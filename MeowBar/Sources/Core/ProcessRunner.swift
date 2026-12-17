import Foundation

// Runs a configured Process to completion → (exit status, stdout).
// -1 = could not launch, -2 = timed out (killed).
//
// Never parks a thread: exit arrives via terminationHandler and output via
// readabilityHandler, so a call costs one waiting caller and nothing else.
// The first version called waitUntilExit() on GCD workers, which can wait
// forever (seen after sleep/wake); with `ps` every 2s, 64 stuck workers
// filled GCD's pool within hours and every later command — Keychain reads
// included — timed out.
enum ProcessRunner {
    static func run(_ p: Process, timeout: TimeInterval, input: Data? = nil,
                    onLaunch: ((Int32) -> Void)? = nil) -> (status: Int32, output: Data) {
        let pipe = Pipe(), lock = NSLock(), reader = pipe.fileHandleForReading
        let exited = DispatchSemaphore(value: 0), eof = DispatchSemaphore(value: 0)
        var out = Data(), closed = false
        // The read end is closed explicitly — releasing a handle that had a
        // readabilityHandler does not reliably close its fd (measured: ~0.7
        // fds leaked per run, fatal at one `ps` every 2s for weeks). Reads and
        // the close share `lock`, so a late handler call never touches a
        // closed handle (which would raise).
        func closeReader() {
            guard !closed else { return }
            closed = true
            reader.readabilityHandler = nil
            try? reader.close()
        }
        p.standardOutput = pipe
        // Foundation defaults stderr to inherited fd 2 rather than nil. Treat
        // that as unspecified: child diagnostics must never leak into the GUI
        // app's stderr (they can echo provider-controlled text), while a real
        // caller-installed pipe/handle is preserved.
        let inheritedStderr = (p.standardError as? FileHandle)?.fileDescriptor == STDERR_FILENO
        if p.standardError == nil || inheritedStderr { p.standardError = FileHandle.nullDevice }
        let inputWriter: FileHandle?
        let inputPipe: Pipe?
        if let input {
            // An explicit input payload overrides stdin. Foundation's default
            // is the inherited fd 0 (not nil), so branching on nil here used
            // to silently drop every payload.
            let pipe = Pipe()
            inputPipe = pipe
            p.standardInput = pipe
            inputWriter = pipe.fileHandleForWriting
            // Writing concurrently is essential: a chained command can produce
            // output before it has consumed all of stdin, and filling either
            // pipe must not deadlock the pair.
            DispatchQueue.global(qos: .utility).async {
                try? inputWriter?.write(contentsOf: input)
                try? inputWriter?.close()
            }
        } else {
            inputPipe = nil
            inputWriter = nil
            // Likewise, inherited fd 0 is a default rather than an explicit
            // caller choice. Do not let child processes consume the GUI app's
            // stdin; preserve any custom pipe/handle a caller installed.
            let inheritedStdin = (p.standardInput as? FileHandle)?.fileDescriptor == STDIN_FILENO
            if p.standardInput == nil || inheritedStdin { p.standardInput = FileHandle.nullDevice }
        }
        // Keep the Pipe object itself alive until the child is reaped; its
        // read end must survive long enough to be inherited at launch.
        defer { _ = inputPipe }
        p.terminationHandler = { _ in exited.signal() }
        // Drained as it arrives: a >64KB write would otherwise fill the pipe
        // and the child would never exit.
        reader.readabilityHandler = { h in
            lock.lock(); defer { lock.unlock() }
            guard !closed else { return }
            let chunk = h.availableData
            if chunk.isEmpty { closeReader(); eof.signal(); return }
            out.append(chunk)
        }
        do { try p.run() } catch {
            lock.lock(); closeReader(); lock.unlock()
            try? pipe.fileHandleForWriting.close()
            return (-1, Data())
        }
        onLaunch?(p.processIdentifier)
        var status: Int32 = -2
        if exited.wait(timeout: .now() + timeout) == .success {
            status = p.terminationStatus
        } else {
            // A stuck child (e.g. a wedged CLI) must not hang a caller.
            p.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                // Reap the corpse as well as stopping it; otherwise repeated
                // timeouts accumulate zombie children.
                _ = exited.wait(timeout: .now() + 1)
            }
        }
        // EOF follows exit immediately unless a grandchild still holds the
        // pipe — then take what arrived rather than wait on it.
        _ = eof.wait(timeout: .now() + 1)
        lock.lock(); defer { lock.unlock() }
        closeReader()
        return (status, out)
    }
}
