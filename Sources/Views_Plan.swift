import SwiftUI
import AppKit

// Plan Tab (FIG. 05): account header, protractor/classic quota gauges, AI Credits pool ledger & colophon.

func formatQuotaResetDuration(_ date: Date, now: Date = Date(), includeDays: Bool = true) -> String {
    let s = max(0, date.timeIntervalSince(now))
    if s < 60 { return "<1m" }
    if s < 3600 { return "\(Int(s / 60))m" }
    if !includeDays || s < 86400 {
        let h = Int(s / 3600), m = Int((s.truncatingRemainder(dividingBy: 3600)) / 60)
        return m > 0 ? "\(h)h \(m)m" : "\(h)h"
    }
    let d = Int(s / 86400), h = Int((s.truncatingRemainder(dividingBy: 86400)) / 3600)
    return h > 0 ? "\(d)d \(h)h" : "\(d)d"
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
    guard seconds.isFinite, seconds >= 0 else { return "<1m" }
    if seconds < 60 { return "<1m" }
    if seconds < 3600 { return "\(Int(seconds / 60))m" }
    if !includeDays || seconds < 86400 {
        let h = Int(seconds / 3600), m = Int((seconds.truncatingRemainder(dividingBy: 3600)) / 60)
        return (h >= 10 || m == 0) ? "\(h)h" : "\(h)h\(m)m"
    }
    let d = Int(seconds / 86400), h = Int((seconds.truncatingRemainder(dividingBy: 86400)) / 3600)
    return h > 0 ? "\(d)d\(h)h" : "\(d)d"
}

func formatQuotaBurnRate(_ burnPctPerHour: Double) -> String {
    guard burnPctPerHour.isFinite, burnPctPerHour > 0 else { return "0%/h" }
    if burnPctPerHour >= 10 { return "\(Int(burnPctPerHour.rounded()))%/h" }
    return String(format: "%.1f%%/h", locale: Locale(identifier: "en_US_POSIX"), burnPctPerHour)
}

func formatQuotaBurnETABadge(
    projection: QuotaBurnProjection,
    driver: ActiveTopologyDriver,
    includeDays: Bool,
    includeTopology: Bool = true
) -> String? {
    guard projection.willExhaustBeforeReset, let secs = projection.secondsToExhaustion else { return nil }
    let dur = formatQuotaBurnETADuration(secs, includeDays: includeDays)
    if includeTopology, let tag = driver.badgeText { return "ETA \(dur) · \(tag)" }
    return "ETA \(dur)"
}

func quotaBurnAlertColor(projection: QuotaBurnProjection, remaining: Int, windowSec: TimeInterval, theme: AGYTheme) -> Color {
    let urgentSec: TimeInterval = windowSec >= QuotaPaceLogic.sevenDayWindowSeconds ? (6 * 3600) : (30 * 60)
    if remaining < 15 || (projection.secondsToExhaustion.map { $0 <= urgentSec } == true) {
        return theme.signalRed
    }
    return theme.signalAmber
}

