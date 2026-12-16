import SwiftUI
import AppKit

// Plan Tab (FIG. 05): account header, protractor/classic quota gauges, AI Credits pool ledger & colophon.

func formatQuotaResetDuration(_ date: Date, now: Date = Date(), includeDays: Bool = true) -> String {
    PlanSummaryBuilder.formatResetDuration(until: date, now: now, includeDays: includeDays)
}

func stripLeadingIndexPrefix(_ raw: String) -> String {
    if let range = raw.range(of: " // "), raw.distance(from: raw.startIndex, to: range.lowerBound) <= 4 {
        return String(raw[range.upperBound...])
    }
    return raw
}

func formatSignedPaceDelta(_ delta: Int) -> String { delta > 0 ? "+\(delta)%" : (delta < 0 ? "−\(abs(delta))%" : "0%") }

func quotaFamilyAccent(useSecondaryAccent: Bool, theme: AGYTheme) -> Color {
    useSecondaryAccent ? (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary) : theme.accent
}

func quotaStatusColor(remaining: Int, useSecondaryAccent: Bool, theme: AGYTheme) -> Color {
    remaining >= 30 ? quotaFamilyAccent(useSecondaryAccent: useSecondaryAccent, theme: theme) : (remaining >= 10 ? theme.signalAmber : theme.signalRed)
}

func formatQuotaBurnETADuration(_ seconds: TimeInterval, includeDays: Bool = true) -> String {
    PlanSummaryBuilder.formatBurnETADuration(seconds, includeDays: includeDays)
}

func formatQuotaBurnRate(_ burnPctPerHour: Double) -> String {
    guard burnPctPerHour.isFinite, burnPctPerHour > 0 else { return "0%/h" }
    if burnPctPerHour >= 10 { return "\(Int(burnPctPerHour.rounded()))%/h" }
    return String(format: "%.1f%%/h", locale: Locale(identifier: "en_US_POSIX"), burnPctPerHour)
}

func formatQuotaBurnETABadge(
    projection: QuotaBurnProjection,
    driver: ActiveTopologyDriver = .idle,
    includeDays: Bool,
    includeTopology: Bool = false
) -> String? {
    guard projection.willExhaustBeforeReset, let secs = projection.secondsToExhaustion else { return nil }
    let dur = formatQuotaBurnETADuration(secs, includeDays: includeDays)
    if includeTopology, let tag = driver.badgeText { return "ETA \(dur) · \(tag)" }
    return "ETA \(dur)"
}

func quotaBurnAlertColor(projection: QuotaBurnProjection, remaining: Int, windowSec: TimeInterval?, theme: AGYTheme) -> Color {
    if remaining < 15 { return theme.signalRed }
    if let windowSec {
        let urgentSec: TimeInterval = QuotaPaceLogic.isWeeklyWindowDuration(windowSec) ? (6 * 3600) : (30 * 60)
        if projection.secondsToExhaustion.map({ $0 <= urgentSec }) == true {
            return theme.signalRed
        }
    }
    return theme.signalAmber
}

func formatQuotaBurnTooltip(
    projection: QuotaBurnProjection?,
    driver: ActiveTopologyDriver = .idle,
    includeDays: Bool
) -> String {
    guard let proj = projection, proj.burnPctPerHour >= 0.1 else { return "" }
    let rate = formatQuotaBurnRate(proj.burnPctPerHour)
    if proj.willExhaustBeforeReset,
       let eta = formatQuotaBurnETABadge(projection: proj, driver: driver, includeDays: includeDays, includeTopology: false) {
        return "\(eta) · \(rate)"
    }
    if let secs = proj.secondsToExhaustion {
        return "BURN \(rate) · ETA \(formatQuotaBurnETADuration(secs, includeDays: includeDays))"
    }
    return "BURN \(rate)"
}

// MARK: - Plan Tab View

