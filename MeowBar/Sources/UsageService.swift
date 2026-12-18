import Foundation
import CommonCrypto
import SQLite3
import UserNotifications

// MARK: - Errors (models live in Core/Models.swift)

enum UsageError: LocalizedError {
    case noCredentials(String), http(Int, String), refreshFailed(String)
    case actionable(String, ProviderAction?)
    // A local tool started but gave no usable answer; worth a retry.
    case noAnswer(String)

    var errorDescription: String? {
        switch self {
        case .noCredentials(let hint): return hint
        case .http(let code, let hint): return "HTTP \(code). \(hint)"
        case .refreshFailed(let hint): return hint
        case .actionable(let hint, _): return hint
        case .noAnswer(let hint): return hint
        }
    }

    var action: ProviderAction? {
        if case .actionable(_, let a) = self { return a }
        return nil
    }
}

// MARK: - HTTP helper

// Provider requests carry bearer tokens. Refusing redirects means a redirect
// can never forward those credentials to an unexpected destination; callers
// validate the destination URL before constructing the request.
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private let providerURLSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 20
    return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
}()

private func httpRequest(_ url: URL, method: String = "GET",
                         headers: [String: String] = [:], jsonBody: [String: Any]? = nil) async throws -> (Int, Data, [String: String]) {
    var req = URLRequest(url: url)
    req.httpMethod = method
    req.timeoutInterval = 15
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    if let jsonBody {
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
    }
    let (data, resp) = try await providerURLSession.data(for: req)
    let http = resp as? HTTPURLResponse
    let hdrs = (http?.allHeaderFields ?? [:]).reduce(into: [String: String]()) {
        $0["\($1.key)".lowercased()] = "\($1.value)"
    }
    return (http?.statusCode ?? 0, data, hdrs)
}

private func jsonDict(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

// MARK: - CLI discovery and process execution

private func runProcess(_ launch: String, _ args: [String], timeout: TimeInterval = 30,
                        cliPathEnvironment: Bool = false) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: launch)
    p.arguments = args
    if cliPathEnvironment { p.environment = cliEnvironment(for: launch) }
    let (status, out) = ProcessRunner.run(p, timeout: timeout)
    return (status, String(data: out, encoding: .utf8) ?? "")
}

// GUI apps inherit a minimal PATH, so `which` alone misses CLIs installed via
// brew/npm/nvm/volta/asdf/mise/fnm. Search PATH plus the usual manager dirs
// (including versioned subdirs for nvm/fnm/mise): every directory a CLI (or the node runtime an npm-installed CLI needs) may
// live in. A menu bar app launched at login gets PATH=/usr/bin:/bin:… only.
private func cliSearchDirs() -> [String] {
    let home = NSHomeDirectory()
    var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
        .split(separator: ":").map(String.init)
    dirs += [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
        home + "/.local/bin", home + "/.volta/bin", home + "/.npm-global/bin",
        home + "/Library/pnpm", home + "/.yarn/bin",
        home + "/.config/yarn/global/node_modules/.bin",
        home + "/.asdf/shims", home + "/.local/share/mise/shims", home + "/bin",
    ]
    let fm = FileManager.default
    for base in [home + "/.nvm/versions/node", home + "/.local/share/mise/installs/node",
                 home + "/Library/Application Support/fnm/node-versions",
                 home + "/.local/share/fnm/node-versions"] {
        for v in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
            dirs.append("\(base)/\(v)/bin")
        }
    }
    var seen = Set<String>()
    return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
}

// A `#!` script (npm installs are `#!/usr/bin/env node`) needs an
// interpreter on PATH; a native binary doesn't.
private func isScript(_ path: String) -> Bool {
    guard let h = FileHandle(forReadingAtPath: path) else { return false }
    defer { try? h.close() }
    return (try? h.read(upToCount: 2)) == Data("#!".utf8)
}

// Every install of `name`, one per real file, native binaries first. A stale
// npm copy in /opt/homebrew/bin used to shadow the native Codex in
// ~/.local/bin, and died at once without node on the GUI's PATH.
func cliCandidates(_ name: String) -> [String] {
    let fm = FileManager.default
    var seen = Set<String>(), found: [(path: String, script: Bool)] = []
    for d in cliSearchDirs() {
        let p = d + "/" + name
        guard fm.isExecutableFile(atPath: p) else { continue }
        let real = (p as NSString).resolvingSymlinksInPath
        guard seen.insert(real).inserted else { continue }
        found.append((p, isScript(real)))
    }
    return found.filter { !$0.script }.map(\.path) + found.filter(\.script).map(\.path)
}

func cliPath(_ name: String) -> String? { cliCandidates(name).first }

// Environment for a spawned CLI: the GUI's PATH plus every place node and
// friends may live, so script installs can find their interpreter.
func cliEnvironment(for bin: String) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    let real = (bin as NSString).resolvingSymlinksInPath
    let dirs = [(bin as NSString).deletingLastPathComponent,
                (real as NSString).deletingLastPathComponent] + cliSearchDirs()
    var seen = Set<String>()
    env["PATH"] = (dirs + ["/bin", "/usr/sbin", "/sbin"])
        .filter { seen.insert($0).inserted }.joined(separator: ":")
    return env
}

// MARK: - Provider-local credential discovery (read-only)

// Codex usage comes from its CLI's own app-server interface. Claude uses the
// status-line bridge when it has fresh numbers and otherwise Claude Code's
// own sign-in (below). Devin prefers its CLI credentials file and falls back
// to the desktop app's sign-in.

private func devinCredentialsPath() -> String {
    if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"],
       xdg.hasPrefix("/") {
        return xdg + "/devin/credentials.toml"
    }
    return NSHomeDirectory() + "/.local/share/devin/credentials.toml"
}

private func loadDevinCredential() throws -> DevinCLICredential {
    let path = devinCredentialsPath()
    guard let data = SecureFileStore.read(atPath: path),
          let text = String(data: data, encoding: .utf8),
          let cred = DevinCLICredentialParser.parse(text) else {
        throw UsageError.actionable(
            "Devin CLI isn't signed in — sign in with `devin auth login`",
            .runInTerminal("devin auth login"))
    }
    guard EndpointSecurity.secureBaseURL(cred.apiServerURL) != nil else {
        throw UsageError.actionable(
            "Devin's configured API server is not a valid HTTPS endpoint — sign in again with `devin auth login`",
            .runInTerminal("devin auth login"))
    }
    return cred
}

private func devinStatusEndpoint(_ credential: DevinCLICredential) throws -> URL {
    guard let base = EndpointSecurity.secureBaseURL(credential.apiServerURL),
          let url = EndpointSecurity.endpoint(
            base: base,
            pathSuffix: "/exa.seat_management_pb.SeatManagementService/GetUserStatus") else {
        throw UsageError.actionable("Devin's API server URL is invalid", nil)
    }
    return url
}

// MARK: - Claude Code sign-in (restored)
//
// The GUI apps (Claude desktop, editor panels) never run Claude Code's status
// line, so the push bridge alone leaves Claude empty. This is the original,
// working path: read Claude Code's own OAuth item from the login Keychain,
// refresh it when expired, and ask the usage endpoint directly.

private let claudeService = "Claude Code-credentials"

// Keychain accounts holding a "Claude Code-credentials" item (current user
// first). Cached 10 min: dumping the keychain every 30s is wasteful.
private var claudeAccountsCache: (at: Date, accounts: [String])?

private func claudeKeychainAccounts() -> [String] {
    if let c = claudeAccountsCache, Date().timeIntervalSince(c.at) < 600 { return c.accounts }
    var accts = [NSUserName()]
    let loginKeychain = NSHomeDirectory() + "/Library/Keychains/login.keychain-db"
    let (status, dump) = runProcess("/usr/bin/security", ["dump-keychain", loginKeychain])
    defer { if status == 0 { claudeAccountsCache = (Date(), accts) } }
    var acct: String? = nil, isClaude = false
    func flush() {
        if isClaude, let a = acct, !accts.contains(a) { accts.append(a) }
        acct = nil; isClaude = false
    }
    for line in dump.split(separator: "\n") {
        if line.hasPrefix("keychain:") || line.hasPrefix("class:") { flush() }
        if let m = line.range(of: "\"acct\"<blob>=\"[^\"]*\"", options: .regularExpression) {
            acct = String(line[m]).components(separatedBy: "\"")[3]
        }
        if line.contains("\"svce\"<blob>=\"\(claudeService)\"") { isClaude = true }
    }
    flush()
    return accts
}

