import Foundation

// Small transport/file guards shared by the app and unit tests.

enum EndpointSecurity {
    // Structural validation for a bearer-token destination. Returns nil for
    // downgrades, userinfo, query/fragment-bearing base URLs and local hosts.
    static func secureBaseURL(_ raw: String) -> URL? {
        guard var u = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              u.scheme?.lowercased() == "https",
              let host = u.host?.lowercased(), !host.isEmpty,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              host != "localhost", !host.hasSuffix(".local"),
              !(u.port != nil && u.port != 443) else { return nil }
        // IP literals are never a legitimate provider destination here. The
        // colon check covers IPv6 forms containing hexadecimal letters.
        if host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return nil }
        if u.path.isEmpty { u = URL(string: "https://" + host)! }
        return u
    }

    static func endpoint(base: URL, pathSuffix: String) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let suffix = pathSuffix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + ([basePath, suffix].filter { !$0.isEmpty }.joined(separator: "/"))
        components.query = nil
        components.fragment = nil
        return components.url
    }

    // The update feed may name a relative DMG or an absolute GitHub asset.
    // Never let a feed update send the user to an unrelated scheme/host.
    static func updateDownloadURL(_ spec: String, feed: URL) -> URL? {
        guard let feedHost = feed.host?.lowercased(),
              let u = URL(string: spec, relativeTo: feed)?.absoluteURL,
              u.scheme?.lowercased() == "https",
              u.user == nil, u.password == nil,
              let host = u.host?.lowercased() else { return nil }
        let absolute = URL(string: spec)?.host != nil
        if !absolute { return host == feedHost ? u : nil }
        return host == feedHost || githubAssetHost(host) ? u : nil
    }

    static func githubAssetHost(_ host: String) -> Bool {
        host == "github.com" || host == "objects.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    // GitHub release downloads redirect to its asset hosts. Redirects anywhere
    // else are refused; the original URL is still validated before downloading.
    static func updateRedirectAllowed(to url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        return githubAssetHost(host)
    }
}


enum SecretRedactor {
    // Defense in depth for diagnostics and provider error strings. MeowBar
    // never intentionally logs credentials; this catches tokens if a server
    // or CLI ever echoes part of a request back.
    static func redact(_ text: String) -> String {
        var out = text
        let patterns = [
            #"devin-session-token\$[^\s\"']+"#,
            #"sk-ant-[A-Za-z0-9_-]+"#,
            #"sk-[A-Za-z0-9_-]{20,}"#,
            #"Bearer\s+[A-Za-z0-9._~+/=-]+"#,
            #"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#,
        ]
        for pattern in patterns {
            out = out.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
        return out
    }
}

enum SecureFileStore {
    // Application Support files are cache/state, not user documents. Keep the
    // directory private and never follow a final-path symlink for app-owned data.
    @discardableResult
    static func prepareDirectory(_ path: String) -> Bool {
        let fm = FileManager.default
        if isSymlink(path) { return false }
        if !fm.fileExists(atPath: path) {
            guard (try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)) != nil else { return false }
        }
        return chmod(path, 0o700) == 0
    }

    static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    @discardableResult
    static func secureFile(_ path: String, mode: mode_t = 0o600) -> Bool {
        guard !isSymlink(path) else { return false }
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        return chmod(path, mode) == 0
    }

    // Owner-only atomic replace: create a fresh mode-0600 sibling with O_EXCL,
    // write it fully, then rename over the destination. rename replaces the
    // symlink itself rather than writing through it.
    @discardableResult
    static func writeAtomic(_ data: Data, to path: String, mode: mode_t = 0o600,
                            prepareParent: Bool = true) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        if prepareParent {
            guard prepareDirectory(dir) else { return false }
        } else {
            guard !isSymlink(dir), FileManager.default.fileExists(atPath: dir) else { return false }
        }
        let tmp = dir + "/.meowbar-write-\(UUID().uuidString)"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard fd >= 0 else { return false }
        var ok = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return true }
            var written = 0
            while written < data.count {
                let n = write(fd, base.advanced(by: written), data.count - written)
                if n <= 0 { return false }
                written += n
            }
            return true
        }
        if close(fd) != 0 { ok = false }
        if ok { ok = chmod(tmp, mode) == 0 }
        if ok { ok = rename(tmp, path) == 0 }
        if !ok { unlink(tmp) }
        return ok
    }

    static func read(atPath path: String) -> Data? {
        guard !isSymlink(path) else { return nil }
        return FileManager.default.contents(atPath: path)
    }
}

struct BackoffPolicy: Equatable {
    var failures = 0
    var nextAttempt = Date.distantPast

    func canAttempt(now: Date = Date()) -> Bool { now >= nextAttempt }

    mutating func success() {
        failures = 0
        nextAttempt = .distantPast
    }

    // Exponential retry with ±25% jitter. `unit` is injectable so tests are
    // deterministic; production passes Double.random(in: 0...1).
    @discardableResult
    mutating func failure(now: Date = Date(), base: TimeInterval = 60,
                          maximum: TimeInterval = 900, unit: Double = 0.5) -> Date {
        failures += 1
        let exp = min(maximum, base * pow(2.0, Double(max(0, failures - 1))))
        let jitter = 0.75 + min(1, max(0, unit)) * 0.5
        nextAttempt = now.addingTimeInterval(exp * jitter)
        return nextAttempt
    }
}
