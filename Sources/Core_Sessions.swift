import Foundation

// Live Antigravity sessions, presence locks, conversation metadata, swarm/subagent records & jump targeting.
public enum SessionStatus: String, Codable, Equatable, Sendable {
    case busy, shell, idle, waiting, unknown
    public init(from decoder: Decoder) throws {
        self = SessionStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
public enum SessionWaitReason: Equatable, Sendable { case needsConfirmation, needsInput }

public struct SessionInfo: Codable, Equatable, Identifiable, Sendable {
    public let pid: Int
    public let sessionId, cwd: String
    public let status: SessionStatus
    public let waitingFor: String?
    public let startedAt, updatedAt, statusUpdatedAt: Double?
    public let version, kind, entrypoint, surface, title: String?
    public let isInternal: Bool
    public let parentSessionId: String?
    public let waitingToolName: String?
    public let hasError: Bool
    public let faultReason: String?
    public let swarmWorkerCount: Int
    public let source: AgentSource
    public var id: String { sessionId }
    public var shortId: String { String(sessionId.prefix(8)) }
    public var waitReason: SessionWaitReason? {
        guard status == .waiting else { return nil }
        if let tool = waitingToolName, !tool.isEmpty {
            let low = tool.lowercased()
            if low == "ask_question" || low == "ask_user" || low == "ask_followup_question" || low == "request_user_input" { return .needsInput }
            return .needsConfirmation
        }
        switch waitingFor {
        case "permission prompt", "tool confirmation", "approval needed": return .needsConfirmation
        default: return .needsInput
        }
    }

    enum CodingKeys: String, CodingKey {
        case pid, sessionId, cwd, status, waitingFor, startedAt, updatedAt, statusUpdatedAt
        case version, kind, entrypoint, surface, title, isInternal, parentSessionId
        case waitingToolName, hasError, faultReason, swarmWorkerCount, source
    }
    public init(
        pid: Int, sessionId: String, cwd: String, status: SessionStatus, waitingFor: String? = nil,
        startedAt: Double? = nil, updatedAt: Double? = nil, statusUpdatedAt: Double? = nil,
        version: String? = nil, kind: String? = nil, entrypoint: String? = nil,
        surface: String? = nil, title: String? = nil, isInternal: Bool = false, parentSessionId: String? = nil,
        waitingToolName: String? = nil, hasError: Bool = false, faultReason: String? = nil, swarmWorkerCount: Int = 0,
        source: AgentSource = .antigravity
    ) {
        (self.pid, self.sessionId, self.cwd, self.status, self.waitingFor) = (pid, sessionId, cwd, status, waitingFor)
        (self.startedAt, self.updatedAt, self.statusUpdatedAt, self.version, self.kind) = (startedAt, updatedAt, statusUpdatedAt, version, kind)
        (self.entrypoint, self.surface, self.title, self.isInternal, self.parentSessionId) = (entrypoint, surface, title, isInternal, parentSessionId)
        let wt = waitingToolName.flatMap(CoreKit.nonEmpty)
        let fr = faultReason.flatMap(CoreKit.nonEmpty)
        (self.waitingToolName, self.hasError, self.faultReason, self.swarmWorkerCount) = (wt, hasError, fr, max(0, swarmWorkerCount))
        self.source = source
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ k: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil }
        guard let pid: Int = opt(.pid) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "session file missing pid"))
        }
        guard let sid: String = opt(.sessionId), !sid.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "session file missing sessionId"))
        }
        (self.pid, self.sessionId, self.cwd, self.status, self.waitingFor) = (pid, sid, opt(.cwd) ?? "", opt(.status) ?? .unknown, opt(.waitingFor))
        (self.startedAt, self.updatedAt, self.statusUpdatedAt, self.version, self.kind) = (opt(.startedAt), opt(.updatedAt), opt(.statusUpdatedAt), opt(.version), opt(.kind))
        (self.entrypoint, self.surface, self.title, self.isInternal, self.parentSessionId) = (opt(.entrypoint), opt(.surface), opt(.title), opt(.isInternal) ?? false, opt(.parentSessionId))
        self.waitingToolName = (opt(.waitingToolName) as String?).flatMap(CoreKit.nonEmpty)
        self.hasError = opt(.hasError) ?? false
        self.faultReason = (opt(.faultReason) as String?).flatMap(CoreKit.nonEmpty)
        self.swarmWorkerCount = max(0, opt(.swarmWorkerCount) ?? 0)
        self.source = opt(.source) ?? .antigravity
    }
}

public struct SessionGroup: Identifiable, Equatable, Sendable {
    public let cwd, label: String
    public let sessions: [SessionInfo]
    public var id: String { cwd }
    public var anyBusy: Bool { sessions.contains { $0.status == .busy } }
    public var mostRecentUpdate: Double { sessions.compactMap(\.updatedAt).max() ?? 0 }
    public init(cwd: String, label: String, sessions: [SessionInfo]) { (self.cwd, self.label, self.sessions) = (cwd, label, sessions) }
}

public enum TerminalKind: String, Equatable, Sendable { case otty, appleTerminal, iterm2, ghostty, wezterm, kitty, alacritty, antigravity, unknown }
public struct OttyPane: Equatable, Sendable {
    public let id, cwd, title: String
    public init(id: String, cwd: String, title: String) { (self.id, self.cwd, self.title) = (id, cwd, title) }
}
public enum OttyMatch: Equatable, Sendable { case exact(paneId: String), ambiguous, none }

public struct AGYPresenceLock: Equatable, Sendable {
    public let pid: Int
    public let conversationId, lockPath: String
    public let cwd, command: String?
    public init(pid: Int, conversationId: String, cwd: String? = nil, command: String? = nil, lockPath: String) {
        (self.pid, self.conversationId, self.cwd, self.command, self.lockPath) = (pid, conversationId, cwd, command, lockPath)
    }
}

public struct AGYConversationMeta: Equatable, Sendable {
    public let conversationId: String
    public let title, preview: String?
    public let stepCount: Int
    public let updatedAt, lastModifiedAt: Date?
    public let workspacePaths: [String]
    public let appDataDir, status: String?
    public let notFullyIdle, isInternal, isKilled: Bool
    public let agentName, parentConversationId: String?
    public let nestingDepth: Int
    public var primaryWorkspace: String? { workspacePaths.first }
    public var effectiveUpdatedAtMs: Double? {
        switch (updatedAt, lastModifiedAt) {
        case let (u?, m?): max(u.timeIntervalSince1970, m.timeIntervalSince1970) * 1000.0
        case let (u?, nil): u.timeIntervalSince1970 * 1000.0
        case let (nil, m?): stepCount > 0 ? m.timeIntervalSince1970 * 1000.0 : nil
        case (nil, nil): nil
        }
    }
    public init(
        conversationId: String, title: String? = nil, preview: String? = nil, stepCount: Int = 0,
        updatedAt: Date? = nil, lastModifiedAt: Date? = nil, workspacePaths: [String] = [],
        appDataDir: String? = nil, status: String? = nil, notFullyIdle: Bool = false,
        isInternal: Bool = false, isKilled: Bool = false, agentName: String? = nil,
        parentConversationId: String? = nil, nestingDepth: Int = 0
    ) {
        (self.conversationId, self.title, self.preview, self.stepCount, self.updatedAt, self.lastModifiedAt) = (conversationId, title, preview, stepCount, updatedAt, lastModifiedAt)
        (self.workspacePaths, self.appDataDir, self.status, self.notFullyIdle, self.isInternal, self.isKilled) = (workspacePaths, appDataDir, status, notFullyIdle, isInternal, isKilled)
        (self.agentName, self.parentConversationId, self.nestingDepth) = (agentName, parentConversationId, nestingDepth)
    }
}