// Credentials plus the keychain account they came from, so a refresh writes
// back to the same item. Picks the freshest item when duplicates exist.
private func loadClaudeCredentials() throws -> (cred: [String: Any], account: String) {
    var best: (dict: [String: Any], acct: String, exp: Double)? = nil
    for acct in claudeKeychainAccounts() {
        let (status, out) = runProcess("/usr/bin/security",
            ["find-generic-password", "-s", claudeService, "-a", acct, "-w"])
        guard status == 0,
              let dict = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              dict["claudeAiOauth"] is [String: Any] else { continue }
        let exp = claudeExpiresAt(dict)
        if best == nil || exp > best!.exp { best = (dict, acct, exp) }
    }
    if let best { return (best.dict, best.acct) }
    let path = NSHomeDirectory() + "/.claude/.credentials.json"
    if let data = SecureFileStore.read(atPath: path),
       let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       dict["claudeAiOauth"] != nil {
        return (dict, NSUserName())
    }
    throw UsageError.noCredentials("No Claude sign-in found — open Claude Code once to sign in")
}

private func saveClaudeCredentials(_ dict: [String: Any], account: String) {
    guard let data = try? JSONSerialization.data(withJSONObject: dict),
          let json = String(data: data, encoding: .utf8) else { return }
    _ = runProcess("/usr/bin/security", ["add-generic-password", "-U", "-a", account, "-s", claudeService, "-w", json])
}

private func claudeExpiresAt(_ cred: [String: Any]) -> Double {
    guard let oauth = cred["claudeAiOauth"] as? [String: Any] else { return 0 }
    return ProviderParse.number(oauth["expiresAt"]) ?? 0
}

private func refreshClaudeToken(_ cred: [String: Any], account: String) async throws -> [String: Any] {
    guard let oauth = cred["claudeAiOauth"] as? [String: Any],
          let refresh = oauth["refreshToken"] as? String, !refresh.isEmpty else {
        throw UsageError.refreshFailed("Claude sign-in expired — open Claude Code once to renew it")
    }
    let (status, data, _) = try await httpRequest(
        URL(string: "https://api.anthropic.com/v1/oauth/token")!, method: "POST",
        headers: ["User-Agent": "claude-cli/2.0.30 (external, cli)"],
        jsonBody: [
            "client_id": "9d1c250a-e61b-44d9-88ed-5944d1962f5e",
            "grant_type": "refresh_token",
            "refresh_token": refresh,
        ])
    let resp = jsonDict(data)
    guard status == 200, let access = resp["access_token"] as? String else {
        throw UsageError.refreshFailed("Claude sign-in expired and couldn't renew — open Claude Code once")
    }
    var updated = cred
    var newOAuth = oauth
    newOAuth["accessToken"] = access
    if let r = resp["refresh_token"] as? String { newOAuth["refreshToken"] = r }
    let expiresIn = ProviderParse.number(resp["expires_in"]) ?? 28800
    newOAuth["expiresAt"] = (Date().timeIntervalSince1970 + expiresIn) * 1000
    updated["claudeAiOauth"] = newOAuth
    saveClaudeCredentials(updated, account: account)
    return updated
}

// Claude Code renews its own token on startup. When ours is expired and the
// refresh failed, let the CLI renew itself (nothing is sent to the model).
// Backed off 30 min so a signed-out user doesn't respawn it every cycle.
private var claudeReviveBlockedUntil = Date.distantPast

private func reviveClaudeToken() -> Bool {
    guard Date() >= claudeReviveBlockedUntil, let bin = cliPath("claude") else { return false }
    claudeReviveBlockedUntil = Date().addingTimeInterval(30 * 60)
    func fresh() -> Bool {
        guard let (c, _) = try? loadClaudeCredentials() else { return false }
        return claudeExpiresAt(c) > Date().timeIntervalSince1970 * 1000
    }
    _ = runProcess(bin, ["auth", "status"], timeout: 15, cliPathEnvironment: true)
    if fresh() { return true }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "printf '/exit\\n' | \"$0\"", bin]
    p.environment = cliEnvironment(for: bin)
    _ = ProcessRunner.run(p, timeout: 15)
    return fresh()
}

private func claudeAccessToken() async throws -> String {
    var (cred, account) = try loadClaudeCredentials()
    if claudeExpiresAt(cred) < Date().timeIntervalSince1970 * 1000 {
        do {
            cred = try await refreshClaudeToken(cred, account: account)
        } catch {
            if reviveClaudeToken(), let (fresh, acct) = try? loadClaudeCredentials() {
                cred = fresh; account = acct
            } else { throw error }
        }
    }
    guard let oauth = cred["claudeAiOauth"] as? [String: Any],
          let token = oauth["accessToken"] as? String, !token.isEmpty else {
        throw UsageError.noCredentials("No Claude access token — open Claude Code once")
    }
    return token
}

// MARK: - Devin desktop app sign-in (restored)
//
// The Devin desktop app is a VS Code fork: its secrets live in
// state.vscdb under "secret://{...}" keys, each a {"type":"Buffer","data":[…]}
// blob — "v10" + AES-128-CBC ciphertext keyed by PBKDF2-SHA1 of the
// "Devin Safe Storage" Keychain password (Chromium os_crypt convention).
// Used when there is no Devin CLI sign-in.

private let devinDBPath = NSHomeDirectory() +
    "/Library/Application Support/Devin/User/globalStorage/state.vscdb"
private let SQLITE_TRANSIENT_PTR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private func pbkdf2SHA1(password: String, salt: String, iterations: UInt32, keyLen: Int) -> Data? {
    var out = [UInt8](repeating: 0, count: keyLen)
    let ok = password.withCString { pw in salt.withCString { s in
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, strlen(pw), s, strlen(s),
                             CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), iterations,
                             &out, keyLen)
    }}
    return ok == kCCSuccess ? Data(out) : nil
}

private func aes128CBCDecrypt(key: Data, ciphertext: Data) -> Data? {
    var outLen = 0
    var out = [UInt8](repeating: 0, count: ciphertext.count + kCCBlockSizeAES128)
    var iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128) // 16 spaces, per os_crypt
    let ok = key.withUnsafeBytes { k in ciphertext.withUnsafeBytes { c in
        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                CCOptions(kCCOptionPKCS7Padding),
                k.baseAddress, k.count, &iv, c.baseAddress, c.count, &out, out.count, &outLen)
    }}
    return ok == kCCSuccess ? Data(out.prefix(outLen)) : nil
}

private func devinDesktopSecret(_ secretKey: String) throws -> String {
    var db: OpaquePointer?
    guard sqlite3_open_v2(devinDBPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        sqlite3_close(db)
        throw UsageError.noCredentials("Devin app storage not found — sign in to the Devin app first")
    }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    let key = "secret://{\"extensionId\":\"codeium.windsurf\",\"key\":\"\(secretKey)\"}"
    guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = ?", -1, &stmt, nil) == SQLITE_OK else {
        throw UsageError.noCredentials("Devin app storage unreadable")
    }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT_PTR)
    guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
        throw UsageError.noCredentials("Devin session not found — sign in to the Devin app first")
    }
    let blobJSON = String(cString: cStr)
    guard let bytes = (jsonDict(Data(blobJSON.utf8))["data"] as? [Any])?
            .compactMap({ ($0 as? NSNumber)?.uint8Value }),
          bytes.count > 4, bytes[0] == UInt8(ascii: "v") else {
        throw UsageError.noCredentials("Devin session format unrecognized")
    }
    let (status, pw) = runProcess("/usr/bin/security",
        ["find-generic-password", "-s", "Devin Safe Storage", "-a", "Devin Key", "-w"])
    guard status == 0, !pw.isEmpty else {
        throw UsageError.noCredentials("Devin Safe Storage key unavailable — allow access if macOS asks")
    }
    guard let keyData = pbkdf2SHA1(password: pw.trimmingCharacters(in: .whitespacesAndNewlines),
                                   salt: "saltysalt", iterations: 1003, keyLen: 16),
          let plain = aes128CBCDecrypt(key: keyData, ciphertext: Data(bytes.dropFirst(3))),
          let str = String(data: plain, encoding: .utf8) else {
        throw UsageError.noCredentials("Could not decrypt the Devin session")
    }
    return str
}

