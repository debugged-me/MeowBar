import Foundation
import SQLite3
import UserNotifications

// MARK: - Errors (models live in Core/Models.swift)

enum UsageError: LocalizedError {
    case noCredentials(String), http(Int, String), refreshFailed(String)
    case actionable(String, ProviderAction?)

    var errorDescription: String? {
        switch self {
        case .noCredentials(let hint): return hint
        case .http(let code, let hint): return "HTTP \(code). \(hint)"
        case .refreshFailed(let hint): return hint
        case .actionable(let hint, _): return hint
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

private func cliEnvironment(for binary: String? = nil) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    var dirs: [String] = []
    if let binary { dirs.append((binary as NSString).deletingLastPathComponent) }
    dirs += ["/opt/homebrew/bin", "/usr/local/bin"]
    dirs.append(env["PATH"] ?? "/usr/bin:/bin")
    env["PATH"] = dirs.joined(separator: ":")
    return env
}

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
// (including versioned subdirs for nvm/fnm/mise).
private func cliPath(_ name: String) -> String? {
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
    for d in dirs where fm.isExecutableFile(atPath: d + "/" + name) {
        return d + "/" + name
    }
    return nil
}

// MARK: - Provider-local credential discovery (read-only)

// MeowBar no longer reads provider-owned keychain items, refreshes OAuth
// tokens, or rewrites CLI credential files. Claude and Codex usage come from
// their CLIs' own interfaces. Devin has no documented machine-readable quota
// command yet; its documented CLI credentials file is read-only and used only
// for the read-only quota query below.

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

    static func fetchClaude(force: Bool = false) async -> ProviderUsage {
        var u = ProviderUsage(name: "Claude")
        let auth = probeClaudeAuth(force: force)
        u.note = auth.plan

        if StatuslineBridge.isInstalled {
            if var bridged = ClaudeSnapshotParser.usage(from: StatuslineBridge.snapshot() ?? [:]) {
                bridged.note = bridged.note ?? auth.plan
                return bridged
            }
            if StatuslineBridge.isBroken {
                u.error = "The Claude status line points at a missing helper — repair it in Settings"
                u.action = .installStatusline
                return u
            }
            if applyClaudeAuthProblem(auth, to: &u) { return u }
            u.error = "Always fresh is on but nothing has pushed yet — the status line only runs in terminal `claude`, not in editor panels"
            return u
        }

        if applyClaudeAuthProblem(auth, to: &u) { return u }
        u.error = "Claude usage needs Always fresh: Claude Code sends rate limits through its own status line after each message"
        u.action = .installStatusline
        return u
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
        guard let bin = cliPath("codex") else {
            throw UsageError.actionable("Codex isn't installed on this Mac", nil)
        }
        let rpc = try await Task.detached(priority: .utility) { () throws -> [Int: [String: Any]] in
            try CodexRPC.run(binary: bin)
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
            throw UsageError.http(0, "Codex didn't answer")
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

    static func fetchDevin(force: Bool = false) async -> ProviderUsage {
        if !force, let u = backedOffUsage(name: "Devin", cache: devinCache, backoff: devinBackoff) {
            return u
        }
        do {
            let cred = try loadDevinCredential()
            let endpoint = try devinStatusEndpoint(cred)
            let version = UpdateCheck.currentVersion
            let (status, data, _) = try await httpRequest(
                endpoint,
                method: "POST",
                headers: ["Connect-Protocol-Version": "1"],
                jsonBody: ["metadata": [
                    "apiKey": cred.accessToken,
                    "ideName": "meowbar", "ideVersion": version,
                    "extensionName": "meowbar", "extensionVersion": version,
                    "locale": "en", "osName": "macos", "osArch": "arm64",
                ]])
            let json = jsonDict(data)
            if status == 401 || status == 403 || (json["code"] as? String == "unauthenticated") {
                // A rejected token is user-actionable, but retrying it every
                // 30s is still pointless. Back off; a manual refresh bypasses.
                devinBackoff.failure(now: Date(), base: 300, maximum: 1800,
                                     unit: Double.random(in: 0...1))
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
                if level >= 90, let alt = others
                    .compactMap({ o in o.displayLeft.map { (o.name, $0) } })
                    .filter({ $0.1 >= 30 }).max(by: { $0.1 < $1.1 }) {
                    body += (body.isEmpty ? "" : " ") + "\(alt.0) has \(Int(alt.1))% left."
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
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ((bin as NSString).deletingLastPathComponent) + ":/opt/homebrew/bin:/usr/local/bin:"
            + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env
        var pid: Int32 = 0
        let (status, reply) = ProcessRunner.run(p, timeout: 90) {
            pid = $0
            meowbarSpawned.insert($0)
        }
        meowbarSpawned.remove(pid)
        return status == 0 && !reply.isEmpty
    }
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
        p.standardError = FileHandle.nullDevice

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

        do { try p.run() } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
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
        lock.unlock()
        guard result[2] != nil, result[3] != nil else {
            throw UsageError.http(0, "Codex didn't answer")
        }
        return result
    }
}