public struct AGYSwarmMember: Equatable, Sendable {
    public let name, conversationId, role, phase: String
    public let wakeMode, appliedModel, desiredModel: String?
    public let killed: Bool
    public let waitSince: Date?
    public let waitSinceSeq, lastReadSeq: Int?
    public var isActivelyWorking: Bool { !killed && phase.uppercased() == "RUNNING" && wakeMode?.lowercased() == "working" }
    public init(
        name: String, conversationId: String, role: String, phase: String,
        wakeMode: String? = nil, killed: Bool = false, appliedModel: String? = nil,
        desiredModel: String? = nil, waitSince: Date? = nil, waitSinceSeq: Int? = nil, lastReadSeq: Int? = nil
    ) {
        (self.name, self.conversationId, self.role, self.phase) = (name, conversationId, role, phase)
        (self.wakeMode, self.killed, self.appliedModel, self.desiredModel) = (wakeMode, killed, appliedModel, desiredModel)
        (self.waitSince, self.waitSinceSeq, self.lastReadSeq) = (waitSince, waitSinceSeq, lastReadSeq)
    }
}

public struct AGYDaemonHubInfo: Equatable, Sendable {
    public let pid: Int
    public let httpPort: Int
    public let csrfToken: String
    public init(pid: Int, httpPort: Int, csrfToken: String) {
        (self.pid, self.httpPort, self.csrfToken) = (pid, httpPort, csrfToken)
    }
}

public struct SubagentRecord: Equatable, Sendable {
    public let conversationId, state: String
    public let typeName, role: String?
    public var isAlive: Bool { state.uppercased() == "SUBAGENT_STATE_ALIVE" }
    public init(conversationId: String, state: String, typeName: String? = nil, role: String? = nil) {
        (self.conversationId, self.state, self.typeName, self.role) = (conversationId, state, typeName, role)
    }
}

public enum SessionLogic {
    private static let listableEntrypoints: Set<String> = ["cli", "agy", "ide", "desktop", "antigravity-cli", "antigravity", "antigravity-ide"]
    private static let validEpochFloor = 946_684_800.0

    public static func parse(jsonData: Data) -> SessionInfo? { try? JSONDecoder().decode(SessionInfo.self, from: jsonData) }
    public static func listable(_ s: SessionInfo) -> Bool {
        !s.isInternal && (s.parentSessionId ?? "").isEmpty && s.entrypoint.map(listableEntrypoints.contains) == true && s.status != .unknown && s.kind != "bg"
    }
    public static func basename(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }
    public static func grouped(_ sessions: [SessionInfo]) -> [SessionGroup] {
        var byCwd: [String: [SessionInfo]] = [:]
        var order: [String] = []
        for s in sessions {
            if byCwd[s.cwd] == nil { order.append(s.cwd) }
            byCwd[s.cwd, default: []].append(s)
        }
        return order.map { SessionGroup(cwd: $0, label: basename($0), sessions: (byCwd[$0] ?? []).sorted(by: sessionOrder)) }.sorted(by: groupOrder)
    }
    public static func sessionOrder(_ a: SessionInfo, _ b: SessionInfo) -> Bool {
        let (ab, bb) = (a.status == .busy, b.status == .busy)
        if ab != bb { return ab }
        let (au, bu) = (a.updatedAt ?? 0, b.updatedAt ?? 0)
        return au != bu ? au > bu : a.sessionId < b.sessionId
    }
    public static func groupOrder(_ a: SessionGroup, _ b: SessionGroup) -> Bool {
        if a.anyBusy != b.anyBusy { return a.anyBusy }
        if a.mostRecentUpdate != b.mostRecentUpdate { return a.mostRecentUpdate > b.mostRecentUpdate }
        return a.cwd < b.cwd
    }
    public static func dedupBySessionId(_ sessions: [SessionInfo]) -> [SessionInfo] {
        var winner: [String: SessionInfo] = [:]
        var order: [String] = []
        for s in sessions {
            if let cur = winner[s.sessionId] { if isFresher(s, than: cur) { winner[s.sessionId] = s } }
            else {
                winner[s.sessionId] = s
                order.append(s.sessionId)
            }
        }
        return order.compactMap { winner[$0] }
    }
    public static func isFresher(_ a: SessionInfo, than b: SessionInfo) -> Bool {
        let (af, bf) = (freshness(a), freshness(b))
        return af != bf ? af > bf : a.pid > b.pid
    }
    public static func freshness(_ s: SessionInfo) -> Double { max(s.updatedAt ?? 0, s.statusUpdatedAt ?? 0, s.startedAt ?? 0) }