private func loadDevinDesktopCredential() throws -> DevinCLICredential {
    let sessions = try devinDesktopSecret("windsurf_auth.sessions")
    let server = (try? devinDesktopSecret("windsurf_auth.apiServerUrl")) ?? "https://server.codeium.com"
    guard let arr = try? JSONSerialization.jsonObject(with: Data(sessions.utf8)) as? [[String: Any]],
          let token = arr.first?["accessToken"] as? String, !token.isEmpty else {
        throw UsageError.noCredentials("No Devin session — sign in to the Devin app first")
    }
    guard EndpointSecurity.secureBaseURL(server) != nil else {
        throw UsageError.noCredentials("Devin's configured API server is not a valid HTTPS endpoint")
    }
    return DevinCLICredential(accessToken: token, apiServerURL: server)
}

// How much of a transcript the turn trackers read the first time they see it.
private let tailBytes: UInt64 = 256 * 1024

// Codex persists explicit task_started/task_complete markers in each local
// rollout. Reading those markers is more accurate than CPU alone because an
// IDE task remains active while it waits on the model or a tool. Files are
// consumed incrementally, so the 2-second activity check only reads new bytes.
private final class CodexTurnTracker: @unchecked Sendable {
    private struct State {
        var offset: UInt64 = 0
        var active = false
        var seen = Date()
    }

    private var states: [String: State] = [:]
    private var nextPrune = Date.distantPast
    private let lock = NSLock()

    func isActive(rolloutPath: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let handle = FileHandle(forReadingAtPath: rolloutPath) else { return false }
        defer { try? handle.close() }

        let end = handle.seekToEndOfFile()
        var state = states[rolloutPath] ?? State()
        if end < state.offset { state = State() }
        // Small overlap protects against observing a line while it is being
        // appended. Reprocessing a marker is harmless because it is a state.
        // First sight reads only the tail: rollouts run to many MB, and the
        // latest markers are all that matter (a cut first line just fails to
        // parse).
        let start = state.offset == 0 ? end - min(end, tailBytes) : state.offset - min(state.offset, 4096)
        handle.seek(toFileOffset: start)
        let data = handle.readDataToEndOfFile()
        for line in data.split(separator: 0x0A) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  json["type"] as? String == "event_msg",
                  let payload = json["payload"] as? [String: Any],
                  let marker = payload["type"] as? String else { continue }
            if marker == "task_started" { state.active = true }
            if marker == "task_complete" { state.active = false }
        }
        state.offset = end
        state.seen = Date()
        states[rolloutPath] = state
        // One entry per rollout path ever seen: sweep states untouched for
        // 2h (long off the recent-threads query) or they'd grow for weeks.
        if state.seen >= nextPrune {
            nextPrune = state.seen.addingTimeInterval(600)
            states = states.filter { state.seen.timeIntervalSince($0.value.seen) < 2 * 3600 }
        }
        return state.active
    }
}

private let codexTurnTracker = CodexTurnTracker()

private final class ClaudeTurnTracker: @unchecked Sendable {
    private struct State {
        var offset: UInt64 = 0
        var active = false
    }

    private var states: [String: State] = [:]
    private var candidates: [String] = []
    private var discoverAfter = Date.distantPast
    private let lock = NSLock()

    func hasActiveTurn() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        if now >= discoverAfter {
            candidates = discoverRecentTranscripts()
            discoverAfter = now.addingTimeInterval(10)
            // Offsets for transcripts that left the recent set are dead
            // weight — dropping them keeps `states` bounded indefinitely.
            let keep = Set(candidates)
            states = states.filter { keep.contains($0.key) }
        }
        for path in candidates {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) < 15 * 60 else { continue }
            if update(path: path) { return true }
        }
        return false
    }

    private func discoverRecentTranscripts() -> [String] {
        let root = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [(String, Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate else { continue }
            found.append((url.path, modified))
        }
        return found.sorted { $0.1 > $1.1 }.prefix(12).map(\.0)
    }

    private func update(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let end = handle.seekToEndOfFile()
        var state = states[path] ?? State()
        if end < state.offset { state = State() }
        let start = state.offset == 0 ? end - min(end, tailBytes) : state.offset - min(state.offset, 4096)
        handle.seek(toFileOffset: start)
        let data = handle.readDataToEndOfFile()
        for line in data.split(separator: 0x0A) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = json["type"] as? String else { continue }
            if type == "user" { state.active = true }
            if type == "assistant",
               let message = json["message"] as? [String: Any],
               let stop = message["stop_reason"] as? String {
                if stop == "end_turn" || stop == "stop_sequence" { state.active = false }
                else if stop == "tool_use" { state.active = true }
            }
        }
        state.offset = end
        states[path] = state
        return state.active
    }
}

private let claudeTurnTracker = ClaudeTurnTracker()

// Devin app turns, read from User/acp-messages/<session>.db (one row per
// streamed ACP update; rules in Core/DevinActivity.swift). Only sessions
// written in the last 15 min are opened, read-only.
private final class DevinTurnTracker: @unchecked Sendable {
    private let dir = NSHomeDirectory() + "/Library/Application Support/Devin/User/acp-messages"
    private let lock = NSLock()

    func hasActiveTurn() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default, now = Date()
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return false }
        var recent: [(path: String, written: Date)] = []
        for name in names where name.hasSuffix(".db") {
            let path = dir + "/" + name
            // WAL mode: rows land in the -wal file first.
            let written = [path, path + "-wal"]
                .compactMap { (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
                .max() ?? .distantPast
            if now.timeIntervalSince(written) < 15 * 60 { recent.append((path, written)) }
        }
        for s in recent.sorted(by: { $0.written > $1.written }).prefix(3)
            where DevinActivity.isActive(rows: latestRows(s.path), quietFor: now.timeIntervalSince(s.written)) {
            return true
        }
        return false
    }

    // Newest write to any session db — powers "last active" in the popover.
    // Unlike hasActiveTurn there's no recency gate: yesterday counts.
    func lastActivity() -> Date? {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        var latest = Date.distantPast
        for name in names where name.hasSuffix(".db") {
            let path = dir + "/" + name
            let written = [path, path + "-wal"]
                .compactMap { (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
                .max() ?? .distantPast
            if written > latest { latest = written }
        }
        return latest == .distantPast ? nil : latest
    }

    private func latestRows(_ path: String) -> [DevinActivity.Row] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT kind, json_extract(payload, '$.content.status') FROM messages ORDER BY position DESC LIMIT 5"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [DevinActivity.Row] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(DevinActivity.Row(
                kind: sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "",
                status: sqlite3_column_text(stmt, 1).map { String(cString: $0) }))
        }
        return rows
    }
}

private let devinTurnTracker = DevinTurnTracker()
private let procScan = ProcScan()

