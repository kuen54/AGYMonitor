import Foundation

// Semantic version (SemVer 2.0 strict weak ordering), GitHub release parser & update-checker state machine.
public struct SemanticVersion: Equatable, Hashable, Comparable, Sendable {
    public let major, minor, patch: Int
    public let prerelease: [String]
    public var isPrerelease: Bool { !prerelease.isEmpty }
    public var canonical: String {
        let base = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? base : "\(base)-\(prerelease.joined(separator: "."))"
    }
    public var displayTag: String { "v\(canonical)" }

    public init(major: Int, minor: Int, patch: Int = 0, prerelease: [String] = []) {
        (self.major, self.minor, self.patch, self.prerelease) = (max(0, major), max(0, minor), max(0, patch), prerelease)
    }

    private static func isDigits(_ s: Substring) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }
    private static func isValidIdents(_ parts: [Substring], rejectLeadingZeroNumeric: Bool) -> Bool {
        parts.allSatisfy { p in
            guard !p.isEmpty, p.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
            return !(rejectLeadingZeroNumeric && p.count > 1 && p.first == "0" && isDigits(p))
        }
    }

    public static func parse(_ raw: String) -> SemanticVersion? {
        var s = CoreKit.trim(raw)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        guard !s.isEmpty else { return nil }
        if let plus = s.firstIndex(of: "+") {
            let build = s[s.index(after: plus)...]
            guard !build.isEmpty, isValidIdents(build.split(separator: ".", omittingEmptySubsequences: false), rejectLeadingZeroNumeric: false) else { return nil }
            s = String(s[..<plus])
        }
        guard !s.isEmpty else { return nil }
        let core: Substring
        let pre: [String]
        if let dash = s.firstIndex(of: "-") {
            core = s[..<dash]
            let preRaw = s[s.index(after: dash)...]
            let parts = preRaw.split(separator: ".", omittingEmptySubsequences: false)
            guard !preRaw.isEmpty, isValidIdents(parts, rejectLeadingZeroNumeric: true) else { return nil }
            pre = parts.map(String.init)
        } else {
            (core, pre) = (s[...], [])
        }
        let comps = core.split(separator: ".", omittingEmptySubsequences: false)
        guard comps.count == 2 || comps.count == 3 else { return nil }
        let nums = comps.compactMap { isDigits($0) ? Int($0).flatMap({ $0 >= 0 ? $0 : nil }) : nil }
        guard nums.count == comps.count else { return nil }
        return SemanticVersion(major: nums[0], minor: nums[1], patch: nums.count == 3 ? nums[2] : 0, prerelease: pre)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if (lhs.major, lhs.minor, lhs.patch) != (rhs.major, rhs.minor, rhs.patch) {
            return (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
        }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }
        for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
            let (aNum, bNum) = (isDigits(a[...]), isDigits(b[...]))
            if aNum && bNum {
                // Arbitrary-length ASCII digit comparison (leading-zero invariant -> strict weak ordering).
                let (sa, sb) = (a.drop(while: { $0 == "0" }), b.drop(while: { $0 == "0" }))
                if sa.count != sb.count { return sa.count < sb.count }
                if sa != sb { return sa < sb }
                continue
            }
            if aNum != bNum { return aNum } // SemVer §11.4.3: numeric < non-numeric
            return a < b
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tag, releasePageURLString: String
    public let downloadURLString, summary: String?
    public let publishedAt: Date?

    public init(version: SemanticVersion, tag: String, releasePageURLString: String, downloadURLString: String? = nil, summary: String? = nil, publishedAt: Date? = nil) {
        (self.version, self.tag, self.releasePageURLString, self.downloadURLString, self.summary, self.publishedAt) =
            (version, tag, releasePageURLString, downloadURLString, summary, publishedAt)
    }
}

public enum UpdateReleaseParser {
    public static let defaultRepoOwner = "kuen54"
    public static let defaultRepoName = "AGYMonitor"
    public static func latestReleaseRedirectURLString(repoOwner: String = defaultRepoOwner, repoName: String = defaultRepoName) -> String { "https://github.com/\(repoOwner)/\(repoName)/releases/latest" }
    public static func latestReleaseAPIURLString(repoOwner: String = defaultRepoOwner, repoName: String = defaultRepoName) -> String { "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest" }

