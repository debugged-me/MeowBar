import Foundation
import CoreGraphics
import CryptoKit

// Small JSON files in ~/Library/Application Support/MeowBar: last-good usage
// (a relaunch never opens on a blank or an error) and the usage history.
enum AppFiles {
    static let dir = StatuslineBridge.supportDir
    static let usageCache = dir + "/usage-cache.json"
    static let history = dir + "/history.json"
    static let taskLog = dir + "/tasklog.json"

    static func load<T: Decodable>(_ type: T.Type, from path: String) -> T? {
        guard let data = SecureFileStore.read(atPath: path) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to path: String) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(value) else { return }
        _ = SecureFileStore.writeAtomic(data, to: path)
    }
}

// `MeowBar --json` — the running app's last-good numbers for scripts and shell
// prompts. Reads the cache file only; never touches credentials or the network.
enum UsageJSON {
    static func printCached() -> Bool {
        guard let cache = AppFiles.load([ProviderUsage].self, from: AppFiles.usageCache) else {
            FileHandle.standardError.write(Data("No usage cached yet — launch MeowBar first.\n".utf8))
            return false
        }
        let iso = ISO8601DateFormatter()
        let object = UsageExport.object(
            providers: cache.map { $0.normalized() }, iso: iso)
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return false }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
        return true
    }
}

// Light update check: a version.json (written by build.sh next to
// MeowBar.dmg) fetched once a day. The feed is the MeowBarUpdateURL key in
// Info.plist — empty means checks are off.
struct UpdateInfo: Codable, Equatable {
    var version: String
    var url: String       // usually relative to the feed: "MeowBar.dmg"
    var sha256: String?   // hex digest of the final DMG; required for in-app download
    var bytes: Int?
    var notes: String?
}

private final class UpdateRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(EndpointSecurity.updateRedirectAllowed(to:)) == true ? request : nil)
    }
}

private let updateURLSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 120
    return URLSession(configuration: config, delegate: UpdateRedirectDelegate(), delegateQueue: nil)
}()

enum UpdateCheck {
    static var feedURL: URL? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "MeowBarUpdateURL") as? String,
              !s.isEmpty, let url = URL(string: s),
              url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func downloadURL(_ info: UpdateInfo) -> URL? {
        guard let feed = feedURL else { return nil }
        return EndpointSecurity.updateDownloadURL(info.url, feed: feed)
    }

    static func check() async -> UpdateInfo? {
        guard let feed = feedURL else { return nil }
        var req = URLRequest(url: feed)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        guard let (data, resp) = try? await updateURLSession.data(for: req),
              data.count < 64 * 1024,
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let info = try? JSONDecoder().decode(UpdateInfo.self, from: data),
              AppVersion.isNewer(info.version, than: currentVersion),
              downloadURL(info) != nil else { return nil }
        return info
    }

    enum DownloadError: LocalizedError {
        case invalidRelease, checksumMissing, checksumMismatch, sizeMismatch, downloadFailed

        var errorDescription: String? {
            switch self {
            case .invalidRelease: return "The update release metadata is invalid."
            case .checksumMissing: return "This release does not include a SHA-256 checksum, so MeowBar will not install it automatically."
            case .checksumMismatch: return "The downloaded update did not match the release checksum. It was discarded."
            case .sizeMismatch: return "The downloaded update had an unexpected size. It was discarded."
            case .downloadFailed: return "The update could not be downloaded."
            }
        }
    }

    // Downloads the DMG into ~/Downloads only after checking the exact byte
    // count (when supplied) and the SHA-256 published by the release feed.
    // No archive is opened before verification. The feed itself is protected
    // by HTTPS/GitHub release integrity; it is not separately code-signed.
    static func downloadVerified(_ info: UpdateInfo) async throws -> URL {
        guard let url = downloadURL(info) else { throw DownloadError.invalidRelease }
        guard let expectedHex = info.sha256?.lowercased(),
              expectedHex.count == 64, expectedHex.allSatisfy({ $0.isHexDigit }) else {
            throw DownloadError.checksumMissing
        }
        if let bytes = info.bytes, bytes <= 0 || bytes > 200 * 1024 * 1024 {
            throw DownloadError.invalidRelease
        }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 60
        guard let (data, resp) = try? await updateURLSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { throw DownloadError.downloadFailed }
        if let bytes = info.bytes, data.count != bytes { throw DownloadError.sizeMismatch }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedHex else { throw DownloadError.checksumMismatch }
        let safeVersion = String(info.version.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" || $0 == "_"
        })
        let versioned = safeVersion.isEmpty ? "update" : safeVersion
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Downloads")
        var dest = downloads.appendingPathComponent("MeowBar-\(versioned).dmg")
        var suffix = 2
        while FileManager.default.fileExists(atPath: dest.path), suffix < 1000 {
            dest = downloads.appendingPathComponent("MeowBar-\(versioned)-\(suffix).dmg")
            suffix += 1
        }
        guard !FileManager.default.fileExists(atPath: dest.path) else {
            throw DownloadError.downloadFailed
        }
        // Downloads are user files, unlike app-owned cache: a lost race must
        // never replace a same-named file. Write a private temporary sibling,
        // then use moveItem — which fails rather than overwriting an existing
        // destination — and clean the temporary up on failure.
        let tmp = downloads.appendingPathComponent(".meowbar-download-\(UUID().uuidString)")
        guard SecureFileStore.writeAtomic(data, to: tmp.path, prepareParent: false) else {
            throw DownloadError.downloadFailed
        }
        do {
            try FileManager.default.moveItem(at: tmp, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw DownloadError.downloadFailed
        }
        return dest
    }
}

// "Are you at the Mac?" — no permission needed for either signal.
enum UserPresence {
    static var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                eventType: CGEventType(rawValue: ~0)!)
    }

    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