    public static func conversationId(fromLockPath path: String) -> String? {
        let trimmed = CoreKit.trim(path)
        guard trimmed.hasSuffix(".lock") else { return nil }
        let file = (trimmed as NSString).lastPathComponent
        guard !file.hasPrefix(".") else { return nil }
        let stem = String(file.dropLast(5))
        return (!stem.isEmpty && stem.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-" || $0.isLetter || $0.isNumber || $0 == "_") }) ? stem : nil
    }
    public static func extractPresenceLockId(fromPath path: String) -> String? {
        let trimmed = CoreKit.trim(path)
        guard !trimmed.isEmpty, trimmed.contains("/presence/"), trimmed.hasSuffix(".lock"),
              ((trimmed as NSString).deletingLastPathComponent as NSString).lastPathComponent == "presence" else { return nil }
        return conversationId(fromLockPath: trimmed)
    }
    public static func isAGYProcess(comm: String) -> Bool {
        let trimmed = CoreKit.trim(comm)
        let base = (trimmed as NSString).lastPathComponent.lowercased()
        if base == "agy" || base == "antigravity" || base == "antigravity-cli" { return true }
        let low = trimmed.lowercased()
        return low.contains("/antigravity.app/") || low.contains("/antigravity ide.app/")
    }
    public static func isCodexProcess(comm: String) -> Bool {
        let trimmed = CoreKit.trim(comm)
        guard !trimmed.isEmpty else { return false }
        let low = trimmed.lowercased()
        if low.hasSuffix("/codex.app/contents/macos/codex") { return false }
        let base = (trimmed as NSString).lastPathComponent.lowercased()
        if base == "codex" || base == "codex-cli" { return true }
        if base.hasPrefix("codex-") && (base.contains("darwin") || base.contains("apple") || base.contains("aarch64") || base.contains("x86_64")) {
            return true
        }
        return low.contains("/codexcli.app/contents/macos/codex")
    }
    public static func isClaudeProcess(comm: String) -> Bool {
        let trimmed = CoreKit.trim(comm)
        guard !trimmed.isEmpty else { return false }
        let low = trimmed.lowercased()
        if low.contains("/claude.app/") { return false }
        let base = (trimmed as NSString).lastPathComponent.lowercased()
        if base == "claude" || base == "claude-code" { return true }
        return low.contains("/claude/versions/") || low.contains("/claude-code/")
    }
    public static func isCodexDesktopApp(pathOrBundleId: String) -> Bool {
        let low = CoreKit.trim(pathOrBundleId).lowercased()
        return low.contains("chatgpt.app") || low.contains("codex.app")
            || low.hasPrefix("com.openai.chat") || low.hasPrefix("com.openai.codex")
    }
    public static func isCodexSessionJSONLPath(_ path: String, codexSessionsDir: String) -> Bool {
        let normPath = (CoreKit.trim(path) as NSString).standardizingPath
        let normDir = (CoreKit.trim(codexSessionsDir) as NSString).standardizingPath
        guard normPath.hasSuffix(".jsonl"), !normDir.isEmpty else { return false }
        let prefix = normDir.hasSuffix("/") ? normDir : (normDir + "/")
        return normPath.hasPrefix(prefix)
    }
    public static func isAntigravityDesktopApp(pathOrBundleId: String) -> Bool {
        let low = pathOrBundleId.lowercased()
        return ["antigravity.app", "antigravity ide.app", "google.antigravity", "antigravity-ide"].contains(where: low.contains)
    }
    public static func antigravityAppCandidates(forSurface surface: String?) -> [(bundleId: String, appName: String, appPath: String)] {
        let ide = ("com.google.antigravity.ide", "Antigravity IDE", "/Applications/Antigravity IDE.app")
        let desktop = ("com.google.antigravity", "Antigravity", "/Applications/Antigravity.app")
        return surface == AGYSurface.ide.rawValue ? [ide, desktop] : [desktop, ide]
    }

    public static func parseLsofPresence(_ output: String) -> [AGYPresenceLock] {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true)
        guard let first = lines.first else { return [] }
        var cwds: [Int: String] = [:]
        var raw: [(pid: Int, cmd: String?, convId: String, lockPath: String)] = []

        if first.first == "p", Int(first.dropFirst()) != nil {
            var (pid, cmd, fd) = (Int?.none, String?.none, String?.none)
            for line in lines {
                guard let tag = line.first else { continue }
                let val = String(line.dropFirst())
                switch tag {
                case "p": (pid, cmd, fd) = (Int(val), nil, nil)
                case "c": cmd = val
                case "f": fd = val
                case "n":
                    guard let p = pid else { continue }
                    if fd == "cwd" { cwds[p] = val }
                    else if let cid = extractPresenceLockId(fromPath: val) { raw.append((p, cmd, cid, val)) }
                default: break
                }
            }
        } else {
            for sub in lines {
                let line = sub.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("COMMAND ") { continue }
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard cols.count >= 9, let p = Int(cols[1]), let path = extractTrailingPath(line) else { continue }
                if cols[3] == "cwd" { cwds[p] = path }
                else if let cid = extractPresenceLockId(fromPath: path) { raw.append((p, String(cols[0]), cid, path)) }
            }
        }
        var seen = Set<String>()
        return raw.compactMap {
            seen.insert("\($0.pid):\($0.convId)").inserted ? AGYPresenceLock(pid: $0.pid, conversationId: $0.convId, cwd: cwds[$0.pid], command: $0.cmd, lockPath: $0.lockPath) : nil
        }
    }

    private static func extractTrailingPath(_ line: String) -> String? {
        var idx = line.startIndex
        for _ in 0..<8 {
            while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") { idx = line.index(after: idx) }
            guard idx < line.endIndex else { return nil }
            while idx < line.endIndex && line[idx] != " " && line[idx] != "\t" { idx = line.index(after: idx) }
        }
        let rem = line[idx...].trimmingCharacters(in: .whitespaces)
        guard let slash = rem.firstIndex(of: "/") else { return nil }
        var path = String(rem[slash...])
        if let r = path.range(of: ".lock ") { path = String(path[..<r.lowerBound]) + ".lock" }
        return path
    }

    public static func parseLsofCwds(_ output: String) -> [Int: String] {
        var cwds: [Int: String] = [:]
        var pid: Int?
        for sub in output.split(separator: "\n") {
            guard let tag = sub.first else { continue }
            let rest = String(sub.dropFirst())
            if tag == "p" { pid = Int(rest) } else if tag == "n", let p = pid, !rest.isEmpty { cwds[p] = rest }
        }
        return cwds
    }
    public static func parseSingleLsofCwd(_ output: String) -> String? {
        output.split(separator: "\n").first { $0.hasPrefix("n") && $0.count > 1 }.map { String($0.dropFirst()) }
    }

    public static func workspacePath(fromURI uri: String) -> String? {
        guard let trimmed = CoreKit.nonEmpty(uri) else { return nil }
        let path: String
        if trimmed.lowercased().hasPrefix("file://") {
            if let url = URL(string: trimmed), url.isFileURL { path = url.path }
            else {
                var stripped = String(trimmed.dropFirst(7))
                if stripped.hasPrefix("localhost/") { stripped = "/" + stripped.dropFirst(10) }
                path = stripped.removingPercentEncoding ?? stripped
            }
        } else if trimmed.hasPrefix("/") {
            path = trimmed
        } else {
            return nil
        }
        guard !path.isEmpty else { return nil }
        return (path.count > 1 && path.hasSuffix("/")) ? String(path.dropLast()) : path
    }

    public static func parseWorkspaceURIsJSON(_ jsonString: String?) -> [String] {
        guard let s = CoreKit.nonEmpty(jsonString) else { return [] }
        if s == "[]" { return [] }
        // Zero-ObjC fast path for standard single-element `["file:///..."]` without escapes
        if s.hasPrefix("[\""), s.hasSuffix("\"]"), s.count >= 4 {
            let inner = s.dropFirst(2).dropLast(2)
            if !inner.contains("\"") && !inner.contains("\\") {
                return workspacePath(fromURI: String(inner)).map { [$0] } ?? []
            }
        }
        guard let data = s.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return arr.compactMap(workspacePath(fromURI:))
    }

    public static func parseConversationMetadataJSON(_ data: Data) -> [String: AGYConversationMeta] {
        guard let root = CoreKit.jsonDict(data) else { return [:] }
        let convDict = (root["conversations"] as? [String: Any]) ?? root
        var out: [String: AGYConversationMeta] = [:]
        for (convId, raw) in convDict where !convId.isEmpty {
            guard let e = raw as? [String: Any] else { continue }
            let s = e["summary"] as? [String: Any]
            let id = (s?["ID"] as? String) ?? convId
            let workspaces = (s?["WorkspaceURIs"] as? [String])?.compactMap(workspacePath(fromURI:))
                ?? (e["workspace_uris"] as? String).map(parseWorkspaceURIsJSON) ?? []
            func optStr(_ a: Any?, _ b: Any?) -> String? { ((a as? String) ?? (b as? String)).flatMap { $0.isEmpty ? nil : $0 } }
            out[id] = AGYConversationMeta(
                conversationId: id,
                title: TranscriptParse.cleaned((s?["Title"] as? String) ?? (e["title"] as? String)),
                preview: TranscriptParse.cleaned((s?["Preview"] as? String) ?? (e["preview"] as? String)),
                stepCount: (s?["NumSteps"] as? Int) ?? (e["step_count"] as? Int) ?? 0,
                updatedAt: AppDate.parseISO8601((s?["UpdatedAt"] as? String) ?? (e["updated_at"] as? String)),
                lastModifiedAt: AppDate.parseISO8601(e["last_modified_time"] as? String),
                workspacePaths: workspaces,
                appDataDir: optStr(s?["AppDataDir"], e["app_data_dir"]),
                status: optStr(s?["Status"], e["status"]),
                notFullyIdle: CoreKit.flag(e, "not_fully_idle") ?? (s?["NotFullyIdle"] as? Bool) ?? false,
                isInternal: (e["is_internal"] as? Bool) ?? (s?["Internal"] as? Bool) ?? false,
                isKilled: CoreKit.flag(e, "killed") ?? (s?["Killed"] as? Bool) ?? false,
                agentName: optStr(s?["AgentName"], e["agent_name"]),
                parentConversationId: optStr(s?["ParentConversationID"], e["parent_conversation_id"]),
                nestingDepth: (s?["NestingDepth"] as? Int) ?? (e["nesting_depth"] as? Int) ?? 0
            )
        }
        return out
    }