    public static func isAllowedReleaseURL(_ urlString: String, repoOwner: String = defaultRepoOwner, repoName: String = defaultRepoName) -> Bool {
        guard let c = URLComponents(string: urlString),
              c.scheme?.lowercased() == "https", c.host?.lowercased() == "github.com",
              c.user == nil, c.password == nil, c.port == nil else { return false }
        let enc = c.percentEncodedPath.lowercased()
        if ["%2e", "%2f", "%5c", "\\"].contains(where: enc.contains) { return false }
        let dec = c.path
        if dec.contains("\\") || dec.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == "." || $0 == ".." }) { return false }
        let prefix = "/\(repoOwner)/\(repoName)/releases/".lowercased()
        return dec.lowercased().hasPrefix(prefix) && (dec as NSString).standardizingPath.lowercased().hasPrefix(prefix)
    }

    public static func releasePageURLString(forTag rawTag: String, repoOwner: String = defaultRepoOwner, repoName: String = defaultRepoName) -> String? {
        let tag = CoreKit.trim(rawTag)
        guard !tag.isEmpty, tag == rawTag, SemanticVersion.parse(tag) != nil else { return nil }
        let url = "https://github.com/\(repoOwner)/\(repoName)/releases/tag/\(tag)"
        return isAllowedReleaseURL(url, repoOwner: repoOwner, repoName: repoName) ? url : nil
    }

    public static func parseRedirectURL(_ rawLocation: String, repoOwner: String = defaultRepoOwner, repoName: String = defaultRepoName) -> ReleaseInfo? {
        guard let trimmed = CoreKit.nonEmpty(rawLocation) else { return nil }
        let resolved = trimmed.hasPrefix("/") ? "https://github.com\(trimmed)" : trimmed
        guard isAllowedReleaseURL(resolved, repoOwner: repoOwner, repoName: repoName), let comps = URLComponents(string: resolved) else { return nil }
        let p = comps.path.split(separator: "/").map(String.init)
        guard p.count == 5, p[0].lowercased() == repoOwner.lowercased(), p[1].lowercased() == repoName.lowercased(),
              p[2].lowercased() == "releases", p[3].lowercased() == "tag",
              let ver = SemanticVersion.parse(p[4]), !ver.isPrerelease,
              let page = releasePageURLString(forTag: p[4], repoOwner: repoOwner, repoName: repoName) else { return nil }
        return ReleaseInfo(version: ver, tag: p[4], releasePageURLString: page)
    }

    public static func parseGitHubReleaseJSON(_ data: Data, repoOwner: String = defaultRepoOwner, repoName: String = defaultRepoName) -> ReleaseInfo? {
        guard let obj = CoreKit.jsonDict(data), (obj["draft"] as? Bool) != true, (obj["prerelease"] as? Bool) != true,
              let tag = CoreKit.nonEmptyStr(obj, "tag_name"), let ver = SemanticVersion.parse(tag), !ver.isPrerelease,
              let fallback = releasePageURLString(forTag: tag, repoOwner: repoOwner, repoName: repoName) else { return nil }
        let pageURL = (obj["html_url"] as? String).flatMap { isAllowedReleaseURL($0, repoOwner: repoOwner, repoName: repoName) ? $0 : nil } ?? fallback
        let dmgURL = (obj["assets"] as? [[String: Any]])?.first {
            ($0["name"] as? String)?.lowercased().hasSuffix(".dmg") == true
                && ($0["browser_download_url"] as? String).map { isAllowedReleaseURL($0, repoOwner: repoOwner, repoName: repoName) } == true
        }?["browser_download_url"] as? String
        return ReleaseInfo(
            version: ver, tag: tag, releasePageURLString: pageURL, downloadURLString: dmgURL,
            summary: extractSummaryLine(from: obj["body"] as? String),
            publishedAt: (obj["published_at"] as? String).flatMap { AppDate.parseISO8601($0) }
        )
    }

    private static func extractSummaryLine(from body: String?) -> String? {
        guard let body, !body.isEmpty else { return nil }
        for raw in body.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("---") || line.hasPrefix("<!--") { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            if !line.isEmpty { return line.count > 120 ? String(line.prefix(117)) + "…" : line }
        }
        return nil
    }
}

public enum UpdateTiming {
    public static let launchDelay = 10.0
    public static let autoCheckInterval = 24.0 * 3600
    public static let failureRetryInterval = 2.0 * 3600
    public static let manualCooldown = 3.0
    public static let transientFeedbackDuration = 4.0
}

public enum UpdateCheckTrigger: Equatable, Sendable { case automatic, manual }
public enum UpdateFetchResult: Equatable, Sendable { case release(ReleaseInfo), noReleaseFound, failure(String) }
public enum UpdateCheckPhase: Equatable, Sendable {
    case idle, checking(trigger: UpdateCheckTrigger), upToDate(checkedAt: Date, trigger: UpdateCheckTrigger)
    case available(ReleaseInfo), failed(message: String, trigger: UpdateCheckTrigger)
}
public enum UpdateBannerDisplay: Equatable, Sendable { case none, available(ReleaseInfo), checking, upToDate(SemanticVersion), failed }

