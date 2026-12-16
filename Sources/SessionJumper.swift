import AppKit
import Darwin
import Foundation

enum JumpOutcome: Equatable {
    case focusedPane
    case appOnly(JumpReason)
    case failed(JumpReason)
}

enum JumpReason: String, Equatable {
    case ambiguous, permissionDenied, unsupported, noTarget, launchFailed
}

/// Click-to-jump: focuses exact terminal pane/tab or raises Desktop/IDE app.
final class SessionJumper {
    private let queue = DispatchQueue(label: "com.kuen54.AGYMonitor.jump", qos: .userInitiated, attributes: .concurrent)
    private let gateLock = NSLock()
    private var requestGate = JumpRequestGate()
    private var activeOsascriptPid: pid_t = 0

    func jump(session: SessionInfo, target: SessionTarget, knownTitle: String? = nil, completion: ((JumpOutcome) -> Void)? = nil) {
        let (gen, stalePid) = gateLock.withLock { () -> (Int, pid_t) in
            let g = requestGate.beginRequest(), old = activeOsascriptPid
            activeOsascriptPid = 0
            return (g, old)
        }
        if stalePid > 0 { kill(stalePid, SIGTERM) }

        queue.async { [weak self] in
            guard let self = self, self.isLatest(gen) else { return }
            self.perform(session: session, target: target, knownTitle: knownTitle, gen: gen) { [weak self] outcome in
                guard let self = self, self.isLatest(gen), let completion = completion else { return }
                if Thread.isMainThread { completion(outcome) }
                else { DispatchQueue.main.async { [weak self] in if self?.isLatest(gen) == true { completion(outcome) } } }
            }
        }
    }

    private func isLatest(_ gen: Int) -> Bool { gateLock.withLock { requestGate.isLatest(gen) } }

