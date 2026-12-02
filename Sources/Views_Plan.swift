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
        VStack(spacing: 0) {
            switch store.effectiveQuotaPhase {
            case .ready(let q, _, _, let notice, let isRefreshing):
                quotaSections(q, notice: notice, isRefreshing: isRefreshing)
            case .failed(let err, let retryAt):
                if err == .rateLimited, let retryAt, retryAt > Date() {
                    if isPanelVisible && !isStaticRender {
                        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 15.0)) { ctx in
                            stateMessage(text: errorText(for: err, retryAt: retryAt, now: ctx.date), showRetry: true, retryEnabled: retryAt <= ctx.date)
                        }
                    } else { stateMessage(text: errorText(for: err, retryAt: retryAt), showRetry: true, retryEnabled: false) }
                } else { stateMessage(text: errorText(for: err, retryAt: retryAt), showRetry: true) }
            case .noAccount: stateMessage(text: loc("subNoToken"), showRetry: true)
            case .loading:   TelemetrySkeleton()
            }
        }
        .overlay {
            if let retryAt = store.quotaRetryAt, isPanelVisible, !isStaticRender {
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

    @ViewBuilder
    private func quotaSections(_ q: OAuthUsage, notice: QuotaRefreshNotice, isRefreshing: Bool) -> some View {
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
                OrbitalPlanDeck(quota: q, geminiWeeklyLimits: geminiWeekly, claudeWeeklyLimits: claudeWeekly, hasGemini5h: hasGemini5h, hasClaude5h: hasClaude5h)
            }
        } else {
            let showGemini = hasGemini5h || !geminiWeekly.isEmpty, showClaude = hasClaude5h || !claudeWeekly.isEmpty
            if showGemini {
                classicFamilySection(tag: "05.1", title: stripLeadingIndexPrefix(loc("planGeminiFamily")), codes: "CRB · ARG · NEO · HYD · FLS",
                                     has5h: hasGemini5h, fiveHourUsed: q.five_hour.displayPercent, fiveHourReset: q.fiveHourResetDate, weekly: geminiWeekly, useSecondary: false)
                if showClaude { HairlineRule(showCrosshairs: true) }
            }
            if showClaude {
                classicFamilySection(tag: "05.2", title: stripLeadingIndexPrefix(loc("planClaudeFamily")), codes: "CLD · OTH",
                                     has5h: hasClaude5h, fiveHourUsed: q.seven_day.displayPercent, fiveHourReset: q.sevenDayResetDate, weekly: claudeWeekly, useSecondary: true)
            }
        }

        ForEach(Array(customScoped.enumerated()), id: \.offset) { idx, lim in
            if idx > 0 || hasPrimary { HairlineRule(showCrosshairs: true) }
            let rawName = lim.modelDisplayName ?? "", cls = ModelClass.classify(rawName)
            VStack(alignment: .leading, spacing: 8) {
                familyHeader(tag: nil, title: rawName.uppercased(), codes: cls.shortCode, useSecondary: cls == .claude)
                quotaTrackRow(label: String(format: loc("sub7dScopedFmt"), rawName), usedPercent: lim.displayPercent, resetAt: lim.resetDate,
                              windowSec: QuotaPaceLogic.sevenDayWindowSeconds, useSecondary: cls == .claude)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }

        if showSonnet, let sonnet = q.seven_day_sonnet {
            if hasPrimary || !customScoped.isEmpty { HairlineRule(showCrosshairs: true) }
            quotaTrackRow(label: nonEmpty(sonnet.label) ?? loc("sub7dSonnetLabel"), usedPercent: sonnet.displayPercent, resetAt: q.sevenDaySonnetResetDate,
                          windowSec: QuotaPaceLogic.fiveHourWindowSeconds, useSecondary: true)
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

    private func quotaTrackRow(label: String, usedPercent: Int, resetAt: Date?, windowSec: TimeInterval, useSecondary: Bool) -> some View {
        let remaining = max(0, 100 - usedPercent), status = quotaStatusColor(remaining: remaining, useSecondaryAccent: useSecondary, theme: theme)
        let pace = QuotaPaceLogic.compute(usedPercent: usedPercent, resetAt: resetAt, windowDurationSeconds: windowSec, now: Date())
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                monoText(label.uppercased(), 8.5, weight: .medium, color: theme.inkSecondary, tracking: 0.6)
                Spacer(minLength: 4)
                if let p = pace {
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
                            paceMarkerFraction: pace.map { CGFloat($0.expectedRemainingFraction) }, paceWarning: pace?.isOverPaceWarning == true, ticks: 60)
        }
    }

    private func classicFamilySection(
        tag: String, title: String, codes: String, has5h: Bool, fiveHourUsed: Int, fiveHourReset: Date?, weekly: [OAuthUsageLimit], useSecondary: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            familyHeader(tag: tag, title: title, codes: codes, useSecondary: useSecondary)
            if has5h {
                quotaTrackRow(label: loc("planWindow5h"), usedPercent: fiveHourUsed, resetAt: fiveHourReset,
                              windowSec: QuotaPaceLogic.fiveHourWindowSeconds, useSecondary: useSecondary)
            }
            ForEach(Array(weekly.enumerated()), id: \.offset) { _, lim in
                Rectangle().fill(theme.hairline).frame(height: 1)
                quotaTrackRow(label: loc("planWindow7d"), usedPercent: lim.displayPercent, resetAt: lim.resetDate,
                              windowSec: QuotaPaceLogic.sevenDayWindowSeconds, useSecondary: useSecondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder
    private func aiCreditsSection(prompt: Int?, flow: Int?, flex: Int?) -> some View {
        let items: [(label: String, value: Int)] = [(loc("subPromptCredits"), prompt), (loc("subFlowCredits"), flow), (loc("subFlexCredits"), flex)]
            .compactMap { l, v in v.map { (l, $0) } }
        if !items.isEmpty {
            let maxPool = items.map(\.value).max() ?? 0, largestIdx = maxPool > 0 ? items.firstIndex(where: { $0.value == maxPool }) : nil
            VStack(alignment: .leading, spacing: 0) {
                PlateHeaderRow(index: "05.3", title: loc("subCreditsTitle").uppercased()) {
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

    private func noticeRow(text: String, showRetry: Bool, isRefreshing: Bool) -> some View {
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
                .onTapGesture { if !isRefreshing { store.refreshQuota(force: true) } }
                .accessibilityAddTraits(.isButton).accessibilityLabel(loc("retry"))
            } else if isRefreshing && !isStaticRender { ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 10, height: 10) }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func stateMessage(text: String, showRetry: Bool = false, retryEnabled: Bool = true) -> some View {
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
                    .onTapGesture { if retryEnabled { store.refreshQuota(force: true) } }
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