struct SubscriptionView: View {
    @ObservedObject var store: UsageStore
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryStaticRender) private var isStaticRender

    private func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private var compact: Bool { store.dataSources.hasMultipleSources }

    var body: some View {
        if isPanelVisible && !isStaticRender {
            let now = Date()
            let retry = store.activePlanRetryAt
            let resets = store.dataSources.isEnabled(.codex)
                ? store.effectiveQuotaPhase(for: .codex).snapshot?.codex?.windows.compactMap(\.resetAt) ?? []
                : []
            let deadlines = (resets + [retry].compactMap { $0 }).filter { $0 > now }.sorted()
            TimelineView(.explicit([now] + deadlines)) { tick in
                TimelineView(.periodic(from: tick.date, by: retry == nil ? 60 : 15)) { clock in
                    planBody(now: Date())
                        .onAppear { reconcileRetry(retry) }
                        .onChange(of: clock.date) { _ in reconcileRetry(retry) }
                }
            }
        } else {
            planBody(now: Date())
        }
    }

    private func reconcileRetry(_ retry: Date?) {
        if let retry, retry <= Date() { store.reconcileQuotaCooldown() }
    }

    private func planBody(now: Date) -> some View {
        let sources = store.dataSources.orderedEnabledSources
        return VStack(spacing: 0) {
            ForEach(sources, id: \.self) { source in
                sourceSection(source, isFirst: source == sources.first, now: now)
            }
            HairlineRule(showCrosshairs: false)
            SpecimenColophon(
                note: compact ? sources.map(sourceName).joined(separator: "  /  ") : "* Rolling 5h & 7d quota buckets synced from Antigravity quota service",
                figure: "FIG. 05"
            )
        }
    }

    private func sourceName(_ source: AgentSource) -> String {
        source == .antigravity ? "AGY" : source.displayName
    }

    @ViewBuilder
    private func sourceSection(_ source: AgentSource, isFirst: Bool, now: Date) -> some View {
        let phase = store.effectiveQuotaPhase(for: source)
        let summary = store.planSourceSummary(for: source, now: now)
        if compact {
            sourceHeader(summary, quota: phase.snapshot, now: now)
                .background(theme.surfaceRaised.opacity(theme.isDark ? 0.36 : 0.54))
                .overlay(alignment: .top) {
                    if !isFirst { HairlineRule(showCrosshairs: false) }
                }
                .overlay(alignment: .bottom) { HairlineRule(showCrosshairs: false) }
        }
        switch phase {
        case .ready(let quota, _, _, let notice, let refreshing):
            switch source {
            case .antigravity:
                quotaSections(quota, summary: summary, now: now)
            case .codex:
                codexQuotaSections(quota.codex, summary: summary, now: now)
            case .claudeCode:
                claudeQuotaSections(quota, summary: summary, now: now)
            }
            if source != .codex && summary.activeWindows.isEmpty && !quota.hasCredits
                && quota.extra_usage?.is_enabled != true && notice == .none {
                stateMessage(text: loc("planRowUnobserved"), retryEnabled: !refreshing, source: source)
            }
            noticeSection(notice: notice, now: now, isRefreshing: refreshing, source: source)
        case .failed(let error, let retryAt):
            stateMessage(text: errorText(for: error, source: source, retryAt: retryAt, now: now),
                         retryEnabled: retryAt.map { $0 <= now } ?? true, source: source)
        case .noAccount:
            let key = source == .codex ? "codexNoToken" : (source == .claudeCode ? "claudeNoToken" : "subNoToken")
            stateMessage(text: loc(key), source: source)
        case .loading:
            stateMessage(text: loc("planRowSyncing"), retryEnabled: false, source: source)
        }
    }

    private func sourceHeader(_ summary: PlanSourceSummary, quota: OAuthUsage?, now: Date) -> some View {
        let source = summary.source
        let log = quota?.codex
        let identity = [log?.authPlanTier, log?.accountEmail].compactMap { nonEmpty($0) }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                AgentSourceIcon(source: source, size: 13, color: theme.inkPrimary)
                monoText(sourceName(source), 10, weight: .semibold, color: theme.inkPrimary).fixedSize()
                if let tier = PlanSummaryBuilder.compactTierLabel(summary.planTier) {
                    DiamondTagBadge(text: tier, color: theme.accent, showDiamond: false)
                        .frame(maxWidth: 88, alignment: .leading)
                }
                Spacer(minLength: 0)
                if source == .codex {
                    if let stamp = summary.updatedAt {
                        let prefix = summary.isSampleTimestampFallback ? "FILE" : "LOG"
                        let age = PlanSummaryBuilder.formatCompactAge(since: stamp, now: now)
                        monoText("\(prefix) · \(age)", 8.5, color: theme.inkSecondary, tabular: true).fixedSize()
                    }
                    if !identity.isEmpty { authDisclosure(identity) }
                } else if summary.isOfflineCached {
                    DiamondTagBadge(text: loc("subOfflineCached").uppercased(), color: theme.signalAmber)
                } else if let email = nonEmpty(quota?.accountEmail) {
                    monoText(email, 8.5, color: theme.inkMuted).lineLimit(1).truncationMode(.middle)
                }
                if summary.isRefreshing && !isStaticRender {
                    ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 10, height: 10)
                }
            }
            .frame(height: 28)
            if source == .codex && store.isPlanAuthDisclosureExpanded && !isStaticRender && !identity.isEmpty {
                HStack(spacing: 5) {
                    monoText(loc("codexAuthHint"), 8, color: theme.inkMuted).fixedSize()
                    monoText("· \(identity)", 8, color: theme.inkSecondary).lineLimit(1).truncationMode(.middle)
                }
                .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 14)
    }

    private func authDisclosure(_ identity: String) -> some View {
        let expanded = store.isPlanAuthDisclosureExpanded && !isStaticRender
        let collapsedHint = loc("codexAuthDisclosureHint")
        let a11yLabel = expanded ? "\(loc("codexAuthHint")) — \(identity)" : collapsedHint
        return HStack(spacing: 3) {
            monoText(loc("codexAuthDisclosureTag"), 7.8, color: theme.inkMuted)
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 7, weight: .semibold))
                .foregroundColor(theme.inkMuted)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(theme.surfaceRaised.opacity(theme.isDark ? 0.30 : 0.45))
        .overlay(Rectangle().strokeBorder(theme.hairline.opacity(0.85), lineWidth: 0.65))
        .modifier(PlanStaticSafeTapModifier(
            isStaticRender: isStaticRender,
            cursorToken: "codex-auth-disclosure",
            enabled: true,
            helpText: collapsedHint,
            a11yLabel: a11yLabel,
            a11yActionName: loc("codexAuthDisclosureTag"),
            isSelected: expanded,
            onHoverChanged: nil,
            onTap: { store.isPlanAuthDisclosureExpanded.toggle() }
        ))
    }

    @ViewBuilder
    private func quotaSections(
        _ q: OAuthUsage,
        summary: PlanSourceSummary,
        now: Date
    ) -> some View {
        let topologyDriver = store.activeTopologyDriver(for: .antigravity)
        let gemini5hWin = summary.activeWindows.first { $0.poolKind == .agyGemini5h }
        let partner5hWin = summary.activeWindows.first { $0.poolKind == .agyPartner5h }
        let geminiWeeklyWins = summary.activeWindows.filter { $0.poolKind == .agyGemini7d }
        let partnerWeeklyWins = summary.activeWindows.filter { $0.poolKind == .agyPartner7d }
        let customWindows = summary.activeWindows.filter { $0.poolKind == .agyCustomScoped }
        let sonnetWin = summary.activeWindows.first { $0.poolKind == .agySonnet }

        let hasPrimary = gemini5hWin != nil || partner5hWin != nil || !geminiWeeklyWins.isEmpty || !partnerWeeklyWins.isEmpty

        if !compact && (nonEmpty(q.accountEmail) != nil || summary.isOfflineCached) {
            accountStrip(email: q.accountEmail, isOfflineCached: summary.isOfflineCached, isRefreshing: summary.isRefreshing)
            HairlineRule(showCrosshairs: true)
        }

        if store.visualMode == .instrument {
            if hasPrimary {
                OrbitalPlanDeck(
                    gemini5h: gemini5hWin,
                    partner5h: partner5hWin,
                    geminiWeekly: geminiWeeklyWins,
                    partnerWeekly: partnerWeeklyWins,
                    now: now,
                    topologyDriver: topologyDriver,
                    compact: compact
                )
            }
        } else {
            let showGemini = gemini5hWin != nil || !geminiWeeklyWins.isEmpty
            let showPartner = partner5hWin != nil || !partnerWeeklyWins.isEmpty
            if showGemini {
                classicFamilySection(
                    tag: "05.1",
                    title: stripLeadingIndexPrefix(loc("planGeminiFamily")),
                    codes: "CRB · ARG · NEO · HYD · FLS",
                    fiveHour: gemini5hWin,
                    weekly: geminiWeeklyWins,
                    now: now,
                    topologyDriver: topologyDriver,
                    useSecondary: false
                )
                if showPartner { HairlineRule(showCrosshairs: true) }
            }
            if showPartner {
                classicFamilySection(
                    tag: "05.2",
                    title: stripLeadingIndexPrefix(loc("planClaudeFamily")),
                    codes: "CLD · OTH",
                    fiveHour: partner5hWin,
                    weekly: partnerWeeklyWins,
                    now: now,
                    topologyDriver: topologyDriver,
                    useSecondary: true
                )
            }
        }

        ForEach(Array(customWindows.enumerated()), id: \.element.id) { idx, win in
            if idx > 0 || hasPrimary { HairlineRule(showCrosshairs: true) }
            let rawName = win.rawDisplayName ?? win.label
            let cls = ModelClass.classify(rawName)
            VStack(alignment: .leading, spacing: 8) {
                familyHeader(tag: nil, title: rawName.uppercased(), codes: cls.shortCode, useSecondary: cls == .claude)
                quotaTrackRow(label: String(format: loc("sub7dScopedFmt"), rawName), usedPercent: win.usedPercent, resetAt: win.resetAt,
                              windowSec: win.durationSeconds, useSecondary: cls == .claude, now: now,
                              projection: win.burnProjection, topologyDriver: topologyDriver)
            }
            .padding(.horizontal, 14).padding(.vertical, compact ? 4 : 10)
        }

        if let sonnet = sonnetWin {
            if hasPrimary || !customWindows.isEmpty { HairlineRule(showCrosshairs: true) }
            quotaTrackRow(label: sonnet.rawDisplayName ?? loc("sub7dSonnetLabel"), usedPercent: sonnet.usedPercent, resetAt: sonnet.resetAt,
                          windowSec: sonnet.durationSeconds, useSecondary: true, now: now,
                          projection: sonnet.burnProjection, topologyDriver: topologyDriver)
                .padding(.horizontal, 14).padding(.vertical, compact ? 4 : 10)
        }

        if q.hasCredits {
            if hasPrimary || !customWindows.isEmpty || sonnetWin != nil { HairlineRule(showCrosshairs: true) }
            aiCreditsSection(prompt: q.promptCredits, flow: q.flowCredits, flex: q.flexCredits)
        }

        if q.extra_usage?.is_enabled == true {
            HairlineRule(showCrosshairs: false)
            HStack(spacing: 6) {
                Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                monoText(loc("subExtraOn"), 8.5, color: theme.inkSecondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
        }
    }

    // MARK: - Codex Plan Detail Deck

    private func codexReasonLabel(_ reason: CodexLimitReason) -> String {
        switch reason {
        case .rateLimit(let kind):
            return kind == "true" ? loc("codexLimitReached") : "\(loc("codexLimitReached")) · \(kind)"
        case .spendControl: return loc("codexSpendLimit")
        case .individual: return loc("codexIndividualLimit")
        }
    }

    private func codexWindowTitle(_ window: PlanWindowSummary) -> String {
        let name = (window.rawDisplayName ?? window.label).prefix(16).uppercased()
        if let tag = window.durationTag { return "\(name) · \(tag)" }
        return String(name)
    }

    @ViewBuilder
    private func codexQuotaSections(
        _ log: CodexQuotaUsage?,
        summary: PlanSourceSummary,
        now: Date
    ) -> some View {
        let active = summary.activeWindows
        let driver = store.activeTopologyDriver(for: .codex)
        let groups = PlanSummaryBuilder.partitionCodexInstrumentWindows(active)
        let expired = summary.expiredWindows
        let hasExtras = log?.credits != nil || !expired.isEmpty || log?.limitReasons.isEmpty == false
        if active.isEmpty {
            if expired.isEmpty {
                monoText(loc("codexUnobserved"), 9, color: theme.inkSecondary)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: hasExtras ? 26 : 48, alignment: .leading)
            }
        } else if store.visualMode == .instrument {
            if !groups.primaryDials.isEmpty {
                DividedRow(items: groups.primaryDials, dividerOpacity: 0.85) { _, dial in
                    if let duration = dial.durationSeconds {
                        OrbitalQuotaDial(
                            indexTag: nil, title: dial.isEligibleFor5hDial ? "CODEX · 5H" : "CODEX · 7D", codes: nil,
                            usedPercent: dial.usedPercent, resetAt: dial.resetAt,
                            windowDurationSeconds: duration, dialSeed: dial.isEligibleFor5hDial ? 41 : 43,
                            projection: dial.burnProjection, now: now, topologyDriver: driver, size: .compact
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            if !groups.secondaryVerniers.isEmpty {
                if !groups.primaryDials.isEmpty { HairlineRule(showCrosshairs: false) }
                let items = groups.secondaryVerniers.map { win in
                    PlanVernierItem(title: codexWindowTitle(win), usedPercent: win.usedPercent,
                                    resetAt: win.resetAt, windowDurationSeconds: win.durationSeconds,
                                    useSecondaryAccent: !win.isMain, projection: win.burnProjection)
                }
                PlanWeeklyVernierStrip(items: items, now: now, topologyDriver: driver, compact: true, stacked: false)
            }
        } else {
            ForEach(groups.primaryDials + groups.secondaryVerniers) { win in
                quotaTrackRow(label: codexWindowTitle(win), usedPercent: win.usedPercent, resetAt: win.resetAt,
                              windowSec: win.durationSeconds, useSecondary: !win.isMain, now: now,
                              projection: win.burnProjection, topologyDriver: driver)
                    .padding(.horizontal, 14).padding(.vertical, 5)
            }
        }
        if hasExtras {
            if !active.isEmpty || expired.isEmpty { HairlineRule(showCrosshairs: false) }
            codexExtras(log, expired: expired)
        }
    }

    private func codexExtras(_ log: CodexQuotaUsage?, expired: [PlanWindowSummary]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let credits = log?.credits {
                HStack(spacing: 6) {
                    monoText(loc("codexCreditsTitle"), 9, color: theme.inkSecondary)
                    Spacer(minLength: 4)
                    switch credits {
                    case .unlimited:
                        DiamondTagBadge(text: loc("codexUnlimited"), color: theme.accent, tracking: 0)
                    case .metered(let amount):
                        monoText(amount.map { NSDecimalNumber(decimal: $0).stringValue } ?? "—", 11,
                                 color: theme.inkPrimary, tabular: true).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .frame(height: 26)
            }
            if !expired.isEmpty {
                let tags = expired.map(codexWindowTitle).joined(separator: ", ")
                HStack(spacing: 6) {
                    monoText(loc("codexStale"), 8.5, color: theme.signalAmber).fixedSize()
                    let tagView = monoText(tags, 8, color: theme.inkMuted).lineLimit(1)
                    if isStaticRender { tagView } else { tagView.help(tags) }
                }
                .frame(height: 26)
            }
            if let reasons = log?.limitReasons, !reasons.isEmpty {
                let text = reasons.map(codexReasonLabel).joined(separator: " · ")
                let reasonView = monoText(text, 8.5, color: theme.signalAmber).lineLimit(2).frame(height: 26)
                if isStaticRender { reasonView } else { reasonView.help(text) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    // MARK: - Claude Code Plan Detail Deck

    @ViewBuilder
    private func claudeQuotaSections(
        _ q: OAuthUsage,
        summary: PlanSourceSummary,
        now: Date
    ) -> some View {
        let topologyDriver = store.activeTopologyDriver(for: .claudeCode)
        let cc5hWin = summary.activeWindows.first { $0.poolKind == .claudeAccount5h }
        let cc7dWindows = summary.activeWindows.filter { $0.poolKind == .claudeAccount7d }
        let sonnetWin = summary.activeWindows.first { $0.poolKind == .claudeSonnet7d }
        let extraScoped = summary.activeWindows.filter { $0.poolKind == .claudeCustomScoped }

        let vernierItems: [PlanVernierItem] = {
            var out: [PlanVernierItem] = cc7dWindows.map {
                PlanVernierItem(title: "CLAUDE · 7D", usedPercent: $0.usedPercent, resetAt: $0.resetAt,
                                windowDurationSeconds: $0.durationSeconds, useSecondaryAccent: false, projection: $0.burnProjection)
            }
            for win in extraScoped {
                let rawName = (win.rawDisplayName ?? win.label).uppercased()
                let title = win.durationTag.map { "\(rawName) · \($0)" } ?? rawName
                out.append(PlanVernierItem(title: title, usedPercent: win.usedPercent, resetAt: win.resetAt,
                                           windowDurationSeconds: win.durationSeconds, useSecondaryAccent: true, projection: win.burnProjection))
            }
            return out
        }()

        if store.visualMode == .instrument {
            if cc5hWin != nil || sonnetWin != nil {
                HStack(spacing: 0) {
                    if let w5h = cc5hWin {
                        OrbitalQuotaDial(
                            indexTag: nil,
                            title: "CLAUDE · 5H",
                            codes: "FBL · OPS · SNT · HKU",
                            usedPercent: w5h.usedPercent,
                            resetAt: w5h.resetAt,
                            windowDurationSeconds: w5h.durationSeconds ?? QuotaPaceLogic.fiveHourWindowSeconds,
                            dialSeed: 53,
                            projection: w5h.burnProjection,
                            now: now,
                            topologyDriver: topologyDriver,
                            size: .compact
                        )
                        .frame(maxWidth: .infinity)
                    }
                    if cc5hWin != nil && sonnetWin != nil { Rectangle().fill(theme.hairline.opacity(0.85)).frame(width: 1) }
                    if let s7d = sonnetWin {
                        OrbitalQuotaDial(
                            indexTag: nil,
                            title: "SONNET · 7D",
                            codes: "SNT",
                            usedPercent: s7d.usedPercent,
                            resetAt: s7d.resetAt,
                            windowDurationSeconds: s7d.durationSeconds ?? QuotaPaceLogic.sevenDayWindowSeconds,
                            dialSeed: 67,
                            useSecondaryAccent: true,
                            projection: s7d.burnProjection,
                            now: now,
                            topologyDriver: topologyDriver,
                            size: .compact
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !vernierItems.isEmpty {
                if cc5hWin != nil || sonnetWin != nil { HairlineRule(showCrosshairs: true) }
                PlanWeeklyVernierStrip(items: vernierItems, now: now, topologyDriver: topologyDriver, compact: true)
            }
        } else {
            if cc5hWin != nil || !cc7dWindows.isEmpty {
                classicFamilySection(
                    tag: "05.1", title: loc("planClaude5hTitle"), codes: "FBL · OPS · SNT · HKU",
                    fiveHour: cc5hWin, weekly: cc7dWindows, now: now,
                    topologyDriver: topologyDriver, useSecondary: false
                )
            }
            if let s7d = sonnetWin {
                if cc5hWin != nil || !cc7dWindows.isEmpty { HairlineRule(showCrosshairs: true) }
                quotaTrackRow(
                    label: s7d.rawDisplayName ?? loc("planClaudeSonnetTitle"),
                    usedPercent: s7d.usedPercent,
                    resetAt: s7d.resetAt,
                    windowSec: s7d.durationSeconds,
                    useSecondary: true,
                    now: now,
                    projection: s7d.burnProjection,
                    topologyDriver: topologyDriver
                )
                .padding(.horizontal, 14).padding(.vertical, compact ? 4 : 10)
            }
            ForEach(Array(extraScoped.enumerated()), id: \.element.id) { _, win in
                HairlineRule(showCrosshairs: true)
                let rawName = win.rawDisplayName ?? win.label
                quotaTrackRow(
                    label: String(format: loc("sub7dScopedFmt"), rawName),
                    usedPercent: win.usedPercent,
                    resetAt: win.resetAt,
                    windowSec: win.durationSeconds,
                    useSecondary: true,
                    now: now,
                    projection: win.burnProjection,
                    topologyDriver: topologyDriver
                )
                .padding(.horizontal, 14).padding(.vertical, compact ? 4 : 10)
            }
        }

        if let extra = q.extra_usage, extra.is_enabled {
            HairlineRule(showCrosshairs: true)
            claudeExtraUsageRow(extra)
        }
    }

    // Anthropic /api/oauth/usage reports used_credits & monthly_limit in USD cents (minor units).
    private func claudeExtraUsageRow(_ extra: OAuthExtraUsage) -> some View {
        let used = extra.used_credits.map { max(0, $0) / 100.0 }
        let limit = extra.monthly_limit.map { max(0, $0) / 100.0 }
        let ratio: CGFloat? = {
            guard let u = used, let l = limit, l > 0 else { return nil }
            return CGFloat(min(1.0, max(0.0, u / l)))
        }()
        let barColor: Color = (ratio ?? 0) >= 0.90 ? theme.signalRed : ((ratio ?? 0) >= 0.70 ? theme.signalAmber : theme.accent)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                monoText(loc("claudeExtraUsageTitle"), 8, weight: .medium, color: theme.inkSecondary, tracking: 0.8)
                Spacer(minLength: 4)
                if let u = used, let l = limit, l > 0 {
                    monoText("\(formatCostTabular(u)) / \(formatCostTabular(l))", 9.5, weight: .semibold, color: theme.inkPrimary, tabular: true)
                } else if let u = used {
                    monoText(formatCostTabular(u), 9.5, weight: .semibold, color: theme.inkPrimary, tabular: true)
                } else {
                    monoText(loc("claudeExtraUsageEnabled"), 8.5, color: theme.inkSecondary)
                }
            }
            if let r = ratio {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(theme.hairline.opacity(theme.isDark ? 0.85 : 0.78))
                        if r > 0 {
                            Rectangle().fill(barColor).frame(width: max(2, geo.size.width * r))
                        }
                    }
                }
                .frame(height: 2)
                .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    @ViewBuilder
    private func noticeSection(notice: QuotaRefreshNotice, now: Date, isRefreshing: Bool, source: AgentSource) -> some View {
        switch notice {
        case .none: EmptyView()
        case .rateLimited(let retryAt):
            HairlineRule(showCrosshairs: false)
            noticeRow(text: errorText(for: .rateLimited, source: source, retryAt: retryAt, now: now), showRetry: retryAt.map { $0 <= now } ?? true, isRefreshing: isRefreshing, source: source)
        case .staleError(let err):
            HairlineRule(showCrosshairs: false)
            noticeRow(text: errorText(for: err, source: source, retryAt: nil, now: now), showRetry: err != .rateLimited, isRefreshing: isRefreshing, source: source)
        }
    }

    private func accountStrip(email: String?, isOfflineCached: Bool, isRefreshing: Bool) -> some View {
        HStack(spacing: 5) {
            monoText("05.", 8.5, weight: .semibold, color: theme.accent)
            if let mail = nonEmpty(email) {
                monoText("USER // \(mail)", 8.5, color: theme.inkSecondary, tracking: 0.6).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if isRefreshing && !isStaticRender { ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 10, height: 10) }
            if isOfflineCached { DiamondTagBadge(text: loc("subOfflineCached").uppercased(), color: theme.signalAmber, tracking: 0.6) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func familyHeader(tag: String?, title: String, codes: String, useSecondary: Bool) -> some View {
        HStack(spacing: 5) {
            if let tag { monoText(tag, 8, weight: .semibold, color: quotaFamilyAccent(useSecondaryAccent: useSecondary, theme: theme).opacity(0.9)) }
            monoText(title, 8.5, weight: .medium, color: theme.inkPrimary, tracking: 0.6)
            Spacer()
            monoText(codes, 7.5, color: theme.inkMuted, tracking: 0.4)
        }
    }

    private func quotaTrackRow(
        label: String, usedPercent: Int, resetAt: Date?, windowSec: TimeInterval?, useSecondary: Bool,
        now: Date = Date(), projection: QuotaBurnProjection? = nil, topologyDriver: ActiveTopologyDriver = .idle
    ) -> some View {
        let remaining = max(0, 100 - usedPercent), status = quotaStatusColor(remaining: remaining, useSecondaryAccent: useSecondary, theme: theme)
        let pace = windowSec.flatMap { QuotaPaceLogic.compute(usedPercent: usedPercent, resetAt: resetAt, windowDurationSeconds: $0, now: now) }
        let isWeekly = QuotaPaceLogic.isWeeklyWindowDuration(windowSec ?? 0)
        let etaBadge = projection.flatMap {
            formatQuotaBurnETABadge(projection: $0, driver: topologyDriver, includeDays: isWeekly, includeTopology: false)
        }
        let helpTip = formatQuotaBurnTooltip(projection: projection, driver: topologyDriver, includeDays: isWeekly)
        let value = PrecisionHeroNumber(whole: "\(remaining)", suffix: "% LEFT", size: compact ? 15 : 24,
                                        weight: .ultraLight, accentPrimary: remaining < 30 ? status : nil)
        let used = monoText(String(format: loc("subUsedFmt"), usedPercent).uppercased(), 8.5, color: theme.inkMuted, tabular: true)
        return VStack(alignment: .leading, spacing: compact ? 1 : 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                monoText(label.uppercased(), 8.5, weight: .medium, color: theme.inkSecondary, tracking: 0.6)
                    .lineLimit(1).truncationMode(.middle)
                if compact {
                    value
                    used.fixedSize()
                }
                Spacer(minLength: 4)
                if let proj = projection, let eta = etaBadge {
                    DiamondTagBadge(text: eta, color: quotaBurnAlertColor(projection: proj, remaining: remaining, windowSec: windowSec, theme: theme), tracking: 0)
                } else if let p = pace {
                    let lbl = String(format: loc("planPaceFmt"), formatSignedPaceDelta(p.paceDeltaPercent))
                    if p.isOverPaceWarning { DiamondTagBadge(text: lbl, color: theme.signalAmber, tracking: 0) }
                    else { monoText(lbl, 8, color: theme.inkSecondary, tabular: true) }
                }
                if let r = resetAt { monoText(String(format: loc("planResetShortFmt"), formatQuotaResetDuration(r, now: now).uppercased()), 8, color: theme.inkMuted, tabular: true) }
            }
            if !compact {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    value
                    Spacer()
                    used
                }
            }
            VernierScaleBar(fraction: max(0, min(1, CGFloat(remaining) / 100.0)), fillColor: status,
                            paceMarkerFraction: pace.map { CGFloat($0.expectedRemainingFraction) },
                            paceWarning: pace?.isOverPaceWarning == true || projection?.willExhaustBeforeReset == true, ticks: 60)
                .scaleEffect(x: 1, y: compact ? 11.0 / 17 : 1)
                .frame(height: compact ? 11 : 17)
        }
        .modifier(PlanStaticSafeHoverModifier(isStaticRender: isStaticRender, helpText: helpTip))
    }

    private func classicFamilySection(
        tag: String, title: String, codes: String,
        fiveHour: PlanWindowSummary?, weekly: [PlanWindowSummary],
        now: Date = Date(), topologyDriver: ActiveTopologyDriver = .idle, useSecondary: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 10) {
            familyHeader(tag: compact ? nil : tag, title: title, codes: codes, useSecondary: useSecondary)
            if let f = fiveHour {
                quotaTrackRow(
                    label: loc("planWindow5h"),
                    usedPercent: f.usedPercent,
                    resetAt: f.resetAt,
                    windowSec: f.durationSeconds,
                    useSecondary: useSecondary,
                    now: now,
                    projection: f.burnProjection,
                    topologyDriver: topologyDriver
                )
            }
            ForEach(Array(weekly.enumerated()), id: \.element.id) { idx, wk in
                if !compact && (fiveHour != nil || idx > 0) { Rectangle().fill(theme.hairline).frame(height: 1) }
                quotaTrackRow(
                    label: loc("planWindow7d"),
                    usedPercent: wk.usedPercent,
                    resetAt: wk.resetAt,
                    windowSec: wk.durationSeconds,
                    useSecondary: useSecondary,
                    now: now,
                    projection: wk.burnProjection,
                    topologyDriver: topologyDriver
                )
            }
        }
        .padding(.horizontal, 14).padding(.vertical, compact ? 4 : 10)
    }

    @ViewBuilder
    private func aiCreditsSection(prompt: Int?, flow: Int?, flex: Int?) -> some View {
        let items: [(label: String, value: Int)] = [(loc("subPromptCredits"), prompt), (loc("subFlowCredits"), flow), (loc("subFlexCredits"), flex)]
            .compactMap { l, v in v.map { (l.uppercased(), $0) } }
        let title = loc("subCreditsTitle").uppercased()
        if compact {
            let exact = items.map { "\($0.label) \(formatNumber($0.value))" }.joined(separator: " · ")
            HStack(spacing: 6) {
                monoText(title, 8.5, color: theme.inkMuted).fixedSize()
                ViewThatFits(in: .horizontal) {
                    creditPairs(items, abbreviated: false)
                    creditPairs(items, abbreviated: true)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(exact)
                .modifier(PlanStaticSafeHoverModifier(isStaticRender: isStaticRender, helpText: exact))
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                PlateHeaderRow(index: "05.3", title: title) {
                    monoText("POOL LEDGER", 7.5, color: theme.inkMuted, tracking: 0.7)
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                Rectangle().fill(theme.hairline).frame(height: 1)
                DividedRow(items: items, dividerOpacity: 0.85) { _, pool in
                    VStack(alignment: .leading, spacing: 5) {
                        monoText(pool.label, 7.5, color: theme.inkMuted, tracking: 0.8).lineLimit(1)
                        monoText(formatNumber(pool.value), 21, weight: .ultraLight, color: theme.inkPrimary, tabular: true)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 9)
                }
            }
        }
    }

    private func creditPairs(_ items: [(label: String, value: Int)], abbreviated: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            ForEach(items, id: \.label) { pool in
                if pool.label != items.first?.label { monoText("·", 9, color: theme.inkMuted) }
                monoText(pool.label, 8, color: theme.inkSecondary, tracking: 0.2)
                let amount = abbreviated
                    ? pool.value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))
                        .grouping(.never).locale(Locale(identifier: "en_US")))
                    : formatNumber(pool.value)
                monoText(amount, abbreviated ? 10 : 11, weight: .medium, color: theme.inkPrimary, tabular: true)
            }
        }
        .fixedSize()
    }

    private func noticeRow(text: String, showRetry: Bool, isRefreshing: Bool, source: AgentSource = .antigravity) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(theme.signalAmber).frame(width: 4.5, height: 4.5).rotationEffect(.degrees(45))
            monoText(text, 8.5, color: theme.inkSecondary)
            Spacer()
            if showRetry {
                HStack(spacing: 4) {
                    if isRefreshing && !isStaticRender { ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 10, height: 10) }
                    monoText(loc("retry").uppercased(), 8, weight: .medium, color: isRefreshing ? theme.inkMuted : theme.accent, tracking: 0.7)
                }
                .opacity(isRefreshing ? 0.75 : 1.0)
                .modifier(PlanStaticSafeTapModifier(
                    isStaticRender: isStaticRender,
                    cursorToken: "plan-notice-retry-\(source.rawValue)",
                    enabled: !isRefreshing,
                    helpText: "",
                    a11yLabel: "\(loc("retry")) \(source.displayName)",
                    a11yActionName: "\(loc("retry")) \(source.displayName)",
                    isSelected: false,
                    onHoverChanged: nil,
                    onTap: { store.refreshQuota(for: source, force: true) }
                ))
            } else if isRefreshing && !isStaticRender { ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 10, height: 10) }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func stateMessage(text: String, retryEnabled: Bool = true, source: AgentSource) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(theme.signalAmber).frame(width: 5, height: 5).rotationEffect(.degrees(45))
            monoText(text, 9.5, color: theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            monoText(loc("retry").uppercased(), 8, weight: .medium, color: retryEnabled ? theme.accent : theme.inkMuted, tracking: 0.8)
                .fixedSize().padding(.horizontal, 8).padding(.vertical, 4).background(theme.surfaceRaised.opacity(theme.isDark ? 0.35 : 0.55))
                .overlay(Rectangle().strokeBorder(retryEnabled ? theme.accent.opacity(0.55) : theme.hairlineStrong.opacity(0.55), lineWidth: 0.75))
                .opacity(retryEnabled ? 1.0 : 0.5)
                .modifier(PlanStaticSafeTapModifier(
                    isStaticRender: isStaticRender,
                    cursorToken: "plan-state-retry-\(source.rawValue)",
                    enabled: retryEnabled,
                    helpText: "",
                    a11yLabel: "\(loc("retry")) \(source.displayName)",
                    a11yActionName: "\(loc("retry")) \(source.displayName)",
                    isSelected: false,
                    onHoverChanged: nil,
                    onTap: { store.refreshQuota(for: source, force: true) }
                ))
        }
        .padding(.horizontal, 14).frame(minHeight: 54)
    }

    private func errorText(for error: CoreQuotaError?, source: AgentSource = .antigravity, retryAt: Date?, now: Date = Date()) -> String {
        switch error {
        case .unauthorized:
            switch source {
            case .claudeCode:  return loc("claudeTokenExpired")
            case .codex:       return loc("codexTokenExpired")
            case .antigravity: return loc("quotaTokenExpired")
            }
        case .rateLimited:
            if let retryAt, retryAt > now { return String(format: loc("quotaRateLimitedRetry"), formatQuotaResetDuration(retryAt, now: now, includeDays: false)) }
            return loc("quotaRateLimited")
        case .decodeFailure:       return loc("quotaDecodeFail")
        case .networkFailure, nil: return loc("quotaFetchFail")
        }
    }
}