    private func perform(session: SessionInfo, target: SessionTarget, knownTitle: String?, gen: Int, completion: @escaping (JumpOutcome) -> Void) {
        guard isLatest(gen) else { return }
        let surface = target.surface ?? session.surface ?? session.entrypoint ?? ""
        if surface == "antigravity" || surface == "antigravity-ide" || target.terminal == .antigravity
            || (target.terminal == .unknown && target.appName?.lowercased().contains("antigravity") == true) {
            let isIDE = surface == "antigravity-ide" || target.appName?.lowercased().contains("ide") == true
            activateOrLaunch(
                pid: target.appPid,
                bundleIds: [target.bundleId, isIDE ? "com.google.antigravity.ide" : "com.google.antigravity", isIDE ? "com.google.antigravity-ide" : nil].compactMap { $0 },
                names: isIDE ? ["Antigravity IDE", "Antigravity"] : ["Antigravity", "Antigravity IDE"],
                appPaths: isIDE ? ["/Applications/Antigravity IDE.app", "/Applications/Antigravity.app"] : ["/Applications/Antigravity.app", "/Applications/Antigravity IDE.app"],
                bundleId: target.bundleId, appName: target.appName, gen: gen, onSuccess: .focusedPane, completion: completion
            )
            return
        }
        let bundleLow = (target.bundleId ?? "").lowercased()
        let appLow = (target.appName ?? "").lowercased()
        if surface == "codex-app"
            || bundleLow.hasPrefix("com.openai.chat")
            || bundleLow.hasPrefix("com.openai.codex")
            || (target.terminal == .unknown && (appLow == "chatgpt" || appLow == "codex")) {
            let isCodexApp = bundleLow.hasPrefix("com.openai.codex") || appLow == "codex"
            let url = session.source == .codex ? SessionLogic.buildCodexThreadDeepLink(threadId: session.sessionId) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isLatest(gen) else { return }
                if let url, NSWorkspace.shared.urlForApplication(toOpen: url) != nil,
                   self.isLatest(gen), NSWorkspace.shared.open(url) {
                    completion(.focusedPane)
                    return
                }
                self.activateOrLaunch(
                    pid: target.appPid,
                    bundleIds: [
                        target.bundleId,
                        isCodexApp ? "com.openai.codex" : "com.openai.chat",
                        isCodexApp ? "com.openai.chat" : "com.openai.codex",
                    ].compactMap { $0 },
                    names: isCodexApp ? ["Codex", "ChatGPT"] : ["ChatGPT", "Codex"],
                    appPaths: isCodexApp ? ["/Applications/Codex.app", "/Applications/ChatGPT.app"] : ["/Applications/ChatGPT.app", "/Applications/Codex.app"],
                    bundleId: target.bundleId, appName: target.appName, gen: gen, onSuccess: .focusedPane, completion: completion
                )
            }
            return
        }
        switch target.terminal {
        case .otty:                   jumpOtty(session: session, target: target, knownTitle: knownTitle, gen: gen, completion: completion)
        case .appleTerminal, .iterm2: jumpAppleScript(target: target, kind: target.terminal, gen: gen, completion: completion)
        case .wezterm:                jumpWezterm(target: target, gen: gen, completion: completion)
        case .ghostty, .kitty:        activateApp(target, reason: .ambiguous, gen: gen, completion: completion)
        case .alacritty:              activateApp(target, reason: .unsupported, gen: gen, completion: completion)
        case .antigravity, .unknown:  activateApp(target, reason: target.multiplexed ? .ambiguous : .unsupported, gen: gen, completion: completion)
        }
    }

    private func jumpOtty(session: SessionInfo, target: SessionTarget, knownTitle: String?, gen: Int, completion: @escaping (JumpOutcome) -> Void) {
        let cliPaths = [target.bundleId.flatMap(NSWorkspace.shared.urlForApplication(withBundleIdentifier:))?.appendingPathComponent("Contents/MacOS/otty-cli").path, "/Applications/Otty.app/Contents/MacOS/otty-cli"].compactMap { $0 }
        guard let cli = cliPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            activateApp(target, reason: .unsupported, gen: gen, completion: completion)
            return
        }
        guard isLatest(gen), let (_, out) = run(cli, ["pane", "list", "--json"]),
              let panes = SessionLogic.parseOttyPanes(out), isLatest(gen) else {
            if isLatest(gen) { activateApp(target, reason: .ambiguous, gen: gen, completion: completion) }
            return
        }
        let title = (knownTitle?.isEmpty == false) ? knownTitle : AITitleReader.latestAITitle(sessionId: session.sessionId)
        if case .exact(let paneId) = SessionLogic.matchOttyPane(cwd: session.cwd, title: title, panes: panes) {
            guard isLatest(gen) else { return }
            _ = run(cli, ["pane", "focus", paneId, "--json"])
            activatePidAsync(target.appPid, gen: gen)
            completion(.focusedPane)
        } else {
            activateApp(target, reason: .ambiguous, gen: gen, completion: completion)
        }
    }

    private func jumpAppleScript(target: SessionTarget, kind: TerminalKind, gen: Int, completion: @escaping (JumpOutcome) -> Void) {
        guard let dev = SessionLogic.devTTY(target.tty) else {
            activateApp(target, reason: .noTarget, gen: gen, completion: completion)
            return
        }
        let script = kind == .iterm2 ? SessionLogic.itermFocusScript(devTTY: dev) : SessionLogic.appleTerminalFocusScript(devTTY: dev)
        let res = ProcessRunner.runDetailed(
            "/usr/bin/osascript", ["-e", script], timeout: 30.0,
            onStart: { [weak self] pid in
                self?.gateLock.withLock {
                    guard let self = self, self.requestGate.isLatest(gen) else { return false }
                    self.activeOsascriptPid = pid
                    return true
                } ?? false
            },
            onExit: { [weak self] pid in
                self?.gateLock.withLock { if self?.activeOsascriptPid == pid { self?.activeOsascriptPid = 0 } }
            }
        )
        guard isLatest(gen) else { return }
        guard let res = res else {
            activateApp(target, reason: .unsupported, gen: gen, completion: completion)
            return
        }
        if !res.timedOut && res.status == 0 && res.output.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" {
            completion(.focusedPane)
        } else {
            activateApp(target, reason: (res.timedOut || res.status == 0) ? .ambiguous : .permissionDenied, gen: gen, completion: completion)
        }
    }

    private func jumpWezterm(target: SessionTarget, gen: Int, completion: @escaping (JumpOutcome) -> Void) {
        guard let dev = SessionLogic.devTTY(target.tty), let cli = which("wezterm") else {
            activateApp(target, reason: target.tty == nil ? .noTarget : .unsupported, gen: gen, completion: completion)
            return
        }
        guard isLatest(gen), let (_, json) = run(cli, ["cli", "list", "--format", "json"]), isLatest(gen) else {
            if isLatest(gen) { activateApp(target, reason: .ambiguous, gen: gen, completion: completion) }
            return
        }
        if let paneId = SessionLogic.matchWeztermPaneId(devTTY: dev, jsonString: json) {
            _ = run(cli, ["cli", "activate-pane", "--pane-id", paneId])
            activatePidAsync(target.appPid, gen: gen)
            completion(.focusedPane)
        } else {
            activateApp(target, reason: .ambiguous, gen: gen, completion: completion)
        }
    }

    private func activateApp(_ target: SessionTarget, reason: JumpReason, gen: Int, completion: @escaping (JumpOutcome) -> Void) {
        activateOrLaunch(pid: target.appPid, bundleIds: [], names: [], appPaths: [], bundleId: target.bundleId, appName: target.appName, gen: gen, onSuccess: .appOnly(reason), completion: completion)
    }

    private func activateOrLaunch(
        pid: Int?, bundleIds: [String], names: [String], appPaths: [String],
        bundleId: String?, appName: String?, gen: Int, onSuccess: JumpOutcome, completion: @escaping (JumpOutcome) -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isLatest(gen) else { return }
            let activated = (pid.flatMap { $0 > 0 ? NSRunningApplication(processIdentifier: pid_t($0)) : nil }?.activateCompat() == true)
                || bundleIds.contains { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.activateCompat() == true }
                || names.contains { w in NSWorkspace.shared.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(w) == .orderedSame }?.activateCompat() == true }
            if activated {
                completion(onSuccess)
                return
            }
            self.queue.async { [weak self] in
                guard let self = self else { return }
                var ok = false
                for p in appPaths where !ok && AppFS.stat(p) != nil && self.isLatest(gen) { ok = self.run("/usr/bin/open", ["-a", p])?.0 == 0 }
                if !ok, let bid = bundleId, self.isLatest(gen) { ok = self.run("/usr/bin/open", ["-b", bid])?.0 == 0 }
                if !ok, let name = appName, self.isLatest(gen) { ok = self.run("/usr/bin/open", ["-a", name])?.0 == 0 }
                if self.isLatest(gen) { completion(ok ? onSuccess : .failed(.launchFailed)) }
            }
        }
    }

    private func activatePidAsync(_ pid: Int?, gen: Int) {
        guard let pid = pid, pid > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            if self?.isLatest(gen) == true { NSRunningApplication(processIdentifier: pid_t(pid))?.activateCompat() }
        }
    }

    private func which(_ name: String) -> String? {
        if let d = ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return d }
        guard let (status, out) = run("/usr/bin/which", [name]), status == 0, !out.isEmpty else { return nil }
        return out
    }

    @discardableResult
    private func run(_ launchPath: String, _ args: [String], timeout: TimeInterval = 5.0) -> (Int32, String)? {
        ProcessRunner.run(launchPath, args, timeout: timeout).map { ($0.status, $0.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}