    public static func isSubagentOrInternal(_ meta: AGYConversationMeta) -> Bool {
        meta.isInternal || meta.nestingDepth > 0 || !(meta.parentConversationId ?? "").isEmpty
    }
    public static func isUserVisibleConversation(_ meta: AGYConversationMeta, hasLiveLock: Bool = false) -> Bool {
        !meta.isKilled && !isSubagentOrInternal(meta) && (meta.stepCount > 0 || meta.updatedAt != nil || hasLiveLock)
    }

    public static func mapCascadeStatus(_ rawStatus: String?, notFullyIdle: Bool = false, transcriptSummary: TranscriptSummary? = nil, now: Date = Date()) -> (status: SessionStatus, waitingFor: String?) {
        if transcriptSummary?.isWaitingForQuestion == true { return (.waiting, "input needed") }
        if let raw = CoreKit.nonEmpty(rawStatus)?.uppercased() {
            let needsConfirm = raw.contains("CONFIRM") || raw.contains("PERMISSION") || raw.contains("APPROVAL")
            if needsConfirm || raw.contains("WAITING") { return (.waiting, needsConfirm ? "permission prompt" : "input needed") }
            if raw.contains("RUNNING") || raw.contains("BUSY") || raw.contains("EXECUTING") { return (.busy, nil) }
            if raw.contains("IDLE") && !notFullyIdle {
                if let inf = transcriptSummary?.inferredStatus(notFullyIdle: false, now: now), inf.status == .waiting { return inf }
                return (.idle, nil)
            }
        }
        if let ts = transcriptSummary { return ts.inferredStatus(notFullyIdle: notFullyIdle ? true : nil, now: now) }
        return notFullyIdle ? (.busy, nil) : (.idle, nil)
    }