public struct UpdateCheckerState: Equatable, Sendable {
    public var currentVersion: SemanticVersion
    public var phase: UpdateCheckPhase
    public var knownRelease: ReleaseInfo?
    public var isStarted, autoCheckEnabled: Bool
    public var lastCheckAt, lastManualRequestAt: Date?
    public var skippedVersion, notifiedVersion: String?
    public var checkGeneration: UInt64

    public init(
        currentVersion: SemanticVersion, autoCheckEnabled: Bool = true, lastCheckAt: Date? = nil,
        skippedVersion: String? = nil, notifiedVersion: String? = nil, cachedLatestTag: String? = nil,
        repoOwner: String = UpdateReleaseParser.defaultRepoOwner, repoName: String = UpdateReleaseParser.defaultRepoName
    ) {
        self.currentVersion = currentVersion
        if let rawTag = CoreKit.nonEmpty(cachedLatestTag), let ver = SemanticVersion.parse(rawTag), !ver.isPrerelease, ver > currentVersion,
           let page = UpdateReleaseParser.releasePageURLString(forTag: rawTag, repoOwner: repoOwner, repoName: repoName) {
            let info = ReleaseInfo(version: ver, tag: rawTag, releasePageURLString: page)
            (self.knownRelease, self.phase) = (info, .available(info))
        } else {
            (self.knownRelease, self.phase) = (nil, .idle)
        }
        (self.isStarted, self.autoCheckEnabled, self.lastCheckAt, self.lastManualRequestAt, self.skippedVersion, self.notifiedVersion, self.checkGeneration) =
            (false, autoCheckEnabled, lastCheckAt, nil, skippedVersion, notifiedVersion, 0)
    }

    public var isChecking: Bool {
        if case .checking = phase { return true }
        return false
    }
    public var isManualChecking: Bool {
        if case .checking(.manual) = phase { return true }
        return false
    }
    public var availableUpdate: ReleaseInfo? { knownRelease.flatMap { $0.version > currentVersion ? $0 : nil } }
    public var showsAvailableBanner: Bool { availableUpdate.map { skippedVersion != $0.version.canonical } ?? false }
    public var bannerDisplay: UpdateBannerDisplay {
        switch phase {
        case .checking(.manual): .checking
        case .upToDate(_, .manual): .upToDate(currentVersion)
        case .failed(_, .manual): .failed
        case .idle, .available, .checking(.automatic), .upToDate(_, .automatic), .failed(_, .automatic):
            availableUpdate.flatMap { skippedVersion != $0.version.canonical ? .available($0) : nil } ?? .none
        }
    }
}

public enum UpdateCheckerEvent: Equatable, Sendable {
    case start(now: Date), stop, periodicTick(now: Date), wake(now: Date), manualCheckRequested(now: Date)
    case checkCompleted(generation: UInt64, result: UpdateFetchResult, now: Date)
    case dismissAvailableUpdate, clearTransientFeedback, setAutoCheckEnabled(Bool, now: Date)
}

public enum UpdateCheckerEffect: Equatable, Sendable {
    case scheduleAutoCheck(afterSeconds: Double), cancelAutoCheck, performFetch(generation: UInt64, trigger: UpdateCheckTrigger)
    case persistLastCheckAt(Date), persistLatestReleaseTag(String?), persistSkippedVersion(String?)
    case persistNotifiedVersion(String), persistAutoCheckEnabled(Bool), postSystemNotification(ReleaseInfo)
    case scheduleTransientFeedbackClear(afterSeconds: Double), cancelTransientFeedbackClear
}