private func codexIDEHasActiveTask() -> Bool {
    let codexHome = NSHomeDirectory() + "/.codex"
    let fm = FileManager.default
    let candidates = ((try? fm.contentsOfDirectory(atPath: codexHome)) ?? [])
        .filter { $0.range(of: #"^state_[0-9]+\.sqlite$"#, options: .regularExpression) != nil }
        .map { codexHome + "/" + $0 }
        .sorted {
            let a = (try? fm.attributesOfItem(atPath: $0)[.modificationDate] as? Date) ?? .distantPast
            let b = (try? fm.attributesOfItem(atPath: $1)[.modificationDate] as? Date) ?? .distantPast
            return a > b
        }
    guard let dbPath = candidates.first else { return false }

    var db: OpaquePointer?
    guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    let sql = "SELECT rollout_path FROM threads WHERE archived = 0 ORDER BY updated_at_ms DESC LIMIT 4"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
    defer { sqlite3_finalize(stmt) }
    while sqlite3_step(stmt) == SQLITE_ROW {
        guard let cPath = sqlite3_column_text(stmt, 0) else { continue }
        let path = String(cString: cPath)
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let modified = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < 15 * 60 else { continue }
        if codexTurnTracker.isActive(rolloutPath: path) { return true }
    }
    return false
}

// MARK: - Usage fetches

enum UsageService {

    // True when the claude/codex/devin CLI process exists and is burning CPU
    // (an idle REPL sits ~0%), or its local transcript shows a turn in
    // flight. The CPU check matches case-sensitively so the "Devin" IDE app
    // (capital D, busy with UI) doesn't count — its agent turns come from the
    // ACP session log instead.
    static func activeCLIs() -> (claude: Bool, codex: Bool, devin: Bool, devinLastActive: Date?) {
        // Executable names (ucomm) — a path can hide `codex`/`claude` when
        // they live inside an editor extension. Read in-process (libproc),
        // not by spawning `ps` every 2s.
        let procs = procScan.sample(names: ["claude", "codex", "devin", "Devin"])
        let codexTurnActive = codexIDEHasActiveTask()
        let claudeTurnActive = claudeTurnTracker.hasActiveTurn()
        let devinTurnActive = devinTurnTracker.hasActiveTurn()
        var c = false, x = false, d = false
        var claudeExists = false, codexExists = false, devinExists = false
        for proc in procs {
            let executable = proc.name
            // Ignore only the short-lived processes MeowBar itself launches
            // (codex app-server for usage data, the session-clock prompt).
            // An IDE-owned app-server can represent real work.
            if meowbarSpawned.contains(proc.pid) { continue }
            if executable == "claude" { claudeExists = true }
            if executable == "codex" { codexExists = true }
            if executable == "devin" || executable == "Devin" { devinExists = true }
            guard proc.cpuPercent > 1.5 else { continue }
            switch executable {
            case "claude": c = true
            case "codex": x = true
            case "devin": d = true
            default: break
            }
        }
        c = c || (claudeExists && claudeTurnActive)
        x = x || (codexExists && codexTurnActive)
        d = d || (devinExists && devinTurnActive)
        return (c, x, d, devinTurnTracker.lastActivity())
    }

    // Claude usage is push-only: Claude Code's documented statusLine input
    // carries rate_limits after real Claude work. MeowBar deliberately does
    // not read Claude's Keychain item or call its undocumented OAuth usage
    // endpoint. `auth status` is the CLI's own read-only account check and
    // also supplies the plan label; account identity fields are discarded.
    private struct ClaudeAuthState {
        var installed = false
        var loggedIn: Bool? = nil
        var method: String? = nil
        var provider: String? = nil
        var apiKeySource: String? = nil
        var plan: String? = nil
    }

    private static var claudeAuthProbe: (state: ClaudeAuthState, at: Date)?

    private static func probeClaudeAuth(force: Bool = false) -> ClaudeAuthState {
        if !force, let probe = claudeAuthProbe,
           Date().timeIntervalSince(probe.at) < 300 { return probe.state }
        var state = ClaudeAuthState()
        if let bin = cliPath("claude") {
            state.installed = true
            // Current Claude Code emits JSON by default (`--text` is the
            // human format). Older builds needed --json; use that only as a
            // compatibility fallback when the documented form did not parse.
            var (_, out) = runProcess(bin, ["auth", "status"], timeout: 15,
                                      cliPathEnvironment: true)
            var st = jsonDict(Data(out.utf8))
            if st.isEmpty {
                (_, out) = runProcess(bin, ["auth", "status", "--json"], timeout: 15,
                                      cliPathEnvironment: true)
                st = jsonDict(Data(out.utf8))
            }
            if !st.isEmpty {
                state.loggedIn = st["loggedIn"] as? Bool
                state.method = st["authMethod"] as? String
                state.provider = st["apiProvider"] as? String
                state.apiKeySource = st["apiKeySource"] as? String
                state.plan = PlanNames.display(st["subscriptionType"] as? String)
            }
        }
        claudeAuthProbe = (state, Date())
        return state
    }

    private static func applyClaudeAuthProblem(_ state: ClaudeAuthState, to u: inout ProviderUsage) -> Bool {
        if !state.installed {
            u.error = "Claude Code isn't installed on this Mac"
            return true
        }
        if state.loggedIn == false {
            u.error = "Claude Code isn't signed in"
            u.action = .runInTerminal("claude auth login")
            return true
        }
        if ClaudeAuthClassifier.metered(method: state.method,
                                        provider: state.provider,
                                        apiKeySource: state.apiKeySource) {
            u.error = "Claude Code is signed in with metered billing, which has no plan limits to show"
            return true
        }
        return false
    }

    // The usage endpoint is aggressively rate-limited (429 + Retry-After).
    // Keep last-good numbers and back off 1 → 2 → 4 … 15 min instead of
    // blanking the popover.
    private static var claudeCache: ProviderUsage? = nil
    private static var claudeBlockedUntil: Date = .distantPast
    private static var claude429Streak = 0

    // Plan label from Claude Code's own credential blob, when `claude auth
    // status` isn't available (GUI-only installs).
    private static func keychainPlan() -> String? {
        guard let (cred, _) = try? loadClaudeCredentials(),
              let oauth = cred["claudeAiOauth"] as? [String: Any] else { return nil }
        return PlanNames.display((oauth["subscriptionType"] as? String)
            ?? (oauth["rateLimitTier"] as? String))
    }

    static func fetchClaude(force: Bool = false) async -> ProviderUsage {
        let auth = probeClaudeAuth(force: force)

        // 1. Fresh numbers pushed by the status line (terminal `claude`).
        if StatuslineBridge.isInstalled,
           var bridged = ClaudeSnapshotParser.usage(from: StatuslineBridge.snapshot() ?? [:]) {
            bridged.note = bridged.note ?? auth.plan
            return bridged
        }

        // 2. Otherwise ask the usage endpoint with Claude Code's own sign-in.
        // This is what makes the GUI apps (desktop, editor panels) work: they
        // never render a status line.
        var u = ProviderUsage(name: "Claude")
        u.note = auth.plan
        if auth.installed, applyClaudeAuthProblem(auth, to: &u) { return u }
        if var cached = claudeCache, Date() < claudeBlockedUntil {
            cached.isStale = true
            return cached
        }
        do {
            var token = try await claudeAccessToken()
            if u.note == nil { u.note = keychainPlan() }
            var retried = false
            while true {
                let (status, data, hdrs) = try await httpRequest(
                    URL(string: "https://api.anthropic.com/api/oauth/usage")!,
                    headers: ["Authorization": "Bearer \(token)", "anthropic-beta": "oauth-2025-04-20"])
                if status == 429 {
                    let backoff = min(900, 60 * pow(2, Double(claude429Streak)))
                    let wait = max(Double(hdrs["retry-after"] ?? "") ?? 0, backoff)
                    claude429Streak += 1
                    claudeBlockedUntil = Date().addingTimeInterval(wait)
                    if var cached = claudeCache { cached.isStale = true; return cached }
                    throw UsageError.actionable(
                        "Anthropic is rate-limiting usage checks — retrying \(Notifier.countdown(to: claudeBlockedUntil))", nil)
                }
                if (status == 401 || status == 403) && !retried && reviveClaudeToken() {
                    // Claude Code renewed itself — reload and retry once.
                    retried = true
                    token = try await claudeAccessToken()
                    continue
                }
                guard status == 200 else {
                    if status == 401 || status == 403 {
                        throw UsageError.http(status, "Claude sign-in rejected — open Claude Code once to renew it")
                    }
                    throw UsageError.http(status, "Claude usage unavailable")
                }
                claude429Streak = 0
                let json = jsonDict(data)
                u.session = claudeWindow(json, keys: ["five_hour", "fiveHour", "session", "session_5h"], seconds: 18000)
                u.weekly = claudeWindow(json, keys: ["seven_day", "sevenDay", "weekly", "week"], seconds: 604800)
                u.extras = claudeExtras(json)
                claudeCache = u
                return u
            }
        } catch {
            u.error = SecretRedactor.redact(error.localizedDescription)
            u.action = (error as? UsageError)?.action
            if u.action == nil, let ue = error as? UsageError {
                switch ue {
                case .refreshFailed, .noCredentials: u.action = .renewClaude
                case .http(let code, _) where code == 401 || code == 403: u.action = .renewClaude
                default: break
                }
            }
            return u
        }
    }

    // Per-model and ancillary windows (seven_day_sonnet, seven_day_opus, …)
    // come back next to the base pair; label and span come from the key.
    private static func claudeExtras(_ json: [String: Any]) -> [NamedWindow]? {
        var out: [NamedWindow] = []
        for (key, val) in json {
            guard let label = ExtraWindows.label(forKey: key),
                  let w = claudeWindow([key: val], keys: [key],
                      seconds: ExtraWindows.windowSeconds(forKey: key) ?? 604800),
                  w.resetsAt != nil || w.usedPercent > 0
            else { continue }
            out.append(NamedWindow(label: label, window: w))
        }
        return out.isEmpty ? nil : out.sorted { $0.label < $1.label }
    }

    private static func claudeWindow(_ json: [String: Any], keys: [String], seconds: TimeInterval) -> UsageWindow? {
        for k in keys {
            guard let w = json[k] as? [String: Any] else { continue }
            var win = UsageWindow(windowSeconds: seconds)
            win.usedPercent = min(100, max(0, ProviderParse.number(w["utilization"])
                ?? ProviderParse.number(w["used_percent"]) ?? 0))
            for rk in ["resets_at", "reset_at"] {
                if let s = w[rk] as? String { win.resetsAt = ProviderParse.iso8601(s) }
                else if let d = ProviderParse.unixDate(w[rk]) { win.resetsAt = d }
            }
            return win.hasImpossibleReset() ? nil : win
        }
        return nil
    }

    // Codex uses the CLI's documented `app-server` JSON-RPC surface. It is
    // read-only: no auth.json reads, no token refresh and no credential writes.
    private static var codexCache: ProviderUsage? = nil
    private static var codexBackoff = BackoffPolicy()

    private static func backedOffUsage(name: String, cache: ProviderUsage?,
                                       backoff: BackoffPolicy) -> ProviderUsage? {
        guard !backoff.canAttempt() else { return nil }
        if var cached = cache {
            cached.isStale = true
            return cached
        }
        var u = ProviderUsage(name: name)
        u.error = "\(name) is backing off after repeated failures — retrying \(Notifier.countdown(to: backoff.nextAttempt))"
        return u
    }

    static func fetchCodex(force: Bool = false) async -> ProviderUsage {
        if !force, let u = backedOffUsage(name: "Codex", cache: codexCache, backoff: codexBackoff) {
            return u
        }
        do {
            let u = try await codexViaAppServer()
            codexBackoff.success()
            codexCache = u.hasData ? u : nil
            return u
        } catch {
            let usageError = error as? UsageError
            // User-actionable states are configuration facts, not transient
            // failures. Everything else backs off with jitter so a crashing
            // app-server is not respawned every 30 seconds.
            if usageError?.action == nil {
                codexBackoff.failure(unit: Double.random(in: 0...1))
                if var cached = codexCache {
                    cached.isStale = true
                    return cached
                }
            }
            var u = ProviderUsage(name: "Codex")
            u.error = SecretRedactor.redact(error.localizedDescription)
            u.action = usageError?.action
            return u
        }
    }

    // app-server returns richer data than the old HTTP endpoint: auth method
    // (chatgpt vs api-key), planType, per-limit maps, credit info.
    private static func codexViaAppServer() async throws -> ProviderUsage {
        let bins = cliCandidates("codex")
        guard !bins.isEmpty else {
            throw UsageError.actionable("Codex isn't installed on this Mac", nil)
        }
        // Several installs can coexist (native + an old npm copy). Use the
        // first that answers; report the first failure if none do.
        let rpc = try await Task.detached(priority: .utility) { () throws -> [Int: [String: Any]] in
            var firstError: Error?
            for bin in bins {
                do { return try CodexRPC.run(binary: bin) } catch { firstError = firstError ?? error }
            }
            throw firstError ?? UsageError.noAnswer("Codex didn't answer")
        }.value
        var u = ProviderUsage(name: "Codex")
        if let errMsg = (rpc[2]?["error"] as? [String: Any])?["message"] as? String
            ?? (rpc[3]?["error"] as? [String: Any])?["message"] as? String {
            let lower = errMsg.lowercased()
            if lower.contains("not signed in") || lower.contains("not logged in")
                || lower.contains("authentication required") || lower.contains("unauthorized") {
                u.error = "Codex is installed but not signed in"
                u.action = .runInTerminal("codex login")
                u.fetchedAt = Date()
                return u
            }
            throw UsageError.actionable(SecretRedactor.redact(errMsg), nil)
        }
        guard let acctRes = rpc[2]?["result"] as? [String: Any],
              let rlRes = rpc[3]?["result"] as? [String: Any] else {
            throw UsageError.noAnswer("Codex didn't answer")
        }
        let account = acctRes["account"] as? [String: Any]
        if let account, let type = account["type"] as? String, type != "chatgpt" {
            let mode: String
            switch type {
            case "apiKey": mode = "an API key"
            case "amazonBedrock": mode = "Amazon Bedrock"
            case "gcp": mode = "Google Cloud Vertex AI"
            default: mode = "a non-ChatGPT sign-in"
            }
            u.error = "Codex is signed in with \(mode), which has no ChatGPT plan limits to show"
            u.action = .runInTerminal("codex login")
            return u
        }
        if acctRes["account"] == nil || (acctRes["account"] as? [String: Any]) == nil {
            // Signed out: account/read answers with no account object.
            if let requires = acctRes["requiresOpenaiAuth"] as? Bool, requires {
                u.error = "Codex is installed but not signed in"
                u.action = .runInTerminal("codex login")
                return u
            }
        }
        u = CodexUsageParser.usage(accountResult: acctRes, rateLimitResult: rlRes)
        if !u.hasData { u.error = "Codex hasn't reported any limits yet — they appear after you first use Codex" }
        return u
    }

    // Devin quota: daily + weekly remaining percentages from the Connect-RPC
    // endpoint the Devin CLI itself uses. The endpoint is not yet documented
    // as a stable public interface, so this integration is deliberately
    // read-only, redirect-free and conservative about backoff. The documented
    // CLI credentials file is re-read for each refresh rather than keeping a
    // long-lived token copy in MeowBar memory.
    private static var devinCache: ProviderUsage? = nil
    private static var devinBackoff = BackoffPolicy()

    // Desktop-app credentials need a Keychain read; cache them, and after a
    // failure (denied prompt, signed out) wait 30 min so macOS doesn't ask
    // again every refresh.
    private static var devinDesktopCred: DevinCLICredential? = nil
    private static var devinDesktopBlockedUntil = Date.distantPast

    private static func devinCredential() throws -> (DevinCLICredential, desktop: Bool) {
        if let cli = try? loadDevinCredential() { return (cli, false) }
        if let cached = devinDesktopCred { return (cached, true) }
        guard Date() >= devinDesktopBlockedUntil else {
            throw UsageError.noCredentials("Devin isn't signed in — sign in to the Devin app")
        }
        do {
            let c = try loadDevinDesktopCredential()
            devinDesktopCred = c
            return (c, true)
        } catch {
            devinDesktopBlockedUntil = Date().addingTimeInterval(30 * 60)
            throw error
        }
    }

    static func fetchDevin(force: Bool = false) async -> ProviderUsage {
        if !force, let u = backedOffUsage(name: "Devin", cache: devinCache, backoff: devinBackoff) {
            return u
        }
        do {
            let (cred, desktop) = try devinCredential()
            let endpoint = try devinStatusEndpoint(cred)
            let version = UpdateCheck.currentVersion
            // The desktop app's token is accepted with the app's own client
            // metadata (the request it makes itself); the CLI token with ours.
            let metadata: [String: Any] = desktop
                ? ["api_key": cred.accessToken,
                   "ide_name": "windsurf", "ide_version": "3.10.67",
                   "extension_name": "windsurf", "extension_version": "3.10.67",
                   "locale": "en", "os_name": "macos", "os_arch": "arm64"]
                : ["apiKey": cred.accessToken,
                   "ideName": "meowbar", "ideVersion": version,
                   "extensionName": "meowbar", "extensionVersion": version,
                   "locale": "en", "osName": "macos", "osArch": "arm64"]
            let (status, data, _) = try await httpRequest(
                endpoint,
                method: "POST",
                headers: ["Connect-Protocol-Version": "1"],
                jsonBody: ["metadata": metadata])
            let json = jsonDict(data)
            if status == 401 || status == 403 || (json["code"] as? String == "unauthenticated") {
                // A rejected token is user-actionable, but retrying it every
                // 30s is still pointless. Back off; a manual refresh bypasses.
                devinBackoff.failure(now: Date(), base: 300, maximum: 1800,
                                     unit: Double.random(in: 0...1))
                if desktop {
                    devinDesktopCred = nil   // rotated — re-read next time
                    throw UsageError.actionable("Devin session rejected — open the Devin app to sign in again",
                                                .openApp("Devin"))
                }
                throw UsageError.actionable(
                    "Devin session rejected — sign in again with `devin auth login`",
                    .runInTerminal("devin auth login"))
            }
            guard status == 200 else {
                throw UsageError.http(status, "Devin usage unavailable")
            }
            let u = DevinUsageParser.usage(userStatus: json)
            // A syntactically valid answer is a successful sync even when the
            // plan simply has no quota windows to show.
            devinBackoff.success()
            devinCache = u.hasData ? u : nil
            return u
        } catch {
            let usageError = error as? UsageError
            if usageError?.action == nil {
                devinBackoff.failure(unit: Double.random(in: 0...1))
                if var cached = devinCache {
                    cached.isStale = true
                    return cached
                }
            }
            var u = ProviderUsage(name: "Devin")
            u.error = SecretRedactor.redact(error.localizedDescription)
            u.action = usageError?.action
            return u
        }
    }

    // Popover action buttons. runInTerminal opens Terminal with the command
    // visible; the user chose the action explicitly from the error card.
    static func perform(_ action: ProviderAction) {
        switch action {
        case .installStatusline:
            try? StatuslineBridge.install()
        case .renewClaude:
            // User-triggered: skip the revive back-off.
            claudeReviveBlockedUntil = .distantPast
            _ = reviveClaudeToken()
        case .runInTerminal(let cmd):
            let safe = cmd
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let src = """
                tell application "Terminal" to activate
                tell application "Terminal" to do script "\(safe)"
                """
            var err: NSDictionary?
            NSAppleScript(source: src)?.executeAndReturnError(&err)
        case .openApp(let name):
            _ = runProcess("/usr/bin/open", ["-a", name])
        }
    }


}

// MARK: - Notifications

enum Notifier {
    private static var lastLevel: [String: Int] = [:]
    private static var lastReset: [String: Date] = [:]
    // Reset instants a ~15m heads-up already fired for — one per reset.
    private static var headsUpSent: [String: Date] = [:]
    // Spike alerts re-arm only after the rolling burn cools off.
    private static var spikeArmed: [String: Bool] = [:]

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // `others` lets a limit warning point at a tool that still has headroom.
    // `active` is any agent running — Settings can hold nudges until then.
    static func evaluate(_ u: ProviderUsage, others: [ProviderUsage] = [], active: Bool = true) {
        let d = UserDefaults.standard
        // First launch: defaults register as true
        let on = { d.object(forKey: $0) == nil ? true : d.bool(forKey: $0) }
        let nudgeNow = !d.bool(forKey: "meowbar.nudgeOnlyActive") || active
        let now = Date()
        var wins: [(String, UsageWindow)] =
            [("session", u.session), ("weekly", u.weekly)].compactMap {
                pair in pair.1.map { (pair.0, $0) } }
        for e in u.extras ?? [] { wins.append((e.label.lowercased(), e.window)) }
        wins = wins.filter { !$0.1.isUnknown(now: now) }
        for (label, w) in wins {
            let key = "\(u.name) \(label)"
            if let reset = w.resetsAt {
                if on("meowbar.alertReset"), let prev = lastReset[key],
                   reset > prev.addingTimeInterval(60) {
                    notify("\(u.name) \(label) limit reset", body: "Fresh window started.")
                }
                // ~15m out: a last call to burn the window's leftovers (or a
                // "back soon" when maxed). Marked sent even when skipped so a
                // mid-range window doesn't fire at the boundary every launch.
                if on("meowbar.alertPreReset"), nudgeNow {
                    let t = reset.timeIntervalSince(now)
                    if t > 0, t <= 15 * 60, headsUpSent[key] != reset {
                        headsUpSent[key] = reset
                        let left = 100 - w.usedPercent
                        if left >= 15 {
                            notify("\(u.name) \(label) resets in ~15m",
                                   body: "\(Int(left))% unused — spend it before it rolls over.")
                        } else if w.usedPercent >= 95 {
                            notify("\(u.name) \(label) unlocks in ~15m",
                                   body: "The window resets soon — queue your next task.")
                        }
                    }
                }
                lastReset[key] = reset
            }
            var level = 0
            if on("meowbar.alert95"), w.usedPercent >= 95 { level = 95 }
            else if on("meowbar.alert90"), w.usedPercent >= 90 { level = 90 }
            else if on("meowbar.alert75"), w.usedPercent >= 75 { level = 75 }
            let prev = lastLevel[key] ?? 0
            if nudgeNow, level > prev {
                var body = w.resetsAt.map { "Resets \(Self.countdown(to: $0))." } ?? ""
                if level >= 90,
                   let alt = UsageAdvisor.bestAlternative(in: others, excluding: u.name, now: now) {
                    body += (body.isEmpty ? "" : " ") + alt.summary + "."
                }
                notify("\(u.name) \(label): \(Int(w.usedPercent))% used", body: body)
            }
            lastLevel[key] = w.usedPercent < 70 ? 0 : max(prev, level)
        }
    }

    // Points burned in the last 30 min over the line where an even pace can't
    // explain it — the runaway-task tripwire. Weekly budgets spike at 15 pts
    // (~10x even pace); daily/session meters at 30. Re-arms once the rolling
    // half-hour burn cools below half the threshold.
    static func evaluateSpike(_ u: ProviderUsage, samples: [UsageSample], active: Bool = true) {
        let d = UserDefaults.standard
        let on = d.object(forKey: "meowbar.alertSpike") == nil || d.bool(forKey: "meowbar.alertSpike")
        let weeklyBased = samples.contains { $0.weekly != nil }
        let unit: String
        if weeklyBased { unit = "weekly" }
        else { unit = (u.session?.windowSeconds ?? 0) >= 86400 ? "daily" : "session" }
        let threshold = weeklyBased ? 15.0 : 30.0
        let burned = UsageHistory.recentBurn(samples, within: 1800)
        if burned < threshold * 0.5 { spikeArmed[u.name] = false }
        guard on, burned >= threshold, spikeArmed[u.name] != true else { return }
        if d.bool(forKey: "meowbar.nudgeOnlyActive"), !active { return }
        spikeArmed[u.name] = true
        notify("\(u.name) is burning fast",
               body: "+\(Int(burned.rounded()))% of the \(unit) limit in the last 30 min — check for a runaway task.")
    }

    private static func notify(_ title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    static func countdown(to date: Date) -> String { Countdown.long(to: date) }
}

// MARK: - Claude statusline bridge
//
// Optionally installs `meowbar-statusline` as Claude Code's statusLine
// command. Claude Code then PUSHES fresh rate_limits on every render — no
// polling, no 429s, always current. The helper chains to the user's original
// statusline so their prompt is unchanged. Everything reversible: the prior
// settings.json is backed up and the original statusLine command is stored
// for chaining + restore.

enum StatuslineBridge {
    static let supportDir = NSHomeDirectory() + "/Library/Application Support/MeowBar"
    static let helperPath = supportDir + "/meowbar-statusline"
    static let snapshotPath = supportDir + "/claude-statusline.json"
    static let originalPath = supportDir + "/original-statusline.json"
    static let claudeSettingsPath = NSHomeDirectory() + "/.claude/settings.json"

    // `.claude/settings.json` is sometimes itself a dotfiles symlink. Resolve it
    // deliberately so the atomic replace updates the target and leaves the
    // user's symlink intact. App-owned files below never follow symlinks.
    private static var resolvedSettingsPath: String {
        URL(fileURLWithPath: claudeSettingsPath).resolvingSymlinksInPath().path
    }

    private struct SettingsDocument {
        var settings: [String: Any]
        var originalData: Data?
        var path: String
        var mode: mode_t
    }

    private static func loadSettings() throws -> SettingsDocument {
        let path = resolvedSettingsPath
        var st = stat()
        guard stat(path, &st) == 0 else {
            return SettingsDocument(settings: [:], originalData: nil, path: path, mode: 0o600)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw UsageError.actionable("Claude Code's settings.json is not a regular file", nil)
        }
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let settings = obj as? [String: Any] else {
            throw UsageError.actionable("Can't read Claude Code's settings.json", nil)
        }
        return SettingsDocument(settings: settings, originalData: data,
                                path: path, mode: st.st_mode & 0o777)
    }

    // Best-effort edit-conflict detection: if Claude Code or the user changed
    // settings while we prepared ours, do not silently overwrite their edit.
    // The final rename is atomic, although no filesystem CAS exists on macOS.
    private static func ensureUnchanged(_ doc: SettingsDocument) throws {
        let current = FileManager.default.contents(atPath: doc.path)
        if current != doc.originalData {
            throw UsageError.actionable("Claude Code's settings changed while MeowBar was updating them — try again", nil)
        }
    }

    private static func writeSettings(_ settings: [String: Any], doc: SettingsDocument) throws {
        let dir = (doc.path as NSString).deletingLastPathComponent
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir) {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            _ = chmod(dir, 0o700)
        }
        let out = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted])
        guard SecureFileStore.writeAtomic(out, to: doc.path, mode: doc.mode, prepareParent: false) else {
            throw UsageError.actionable("Couldn't update Claude Code's settings.json", nil)
        }
    }

    private static func removeFileIfPresent(_ path: String) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        let kind = st.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFLNK else {
            throw UsageError.actionable("Refusing to remove non-file at \(path)", nil)
        }
        guard unlink(path) == 0 else {
            throw UsageError.actionable("Couldn't remove \(path)", nil)
        }
    }

    // Exact pre-edit copies are small and owner-only. They are recovery data,
    // not diagnostics; keep only the newest few so old settings do not pile up.
    private static func backupBeforeMutation(_ data: Data?, reason: String) {
        guard let data else { return }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let path = supportDir + "/settings-backup-\(df.string(from: Date()))-\(reason).json"
        _ = SecureFileStore.writeAtomic(data, to: path)
        pruneBackups()
    }

    private static func pruneBackups(keep: Int = 5) {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: supportDir)) ?? [])
            .filter { $0.hasPrefix("settings-backup-") && $0.hasSuffix(".json") }
            .sorted()
        for name in names.dropLast(keep) {
            try? removeFileIfPresent(supportDir + "/" + name)
        }
    }

    // Migration/repair for files created by older MeowBar builds: no world-
    // readable cache, backup, snapshot or copied settings, and no symlinked
    // app-owned data. The helper must stay executable.
    static func secureLocalFiles() {
        _ = SecureFileStore.prepareDirectory(supportDir)
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: supportDir)) ?? [] {
            let path = supportDir + "/" + name
            if name == "meowbar-statusline" {
                _ = SecureFileStore.secureFile(path, mode: 0o755)
            } else if name.hasPrefix("settings-backup") || name.hasSuffix(".json") {
                _ = SecureFileStore.secureFile(path, mode: 0o600)
            }
        }
        _ = SecureFileStore.prepareDirectory(supportDir + "/clock")

        // The settings command intentionally points at this stable copy rather
        // than a path inside the .app. Refresh that copy after an app update
        // (and repair it if it disappeared) without touching Claude settings.
        if isInstalled || isBroken,
           let bundled = Bundle.main.path(forAuxiliaryExecutable: "meowbar-statusline")
                ?? Bundle.main.path(forResource: "meowbar-statusline", ofType: nil),
           let bytes = FileManager.default.contents(atPath: bundled),
           FileManager.default.contents(atPath: helperPath) != bytes {
            _ = SecureFileStore.writeAtomic(bytes, to: helperPath, mode: 0o755)
        }
    }

    private static func settingsStatusLine(_ settings: [String: Any]) -> [String: Any]? {
        settings["statusLine"] as? [String: Any]
    }

    static var isInstalled: Bool {
        guard let data = FileManager.default.contents(atPath: resolvedSettingsPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sl = settingsStatusLine(obj),
              let cmd = sl["command"] as? String else { return false }
        return cmd == helperPath
    }

    // Status a coworker can act on: installed vs broken (settings points at a
    // missing helper — e.g. app moved/deleted while enabled).
    static var isBroken: Bool {
        guard let data = FileManager.default.contents(atPath: resolvedSettingsPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sl = settingsStatusLine(obj),
              let cmd = sl["command"] as? String,
              cmd == helperPath else { return false }
        return !FileManager.default.isExecutableFile(atPath: helperPath)
    }

    static func install() throws {
        guard SecureFileStore.prepareDirectory(supportDir) else {
            throw UsageError.actionable("MeowBar's Application Support folder is not safe to use", nil)
        }

        // 1. helper binary: write the bundled bytes to a stable owner-controlled
        //    path. Never remove a directory or write through a symlink here.
        guard let bundled = Bundle.main.path(forAuxiliaryExecutable: "meowbar-statusline")
                ?? Bundle.main.path(forResource: "meowbar-statusline", ofType: nil),
              let bytes = FileManager.default.contents(atPath: bundled) else {
            throw UsageError.actionable("Bridge helper missing from the app bundle — rebuild MeowBar", nil)
        }
        guard SecureFileStore.writeAtomic(bytes, to: helperPath, mode: 0o755) else {
            throw UsageError.actionable("Couldn't install the statusline helper", nil)
        }

        // 2. Read the complete settings object and back it up before changing
        //    exactly one key. Unknown keys are preserved by the dictionary copy.
        let doc = try loadSettings()
        let transformed = StatuslineSettings.installing(into: doc.settings, helperPath: helperPath)
        let currentCommand = settingsStatusLine(doc.settings)?["command"] as? String
        let alreadyInstalled = currentCommand == helperPath
        if !alreadyInstalled { backupBeforeMutation(doc.originalData, reason: "install") }

        // 3. Preserve any existing statusLine object as the chain/restore target.
        //    On a re-install the stored original is deliberately left untouched.
        if !alreadyInstalled {
            if let original = transformed.original {
                let data = try JSONSerialization.data(withJSONObject: original, options: [.prettyPrinted])
                guard SecureFileStore.writeAtomic(data, to: originalPath) else {
                    throw UsageError.actionable("Couldn't preserve the existing Claude status line", nil)
                }
            } else {
                try removeFileIfPresent(originalPath)
            }
        }

        // 4. Install ours. Existing auxiliary keys (for example padding) remain
        //    in place; type/command are the only replaced fields. The object
        //    transformation itself is unit-tested in MeowBarCore.
        try ensureUnchanged(doc)
        try writeSettings(transformed.settings, doc: doc)
    }

    static func uninstall() throws {
        let doc = try loadSettings()
        guard let current = settingsStatusLine(doc.settings),
              current["command"] as? String == helperPath else { return }
        backupBeforeMutation(doc.originalData, reason: "uninstall")

        let original = SecureFileStore.read(atPath: originalPath)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        // Exact restoration of the pre-install object. Any edits made while
        // the bridge was installed are preserved in the timestamped backup.
        let settings = StatuslineSettings.uninstalling(
            from: doc.settings, helperPath: helperPath, original: original)
        try ensureUnchanged(doc)
        try writeSettings(settings, doc: doc)
        try removeFileIfPresent(originalPath)
    }

    // Latest pushed snapshot, if the bridge produced one. App-owned, so the
    // final path must be a regular file rather than a symlink.
    static func snapshot() -> [String: Any]? {
        guard let data = SecureFileStore.read(atPath: snapshotPath) else { return nil }
        return jsonDict(data)
    }
}

// MARK: - codex app-server (JSON-RPC over stdio)

private final class ProcessIDRegistry: @unchecked Sendable {
    private var ids = Set<Int32>()
    private let lock = NSLock()

    func insert(_ id: Int32) {
        lock.lock(); defer { lock.unlock() }
        ids.insert(id)
    }

    func remove(_ id: Int32) {
        lock.lock(); defer { lock.unlock() }
        ids.remove(id)
    }

    func contains(_ id: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.contains(id)
    }
}

private let meowbarSpawned = ProcessIDRegistry()

// MARK: - Session clock

extension UsageService {
    // Opens Claude's 5h window now with a one-word prompt on the cheapest
    // model. Runs in an empty private folder in Claude's restricted mode:
    // user/project/local settings and hooks are ignored, strict MCP config
    // leaves no MCP servers, every built-in tool is disabled and nothing is
    // saved as a resumable session. `--bare` is deliberately not used: it
    // also skips the subscription login this prompt is meant to exercise.
    // Blocking — call off the main thread. True when Claude answered.
    static func startClaudeClock() -> Bool {
        guard let bin = cliPath("claude") else { return false }
        let dir = StatuslineBridge.supportDir + "/clock"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["-p", "hi", "--restricted", "--strict-mcp-config",
                       "--model", "haiku", "--tools", "", "--no-session-persistence",
                       "--disable-slash-commands", "--output-format", "text"]
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        // GUI apps get a minimal PATH; an npm-installed `claude` needs node.
        p.environment = cliEnvironment(for: bin)
        var pid: Int32 = 0
        let (status, reply) = ProcessRunner.run(p, timeout: 90) {
            pid = $0
            meowbarSpawned.insert($0)
        }
        meowbarSpawned.remove(pid)
        return status == 0 && !reply.isEmpty
    }
}

// "Codex didn't answer" plus the one fact that explains it, when stderr has it.
private func codexFailureHint(_ stderr: String) -> String {
    let lower = stderr.lowercased()
    if lower.contains("node: no such file") || lower.contains("env: node") {
        return "Codex needs Node.js, which this Mac's apps can't find. Install the native Codex instead."
    }
    let last = stderr.split(whereSeparator: \.isNewline).last.map(String.init)?
        .trimmingCharacters(in: .whitespaces) ?? ""
    guard !last.isEmpty else { return "Codex didn't answer. Retrying shortly." }
    return "Codex didn't answer: " + SecretRedactor.redact(String(last.prefix(90)))
}

private enum CodexRPC {
    // One-shot session: initialize → initialized → account/read +
    // account/rateLimits/read, then terminate. Read-only; never touches
    // ~/.codex. Server notifications (remoteControl/status etc.) are ignored.
    //
    // Output arrives on a readabilityHandler and the caller waits on a
    // semaphore with a hard 10s deadline. The old loop blocked a Swift
    // concurrency thread in availableData; that pool is only as wide as the
    // CPU count, so a server (or a child of it) holding stdout open would
    // have frozen every refresh after a handful of stalls.
    static func run(binary: String) throws -> [Int: [String: Any]] {
        let p = Process(), inPipe = Pipe(), outPipe = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["app-server"]
        p.standardInput = inPipe
        p.standardOutput = outPipe
        // npm installs need node; the GUI's PATH doesn't have it.
        p.environment = cliEnvironment(for: binary)
        // Keep the tail of stderr so a failure can say why, in words.
        let errPipe = Pipe()
        p.standardError = errPipe
        var errTail = Data()

        let stdin = inPipe.fileHandleForWriting
        // Throwing write: a server that died mid-session is an error, not a
        // crash (SIGPIPE is ignored app-wide; the legacy write() would raise).
        func send(_ msg: [String: Any]) {
            guard var d = try? JSONSerialization.data(withJSONObject: msg) else { return }
            d.append(0x0A)
            try? stdin.write(contentsOf: d)
        }

        let lock = NSLock(), done = DispatchSemaphore(value: 0)
        var responses: [Int: [String: Any]] = [:]
        var buf = Data(), requested = false, finished = false
        // Reads, and the close in `defer`, share `lock`: a late handler call
        // never touches a closed handle. Closed explicitly because a released
        // handle that had a readabilityHandler can keep its fd open.
        outPipe.fileHandleForReading.readabilityHandler = { h in
            lock.lock(); defer { lock.unlock() }
            guard !finished else { return }
            let chunk = h.availableData
            if chunk.isEmpty {
                finished = true; done.signal(); return
            }
            buf += chunk
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = Data(buf[..<nl]); buf = Data(buf[buf.index(after: nl)...])
                guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if let id = j["id"] as? Int { responses[id] = j }
                if !requested, responses[1] != nil {
                    requested = true
                    send(["method": "initialized", "params": [String: Any]()])
                    send(["id": 2, "method": "account/read", "params": ["refreshToken": false]])
                    send(["id": 3, "method": "account/rateLimits/read",
                          "params": ["excludeResetCreditDetails": true]])
                }
            }
            if responses[2] != nil, responses[3] != nil { finished = true; done.signal() }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            lock.lock(); defer { lock.unlock() }
            guard !chunk.isEmpty, !finished else { return }
            errTail = (errTail + chunk).suffix(2048)
        }
        func closeErr() {
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? errPipe.fileHandleForReading.close()
        }

        do { try p.run() } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            closeErr()
            try? stdin.close()
            throw UsageError.noCredentials("Couldn't start Codex: \(error.localizedDescription)")
        }
        let pid = p.processIdentifier
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        meowbarSpawned.insert(pid)
        defer {
            lock.lock()
            finished = true
            outPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            lock.unlock()
            closeErr()
            // EOF is the documented way for a stdio server to finish. Give it
            // a brief grace period, then escalate so a wedged server can never
            // become a permanent child process.
            try? stdin.close()
            if p.isRunning {
                if exited.wait(timeout: .now() + 0.4) == .timedOut {
                    p.terminate()
                    if exited.wait(timeout: .now() + 0.8) == .timedOut {
                        kill(pid, SIGKILL)
                        _ = exited.wait(timeout: .now() + 1)
                    }
                }
            } else {
                // Process termination handlers are delivered asynchronously;
                // this reap is normally already complete.
                _ = exited.wait(timeout: .now() + 0.2)
            }
            meowbarSpawned.remove(pid)
        }
        send(["id": 1, "method": "initialize",
              "params": ["clientInfo": ["name": "meowbar", "version": "1.0"]]])

        // Watchdog: a stuck server must never block a refresh cycle.
        _ = done.wait(timeout: .now() + 10)
        lock.lock()
        let result = responses
        let stderrText = String(decoding: errTail, as: UTF8.self)
        lock.unlock()
        guard result[2] != nil, result[3] != nil else {
            throw UsageError.noAnswer(codexFailureHint(stderrText))
        }
        return result
    }
}