    private static func parseStrictInt(_ raw: Any?) -> Int? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        guard d.isFinite, d.rounded(.towardZero) == d, d >= Double(Int.min), d <= Double(Int.max) else { return nil }
        return num.intValue
    }

    private static func parseOptionalWaitSince(_ raw: Any?) -> (date: Date?, seq: Int?) {
        if let s = raw as? String {
            return (AppDate.parseISO8601(s), nil)
        }
        if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            let d = num.doubleValue
            guard d.isFinite, d >= 0 else { return (nil, nil) }
            if d >= validEpochFloor {
                let sec = d > 10_000_000_000 ? d / 1000.0 : d
                return (Date(timeIntervalSince1970: sec), nil)
            }
            if d.rounded(.towardZero) == d, d <= Double(Int.max) {
                return (nil, num.intValue)
            }
        }
        return (nil, nil)
    }

    public static func parseSwarmMembersJSON(_ data: Data) -> (title: String?, members: [AGYSwarmMember])? {
        guard let root = CoreKit.jsonDict(data), let dict = root["members"] as? [String: Any] else { return nil }
        let members: [AGYSwarmMember] = dict.keys.sorted().compactMap { name in
            guard let m = dict[name] as? [String: Any], let cid = m["conversation_id"] as? String else { return nil }
            let desired = (CoreKit.str(m, "desired_model", "desiredModel")).flatMap(CoreKit.nonEmpty)
            let waitParsed = parseOptionalWaitSince(m["wait_since"] ?? m["waitSince"])
            let lastRead = parseStrictInt(m["last_read_seq"] ?? m["lastReadSeq"])
            return AGYSwarmMember(
                name: name, conversationId: cid, role: (m["role"] as? String) ?? "worker",
                phase: (m["phase"] as? String) ?? "UNKNOWN", wakeMode: m["wake_mode"] as? String,
                killed: (m["killed"] as? Bool) ?? false, appliedModel: m["applied_model"] as? String,
                desiredModel: desired, waitSince: waitParsed.date, waitSinceSeq: waitParsed.seq, lastReadSeq: lastRead
            )
        }
        return (TranscriptParse.cleaned(root["title"] as? String), members)
    }
    public static func anySwarmWorkerBusy(_ members: [AGYSwarmMember]) -> Bool { members.contains(where: \.isActivelyWorking) }

    public static func parseDaemonHubJSON(_ data: Data) -> AGYDaemonHubInfo? {
        guard let dict = CoreKit.jsonDict(data),
              let pid = parseStrictInt(dict["pid"]), pid > 0,
              let port = parseStrictInt(dict["httpPort"]), (1...65535).contains(port),
              let token = CoreKit.nonEmpty(dict["csrfToken"] as? String) else { return nil }
        return AGYDaemonHubInfo(pid: pid, httpPort: port, csrfToken: token)
    }

    public static func parseSubagentRecordJSON(_ data: Data) -> SubagentRecord? {
        guard let root = CoreKit.jsonDict(data), let cid = CoreKit.nonEmptyStr(root, "conversationId", "conversation_id") else { return nil }
        let desc = CoreKit.dict(root, "subagentDescriptor", "subagent_descriptor")
        return SubagentRecord(conversationId: cid, state: (root["state"] as? String).map(CoreKit.trim) ?? "", typeName: TranscriptParse.cleaned(CoreKit.str(desc, "typeName", "type_name")), role: TranscriptParse.cleaned(desc?["role"] as? String))
    }

    public static func resolveRootAncestor(for id: String, parentById: [String: String], maxDepth: Int = 8) -> String {
        guard maxDepth > 0 else { return id }
        var (cur, visited) = (id, Set([id]))
        for _ in 0..<maxDepth {
            guard let p = CoreKit.nonEmpty(parentById[cur]), visited.insert(p).inserted else { break }
            cur = p
        }
        return cur
    }

    private static func isRecent(_ ts: Double?, now: Double, maxAge: Double) -> Bool {
        guard let ts, ts.isFinite, now.isFinite, ts > validEpochFloor else { return false }
        let age = now - ts
        return age >= -5.0 && age <= maxAge
    }

    public static func isSubagentActivelyGenerating(
        rawStatus: String?, notFullyIdle: Bool, killed: Bool, isAliveDescriptor: Bool,
        transcriptSummary: TranscriptSummary?, transcriptFileMtime: Double?, now: Double,
        hasLiveRoot: Bool = true, metaUpdatedAt: Double? = nil, hasLiveGeneratingDBStep: Bool = false, dbActivityMtime: Double? = nil
    ) -> Bool {
        if killed { return false }
        let bestAge: Double? = now.isFinite ? [transcriptFileMtime, dbActivityMtime, transcriptSummary?.lastStepAt?.timeIntervalSince1970, transcriptSummary?.recentOutputSamples.last?.timestamp]
            .compactMap { ($0?.isFinite == true && $0! > validEpochFloor) ? (now - $0!) : nil }.min() : nil
        if hasLiveGeneratingDBStep, (bestAge ?? 0) >= -5, (bestAge ?? 0) <= 1800 { return true }
        if notFullyIdle || CoreKit.nonEmpty(rawStatus)?.uppercased() == "CASCADE_RUN_STATUS_RUNNING" {
            if let age = bestAge { return age >= -5 && age <= 900 }
            return hasLiveRoot || isRecent(metaUpdatedAt, now: now, maxAge: 900)
        }
        if transcriptSummary?.lastStepStatus == .running { return bestAge.map { $0 >= -5 && $0 <= 180 } ?? hasLiveRoot }
        if isAliveDescriptor {
            if transcriptSummary?.lastStepHadError != true && (isRecent(transcriptFileMtime, now: now, maxAge: 35) || isRecent(dbActivityMtime, now: now, maxAge: 35)) { return true }
            if let sum = transcriptSummary, !sum.pendingToolNames.isEmpty, isRecent(sum.lastStepAt?.timeIntervalSince1970, now: now, maxAge: 180) { return true }
            if isRecent(transcriptSummary?.recentOutputSamples.last?.timestamp, now: now, maxAge: 35) { return true }
        }
        return false
    }

    public struct SurfaceConversationSummary: Equatable, Sendable {
        public var id, title, preview: String
        public var stepCount: Int
        public var updatedAtMs: Double?
        public var cwd, rawStatus: String
        public var notFullyIdle, killed, isInternal: Bool
        public var parentConversationId, appDataDir, source, dbSurface: String

        public var isCrossSurfaceMirror: Bool {
            let (db, app) = (CoreKit.trim(dbSurface).lowercased(), CoreKit.trim(appDataDir).lowercased())
            return (db != "antigravity-cli" && CoreKit.trim(source).uppercased().contains("CLI")) || (!db.isEmpty && !app.isEmpty && db != app)
        }
        public var isActivelyRunning: Bool { notFullyIdle || CoreKit.trim(rawStatus).uppercased() == "CASCADE_RUN_STATUS_RUNNING" }

        public init(
            id: String, title: String, preview: String, stepCount: Int, updatedAtMs: Double?,
            cwd: String, rawStatus: String, notFullyIdle: Bool, killed: Bool, isInternal: Bool,
            parentConversationId: String, appDataDir: String, source: String = "", dbSurface: String = ""
        ) {
            (self.id, self.title, self.preview, self.stepCount, self.updatedAtMs, self.cwd, self.rawStatus) = (id, title, preview, stepCount, updatedAtMs, cwd, rawStatus)
            (self.notFullyIdle, self.killed, self.isInternal, self.parentConversationId, self.appDataDir, self.source, self.dbSurface) =
                (notFullyIdle, killed, isInternal, parentConversationId, appDataDir, source, dbSurface)
        }
    }

    /// Associative, commutative, NaN-safe multi-surface join: owner > mirror, active > idle, newer finite ms.
    public static func mergeConversationSummaryRows(_ lhs: SurfaceConversationSummary, _ rhs: SurfaceConversationSummary) -> SurfaceConversationSummary {
        func finiteMs(_ v: Double?) -> Double? { v.flatMap { $0.isFinite ? $0 : nil } }
        func rank(_ r: SurfaceConversationSummary) -> (Int, Int, Double, Int, Int, String) {
            let tie = "\(r.notFullyIdle ? 1 : 0)\0\(r.rawStatus)\0\(r.dbSurface)\0\(r.appDataDir)\0\(r.source)\0\(r.parentConversationId)\0\(r.title)\0\(r.preview)\0\(r.cwd)"
            return (r.isCrossSurfaceMirror ? 0 : 1, r.isActivelyRunning ? 1 : 0, finiteMs(r.updatedAtMs) ?? -Double.infinity, r.parentConversationId.isEmpty ? 0 : 1, r.stepCount, tie)
        }
        let rhsWins = rank(rhs) > rank(lhs)
        var primary = rhsWins ? rhs : lhs
        let secondary = rhsWins ? lhs : rhs
        if secondary.killed { primary.killed = true }
        if primary.parentConversationId.isEmpty { primary.parentConversationId = secondary.parentConversationId }
        if secondary.isInternal || !primary.parentConversationId.isEmpty { primary.isInternal = true }
        if primary.title.isEmpty { primary.title = secondary.title }
        if primary.preview.isEmpty { primary.preview = secondary.preview }
        if primary.cwd.isEmpty { primary.cwd = secondary.cwd }
        if primary.appDataDir.isEmpty,
           primary.isCrossSurfaceMirror || primary.dbSurface.isEmpty || CoreKit.trim(primary.dbSurface).lowercased() == CoreKit.trim(secondary.appDataDir).lowercased() {
            primary.appDataDir = secondary.appDataDir
        }
        primary.updatedAtMs = [finiteMs(primary.updatedAtMs), finiteMs(secondary.updatedAtMs)].compactMap { $0 }.max()
        primary.stepCount = max(primary.stepCount, secondary.stepCount)
        return primary
    }

    public static func shouldProbeRunningSubagentMeta(updatedAtMs: Double?, nowMs: Double, maxAgeMs: Double = 15 * 60 * 1000) -> Bool {
        guard let ts = updatedAtMs else { return true }
        return ts.isFinite && nowMs.isFinite && (nowMs - ts) < maxAgeMs
    }

    public static func isOrphanSubagentFresh(
        transcriptSummary: TranscriptSummary?, transcriptFileMtime: Double?, now: Double,
        hasLiveGeneratingDBStep: Bool = false, dbActivityMtime: Double? = nil
    ) -> Bool {
        guard now.isFinite else { return false }
        if hasLiveGeneratingDBStep && isRecent(dbActivityMtime ?? transcriptFileMtime, now: now, maxAge: 600) { return true }
        if transcriptSummary?.lastStepHadError != true && (isRecent(dbActivityMtime, now: now, maxAge: 300) || isRecent(transcriptFileMtime, now: now, maxAge: 300)) { return true }
        return isRecent(transcriptSummary?.recentOutputSamples.last?.timestamp, now: now, maxAge: 90)
    }

    public static func appBundlePath(fromExecPath path: String) -> String? {
        if let r = path.range(of: ".app/") { return String(path[..<path.index(r.lowerBound, offsetBy: 4)]) }
        return path.hasSuffix(".app") ? path : nil
    }
    public static func isMultiplexer(comm: String) -> Bool {
        let base = (comm as NSString).lastPathComponent.lowercased()
        return base == "tmux" || base.hasPrefix("tmux:") || base == "screen" || base == "screen-256color"
    }
    public static func classifyTerminal(commPath: String) -> TerminalKind {
        let p = commPath.lowercased()
        if p.contains("/antigravity ide.app/") || p.contains("/antigravity.app/") { return .antigravity }
        if p.contains("/otty.app/") || p.hasSuffix("/otty") { return .otty }
        if p.contains("/ghostty.app/") || p.contains("ghostty") { return .ghostty }
        if p.contains("/iterm.app/") || p.contains("/iterm2") { return .iterm2 }
        if p.contains("/wezterm.app/") || p.contains("wezterm") { return .wezterm }
        if p.contains("/kitty.app/") || p.hasSuffix("/kitty") { return .kitty }
        if p.contains("/alacritty.app/") || p.contains("alacritty") { return .alacritty }
        return p.contains("/terminal.app/") ? .appleTerminal : .unknown
    }
    public static func devTTY(_ tty: String?) -> String? {
        guard let raw = tty, !raw.isEmpty, raw != "??" else { return nil }
        let suffix = raw.hasPrefix("/dev/") ? raw.dropFirst(5) : Substring(raw)
        let ok: Bool = suffix == "console"
            || (suffix.hasPrefix("tty") && suffix.count > 3 && suffix.dropFirst(3).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
            || (suffix.hasPrefix("pts/") && suffix.count > 4 && suffix.dropFirst(4).allSatisfy { $0.isASCII && $0.isNumber })
        return ok ? "/dev/\(suffix)" : nil
    }
    public static func normalizeOttyTitle(_ s: String) -> String {
        CoreKit.trim(String(s.unicodeScalars.drop { !CharacterSet.alphanumerics.contains($0) }))
    }
    public static func matchOttyPane(cwd: String, title: String?, panes: [OttyPane]) -> OttyMatch {
        let byCwd = panes.filter { $0.cwd == cwd }
        if byCwd.isEmpty { return .none }
        if let t = title.map(normalizeOttyTitle), !t.isEmpty {
            let hits = byCwd.filter { normalizeOttyTitle($0.title) == t }
            if hits.count == 1 { return .exact(paneId: hits[0].id) }
        }
        return byCwd.count == 1 ? .exact(paneId: byCwd[0].id) : .ambiguous
    }
    public static func parseOttyPanes(_ json: String) -> [OttyPane]? {
        guard let arr = CoreKit.jsonDict(json)?["data"] as? [[String: Any]] else { return nil }
        return arr.compactMap { p in
            guard let id = p["id"] as? String, let cwd = p["cwd"] as? String else { return nil }
            return OttyPane(id: id, cwd: cwd, title: (p["process"] as? String) ?? "")
        }
    }

    public struct ProcRow: Equatable, Sendable {
        public let ppid: Int
        public let tty, comm: String
        public init(ppid: Int, tty: String, comm: String) { (self.ppid, self.tty, self.comm) = (ppid, tty, comm) }
    }
    public static func parseProcTable(_ out: String) -> [Int: ProcRow] {
        var table: [Int: ProcRow] = [:]
        for line in out.split(separator: "\n") {
            let t = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard t.count >= 4, let pid = Int(t[0]), let ppid = Int(t[1]) else { continue }
            table[pid] = ProcRow(ppid: ppid, tty: String(t[2]), comm: t[3...].joined(separator: " "))
        }
        return table
    }
    public static func parsePsLine(_ line: String) -> (pid: Int, lstart: String, comm: String)? {
        let t = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard t.count >= 7, let pid = Int(t[0]) else { return nil }
        return (pid, t[1...5].joined(separator: " "), t[6...].joined(separator: " "))
    }

    public struct ProcTarget: Equatable, Sendable {
        public let tty: String?
        public let terminal: TerminalKind
        public let appBundlePath: String?
        public let appPid: Int?
        public let multiplexed, pidPresent: Bool
        public init(tty: String?, terminal: TerminalKind, appBundlePath: String?, appPid: Int?, multiplexed: Bool, pidPresent: Bool) {
            (self.tty, self.terminal, self.appBundlePath, self.appPid, self.multiplexed, self.pidPresent) = (tty, terminal, appBundlePath, appPid, multiplexed, pidPresent)
        }
    }
    public static func resolveTarget(table: [Int: ProcRow], pid: Int) -> ProcTarget {
        let own = table[pid]
        var (multiplexed, terminal, appPid, appBundle, cursor) = (false, TerminalKind.unknown, Int?.none, String?.none, own?.ppid ?? 0)
        for _ in 0..<12 {
            guard let row = table[cursor] else { break }
            if isMultiplexer(comm: row.comm) { multiplexed = true }
            if let bundle = appBundlePath(fromExecPath: row.comm) {
                (appBundle, appPid, terminal) = (bundle, cursor, classifyTerminal(commPath: row.comm))
                break
            }
            if row.ppid <= 1 { break }
            cursor = row.ppid
        }
        return ProcTarget(tty: own?.tty, terminal: terminal, appBundlePath: appBundle, appPid: appPid, multiplexed: multiplexed, pidPresent: own != nil)
    }

    public static func resolveCodexTarget(table: [Int: ProcRow], pid: Int) -> (procTarget: ProcTarget, isDesktopApp: Bool) {
        let pt = resolveTarget(table: table, pid: pid)
        if let bundle = pt.appBundlePath, isCodexDesktopApp(pathOrBundleId: bundle) {
            return (ProcTarget(tty: nil, terminal: .unknown, appBundlePath: bundle, appPid: pt.appPid, multiplexed: false, pidPresent: pt.pidPresent), true)
        }
        if pt.terminal == .unknown, let own = table[pid],
           let ownBundle = appBundlePath(fromExecPath: own.comm),
           isCodexDesktopApp(pathOrBundleId: ownBundle) {
            var guiPid: Int?
            var cursor = own.ppid
            for _ in 0..<12 {
                guard let row = table[cursor] else { break }
                if !row.comm.contains(".app/Contents/Frameworks/"),
                   let b = appBundlePath(fromExecPath: row.comm),
                   b.caseInsensitiveCompare(ownBundle) == .orderedSame {
                    guiPid = cursor
                    break
                }
                if row.ppid <= 1 { break }
                cursor = row.ppid
            }
            return (ProcTarget(tty: nil, terminal: .unknown, appBundlePath: ownBundle, appPid: guiPid, multiplexed: false, pidPresent: true), true)
        }
        return (pt, false)
    }

    // MARK: - Pure Codex Live Session Head/Tail Parser

    public struct CodexLiveSessionSummary: Equatable, Sendable {
        public let sessionId: String?
        public let cwd: String?
        public let model: String?
        public let rawStatus: SessionStatus
        public let waitingFor: String?
        public let waitingToolName: String?
        public let title: String?
        public let instruction: String?
        public let contextUsedTokens: Int?
        public let contextWindowTokens: Int?
        public let cacheHitRatio: Double?
        public let lastActivityAt: Double?
        public let recentOutputSamples: [OutputTokenSample]

        public init(
            sessionId: String? = nil, cwd: String? = nil, model: String? = nil,
            rawStatus: SessionStatus = .idle, waitingFor: String? = nil, waitingToolName: String? = nil,
            title: String? = nil, instruction: String? = nil,
            contextUsedTokens: Int? = nil, contextWindowTokens: Int? = nil, cacheHitRatio: Double? = nil,
            lastActivityAt: Double? = nil, recentOutputSamples: [OutputTokenSample] = []
        ) {
            self.sessionId = CoreKit.nonEmpty(sessionId)
            self.cwd = CoreKit.nonEmpty(cwd)
            self.model = CoreKit.nonEmpty(model)
            self.rawStatus = rawStatus
            self.waitingFor = CoreKit.nonEmpty(waitingFor)
            self.waitingToolName = CoreKit.nonEmpty(waitingToolName)
            self.title = CoreKit.nonEmpty(title)
            self.instruction = CoreKit.nonEmpty(instruction)
            self.contextUsedTokens = contextUsedTokens.flatMap { $0 > 0 ? $0 : nil }
            self.contextWindowTokens = contextWindowTokens.flatMap { $0 > 0 ? $0 : nil }
            self.cacheHitRatio = cacheHitRatio.flatMap { $0.isFinite ? CoreKit.clamp01($0) : nil }
            self.lastActivityAt = lastActivityAt.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            self.recentOutputSamples = recentOutputSamples
        }

        public func resolvedStatus(
            fileMtime: Double?,
            now: Double,
            busyRecencySeconds: Double = 180.0,
            waitingRecencySeconds: Double = 3600.0
        ) -> (status: SessionStatus, waitingFor: String?, waitingToolName: String?) {
            let bestTs: Double? = [fileMtime, lastActivityAt].compactMap { t -> Double? in
                guard let t, t.isFinite, t > SessionLogic.validEpochFloor else { return nil }
                return t
            }.max()
            let age = bestTs.map { now - $0 }
            switch rawStatus {
            case .waiting:
                if let age, age > waitingRecencySeconds { return (.idle, nil, nil) }
                return (.waiting, waitingFor ?? "input needed", waitingToolName)
            case .busy:
                let fresh = age.map { $0 >= -5.0 && $0 < busyRecencySeconds } ?? true
                return fresh ? (.busy, nil, nil) : (.idle, nil, nil)
            case .idle, .shell, .unknown:
                return (.idle, nil, nil)
            }
        }
    }

    private static let codexPromptJunkPrefixes = [
        "<environment_context", "<instructions", "<permissions", "<collaboration_mode",
        "<user_instructions", "# agents.md", "<turn_aborted", "<system_message",
        "<app-context", "<skill>",
    ]

    private static func isCodexBoilerplatePrompt(_ trimmed: String) -> Bool {
        if TranscriptParse.isJunk(trimmed) { return true }
        let low = trimmed.lowercased()
        return codexPromptJunkPrefixes.contains(where: low.hasPrefix)
    }

    private static func extractCodexUserText(fromPayload payload: [String: Any]) -> String? {
        if let msg = CoreKit.nonEmptyStr(payload, "message", "text") {
            let trimmed = CoreKit.trim(msg)
            return (!trimmed.isEmpty && !isCodexBoilerplatePrompt(trimmed)) ? trimmed : nil
        }
        if let s = payload["content"] as? String {
            let trimmed = CoreKit.trim(s)
            return (!trimmed.isEmpty && !isCodexBoilerplatePrompt(trimmed)) ? trimmed : nil
        }
        if let parts = payload["content"] as? [[String: Any]] {
            for part in parts {
                let pType = CoreKit.str(part, "type")?.lowercased() ?? ""
                guard pType.isEmpty || pType == "input_text" || pType == "text" else { continue }
                guard let raw = CoreKit.nonEmptyStr(part, "text") else { continue }
                if !isCodexBoilerplatePrompt(raw) { return raw }
            }
        }
        return nil
    }

    private static func forEachJSONLineData(_ data: Data, _ body: ([String: Any]) -> Void) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let n = raw.count
            var start = 0
            while start < n {
                var end = n
                if let nl = memchr(base.advanced(by: start), 0x0A, n &- start) {
                    end = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
                }
                var s = start, e = end
                start = end &+ 1
                while s < e && base[s] <= 0x20 { s &+= 1 }
                while e > s && base[e &- 1] <= 0x20 { e &-= 1 }
                guard e &- s >= 2, base[s] == 0x7B, base[e &- 1] == 0x7D else { continue }
                if let obj = CoreKit.jsonDict(Data(bytes: base.advanced(by: s), count: e &- s)) {
                    body(obj)
                }
            }
        }
    }

    public static func parseCodexLiveSession(
        headData: Data,
        tailData: Data,
        fileMtime: Double? = nil,
        homeDir: String? = nil
    ) -> CodexLiveSessionSummary {
        var sessionId: String?
        var cwd: String?
        var model: String?
        var contextWindow: Int?
        var contextUsed: Int?
        var cacheHitRatio: Double?
        var firstPrompt: String?
        var latestPrompt: String?
        var rawStatus: SessionStatus = .idle
        var waitingFor: String?
        var waitingToolName: String?
        var lastEventTs: Double?

        func parseEventTimestamp(_ obj: [String: Any]) -> Double? {
            if let s = CoreKit.nonEmptyStr(obj, "timestamp"), let d = AppDate.parseISO8601(s) {
                return d.timeIntervalSince1970
            }
            if let n = CoreKit.number(obj, "timestamp"), n > validEpochFloor {
                return n > 10_000_000_000 ? n / 1000.0 : n
            }
            return nil
        }

        // Pass 1: Head scan (session_meta + first clean user prompt)
        forEachJSONLineData(headData) { obj in
            let type = CoreKit.str(obj, "type") ?? ""
            let payload = CoreKit.dict(obj, "payload")
            if let ts = parseEventTimestamp(obj) {
                lastEventTs = lastEventTs.map { max($0, ts) } ?? ts
            }
            if type == "session_meta", let pl = payload {
                if sessionId == nil { sessionId = CoreKit.nonEmptyStr(pl, "id", "session_id") }
                if cwd == nil { cwd = CoreKit.nonEmptyStr(pl, "cwd") }
                if contextWindow == nil, let cw = CoreKit.number(pl, "context_window"), cw > 0 {
                    contextWindow = Int(cw.rounded())
                }
            } else if type == "turn_context", let pl = payload {
                if cwd == nil { cwd = CoreKit.nonEmptyStr(pl, "cwd") }
                if model == nil { model = CoreKit.nonEmptyStr(pl, "model") }
            } else if firstPrompt == nil {
                if type == "response_item", let pl = payload,
                   CoreKit.str(pl, "type") == "message", CoreKit.str(pl, "role") == "user",
                   let txt = extractCodexUserText(fromPayload: pl) {
                    firstPrompt = txt
                } else if type == "event_msg", let pl = payload,
                          CoreKit.str(pl, "type") == "user_message",
                          let txt = extractCodexUserText(fromPayload: pl) {
                    firstPrompt = txt
                }
            }
        }

        // Pass 2: Tail scan (live status, latest model/cwd, context window & output token deltas)
        var prevTotalOut: Int?
        var prevTokenTs: Double?
        var outputSamples: [OutputTokenSample] = []

        forEachJSONLineData(tailData) { obj in
            let type = CoreKit.str(obj, "type") ?? ""
            let payload = CoreKit.dict(obj, "payload")
            let ts = parseEventTimestamp(obj)
            if let ts { lastEventTs = lastEventTs.map { max($0, ts) } ?? ts }

            switch type {
            case "session_meta":
                if let pl = payload {
                    if sessionId == nil { sessionId = CoreKit.nonEmptyStr(pl, "id", "session_id") }
                    if cwd == nil { cwd = CoreKit.nonEmptyStr(pl, "cwd") }
                    if contextWindow == nil, let cw = CoreKit.number(pl, "context_window"), cw > 0 {
                        contextWindow = Int(cw.rounded())
                    }
                }
            case "turn_context":
                if let pl = payload {
                    if let c = CoreKit.nonEmptyStr(pl, "cwd") { cwd = c }
                    if let m = CoreKit.nonEmptyStr(pl, "model") { model = m }
                }
            case "token_usage_record":
                if let pl = payload, let m = CoreKit.nonEmptyStr(pl, "model") { model = m }
            case "response_item":
                guard let pl = payload, let pType = CoreKit.str(pl, "type") else { break }
                if pType == "function_call" || pType == "custom_tool_call" || pType == "reasoning" {
                    rawStatus = .busy
                    waitingFor = nil
                    waitingToolName = nil
                } else if pType == "message", CoreKit.str(pl, "role") == "user",
                          let txt = extractCodexUserText(fromPayload: pl) {
                    if firstPrompt == nil { firstPrompt = txt }
                    latestPrompt = txt
                }
            case "event_msg":
                guard let pl = payload, let evType = CoreKit.str(pl, "type") else { break }
                switch evType {
                case "task_started":
                    rawStatus = .busy
                    waitingFor = nil
                    waitingToolName = nil
                case "exec_approval_request":
                    rawStatus = .waiting
                    waitingFor = "tool confirmation"
                    waitingToolName = "exec"
                case "apply_patch_approval_request":
                    rawStatus = .waiting
                    waitingFor = "tool confirmation"
                    waitingToolName = "apply_patch"
                case "request_user_input":
                    rawStatus = .waiting
                    waitingFor = "input needed"
                    waitingToolName = "request_user_input"
                case "task_complete", "turn_aborted":
                    rawStatus = .idle
                    waitingFor = nil
                    waitingToolName = nil
                case "user_message":
                    if let txt = extractCodexUserText(fromPayload: pl) {
                        if firstPrompt == nil { firstPrompt = txt }
                        latestPrompt = txt
                    }
                case "token_count":
                    if let info = CoreKit.dict(pl, "info") {
                        if let cw = CoreKit.number(info, "model_context_window"), cw > 0 {
                            contextWindow = Int(cw.rounded())
                        }
                        let lastU = CoreKit.dict(info, "last_token_usage")
                        let totalU = CoreKit.dict(info, "total_token_usage")
                        let ctxDict = lastU ?? totalU
                        if let cd = ctxDict {
                            let inp = max(0, Int((CoreKit.number(cd, "input_tokens") ?? 0).rounded()))
                            let out = max(0, Int((CoreKit.number(cd, "output_tokens") ?? 0).rounded()))
                            let cached = max(0, Int((CoreKit.number(cd, "cached_input_tokens") ?? 0).rounded()))
                            let tot = max(0, Int((CoreKit.number(cd, "total_tokens") ?? 0).rounded()))
                            let effectiveUsed = tot > 0 ? tot : (inp + out)
                            if effectiveUsed > 0 { contextUsed = effectiveUsed }
                            if inp > 0 { cacheHitRatio = CoreKit.clamp01(Double(cached) / Double(inp)) }
                        }
                        if let tu = totalU, let curTotalOutRaw = CoreKit.number(tu, "output_tokens") {
                            let curTotalOut = max(0, Int(curTotalOutRaw.rounded()))
                            let lastOut = max(0, Int((CoreKit.number(lastU, "output_tokens") ?? 0).rounded()))
                            let sampleTs = ts ?? fileMtime
                            if let prev = prevTotalOut {
                                let delta = curTotalOut - prev
                                if delta > 0, let sampleTs, sampleTs > validEpochFloor {
                                    let dur = prevTokenTs.flatMap { p -> Double? in
                                        let d = sampleTs - p
                                        return (d >= 1.0 && d <= 300.0) ? d : nil
                                    }
                                    outputSamples.append(OutputTokenSample(
                                        stepIndex: curTotalOut, timestamp: sampleTs,
                                        outputTokens: delta, durationSeconds: dur
                                    ))
                                    if outputSamples.count > 12 { outputSamples.removeFirst(outputSamples.count - 12) }
                                }
                            } else if lastOut > 0, curTotalOut > 0, let sampleTs, sampleTs > validEpochFloor {
                                outputSamples.append(OutputTokenSample(
                                    stepIndex: curTotalOut, timestamp: sampleTs,
                                    outputTokens: lastOut, durationSeconds: nil
                                ))
                            }
                            if prevTotalOut == nil || curTotalOut > prevTotalOut! {
                                prevTotalOut = curTotalOut
                                if let sampleTs { prevTokenTs = sampleTs }
                            }
                        }
                    }
                default:
                    break
                }
            default:
                break
            }
        }

        let safeTitle = firstPrompt.flatMap { raw -> String? in
            let s = ReplayLogic.sanitizeSessionTitle(raw, homeDir: homeDir)
            return s.isEmpty ? nil : s
        }
        let safeInstruction = (latestPrompt ?? firstPrompt).flatMap { raw -> String? in
            let s = ReplayLogic.sanitizeSessionTitle(raw, homeDir: homeDir)
            return s.isEmpty ? nil : s
        }
        let effectiveActivity = [lastEventTs, fileMtime].compactMap { $0 }.max()

        return CodexLiveSessionSummary(
            sessionId: sessionId,
            cwd: cwd,
            model: model,
            rawStatus: rawStatus,
            waitingFor: waitingFor,
            waitingToolName: waitingToolName,
            title: safeTitle,
            instruction: safeInstruction,
            contextUsedTokens: contextUsed,
            contextWindowTokens: contextWindow,
            cacheHitRatio: cacheHitRatio,
            lastActivityAt: effectiveActivity,
            recentOutputSamples: outputSamples
        )
    }

    public enum SessionDotKind: Equatable, Sendable { case busy, waiting, doneUnseen, grey }
    public static func dotKind(status: SessionStatus, doneUnseen: Bool) -> SessionDotKind {
        switch status {
        case .busy: .busy
        case .waiting: .waiting
        case .idle, .shell, .unknown: doneUnseen ? .doneUnseen : .grey
        }
    }

    private static func sanitizeAppleScriptLiteral(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for s in raw.unicodeScalars where s.value >= 0x20 && s.value != 0x7F && s != "\"" {
            if s == "\\" { out.append("\\\\") } else { out.unicodeScalars.append(s) }
        }
        return out
    }
    public static func appleTerminalFocusScript(devTTY: String) -> String {
        let tty = sanitizeAppleScriptLiteral(devTTY)
        return """
        tell application "Terminal"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        set selected of t to true
                        set index of w to 1
                        return "ok"
                    end if
                end repeat
            end repeat
        end tell
        return "notfound"
        """
    }
    public static func itermFocusScript(devTTY: String) -> String {
        let tty = sanitizeAppleScriptLiteral(devTTY)
        return """
        tell application "iTerm2"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is "\(tty)" then
                            select s
                            select t
                            select w
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "notfound"
        """
    }

    public static func justFinished(previous: [String: SessionStatus], current: [SessionInfo]) -> [String] {
        current.compactMap { s in
            guard !s.hasError,
                  let prev = previous[s.sessionId], (prev == .busy || prev == .waiting),
                  (s.status == .idle || s.status == .shell) else { return nil }
            return s.sessionId
        }
    }
    public static func stepDoneUnseen(prev: [String: SessionStatus], current: [SessionInfo], doneUnseen: [String: Double], seenAll: Bool, now: Double) -> (prev: [String: SessionStatus], doneUnseen: [String: Double]) {
        let cur = Dictionary(current.map { ($0.sessionId, $0.status) }, uniquingKeysWith: { _, b in b })
        guard !seenAll else { return (cur, [:]) }
        var next = doneUnseen
        for id in justFinished(previous: prev, current: current) { next[id] = now }
        let errored = Set(current.lazy.filter(\.hasError).map(\.sessionId))
        for id in Array(next.keys) where cur[id] == nil || cur[id] == .busy || cur[id] == .waiting || errored.contains(id) { next.removeValue(forKey: id) }
        return (cur, next)
    }
    public static func matchWeztermPaneId(devTTY: String, jsonString: String) -> String? {
        let trimmed = CoreKit.trim(devTTY)
        let bare = trimmed.hasPrefix("/dev/") ? String(trimmed.dropFirst(5)) : trimmed
        guard !bare.isEmpty, let data = jsonString.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let hit = rows.first {
            guard let t = $0["tty_name"] as? String else { return false }
            return t == trimmed || t == bare || t.hasSuffix("/\(bare)") || t.hasSuffix(bare)
        }
        return hit?["pane_id"].map { "\($0)" }
    }
}

public struct JumpRequestGate: Equatable, Sendable {
    public private(set) var latestGeneration = 0
    public init() {}
    public mutating func beginRequest() -> Int {
        latestGeneration += 1
        return latestGeneration
    }
    public func isLatest(_ generation: Int) -> Bool { generation == latestGeneration }
}
