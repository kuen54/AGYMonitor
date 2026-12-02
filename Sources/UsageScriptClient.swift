import Foundation
import Darwin

// MARK: - analyze_usage.py invocation (persistent warm worker + one-shot fallback)
struct UsageScriptClient {
    let scriptPath: String, pythonPath: String
    private let worker: PersistentWorker

    init() {
        if let bundled = Bundle.main.path(forResource: "analyze_usage", ofType: "py") {
            scriptPath = bundled
        } else {
            let fm = FileManager.default
            let cwd = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/analyze_usage.py").path
            let rel = URL(fileURLWithPath: CommandLine.arguments.first ?? "").deletingLastPathComponent()
                .appendingPathComponent("../Resources/analyze_usage.py").standardized.path
            let dev = (NSHomeDirectory() as NSString).appendingPathComponent("Developer/AGYMonitor/Resources/analyze_usage.py")
            scriptPath = fm.fileExists(atPath: cwd) ? cwd : (fm.fileExists(atPath: rel) ? rel : dev)
        }
        pythonPath = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
        worker = PersistentWorker(pythonPath: pythonPath, scriptPath: scriptPath)
    }

    func runScript(_ args: [String]) -> [String: Any]? { worker.run(args) ?? runOneShot(args) }

    private func runOneShot(_ args: [String]) -> [String: Any]? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: pythonPath); p.arguments = [scriptPath] + args
        p.environment = ProcessInfo.processInfo.environment
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let pid = p.processIdentifier, lock = NSLock(); var done = false, killItem: DispatchWorkItem?
            let timer = DispatchWorkItem {
                lock.lock(); let fin = done; lock.unlock(); guard !fin, pid > 0 else { return }
                kill(pid, SIGTERM)
                let esc = DispatchWorkItem { lock.lock(); let d = done; lock.unlock(); if !d && pid > 0 { kill(pid, SIGKILL) } }
                lock.lock()
                if !done { killItem = esc; lock.unlock(); DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: esc) }
                else { lock.unlock() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120, execute: timer)
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            p.waitUntilExit()
            lock.lock(); done = true; let pending = killItem; killItem = nil; lock.unlock()
            timer.cancel(); pending?.cancel()
            guard p.terminationStatus == 0 else { return nil }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch { return nil }
    }

    private final class PersistentWorker {
        private let lock = NSLock(), pythonPath: String, scriptPath: String
        private var process: Process?, stdinFD: Int32 = -1, stdoutFD: Int32 = -1
        private var readBuf = Data(), readChunk = [UInt8](repeating: 0, count: 65_536)

        init(pythonPath: String, scriptPath: String) { self.pythonPath = pythonPath; self.scriptPath = scriptPath }
        deinit { stopLocked() }

        func run(_ args: [String]) -> [String: Any]? {
            guard var req = try? JSONSerialization.data(withJSONObject: args) else { return nil }
            req.append(0x0A)
            lock.lock(); defer { lock.unlock() }
            guard ensureStartedLocked(), writeAll(fd: stdinFD, data: req),
                  let lineData = readLineLocked(timeoutMs: 120_000) else { stopLocked(); return nil }
            guard let env = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  (env["ok"] as? Bool) == true, let payload = env["data"] as? [String: Any] else { return nil }
            return payload
        }

        private func ensureStartedLocked() -> Bool {
            if let p = process, p.isRunning, stdinFD >= 0, stdoutFD >= 0 { return true }
            stopLocked()
            let p = Process(); p.executableURL = URL(fileURLWithPath: pythonPath); p.arguments = [scriptPath, "--server"]
            p.environment = ProcessInfo.processInfo.environment
            let inP = Pipe(), outP = Pipe(); p.standardInput = inP; p.standardOutput = outP; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return false }
            process = p; stdinFD = dup(inP.fileHandleForWriting.fileDescriptor); stdoutFD = dup(outP.fileHandleForReading.fileDescriptor)
            try? inP.fileHandleForWriting.close(); try? outP.fileHandleForReading.close()
            readBuf.removeAll(keepingCapacity: true)
            return stdinFD >= 0 && stdoutFD >= 0
        }

        private func stopLocked() {
            if stdinFD >= 0 { close(stdinFD); stdinFD = -1 }
            if stdoutFD >= 0 { close(stdoutFD); stdoutFD = -1 }
            if let p = process { if p.isRunning { p.terminate() }; p.waitUntilExit(); process = nil }
            readBuf.removeAll(keepingCapacity: false)
        }

        private func writeAll(fd: Int32, data: Data) -> Bool {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return true }
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: off), raw.count - off)
                    if n < 0 { if errno == EINTR { continue }; return false }; if n == 0 { return false }; off += n
                }
                return true
            }
        }

        private func readLineLocked(timeoutMs: Int32) -> Data? {
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
            while true {
                if let nl = readBuf.firstIndex(of: 0x0A) {
                    let line = Data(readBuf.prefix(upTo: nl)); readBuf.removeSubrange(readBuf.startIndex...nl); return line
                }
                let now = DispatchTime.now().uptimeNanoseconds; if now >= deadline { return nil }
                var pfd = pollfd(fd: stdoutFD, events: Int16(POLLIN), revents: 0)
                let rc = Darwin.poll(&pfd, 1, Int32(min(Int64(timeoutMs), max(1, Int64((deadline - now) / 1_000_000)))))
                if rc < 0 { if errno == EINTR { continue }; return nil }; if rc == 0 { return nil }
                let n = Darwin.read(stdoutFD, &readChunk, readChunk.count)
                if n < 0 { if errno == EINTR { continue }; return nil }; if n == 0 { return nil }
                readBuf.append(readChunk, count: n)
            }
        }
    }
}