public enum UpdateCheckerMachine {
    public static func reduce(_ state: inout UpdateCheckerState, event: UpdateCheckerEvent) -> [UpdateCheckerEffect] {
        switch event {
        case .start(let now):
            guard !state.isStarted else { return [] }
            state.isStarted = true
            return state.autoCheckEnabled ? [.scheduleAutoCheck(afterSeconds: nextAutoDelay(state: state, now: now))] : []
        case .stop:
            guard state.isStarted else { return [] }
            state.isStarted = false
            state.checkGeneration &+= 1
            if case .checking = state.phase { state.phase = state.availableUpdate.map { .available($0) } ?? .idle }
            return [.cancelAutoCheck, .cancelTransientFeedbackClear]
        case .periodicTick(let now):
            guard state.isStarted, state.autoCheckEnabled, !state.isChecking else { return [] }
            if let last = state.lastCheckAt, now.timeIntervalSince(last) < UpdateTiming.autoCheckInterval {
                return [.scheduleAutoCheck(afterSeconds: max(UpdateTiming.launchDelay, UpdateTiming.autoCheckInterval - now.timeIntervalSince(last)))]
            }
            return beginCheck(&state, trigger: .automatic)
        case .wake(let now):
            guard state.isStarted, state.autoCheckEnabled, !state.isChecking else { return [] }
            if let last = state.lastCheckAt, now.timeIntervalSince(last) < UpdateTiming.autoCheckInterval { return [] }
            return [.scheduleAutoCheck(afterSeconds: UpdateTiming.launchDelay)]
        case .manualCheckRequested(let now):
            if case .checking(.manual) = state.phase { return [] }
            if let last = state.lastManualRequestAt, now.timeIntervalSince(last) < UpdateTiming.manualCooldown { return [] }
            state.lastManualRequestAt = now
            return [.cancelTransientFeedbackClear] + beginCheck(&state, trigger: .manual)
        case .checkCompleted(let gen, let result, let now):
            guard gen == state.checkGeneration, case .checking(let trigger) = state.phase else { return [] }
            var effects: [UpdateCheckerEffect] = []
            var nextDelay = UpdateTiming.autoCheckInterval
            var transient = false
            switch result {
            case .release(let info) where info.version > state.currentVersion:
                let c = info.version.canonical
                (state.lastCheckAt, state.knownRelease, state.phase) = (now, info, .available(info))
                effects += [.persistLastCheckAt(now), .persistLatestReleaseTag(info.tag)]
                if trigger == .manual, state.skippedVersion == c {
                    state.skippedVersion = nil
                    effects.append(.persistSkippedVersion(nil))
                }
                if state.skippedVersion != c && state.notifiedVersion != c {
                    state.notifiedVersion = c
                    effects.append(.persistNotifiedVersion(c))
                    if trigger == .automatic { effects.append(.postSystemNotification(info)) }
                }
            case .release, .noReleaseFound:
                (state.lastCheckAt, state.knownRelease, state.phase) = (now, nil, .upToDate(checkedAt: now, trigger: trigger))
                effects += [.persistLastCheckAt(now), .persistLatestReleaseTag(nil)]
                transient = trigger == .manual
            case .failure(let msg):
                state.phase = .failed(message: msg, trigger: trigger)
                (transient, nextDelay) = (trigger == .manual, UpdateTiming.failureRetryInterval)
            }
            if transient { effects.append(.scheduleTransientFeedbackClear(afterSeconds: UpdateTiming.transientFeedbackDuration)) }
            if state.isStarted && state.autoCheckEnabled { effects.append(.scheduleAutoCheck(afterSeconds: nextDelay)) }
            return effects
        case .dismissAvailableUpdate:
            guard let info = state.availableUpdate else { return [] }
            state.skippedVersion = info.version.canonical
            return [.persistSkippedVersion(info.version.canonical)]
        case .clearTransientFeedback:
            switch state.phase {
            case .upToDate(_, .manual), .failed(_, .manual): state.phase = state.availableUpdate.map { .available($0) } ?? .idle
            default: break
            }
            return []
        case .setAutoCheckEnabled(let enabled, let now):
            guard state.autoCheckEnabled != enabled else { return [] }
            state.autoCheckEnabled = enabled
            let timer: [UpdateCheckerEffect] = state.isStarted ? [enabled ? .scheduleAutoCheck(afterSeconds: nextAutoDelay(state: state, now: now)) : .cancelAutoCheck] : []
            return [.persistAutoCheckEnabled(enabled)] + timer
        }
    }

    private static func beginCheck(_ state: inout UpdateCheckerState, trigger: UpdateCheckTrigger) -> [UpdateCheckerEffect] {
        state.checkGeneration &+= 1
        state.phase = .checking(trigger: trigger)
        return [.performFetch(generation: state.checkGeneration, trigger: trigger)]
    }
    private static func nextAutoDelay(state: UpdateCheckerState, now: Date) -> Double {
        guard let last = state.lastCheckAt else { return UpdateTiming.launchDelay }
        let elapsed = now.timeIntervalSince(last)
        return elapsed >= UpdateTiming.autoCheckInterval ? UpdateTiming.launchDelay : max(UpdateTiming.launchDelay, UpdateTiming.autoCheckInterval - elapsed)
    }
}