func formatQuotaBurnTooltip(
    projection: QuotaBurnProjection?,
    driver: ActiveTopologyDriver,
    includeDays: Bool
) -> String {
    guard let proj = projection, proj.burnPctPerHour >= 0.1 else { return "" }
    let rate = formatQuotaBurnRate(proj.burnPctPerHour)
    if proj.willExhaustBeforeReset,
       let eta = formatQuotaBurnETABadge(projection: proj, driver: driver, includeDays: includeDays) {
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

    var body: some View {
        let selectedSource: AgentSource = store.dataSources.hasMultipleSources ? store.dataSources.selectedPlanSource : .antigravity
        let activePhase = store.effectiveQuotaPhase(for: selectedSource)
        let activeRetry = store.activePlanRetryAt

        VStack(spacing: 0) {
            if store.dataSources.hasMultipleSources {
                MultiSourceQuotaOverviewStrip(
                    cells: overviewCells(now: Date()),
                    selectedSource: selectedSource,
                    onSelect: { store.selectPlanSource($0) }
                )
                HairlineRule(showCrosshairs: true)
            }
            switch activePhase {
            case .ready(let q, _, _, let notice, let isRefreshing):
                switch selectedSource {
                case .antigravity:
                    quotaSections(q, notice: notice, isRefreshing: isRefreshing)
                case .codex:
                    codexQuotaSections(q, notice: notice, isRefreshing: isRefreshing)
                case .claudeCode:
                    claudeQuotaSections(q, notice: notice, isRefreshing: isRefreshing)
                }
            case .failed(let err, let retryAt):
                if err == .rateLimited, let retryAt, retryAt > Date() {
                    if isPanelVisible && !isStaticRender {
                        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 15.0)) { ctx in
                            stateMessage(text: errorText(for: err, retryAt: retryAt, now: ctx.date), showRetry: true, retryEnabled: retryAt <= ctx.date, source: selectedSource)
                        }
                    } else { stateMessage(text: errorText(for: err, retryAt: retryAt), showRetry: true, retryEnabled: false, source: selectedSource) }
                } else { stateMessage(text: errorText(for: err, retryAt: retryAt), showRetry: true, source: selectedSource) }
            case .noAccount:
                let key = selectedSource == .codex ? "codexNoToken" : (selectedSource == .claudeCode ? "claudeNoToken" : "subNoToken")
                stateMessage(text: loc(key), showRetry: true, source: selectedSource)
            case .loading:
                TelemetrySkeleton()
            }
        }
        .overlay {
            if let retryAt = activeRetry, isPanelVisible, !isStaticRender {
                TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 15.0)) { ctx in
                    Color.clear
                        .onChange(of: ctx.date) { if $0 >= retryAt { store.reconcileQuotaCooldown(now: $0) } }
                        .onAppear {
                            let now = Date()
                            if now >= retryAt { store.reconcileQuotaCooldown(now: now) }
                        }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func overviewCells(now: Date) -> [MultiSourceQuotaOverviewCellData] {
        store.dataSources.orderedEnabledSources.map { src in
            let phase = store.effectiveQuotaPhase(for: src)
            switch phase {
            case .ready(let q, _, _, _, let refreshing):
                let summary = primaryRemainingSummary(for: src, quota: q, now: now)
                return MultiSourceQuotaOverviewCellData(
                    source: src,
                    remainingPercent: summary.remaining,
                    windowTag: summary.windowTag,
                    etaText: summary.etaText,
                    etaUrgent: summary.etaUrgent,
                    isLoading: refreshing,
                    hasError: false
                )
            case .loading:
                return MultiSourceQuotaOverviewCellData(source: src, remainingPercent: nil, windowTag: "5H", etaText: nil, etaUrgent: false, isLoading: true, hasError: false)
            case .failed:
                return MultiSourceQuotaOverviewCellData(source: src, remainingPercent: nil, windowTag: "ERR", etaText: nil, etaUrgent: false, isLoading: false, hasError: true)
            case .noAccount:
                return MultiSourceQuotaOverviewCellData(source: src, remainingPercent: nil, windowTag: nil, etaText: nil, etaUrgent: false, isLoading: false, hasError: false)
            }
        }
    }

    private func primaryRemainingSummary(
        for source: AgentSource,
        quota q: OAuthUsage,
        now: Date
    ) -> (remaining: Int?, windowTag: String?, etaText: String?, etaUrgent: Bool) {
        func etaTuple(_ proj: QuotaBurnProjection?, remaining: Int, windowSec: TimeInterval) -> (String?, Bool) {
            guard let proj, proj.willExhaustBeforeReset, let secs = proj.secondsToExhaustion else { return (nil, false) }
            let dur = formatQuotaBurnETADuration(secs, includeDays: windowSec >= QuotaPaceLogic.sevenDayWindowSeconds)
            let urgentSec: TimeInterval = windowSec >= QuotaPaceLogic.sevenDayWindowSeconds ? (6 * 3600) : (30 * 60)
            return (dur, remaining < 15 || secs <= urgentSec)
        }

        switch source {
        case .antigravity:
            let hasGem5h = q.five_hour.resets_at != nil || q.five_hour.displayPercent > 0 || nonEmpty(q.five_hour.label) != nil || q.scopedModelLimits.isEmpty
            let hasCld5h = q.seven_day.resets_at != nil || q.seven_day.displayPercent > 0 || nonEmpty(q.seven_day.label) != nil
            if hasGem5h {
                let rem = q.five_hour.remainingPercent
                let gProj = store.quotaBurnProjection(for: QuotaBurnProjector.gemini5hKey, now: now)
                let cProj = hasCld5h ? store.quotaBurnProjection(for: QuotaBurnProjector.claude5hKey, now: now) : nil
                let chosen: QuotaBurnProjection? = {
                    switch (gProj?.willExhaustBeforeReset == true ? gProj : nil, cProj?.willExhaustBeforeReset == true ? cProj : nil) {
                    case let (a?, b?):
                        return (a.secondsToExhaustion ?? .infinity) <= (b.secondsToExhaustion ?? .infinity) ? a : b
                    case let (a?, nil): return a
                    case let (nil, b?): return b
                    default: return gProj
                    }
                }()
                let (eta, urgent) = etaTuple(chosen, remaining: rem, windowSec: QuotaPaceLogic.fiveHourWindowSeconds)
                return (rem, "5H", eta, urgent)
            }
            if hasCld5h {
                let rem = q.seven_day.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: QuotaBurnProjector.claude5hKey, now: now), remaining: rem, windowSec: QuotaPaceLogic.fiveHourWindowSeconds)
                return (rem, "5H", eta, urgent)
            }
            if let wk = q.scopedModelLimits.first {
                let rem = wk.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: QuotaBurnProjector.geminiWeeklyKey, now: now), remaining: rem, windowSec: QuotaPaceLogic.sevenDayWindowSeconds)
                return (rem, "7D", eta, urgent)
            }
            return (nil, nil, nil, false)

        case .codex:
            let has5h = q.five_hour.resets_at != nil || q.five_hour.displayPercent > 0 || nonEmpty(q.five_hour.label) != nil
            if has5h {
                let rem = q.five_hour.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: "codex_5h", now: now), remaining: rem, windowSec: QuotaPaceLogic.fiveHourWindowSeconds)
                return (rem, "5H", eta, urgent)
            }
            if let wk = q.scopedModelLimits.first(where: { $0.scope?.model?.id == "codex_weekly" }) {
                let rem = wk.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: "codex_weekly", now: now), remaining: rem, windowSec: QuotaPaceLogic.sevenDayWindowSeconds)
                return (rem, "7D", eta, urgent)
            }
            if q.seven_day.resets_at != nil || q.seven_day.displayPercent > 0 || nonEmpty(q.seven_day.label) != nil {
                let rem = q.seven_day.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: "codex_weekly", now: now), remaining: rem, windowSec: QuotaPaceLogic.sevenDayWindowSeconds)
                return (rem, "7D", eta, urgent)
            }
            return (nil, nil, nil, false)

        case .claudeCode:
            let has5h = q.five_hour.resets_at != nil || q.five_hour.displayPercent > 0 || nonEmpty(q.five_hour.label) != nil
            if has5h {
                let rem = q.five_hour.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: "cc_5h", now: now), remaining: rem, windowSec: QuotaPaceLogic.fiveHourWindowSeconds)
                return (rem, "5H", eta, urgent)
            }
            if let wk = q.scopedModelLimits.first(where: { let id = $0.scope?.model?.id ?? ""; return id == "claude_partner_weekly" || id == "cc_weekly" }) {
                let rem = wk.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: "cc_weekly", now: now), remaining: rem, windowSec: QuotaPaceLogic.sevenDayWindowSeconds)
                return (rem, "7D", eta, urgent)
            }
            if q.seven_day.resets_at != nil || q.seven_day.displayPercent > 0 || nonEmpty(q.seven_day.label) != nil {
                let rem = q.seven_day.remainingPercent
                let (eta, urgent) = etaTuple(store.quotaBurnProjection(for: "cc_weekly", now: now), remaining: rem, windowSec: QuotaPaceLogic.sevenDayWindowSeconds)
                return (rem, "7D", eta, urgent)
            }
            return (nil, nil, nil, false)
        }
    }

    @ViewBuilder
    private func quotaSections(_ q: OAuthUsage, notice: QuotaRefreshNotice, isRefreshing: Bool) -> some View {
        let now = Date()
        let topologyDriver = store.activeTopologyDriver
        let gemini5hProj = store.quotaBurnProjection(for: QuotaBurnProjector.gemini5hKey, now: now)
        let claude5hProj = store.quotaBurnProjection(for: QuotaBurnProjector.claude5hKey, now: now)
        let geminiWeeklyProj = store.quotaBurnProjection(for: QuotaBurnProjector.geminiWeeklyKey, now: now)
        let claudeWeeklyProj = store.quotaBurnProjection(for: QuotaBurnProjector.claudeWeeklyKey, now: now)
        let geminiWeekly = q.scopedModelLimits.filter { $0.scope?.model?.id == "gemini_weekly" }
        let claudeWeekly = q.scopedModelLimits.filter { $0.scope?.model?.id == "claude_partner_weekly" }
        let customScoped = q.scopedModelLimits.filter {
            let mid = $0.scope?.model?.id ?? ""
            return mid != "gemini_weekly" && mid != "claude_partner_weekly"
        }
        let hasGemini5h = q.five_hour.resets_at != nil || q.five_hour.displayPercent > 0 || nonEmpty(q.five_hour.label) != nil || q.scopedModelLimits.isEmpty
        let hasClaude5h = q.seven_day.resets_at != nil || q.seven_day.displayPercent > 0 || nonEmpty(q.seven_day.label) != nil
        let hasPrimary = hasGemini5h || hasClaude5h || !geminiWeekly.isEmpty || !claudeWeekly.isEmpty
        let showSonnet = q.seven_day_sonnet.map {
            ($0.displayPercent > 0 || $0.resets_at != nil) && !q.scopedModelLimits.contains { $0.modelDisplayName?.caseInsensitiveCompare("Claude") == .orderedSame }
        } ?? false

        if nonEmpty(q.accountEmail) != nil || q.isOfflineCached {
            accountStrip(email: q.accountEmail, isOfflineCached: q.isOfflineCached, isRefreshing: isRefreshing)
            HairlineRule(showCrosshairs: true)
        }

        if store.visualMode == .instrument {
            if hasPrimary {
                OrbitalPlanDeck(
                    quota: q,
                    geminiWeeklyLimits: geminiWeekly,
                    claudeWeeklyLimits: claudeWeekly,
                    hasGemini5h: hasGemini5h,
                    hasClaude5h: hasClaude5h,
                    gemini5hProjection: gemini5hProj,
                    claude5hProjection: claude5hProj,
                    geminiWeeklyProjection: geminiWeeklyProj,
                    claudeWeeklyProjection: claudeWeeklyProj,
                    topologyDriver: topologyDriver
                )
            }
        } else {
            let showGemini = hasGemini5h || !geminiWeekly.isEmpty, showClaude = hasClaude5h || !claudeWeekly.isEmpty
            if showGemini {
                classicFamilySection(tag: "05.1", title: stripLeadingIndexPrefix(loc("planGeminiFamily")), codes: "CRB · ARG · NEO · HYD · FLS",
                                     has5h: hasGemini5h, fiveHourUsed: q.five_hour.displayPercent, fiveHourReset: q.fiveHourResetDate,
                                     fiveHourProjection: gemini5hProj, weekly: geminiWeekly, weeklyProjection: geminiWeeklyProj,
                                     topologyDriver: topologyDriver, useSecondary: false)
                if showClaude { HairlineRule(showCrosshairs: true) }
            }
            if showClaude {
                classicFamilySection(tag: "05.2", title: stripLeadingIndexPrefix(loc("planClaudeFamily")), codes: "CLD · OTH",
                                     has5h: hasClaude5h, fiveHourUsed: q.seven_day.displayPercent, fiveHourReset: q.sevenDayResetDate,
                                     fiveHourProjection: claude5hProj, weekly: claudeWeekly, weeklyProjection: claudeWeeklyProj,
                                     topologyDriver: topologyDriver, useSecondary: true)
            }
        }

        ForEach(Array(customScoped.enumerated()), id: \.offset) { idx, lim in
            if idx > 0 || hasPrimary { HairlineRule(showCrosshairs: true) }
            let rawName = lim.modelDisplayName ?? "", cls = ModelClass.classify(rawName)
            let customKey = nonEmpty(lim.scope?.model?.id) ?? rawName
            let customProj = customKey.isEmpty ? nil : store.quotaBurnProjection(for: customKey, now: now)
            VStack(alignment: .leading, spacing: 8) {
                familyHeader(tag: nil, title: rawName.uppercased(), codes: cls.shortCode, useSecondary: cls == .claude)
                quotaTrackRow(label: String(format: loc("sub7dScopedFmt"), rawName), usedPercent: lim.displayPercent, resetAt: lim.resetDate,
                              windowSec: QuotaPaceLogic.sevenDayWindowSeconds, useSecondary: cls == .claude,
                              projection: customProj, topologyDriver: topologyDriver)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }

        if showSonnet, let sonnet = q.seven_day_sonnet {
            if hasPrimary || !customScoped.isEmpty { HairlineRule(showCrosshairs: true) }
            quotaTrackRow(label: nonEmpty(sonnet.label) ?? loc("sub7dSonnetLabel"), usedPercent: sonnet.displayPercent, resetAt: q.sevenDaySonnetResetDate,
                          windowSec: QuotaPaceLogic.fiveHourWindowSeconds, useSecondary: true,
                          projection: store.quotaBurnProjection(for: "claude_sonnet", now: now), topologyDriver: topologyDriver)
                .padding(.horizontal, 14).padding(.vertical, 10)
        }

        if q.hasCredits {
            if hasPrimary || !customScoped.isEmpty || showSonnet { HairlineRule(showCrosshairs: true) }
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

        switch notice {
        case .none: EmptyView()
        case .rateLimited(let retryAt):
            HairlineRule(showCrosshairs: false)
            noticeRow(text: errorText(for: .rateLimited, retryAt: retryAt), showRetry: retryAt.map { $0 <= Date() } ?? true, isRefreshing: isRefreshing)
        case .staleError(let err):
            HairlineRule(showCrosshairs: false)
            noticeRow(text: errorText(for: err, retryAt: nil), showRetry: err != .rateLimited, isRefreshing: isRefreshing)
        }

        HairlineRule(showCrosshairs: false)
        SpecimenColophon(note: "* Rolling 5h & 7d quota buckets synced from Antigravity quota service", figure: "FIG. 05")
    }

    // MARK: - Codex Plan Detail Deck

    @ViewBuilder
    private func codexQuotaSections(_ q: OAuthUsage, notice: QuotaRefreshNotice, isRefreshing: Bool) -> some View {
        let now = Date()
        let topologyDriver = store.activeTopologyDriver
        let codex5hProj = store.quotaBurnProjection(for: "codex_5h", now: now)
        let codexWeeklyProj = store.quotaBurnProjection(for: "codex_weekly", now: now)
        let scopedWeekly = q.scopedModelLimits.filter { $0.scope?.model?.id == "codex_weekly" }
        let extraScoped = q.scopedModelLimits.filter { $0.scope?.model?.id != "codex_weekly" }
        let hasSevenDayField = scopedWeekly.isEmpty && (q.seven_day.resets_at != nil || q.seven_day.displayPercent > 0 || nonEmpty(q.seven_day.label) != nil)
        let has5h = q.five_hour.resets_at != nil || q.five_hour.displayPercent > 0 || nonEmpty(q.five_hour.label) != nil || (scopedWeekly.isEmpty && !hasSevenDayField && extraScoped.isEmpty)

        let vernierItems: [PlanVernierItem] = {
            var out: [PlanVernierItem] = scopedWeekly.map {
                PlanVernierItem(title: "CODEX · 7D", usedPercent: $0.displayPercent, resetAt: $0.resetDate,
                                windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: false, projection: codexWeeklyProj)
            }
            if hasSevenDayField {
                out.append(PlanVernierItem(title: "CODEX · 7D", usedPercent: q.seven_day.displayPercent, resetAt: q.sevenDayResetDate,
                                           windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: false, projection: codexWeeklyProj))
            }
            for lim in extraScoped {
                let rawName = nonEmpty(lim.modelDisplayName) ?? nonEmpty(lim.scope?.model?.id) ?? "PREMIUM"
                let key = nonEmpty(lim.scope?.model?.id) ?? rawName
                out.append(PlanVernierItem(title: rawName.uppercased(), usedPercent: lim.displayPercent, resetAt: lim.resetDate,
                                           windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: true,
                                           projection: store.quotaBurnProjection(for: key, now: now)))
            }
            return out
        }()

        if nonEmpty(q.planTier) != nil || nonEmpty(q.accountEmail) != nil || q.isOfflineCached {
            externalAccountStrip(planTier: q.planTier, email: q.accountEmail, isOfflineCached: q.isOfflineCached, isRefreshing: isRefreshing)
            HairlineRule(showCrosshairs: true)
        }

        if store.visualMode == .instrument {
            if has5h {
                OrbitalQuotaDial(
                    indexTag: "05.1",
                    title: loc("planCodex5hTitle"),
                    codes: "SOL · AST · CDX",
                    usedPercent: q.five_hour.displayPercent,
                    resetAt: q.fiveHourResetDate,
                    windowDurationSeconds: QuotaPaceLogic.fiveHourWindowSeconds,
                    dialSeed: 41,
                    projection: codex5hProj,
                    topologyDriver: topologyDriver
                )
                .frame(maxWidth: .infinity)
            }
            if !vernierItems.isEmpty {
                if has5h { HairlineRule(showCrosshairs: true) }
                PlanWeeklyVernierStrip(items: vernierItems, topologyDriver: topologyDriver)
            }
        } else {
            let weeklyLimits: [OAuthUsageLimit] = !scopedWeekly.isEmpty ? scopedWeekly
                : (hasSevenDayField ? [OAuthUsageLimit(kind: "weekly", percent: q.seven_day.utilization, resets_at: q.seven_day.resets_at)] : [])
            classicFamilySection(
                tag: "05.1",
                title: loc("planCodex5hTitle"),
                codes: "SOL · AST · CDX",
                has5h: has5h,
                fiveHourUsed: q.five_hour.displayPercent,
                fiveHourReset: q.fiveHourResetDate,
                fiveHourProjection: codex5hProj,
                weekly: weeklyLimits,
                weeklyProjection: codexWeeklyProj,
                topologyDriver: topologyDriver,
                useSecondary: false
            )
            ForEach(Array(extraScoped.enumerated()), id: \.offset) { _, lim in
                HairlineRule(showCrosshairs: true)
                let rawName = nonEmpty(lim.modelDisplayName) ?? nonEmpty(lim.scope?.model?.id) ?? "PREMIUM"
                let key = nonEmpty(lim.scope?.model?.id) ?? rawName
                quotaTrackRow(
                    label: rawName.uppercased(),
                    usedPercent: lim.displayPercent,
                    resetAt: lim.resetDate,
                    windowSec: QuotaPaceLogic.sevenDayWindowSeconds,
                    useSecondary: true,
                    projection: store.quotaBurnProjection(for: key, now: now),
                    topologyDriver: topologyDriver
                )
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }

        if q.hasCredits {
            HairlineRule(showCrosshairs: true)
            aiCreditsSection(prompt: q.promptCredits, flow: q.flowCredits, flex: q.flexCredits, titleOverride: loc("codexCreditsTitle"))
        }

        externalNoticeSection(notice: notice, isRefreshing: isRefreshing, source: .codex)

        HairlineRule(showCrosshairs: false)
        SpecimenColophon(note: loc("codexQuotaColophon"), figure: "FIG. 05")
    }

    // MARK: - Claude Code Plan Detail Deck

    @ViewBuilder
    private func claudeQuotaSections(_ q: OAuthUsage, notice: QuotaRefreshNotice, isRefreshing: Bool) -> some View {
        let now = Date()
        let topologyDriver = store.activeTopologyDriver
        let cc5hProj = store.quotaBurnProjection(for: "cc_5h", now: now)
        let ccWeeklyProj = store.quotaBurnProjection(for: "cc_weekly", now: now)
        let ccSonnetProj = store.quotaBurnProjection(for: "cc_sonnet", now: now)

        let scopedWeekly = q.scopedModelLimits.filter {
            let id = $0.scope?.model?.id ?? ""
            return id == "claude_partner_weekly" || id == "cc_weekly"
        }
        let extraScoped = q.scopedModelLimits.filter {
            let id = $0.scope?.model?.id ?? ""
            return id != "claude_partner_weekly" && id != "cc_weekly"
        }
        let hasSevenDayField = scopedWeekly.isEmpty && (q.seven_day.resets_at != nil || q.seven_day.displayPercent > 0 || nonEmpty(q.seven_day.label) != nil)
        let hasSonnetDial = q.seven_day_sonnet.map { $0.displayPercent > 0 || $0.resets_at != nil || nonEmpty($0.label) != nil } ?? false
        let has5h = q.five_hour.resets_at != nil || q.five_hour.displayPercent > 0 || nonEmpty(q.five_hour.label) != nil || (scopedWeekly.isEmpty && !hasSevenDayField && !hasSonnetDial)

        let vernierItems: [PlanVernierItem] = {
            var out: [PlanVernierItem] = scopedWeekly.map {
                PlanVernierItem(title: "CLAUDE · 7D", usedPercent: $0.displayPercent, resetAt: $0.resetDate,
                                windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: false, projection: ccWeeklyProj)
            }
            if hasSevenDayField {
                out.append(PlanVernierItem(title: "CLAUDE · 7D", usedPercent: q.seven_day.displayPercent, resetAt: q.sevenDayResetDate,
                                           windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: false, projection: ccWeeklyProj))
            }
            for lim in extraScoped {
                let rawName = nonEmpty(lim.modelDisplayName) ?? nonEmpty(lim.scope?.model?.id) ?? "SCOPED"
                let key = nonEmpty(lim.scope?.model?.id) ?? rawName
                let proj = key.lowercased().contains("sonnet") ? ccSonnetProj : store.quotaBurnProjection(for: key, now: now)
                out.append(PlanVernierItem(title: "\(rawName.uppercased()) · 7D", usedPercent: lim.displayPercent, resetAt: lim.resetDate,
                                           windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: true, projection: proj))
            }
            return out
        }()

        if nonEmpty(q.planTier) != nil || nonEmpty(q.accountEmail) != nil || q.isOfflineCached {
            externalAccountStrip(planTier: q.planTier, email: q.accountEmail, isOfflineCached: q.isOfflineCached, isRefreshing: isRefreshing)
            HairlineRule(showCrosshairs: true)
        }

        if store.visualMode == .instrument {
            if has5h || hasSonnetDial {
                HStack(spacing: 0) {
                    if has5h {
                        OrbitalQuotaDial(
                            indexTag: "05.1",
                            title: loc("planClaude5hTitle"),
                            codes: "FBL · OPS · SNT · HKU",
                            usedPercent: q.five_hour.displayPercent,
                            resetAt: q.fiveHourResetDate,
                            windowDurationSeconds: QuotaPaceLogic.fiveHourWindowSeconds,
                            dialSeed: 53,
                            projection: cc5hProj,
                            topologyDriver: topologyDriver
                        )
                        .frame(maxWidth: .infinity)
                    }
                    if has5h && hasSonnetDial { Rectangle().fill(theme.hairline.opacity(0.85)).frame(width: 1) }
                    if hasSonnetDial, let sonnet = q.seven_day_sonnet {
                        OrbitalQuotaDial(
                            indexTag: "05.2",
                            title: loc("planClaudeSonnetTitle"),
                            codes: "SNT",
                            usedPercent: sonnet.displayPercent,
                            resetAt: q.sevenDaySonnetResetDate,
                            windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds,
                            dialSeed: 67,
                            useSecondaryAccent: true,
                            projection: ccSonnetProj,
                            topologyDriver: topologyDriver
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !vernierItems.isEmpty {
                if has5h || hasSonnetDial { HairlineRule(showCrosshairs: true) }
                PlanWeeklyVernierStrip(items: vernierItems, topologyDriver: topologyDriver)
            }
        } else {
            let weeklyLimits: [OAuthUsageLimit] = !scopedWeekly.isEmpty ? scopedWeekly
                : (hasSevenDayField ? [OAuthUsageLimit(kind: "weekly", percent: q.seven_day.utilization, resets_at: q.seven_day.resets_at)] : [])
            classicFamilySection(
                tag: "05.1",
                title: loc("planClaude5hTitle"),
                codes: "FBL · OPS · SNT · HKU",
                has5h: has5h,
                fiveHourUsed: q.five_hour.displayPercent,
                fiveHourReset: q.fiveHourResetDate,
                fiveHourProjection: cc5hProj,
                weekly: weeklyLimits,
                weeklyProjection: ccWeeklyProj,
                topologyDriver: topologyDriver,
                useSecondary: false
            )
            if hasSonnetDial, let sonnet = q.seven_day_sonnet {
                HairlineRule(showCrosshairs: true)
                quotaTrackRow(
                    label: nonEmpty(sonnet.label) ?? loc("planClaudeSonnetTitle"),
                    usedPercent: sonnet.displayPercent,
                    resetAt: q.sevenDaySonnetResetDate,
                    windowSec: QuotaPaceLogic.sevenDayWindowSeconds,
                    useSecondary: true,
                    projection: ccSonnetProj,
                    topologyDriver: topologyDriver
                )
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            ForEach(Array(extraScoped.enumerated()), id: \.offset) { _, lim in
                HairlineRule(showCrosshairs: true)
                let rawName = nonEmpty(lim.modelDisplayName) ?? nonEmpty(lim.scope?.model?.id) ?? "SCOPED"
                let key = nonEmpty(lim.scope?.model?.id) ?? rawName
                quotaTrackRow(
                    label: String(format: loc("sub7dScopedFmt"), rawName),
                    usedPercent: lim.displayPercent,
                    resetAt: lim.resetDate,
                    windowSec: QuotaPaceLogic.sevenDayWindowSeconds,
                    useSecondary: true,
                    projection: store.quotaBurnProjection(for: key, now: now),
                    topologyDriver: topologyDriver
                )
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }

        if let extra = q.extra_usage, extra.is_enabled {
            HairlineRule(showCrosshairs: true)
            claudeExtraUsageRow(extra)
        }

        externalNoticeSection(notice: notice, isRefreshing: isRefreshing, source: .claudeCode)

        HairlineRule(showCrosshairs: false)
        SpecimenColophon(note: loc("claudeQuotaColophon"), figure: "FIG. 05")
    }

    private func externalAccountStrip(planTier: String?, email: String?, isOfflineCached: Bool, isRefreshing: Bool) -> some View {
        HStack(spacing: 5) {
            monoText("05.", 8.5, weight: .semibold, color: theme.accent)
            if let badge = formatPlanTierBadge(planTier) {
                monoText("\(loc("quotaPlanPrefix")) // \(badge)", 8.5, weight: .semibold, color: theme.inkPrimary, tracking: 0.6).lineLimit(1)
                if let mail = nonEmpty(email) {
                    monoText("· \(mail)", 8.2, color: theme.inkSecondary).lineLimit(1).truncationMode(.middle)
                }
            } else if let mail = nonEmpty(email) {
                monoText("USER // \(mail)", 8.5, color: theme.inkSecondary, tracking: 0.6).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if isRefreshing && !isStaticRender { ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 10, height: 10) }
            if isOfflineCached { DiamondTagBadge(text: loc("subOfflineCached").uppercased(), color: theme.signalAmber, tracking: 0.6) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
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
                monoText("05.3", 8, weight: .semibold, color: theme.accent.opacity(0.92))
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
    private func externalNoticeSection(notice: QuotaRefreshNotice, isRefreshing: Bool, source: AgentSource) -> some View {
        switch notice {
        case .none: EmptyView()
        case .rateLimited(let retryAt):
            HairlineRule(showCrosshairs: false)
            noticeRow(text: errorText(for: .rateLimited, retryAt: retryAt), showRetry: retryAt.map { $0 <= Date() } ?? true, isRefreshing: isRefreshing, source: source)
        case .staleError(let err):
            HairlineRule(showCrosshairs: false)
            noticeRow(text: errorText(for: err, retryAt: nil), showRetry: err != .rateLimited, isRefreshing: isRefreshing, source: source)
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
        label: String, usedPercent: Int, resetAt: Date?, windowSec: TimeInterval, useSecondary: Bool,
        projection: QuotaBurnProjection? = nil, topologyDriver: ActiveTopologyDriver = .idle
    ) -> some View {
        let remaining = max(0, 100 - usedPercent), status = quotaStatusColor(remaining: remaining, useSecondaryAccent: useSecondary, theme: theme)
        let pace = QuotaPaceLogic.compute(usedPercent: usedPercent, resetAt: resetAt, windowDurationSeconds: windowSec, now: Date())
        let isWeekly = windowSec >= QuotaPaceLogic.sevenDayWindowSeconds
        let etaBadge = projection.flatMap {
            formatQuotaBurnETABadge(projection: $0, driver: topologyDriver, includeDays: isWeekly, includeTopology: !isWeekly || topologyDriver.isMultiAgent)
        }
        let helpTip = formatQuotaBurnTooltip(projection: projection, driver: topologyDriver, includeDays: isWeekly)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                monoText(label.uppercased(), 8.5, weight: .medium, color: theme.inkSecondary, tracking: 0.6)
                Spacer(minLength: 4)
                if let proj = projection, let eta = etaBadge {
                    DiamondTagBadge(text: eta, color: quotaBurnAlertColor(projection: proj, remaining: remaining, windowSec: windowSec, theme: theme), tracking: 0)
                } else if let p = pace {
                    let lbl = String(format: loc("planPaceFmt"), formatSignedPaceDelta(p.paceDeltaPercent))
                    if p.isOverPaceWarning { DiamondTagBadge(text: lbl, color: theme.signalAmber, tracking: 0) }
                    else { monoText(lbl, 8, color: theme.inkSecondary, tabular: true) }
                }
                if let r = resetAt { monoText(String(format: loc("planResetShortFmt"), formatQuotaResetDuration(r).uppercased()), 8, color: theme.inkMuted, tabular: true) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PrecisionHeroNumber(whole: "\(remaining)", suffix: "% LEFT", size: 24, weight: .ultraLight, accentPrimary: remaining < 30 ? status : nil)
                Spacer()
                monoText(String(format: loc("subUsedFmt"), usedPercent).uppercased(), 8.5, color: theme.inkMuted, tabular: true)
            }
            VernierScaleBar(fraction: max(0, min(1, CGFloat(remaining) / 100.0)), fillColor: status,
                            paceMarkerFraction: pace.map { CGFloat($0.expectedRemainingFraction) },
                            paceWarning: pace?.isOverPaceWarning == true || projection?.willExhaustBeforeReset == true, ticks: 60)
        }
        .help(helpTip)
    }

    private func classicFamilySection(
        tag: String, title: String, codes: String, has5h: Bool, fiveHourUsed: Int, fiveHourReset: Date?,
        fiveHourProjection: QuotaBurnProjection?, weekly: [OAuthUsageLimit], weeklyProjection: QuotaBurnProjection?,
        topologyDriver: ActiveTopologyDriver, useSecondary: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            familyHeader(tag: tag, title: title, codes: codes, useSecondary: useSecondary)
            if has5h {
                quotaTrackRow(label: loc("planWindow5h"), usedPercent: fiveHourUsed, resetAt: fiveHourReset,
                              windowSec: QuotaPaceLogic.fiveHourWindowSeconds, useSecondary: useSecondary,
                              projection: fiveHourProjection, topologyDriver: topologyDriver)
            }
            ForEach(Array(weekly.enumerated()), id: \.offset) { _, lim in
                Rectangle().fill(theme.hairline).frame(height: 1)
                quotaTrackRow(label: loc("planWindow7d"), usedPercent: lim.displayPercent, resetAt: lim.resetDate,
                              windowSec: QuotaPaceLogic.sevenDayWindowSeconds, useSecondary: useSecondary,
                              projection: weeklyProjection, topologyDriver: topologyDriver)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder
    private func aiCreditsSection(prompt: Int?, flow: Int?, flex: Int?, titleOverride: String? = nil) -> some View {
        let items: [(label: String, value: Int)] = [(loc("subPromptCredits"), prompt), (loc("subFlowCredits"), flow), (loc("subFlexCredits"), flex)]
            .compactMap { l, v in v.map { (l, $0) } }
        if !items.isEmpty {
            let maxPool = items.map(\.value).max() ?? 0, largestIdx = maxPool > 0 ? items.firstIndex(where: { $0.value == maxPool }) : nil
            VStack(alignment: .leading, spacing: 0) {
                PlateHeaderRow(index: "05.3", title: (titleOverride ?? loc("subCreditsTitle")).uppercased()) {
                    monoText("POOL LEDGER", 7.5, color: theme.inkMuted, tracking: 0.7)
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                Rectangle().fill(theme.hairline).frame(height: 1)
                DividedRow(items: items, dividerOpacity: 0.85) { idx, pool in
                    let ratio = maxPool > 0 ? max(0, min(1, CGFloat(pool.value) / CGFloat(maxPool))) : 0
                    let fillCol = (idx == largestIdx) ? theme.accent : (theme.isMultiColorSpectrum ? theme.accentQuaternary.opacity(0.72) : theme.accentSecondary.opacity(0.65))
                    VStack(alignment: .leading, spacing: 5) {
                        monoText(pool.label.uppercased(), 7.5, color: theme.inkMuted, tracking: 0.8)
                        monoText(formatNumber(pool.value), 21, weight: .ultraLight, color: theme.inkPrimary, tabular: true).lineLimit(1).minimumScaleFactor(0.8)
                        Canvas { ctx, sz in
                            ctx.fillRect(CGRect(origin: .zero, size: sz), color: theme.hairline.opacity(theme.isDark ? 0.80 : 0.85))
                            if ratio > 0 { ctx.fillRect(CGRect(x: 0, y: 0, width: min(sz.width, max(2, sz.width * ratio)), height: sz.height), color: fillCol) }
                        }
                        .frame(height: 1.5).padding(.top, 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 9)
                }
            }
        }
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
                .opacity(isRefreshing ? 0.75 : 1.0).contentShape(Rectangle())
                .onTapGesture { if !isRefreshing { store.refreshQuota(for: source, force: true) } }
                .accessibilityAddTraits(.isButton).accessibilityLabel(loc("retry"))
            } else if isRefreshing && !isStaticRender { ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 10, height: 10) }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func stateMessage(text: String, showRetry: Bool = false, retryEnabled: Bool = true, source: AgentSource = .antigravity) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(theme.signalAmber).frame(width: 5, height: 5).rotationEffect(.degrees(45))
            monoText(text, 9.5, color: theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if showRetry {
                monoText(loc("retry").uppercased(), 8, weight: .medium, color: retryEnabled ? theme.accent : theme.inkMuted, tracking: 0.8)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(theme.surfaceRaised.opacity(theme.isDark ? 0.35 : 0.55))
                    .overlay(Rectangle().strokeBorder(retryEnabled ? theme.accent.opacity(0.55) : theme.hairlineStrong.opacity(0.55), lineWidth: 0.75))
                    .opacity(retryEnabled ? 1.0 : 0.5).contentShape(Rectangle())
                    .accessibilityElement(children: .ignore).accessibilityLabel(loc("retry")).accessibilityAddTraits(.isButton)
                    .onTapGesture { if retryEnabled { store.refreshQuota(for: source, force: true) } }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 16)
    }

    private func errorText(for error: CoreQuotaError?, retryAt: Date?, now: Date = Date()) -> String {
        switch error {
        case .unauthorized: return loc("quotaTokenExpired")
        case .rateLimited:
            if let retryAt, retryAt > now { return String(format: loc("quotaRateLimitedRetry"), formatQuotaResetDuration(retryAt, now: now, includeDays: false)) }
            return loc("quotaRateLimited")
        case .decodeFailure:       return loc("quotaDecodeFail")
        case .networkFailure, nil: return loc("quotaFetchFail")
        }
    }
}
