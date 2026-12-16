import SwiftUI

// Archival Specimen Card Snapshot & View (ImageRenderer-Safe: ZERO SwiftUI Buttons)

struct SpecimenModelEntry: Equatable, Sendable {
    let id: String
    let code: String
    let name: String
    let share: Double
    let modelClass: ModelClass
    let sources: Set<AgentSource>

    init(
        id: String = "",
        code: String,
        name: String,
        share: Double,
        modelClass: ModelClass,
        sources: Set<AgentSource> = []
    ) {
        self.id = id.isEmpty ? modelClass.rawValue : id
        self.code = code
        self.name = name
        self.share = share
        self.modelClass = modelClass
        self.sources = sources
    }
}

/// Immutable, strictly source- and period-scoped archival specimen snapshot.
/// Zero cross-month, zero-hours-to-year, or single-month-to-year silent fallbacks.
/// Contains strictly aggregate telemetry — never emails, paths, commands, or task content.
struct SpecimenCardSnapshot: Equatable, Sendable {
    let requestKey: SpecimenRequestKey?
    let year: Int
    let month: Int
    let periodLabel: String
    let generatedDateKey: String
    let observedAt: Date
    let timeZoneId: String
    let themePreset: TelemetryThemePreset
    let isDark: Bool
    let language: AppLanguage

    // Source & device provenance (pinned immutably; strictly anonymous scope)
    let usageFilter: UsageSourceFilter
    let enabledSources: Set<AgentSource>
    let effectiveSources: Set<AgentSource>
    let availableSources: Set<AgentSource>
    let monthAvailableSources: Set<AgentSource>
    let yearAvailableSources: Set<AgentSource>
    let syncEnabled: Bool
    let monthContributingRemoteDeviceCount: Int
    let yearContributingRemoteDeviceCount: Int
    let hasRemoteDevices: Bool
    let monthCompleteness: SpecimenScopeCompleteness
    let yearCompleteness: SpecimenScopeCompleteness
    let monthTimeHasEstimatedDuration: Bool
    let yearTimeHasEstimatedDuration: Bool
    let monthTimeHasMergedOverlaps: Bool
    let yearTimeHasMergedOverlaps: Bool

    // Optional scoped metrics: `nil` = unavailable/missing ("—"), `.some(0)` = genuine zero ("0").
    let totalTokens: Int?
    let totalCost: Double?
    let activeHours: Double?
    let activeDays: Int?
    let longestStreakDays: Int?
    let cacheGrade: String?
    let cacheHitPercent: Int?
    let archetype: OperatorArchetype?
    let polarArcs: [PolarArc]
    let weekDayKeys: [String]
    let todayKey: String
    let yearContourField: ContourFieldResult?
    let yearMonthlyHours: [Double]?
    let yearLabel: Int
    let topModels: [SpecimenModelEntry]

    var monthHasContributingRemoteData: Bool { monthContributingRemoteDeviceCount > 0 }
    var yearHasContributingRemoteData: Bool { yearContributingRemoteDeviceCount > 0 }

    var orderedEffectiveSources: [AgentSource] {
        AgentSource.allCases.filter(effectiveSources.contains)
    }

    var orderedEnabledSources: [AgentSource] {
        AgentSource.allCases.filter(enabledSources.contains)
    }

    var exportFilenameSlug: String {
        switch usageFilter {
        case .all:
            return enabledSources.count > 1 ? "all" : "agy"
        case .antigravity:
            return "agy"
        case .codex:
            return "codex"
        case .claudeCode:
            return "claude"
        }
    }

    func scopeDisplayLabel(_ loc: Localizer) -> String {
        let effective = orderedEffectiveSources
        if enabledSources.count <= 1 {
            return AgentSource.antigravity.shortLabel
        }
        if let single = usageFilter.agentSource {
            return String(format: loc("specimenScopeOnlyFmt"), single.shortLabel)
        }
        let joined = (effective.isEmpty ? orderedEnabledSources : effective)
            .map(\.shortLabel)
            .joined(separator: " · ")
        return String(format: loc("specimenScopeAllFmt"), joined)
    }

    /// Anonymous device provenance badge distinguishing actual scoped remote contribution vs sync-enabled local-only vs local-only.
    func deviceScopeTag(_ loc: Localizer) -> String {
        if monthHasContributingRemoteData && yearHasContributingRemoteData {
            return loc("specimenSyncedDevicesTag")
        }
        if monthHasContributingRemoteData {
            return loc("specimenSyncedMonthTag")
        }
        if yearHasContributingRemoteData {
            return loc("specimenSyncedYearTag")
        }
        if syncEnabled {
            return loc("specimenSyncLocalScopeTag")
        }
        return loc("specimenLocalOnlyTag")
    }

    /// Returns an exact immutable clone with only Light/Dark presentation toggled,
    /// preserving every pinned metric, timestamp, completeness state, and scope identically.
    func withAppearance(isDark nextIsDark: Bool) -> SpecimenCardSnapshot {
        guard nextIsDark != isDark else { return self }
        return SpecimenCardSnapshot(
            requestKey: requestKey,
            year: year,
            month: month,
            periodLabel: periodLabel,
            generatedDateKey: generatedDateKey,
            observedAt: observedAt,
            timeZoneId: timeZoneId,
            themePreset: themePreset,
            isDark: nextIsDark,
            language: language,
            usageFilter: usageFilter,
            enabledSources: enabledSources,
            effectiveSources: effectiveSources,
            availableSources: availableSources,
            monthAvailableSources: monthAvailableSources,
            yearAvailableSources: yearAvailableSources,
            syncEnabled: syncEnabled,
            monthContributingRemoteDeviceCount: monthContributingRemoteDeviceCount,
            yearContributingRemoteDeviceCount: yearContributingRemoteDeviceCount,
            hasRemoteDevices: hasRemoteDevices,
            monthCompleteness: monthCompleteness,
            yearCompleteness: yearCompleteness,
            monthTimeHasEstimatedDuration: monthTimeHasEstimatedDuration,
            yearTimeHasEstimatedDuration: yearTimeHasEstimatedDuration,
            monthTimeHasMergedOverlaps: monthTimeHasMergedOverlaps,
            yearTimeHasMergedOverlaps: yearTimeHasMergedOverlaps,
            totalTokens: totalTokens,
            totalCost: totalCost,
            activeHours: activeHours,
            activeDays: activeDays,
            longestStreakDays: longestStreakDays,
            cacheGrade: cacheGrade,
            cacheHitPercent: cacheHitPercent,
            archetype: archetype,
            polarArcs: polarArcs,
            weekDayKeys: weekDayKeys,
            todayKey: todayKey,
            yearContourField: yearContourField,
            yearMonthlyHours: yearMonthlyHours,
            yearLabel: yearLabel,
            topModels: topModels
        )
    }

    /// Builds an immutable `SpecimenCardSnapshot` purely from a strictly scoped `SpecimenSourceData`.
    /// Never falls back across periods, never substitutes year hours for 0 monthly hours,
    /// never fabricates year topography from single-month data, and never fabricates `steadyPilot`
    /// when monthly time data is missing (while still computing token cache grade independently).
    static func from(
        data: SpecimenSourceData,
        themePreset: TelemetryThemePreset,
        isDark: Bool,
        language: AppLanguage
    ) -> SpecimenCardSnapshot {
        let now = data.observedAt
        let todayKey = data.requestKey?.calendarDayKey.isEmpty == false ? data.requestKey!.calendarDayKey : AppDate.dayKey(now)
        let year = data.year
        let month = data.month
        let monthPrefix = String(format: "%04d-%02d-", year, month)

        let monthAvailable = (data.monthCompleteness == .complete || data.monthCompleteness == .partial)
            && !(data.monthAvailableSources.isEmpty && !data.effectiveSources.isEmpty)
        let activePeriod: PeriodUsage? = monthAvailable ? data.monthPeriod : nil
        let models = activePeriod?.models ?? []
        let modelSourcesMap: [String: Set<AgentSource>] = {
            var norm: [String: Set<AgentSource>] = [:]
            if let raw = data.monthBreakdown?.modelSourcesById {
                for (k, v) in raw { norm[k.lowercased(), default: []].formUnion(v) }
            }
            return norm
        }()

        let positive = models.filter { $0.totalTokens > 0 }.sorted { $0.totalTokens > $1.totalTokens }
        let tokSum = Double(max(1, positive.reduce(0) { $0 + $1.totalTokens }))
        let topModels = positive.prefix(4).map { m in
            SpecimenModelEntry(
                id: m.id,
                code: m.shortCode,
                name: m.name,
                share: Double(m.totalTokens) / tokSum,
                modelClass: m.modelClass,
                sources: modelSourcesMap[m.id.lowercased()] ?? []
            )
        }

        let totalTokens: Int? = activePeriod.map { max(0, $0.totalTokens) }
        let totalCost: Double? = activePeriod.map { CoreKit.nonNeg($0.cost) }
        let totalInputTokens = models.reduce(0) { $0 + max(0, $1.inputTokens) }
        let totalCacheReadTokens = models.reduce(0) { $0 + max(0, $1.cacheRead) }

        // P1-09: Compute cache efficiency grade independently from tokens, even when monthly time data is absent.
        let cacheGrade: String?
        let cacheHitPercent: Int?
        if activePeriod != nil {
            let rating = SpecimenLogic.classifyCacheGrade(
                totalInputTokens: totalInputTokens,
                totalCacheReadTokens: totalCacheReadTokens
            )
            cacheGrade = rating.cacheGrade
            cacheHitPercent = rating.cacheHitPercent
        } else {
            cacheGrade = nil
            cacheHitPercent = nil
        }

        // Monthly time: strictly from target month's scoped TimeData — NEVER fallback to current month or full year.
        // Time-dependent craft archetype is computed ONLY when monthly TimeData is present (`hasTimeData == true`),
        // including genuine 0h months; missing time data keeps `archetype == nil` instead of fabricating `steadyPilot`.
        let monthDaysMap: [String: DayTimeUsage]? = monthAvailable ? data.monthTimeData?.days : nil
        let activeHours: Double?
        let activeDays: Int?
        let polarArcs: [PolarArc]
        let archetype: OperatorArchetype?

        if let daysMap = monthDaysMap {
            let monthKeys = daysMap.keys.filter { $0.hasPrefix(monthPrefix) }
            let monthSeconds = TimeLogic.totalSeconds(in: daysMap, dayKeys: monthKeys)
            let monthActive = monthKeys.reduce(0) { $0 + ((daysMap[$1]?.totalSeconds ?? 0) > 0 ? 1 : 0) }
            let hours = Double(monthSeconds) / 3600.0
            activeHours = hours
            activeDays = monthActive
            let diurnal = InstrumentMath.buildMonthDiurnalProfile(days: daysMap, year: year, month: month, binCount: 48, peakWindowBins: 4)
            archetype = SpecimenLogic.classifyArchetypeIfTimeAvailable(
                diurnalProfile: diurnal,
                activeHours: hours,
                totalInputTokens: totalInputTokens,
                totalCacheReadTokens: totalCacheReadTokens,
                hasTimeData: true
            )
            polarArcs = InstrumentMath.buildPolarWeekArcs(
                dayKeys: data.weekDayKeys,
                days: daysMap,
                monthPrefix: monthPrefix,
                minAngularSeconds: 420
            )
        } else {
            activeHours = nil
            activeDays = nil
            polarArcs = []
            archetype = nil
        }

        // Annual topography: strictly from target year's scoped per-source days — NEVER fabricate from a single month.
        let yearAvailable = (data.yearCompleteness == .complete || data.yearCompleteness == .partial)
        let longestStreakDays: Int?
        let contourField: ContourFieldResult?
        let yearMonthlyHours: [Double]?
        if yearAvailable, let yearDays = data.yearDays {
            let yearSummary = TimeLogic.yearSummary(days: yearDays, year: year)
            let cutoffYear = AppDate.parseDayKeyComponents(todayKey, minYear: 1970, maxYear: 9998)?.year
                ?? AppDate.gregorian.component(.year, from: now)
            let cutoffKey = (year == cutoffYear) ? todayKey : nil
            longestStreakDays = yearSummary.longestStreakDays
            contourField = YearContourFieldCache.field(
                days: yearDays,
                year: year,
                totalSeconds: yearSummary.totalSeconds,
                cutoffDayKey: cutoffKey
            )
            yearMonthlyHours = InstrumentMath.yearMonthlyHours(days: yearDays, year: year)
        } else {
            longestStreakDays = nil
            contourField = nil
            yearMonthlyHours = nil
        }

        return SpecimenCardSnapshot(
            requestKey: data.requestKey,
            year: year,
            month: month,
            periodLabel: String(format: "%04d.%02d", year, month),
            generatedDateKey: todayKey,
            observedAt: now,
            timeZoneId: data.timeZoneId,
            themePreset: themePreset,
            isDark: isDark,
            language: language,
            usageFilter: data.usageFilter,
            enabledSources: data.enabledSources,
            effectiveSources: data.effectiveSources,
            availableSources: data.availableSources,
            monthAvailableSources: data.monthAvailableSources,
            yearAvailableSources: data.yearAvailableSources,
            syncEnabled: data.syncEnabled,
            monthContributingRemoteDeviceCount: data.monthContributingRemoteDeviceCount,
            yearContributingRemoteDeviceCount: data.yearContributingRemoteDeviceCount,
            hasRemoteDevices: data.monthHasContributingRemoteData || data.yearHasContributingRemoteData,
            monthCompleteness: data.monthCompleteness,
            yearCompleteness: data.yearCompleteness,
            monthTimeHasEstimatedDuration: data.monthTimeHasEstimatedDuration,
            yearTimeHasEstimatedDuration: data.yearTimeHasEstimatedDuration,
            monthTimeHasMergedOverlaps: data.monthTimeHasMergedOverlaps,
            yearTimeHasMergedOverlaps: data.yearTimeHasMergedOverlaps,
            totalTokens: totalTokens,
            totalCost: totalCost,
            activeHours: activeHours,
            activeDays: activeDays,
            longestStreakDays: longestStreakDays,
            cacheGrade: cacheGrade,
            cacheHitPercent: cacheHitPercent,
            archetype: archetype,
            polarArcs: polarArcs,
            weekDayKeys: data.weekDayKeys,
            todayKey: todayKey,
            yearContourField: contourField,
            yearMonthlyHours: yearMonthlyHours,
            yearLabel: year,
            topModels: topModels
        )
    }

    @MainActor
    static func from(store: UsageStore, isDark: Bool, now: Date = Date()) -> SpecimenCardSnapshot {
        let req = store.captureSpecimenRequest(year: store.viewingYear, month: store.viewingMonth, now: now)
        let data = store.specimenDataSnapshot(for: req, now: now)
        return from(data: data, themePreset: store.themePreset, isDark: isDark, language: store.language)
    }
}

extension OperatorArchetypeKind {
    func localizedTitle(_ loc: Localizer) -> String {
        switch self {
        case .nocturnalArchitect: return loc("archetypeNocturnalArchitect")
        case .dawnSynthesizer:    return loc("archetypeDawnSynthesizer")
        case .daylightCraftsman:  return loc("archetypeDaylightCraftsman")
        case .marathonOperator:   return loc("archetypeMarathonOperator")
        case .steadyPilot:        return loc("archetypeSteadyPilot")
        }
    }
}

extension SpecimenAspect {
    var logicalSize: CGSize { self == .portrait4x5 ? CGSize(width: 600, height: 750) : CGSize(width: 800, height: 450) }
    var exportPixelLabel: String { self == .portrait4x5 ? "1200 × 1500 PX · @2X PNG" : "1600 × 900 PX · @2X PNG" }
    func label(_ loc: Localizer) -> String { loc(self == .portrait4x5 ? "specimenAspectPortrait" : "specimenAspectWide") }
}

// MARK: - Archival Specimen Card View (ImageRenderer-Safe: ZERO SwiftUI Buttons)

struct ArchivalSpecimenCardView: View {
    let snapshot: SpecimenCardSnapshot
    let aspect: SpecimenAspect

    private var theme: AGYTheme {
        AGYTheme(preset: snapshot.themePreset, colorScheme: snapshot.isDark ? .dark : .light)
            .forUsageFilter(snapshot.usageFilter, hasFable: snapshot.topModels.contains {
                $0.id == ExternalModelBucket.claudeFable.rawValue
            })
    }
    private var loc: Localizer { Localizer(language: snapshot.language) }
    private var specimenRule: some View { Rectangle().fill(theme.hairline).frame(height: 1) }

    private var polarRightTag: String {
        guard snapshot.activeHours != nil else {
            return loc("specimenUnavailableShort")
        }
        switch snapshot.monthCompleteness {
        case .missing, .loading:
            return loc("specimenUnavailableShort")
        case .partial:
            let pw = snapshot.archetype?.peakWindowLabel ?? "--"
            return pw == "--" ? loc("specimenPartialTag") : "\(loc("specimenPartialTag")) · \(pw)"
        case .complete:
            let pw = snapshot.archetype?.peakWindowLabel ?? "--"
            if aspect == .landscape16x9 {
                return snapshot.monthTimeHasEstimatedDuration ? "\(loc("specimenEstimatedTag")) · \(pw)" : pw
            }
            let base = "\(loc("specimenPeakWindow").uppercased()) \(pw)"
            return snapshot.monthTimeHasEstimatedDuration ? "\(loc("specimenEstimatedTag")) · \(base)" : base
        }
    }

    private var topographyRightTag: String {
        guard snapshot.yearContourField != nil, let streak = snapshot.longestStreakDays else {
            return loc("specimenUnavailableShort")
        }
        let streakText = String(format: "%@ %dD", loc("timeStreak").uppercased(), streak)
        if snapshot.yearCompleteness == .partial {
            return "\(loc("specimenPartialTag")) · \(streakText)"
        }
        if snapshot.yearTimeHasEstimatedDuration {
            return "\(loc("specimenEstimatedTag")) · \(streakText)"
        }
        return streakText
    }

    var body: some View {
        let size = aspect.logicalSize, compact = (aspect == .landscape16x9)
        ZStack {
            theme.canvas
            ArchivalGrainOverlay().environment(\.agyTheme, theme)
            Canvas { ctx, sz in
                var marks = Path()
                for pt in [CGPoint(x: 12, y: 12), CGPoint(x: sz.width - 12, y: 12),
                           CGPoint(x: 12, y: sz.height - 12), CGPoint(x: sz.width - 12, y: sz.height - 12)] {
                    marks.addCross(at: pt, arm: 5.5)
                }
                ctx.stroke(marks, with: .color(theme.reticle.opacity(0.85)), lineWidth: 0.9)
            }
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                masthead(compact: compact)
                specimenRule
                if compact {
                    HStack(spacing: 0) {
                        plate("01", loc("specimenPolarLabel"), polarRightTag, spacing: 6, padH: 16, padV: 12, fixedH: nil) { polarCanvas }
                            .frame(width: 304)
                        Rectangle().fill(theme.hairline).frame(width: 1)
                        VStack(spacing: 0) {
                            kpiStrip(compact: true)
                            specimenRule
                            plate("02", "\(loc("specimenTopographyLabel")) // \(snapshot.yearLabel)",
                                  topographyRightTag,
                                  spacing: 8, padH: 16, padV: 12, fixedH: nil) { contourCanvas }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    kpiStrip(compact: false)
                    specimenRule
                    plate("01", loc("specimenPolarLabel"), polarRightTag,
                          spacing: 8, padH: 18, padV: 14, fixedH: 256) { polarCanvas }
                    specimenRule
                    plate("02", "\(loc("specimenTopographyLabel")) // \(snapshot.yearLabel)",
                          topographyRightTag,
                          spacing: 8, padH: 18, padV: 14, fixedH: 148) { contourCanvas }
                    Spacer(minLength: 0)
                }
                specimenRule
                colophonBar(compact: compact)
            }
            .background(theme.surfaceRaised.opacity(theme.isDark ? 0.14 : 0.35))
            .overlay(Rectangle().stroke(theme.hairlineStrong, lineWidth: 1))
            .padding(24)
        }
        .frame(width: size.width, height: size.height).clipped()
        .environment(\.agyTheme, theme).environment(\.localizer, loc)
    }

    private func plate<Content: View>(
        _ index: String, _ title: String, _ rightTag: String,
        spacing: CGFloat, padH: CGFloat, padV: CGFloat, fixedH: CGFloat?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: 6) {
                monoText(index, 8.2, weight: .bold, color: theme.accent).fixedSize()
                monoText(title.uppercased(), 8.2, weight: .semibold, color: theme.inkSecondary, tracking: 0.8).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                monoText(rightTag.uppercased(), 7.8, weight: .medium, color: theme.inkMuted, tabular: true).fixedSize()
            }
            content()
                .frame(maxWidth: .infinity, maxHeight: fixedH == nil ? .infinity : nil)
                .frame(height: fixedH)
        }
        .padding(.horizontal, padH).padding(.vertical, padV)
    }

    private func masthead(compact: Bool) -> some View {
        let activeSources = snapshot.orderedEffectiveSources.isEmpty ? [AgentSource.antigravity] : snapshot.orderedEffectiveSources
        let scopeText = snapshot.scopeDisplayLabel(loc).uppercased()
        let deviceTag = snapshot.deviceScopeTag(loc).uppercased()
        let isAnyPartial = snapshot.monthCompleteness == .partial || snapshot.yearCompleteness == .partial

        return HStack(spacing: 12) {
            HStack(spacing: 9) {
                LogoShape().fill(theme.accent).frame(width: compact ? 16 : 19, height: compact ? 16 : 19)
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        monoText("AGYMONITOR // TELEMETRY SPECIMEN", compact ? 9.5 : 10.5, weight: .bold, color: theme.inkPrimary, tracking: 1.4)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        monoText(snapshot.periodLabel, compact ? 9.5 : 10.5, weight: .semibold, color: theme.accent)
                            .fixedSize()
                    }
                    HStack(spacing: 5) {
                        HStack(spacing: 2.5) {
                            ForEach(activeSources, id: \.self) { src in
                                AgentSourceIcon(source: src, size: compact ? 9.5 : 10.5, color: theme.sourceAccent(for: src))
                            }
                        }
                        .fixedSize()
                        monoText("\(scopeText) · \(deviceTag) · \(snapshot.generatedDateKey)", compact ? 7.3 : 7.8, weight: .medium, color: theme.inkMuted, tracking: 0.7)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                        if isAnyPartial {
                            monoText(loc("specimenPartialTag").uppercased(), compact ? 6.8 : 7.2, weight: .bold, color: theme.signalAmber, tracking: 0.4)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .overlay(Rectangle().strokeBorder(theme.signalAmber.opacity(0.6), lineWidth: 0.65))
                                .fixedSize()
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            if let archetype = snapshot.archetype {
                HStack(spacing: 6) {
                    Rectangle().fill(theme.accent).frame(width: 4.5, height: 4.5).rotationEffect(.degrees(45))
                    monoText(archetype.kind.localizedTitle(loc).uppercased(), compact ? 8.2 : 9.2,
                             weight: .bold, color: theme.invertedInk, tracking: 1.0)
                        .lineLimit(1)
                }
                .padding(.horizontal, compact ? 9 : 11).padding(.vertical, compact ? 5 : 6).background(theme.invertedBg)
            } else if snapshot.monthCompleteness == .missing {
                HStack(spacing: 5) {
                    monoText(loc("specimenUnavailableShort").uppercased(), compact ? 8.0 : 8.8,
                             weight: .semibold, color: theme.inkMuted, tracking: 0.9)
                        .lineLimit(1)
                }
                .padding(.horizontal, compact ? 9 : 11).padding(.vertical, compact ? 5 : 6)
                .overlay(Rectangle().stroke(theme.hairlineStrong, lineWidth: 0.85))
            }
        }
        .padding(.horizontal, compact ? 16 : 18).padding(.vertical, compact ? 10 : 13)
    }

    private func kpiStrip(compact: Bool) -> some View {
        let tokPrimary = snapshot.totalTokens.map { formatTokensShort($0).uppercased() } ?? "—"
        let tokSub: String = {
            if let cost = snapshot.totalCost {
                return snapshot.monthCompleteness == .partial
                    ? "\(formatCost(cost)) · \(loc("specimenPartialTag").uppercased())"
                    : formatCost(cost)
            }
            return loc("specimenUnavailableShort")
        }()

        let hrsPrimary = snapshot.activeHours.map { String(format: $0 >= 10 ? "%.0fH" : "%.1fH", $0) } ?? "—"
        let hrsSub: String = {
            guard snapshot.activeHours != nil else { return loc("specimenUnavailableShort") }
            let pw = snapshot.archetype?.peakWindowLabel ?? "--"
            if snapshot.monthTimeHasEstimatedDuration {
                return pw == "--" ? loc("specimenEstimatedTag") : "\(loc("specimenEstimatedTag")) · \(pw)"
            }
            return pw
        }()

        let daysPrimary = snapshot.activeDays.map { "\($0)D" } ?? "—"
        let daysSub: String = {
            if let streak = snapshot.longestStreakDays {
                return String(format: loc("specimenAnnualMaxStreakFmt"), streak)
            }
            return "—"
        }()

        let cachePrimary = snapshot.cacheGrade ?? "—"
        let cacheSub = snapshot.cacheHitPercent.map { "\($0)% HIT" } ?? "—"
        let hasValidCacheGrade = (snapshot.cacheGrade != nil && snapshot.cacheGrade != "--")

        let cells: [(String, String, String, Bool)] = [
            (loc("specimenTokensLabel"), tokPrimary, tokSub, false),
            (loc("specimenHoursLabel"), hrsPrimary, hrsSub, false),
            (loc("specimenDaysLabel"), daysPrimary, daysSub, false),
            (loc("specimenCacheLabel"), cachePrimary, cacheSub, hasValidCacheGrade),
        ]
        return DividedRow(items: cells) { _, c in
            VStack(alignment: .leading, spacing: compact ? 2 : 3) {
                monoText(c.0.uppercased(), compact ? 7.2 : 7.8, weight: .medium, color: theme.inkMuted, tracking: 0.9).lineLimit(1)
                monoText(c.1, compact ? 22 : 27, weight: .ultraLight, color: c.3 ? theme.accent : theme.inkPrimary, tabular: true)
                    .lineLimit(1).minimumScaleFactor(0.75)
                monoText(c.2.uppercased(), compact ? 6.8 : 7.4, weight: .medium, color: theme.inkSecondary, tabular: true)
                    .lineLimit(1).minimumScaleFactor(0.72)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, compact ? 12 : 16).padding(.vertical, compact ? 9 : 12)
        }
        .environment(\.agyTheme, theme)
    }

    private func colophonBar(compact: Bool) -> some View {
        let activeSources = snapshot.orderedEffectiveSources.isEmpty ? [AgentSource.antigravity] : snapshot.orderedEffectiveSources
        return HStack(spacing: 8) {
            if !snapshot.topModels.isEmpty {
                HStack(spacing: 7) {
                    monoText(loc("specimenModelMixLabel").uppercased(), 7.4, weight: .semibold, color: theme.inkMuted, tracking: 0.7).fixedSize()
                    ForEach(Array(snapshot.topModels.prefix(3).enumerated()), id: \.offset) { _, e in
                        HStack(spacing: 3.5) {
                            StrataSwatch(
                                color: theme.bucketColor(id: e.id, sources: e.sources),
                                pattern: theme.bucketPattern(id: e.id, sources: e.sources),
                                size: 6
                            )
                            monoText("\(e.code) \(Int((e.share * 100).rounded()))%", 7.8, weight: .medium, color: theme.inkSecondary, tabular: true).fixedSize()
                        }
                    }
                }
            } else if snapshot.monthCompleteness == .missing {
                monoText(loc("specimenUnavailableShort").uppercased(), 7.4, weight: .medium, color: theme.inkMuted, tracking: 0.7).fixedSize()
            }
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(activeSources, id: \.self) { src in
                        AgentSourceIcon(source: src, size: 9, color: theme.sourceAccent(for: src))
                    }
                }
                .fixedSize()
                monoText("\(snapshot.scopeDisplayLabel(loc).uppercased()) · \(snapshot.themePreset.rawValue.uppercased()) · AGYMONITOR",
                         7.4, weight: .medium, color: theme.inkMuted, tracking: 0.65)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
        .padding(.horizontal, compact ? 16 : 18).padding(.vertical, compact ? 9 : 11)
    }

    private var polarCanvas: some View {
        Canvas { context, size in
            var ctx = context
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let outerR = max(44.0, min(size.width, size.height) * 0.5 - 24.0)
            let ringStep = outerR * 0.088, weekendGap = ringStep * 0.42, bezelR = outerR + 8.5
            let ringR: (Int) -> CGFloat = {
                CGFloat(InstrumentMath.polarRingRadius(dayIndex: $0, outerRadius: Double(outerR), ringStep: Double(ringStep), weekendGap: Double(weekendGap)))
            }
            let hubR = max(14.0, ringR(6) - ringStep * 0.95)
            drawPolarBezel(in: &ctx, center: center, bezelR: bezelR, compassR: bezelR + 4.5, hubR: hubR, detailed: false, theme: theme)

            var rings = Path(), wk = Path(), we = Path(), hi = Path()
            for i in 0..<7 { rings.addEllipse(in: .centered(at: center, radius: ringR(i))) }
            ctx.stroke(rings, with: .color(theme.hairline.opacity(0.75)), lineWidth: 0.65)

            if snapshot.activeHours != nil {
                let peakArc = InstrumentMath.peakPolarArc(in: snapshot.polarArcs)
                for arc in snapshot.polarArcs {
                    let r = ringR(arc.dayIndex)
                    if arc.dayKey == snapshot.todayKey || arc == peakArc { hi.addArcSegment(center: center, radius: r, start: arc.startAngle, end: arc.endAngle) }
                    else if arc.dayIndex >= 5 { we.addArcSegment(center: center, radius: r, start: arc.startAngle, end: arc.endAngle) }
                    else { wk.addArcSegment(center: center, radius: r, start: arc.startAngle, end: arc.endAngle) }
                }
                ctx.strokeIfNonEmpty(wk, color: theme.accentSecondary.opacity(theme.isDark ? 0.86 : 0.80), lineWidth: 2.8)
                ctx.strokeIfNonEmpty(we, color: theme.inkSecondary.opacity(0.65), lineWidth: 2.3)
                if !hi.isEmpty {
                    if theme.isDark { ctx.stroke(hi, with: .color(theme.accent.opacity(0.24)), style: StrokeStyle(lineWidth: 6, lineCap: .round)) }
                    ctx.stroke(hi, with: .color(theme.accent), lineWidth: 3.1)
                }
            }

            ctx.fillCircle(at: center, radius: hubR, color: theme.canvas.opacity(0.95))
            ctx.strokeCircle(at: center, radius: hubR, color: theme.hairlineStrong, lineWidth: 0.75)
            if snapshot.activeHours == nil {
                ctx.drawMono("—", size: 9.5, weight: .bold, color: theme.inkMuted, at: CGPoint(x: center.x, y: center.y - 4.0))
                ctx.drawMono(loc("specimenUnavailableShort").uppercased(), size: 5.8, weight: .medium, color: theme.inkMuted, at: CGPoint(x: center.x, y: center.y + 5.5))
            } else {
                ctx.drawMono("24H", size: 8.5, weight: .bold, color: theme.accent, at: CGPoint(x: center.x, y: center.y - 4.5))
                let pw = snapshot.archetype?.peakWindowLabel ?? "--"
                ctx.drawMono(pw == "--" ? "MON–SUN" : pw, size: 6.6, weight: .medium, color: theme.inkMuted, at: CGPoint(x: center.x, y: center.y + 5.5))
            }
        }
        .allowsHitTesting(false)
    }

    private var contourCanvas: some View {
        Canvas { context, size in
            var ctx = context
            drawContour(in: &ctx, size: size)
        }
        .allowsHitTesting(false)
    }

    private func drawContour(in ctx: inout GraphicsContext, size: CGSize) {
        let stripH: CGFloat = 34, gapH: CGFloat = 8, topoH = max(44, size.height - stripH - gapH)
        let topoRect = CGRect(x: 0, y: 0, width: size.width, height: topoH)
        let monthRect = CGRect(x: 0, y: topoH + gapH, width: size.width, height: stripH)
        ctx.fillRect(topoRect, color: theme.surface.opacity(theme.isDark ? 0.40 : 0.45))

        var meridians = Path()
        for col in TimeLogic.monthLabelColumns(year: snapshot.yearLabel).map(\.col) where col > 0 {
            let mx = topoRect.width * CGFloat(col) / 53.0
            meridians.addSegment(CGPoint(x: mx, y: 0), CGPoint(x: mx, y: topoH))
        }
        ctx.stroke(meridians, with: .color(theme.hairline.opacity(0.65)), lineWidth: 0.6)

        guard let field = snapshot.yearContourField, let monthly = snapshot.yearMonthlyHours else {
            // Honest missing-year state: NEVER fabricate topography from single-month data.
            ctx.strokeRect(topoRect, color: theme.hairlineStrong.opacity(0.75), lineWidth: 0.75)
            ctx.drawMono(
                loc("specimenNoAnnualData").uppercased(),
                size: 8.0,
                weight: .medium,
                color: theme.inkMuted,
                at: CGPoint(x: topoRect.midX, y: topoRect.midY),
                tracking: 0.8
            )
            let cellW = monthRect.width / 12
            for m in 0..<12 {
                let x0 = monthRect.minX + CGFloat(m) * cellW
                ctx.drawMono(String(shortMonthNames[m].prefix(1)), size: 7, weight: .regular,
                             color: theme.inkMuted.opacity(0.6), at: CGPoint(x: x0 + cellW * 0.5, y: monthRect.maxY - 4.5))
            }
            return
        }

        let padY: CGFloat = 8, innerH = max(20, topoH - padY * 2)
        let cutoffX = field.cutoffNormX.map { CGFloat($0) * topoRect.width } ?? topoRect.width
        let pt: (Point2D) -> CGPoint = { CGPoint(x: CGFloat($0.x) * topoRect.width, y: padY + CGFloat($0.y) * innerH) }
        if !field.levels.isEmpty {
            var clipped = ctx
            clipped.clip(to: Path(CGRect(x: 0, y: 0, width: cutoffX, height: topoH)))
            drawYearContourLevels(in: &clipped, levels: field.levels, pt: pt, theme: theme, specimenStyle: true)
            for (idx, pk) in field.peaks.enumerated() {
                let p = pt(Point2D(x: pk.x, y: pk.y)), r: CGFloat = idx == 0 ? 4.5 : 3.6
                clipped.fillCircle(at: p, radius: r, color: theme.canvas.opacity(0.92))
                clipped.strokeCircle(at: p, radius: r, color: theme.accent.opacity(idx == 0 ? 1.0 : 0.78), lineWidth: 0.85)
            }
        }
        if field.cutoffNormX != nil && cutoffX < topoRect.width - 1 {
            drawYearFutureHatch(in: &ctx, cutoffX: cutoffX, size: CGSize(width: topoRect.width, height: topoH), step: 6.0, theme: theme)
            ctx.strokeLine(CGPoint(x: cutoffX, y: 0), CGPoint(x: cutoffX, y: topoH), color: theme.accentSecondary.opacity(0.85), lineWidth: 0.9, dash: [2.5, 2.0])
        }
        ctx.strokeRect(topoRect, color: theme.hairlineStrong.opacity(0.75), lineWidth: 0.75)

        let maxMo = max(1.0, monthly.max() ?? 0), peakMo = monthly.enumerated().max { $0.element < $1.element }?.offset
        let barZoneH = max(12, monthRect.height - 12), cellW = monthRect.width / 12
        for m in 0..<12 {
            let hrs = m < monthly.count ? monthly[m] : 0, x0 = monthRect.minX + CGFloat(m) * cellW
            let isPk = (m == peakMo && hrs > 0)
            if hrs > 0 {
                let bh = barZoneH * CGFloat(min(1, max(0.08, hrs / maxMo)))
                let r = CGRect(x: x0 + 2.5, y: monthRect.minY + (barZoneH - bh), width: max(2, cellW - 5), height: bh)
                let col = isPk ? theme.accent : theme.accentSecondary
                ctx.fillRect(r, color: col.opacity(isPk ? 0.85 : 0.36))
                ctx.fillRect(CGRect(x: r.minX, y: r.minY, width: r.width, height: 1.5), color: isPk ? col : col.opacity(0.85))
            }
            ctx.drawMono(String(shortMonthNames[m].prefix(1)), size: 7, weight: isPk ? .bold : .regular,
                         color: isPk ? theme.accent : theme.inkMuted, at: CGPoint(x: x0 + cellW * 0.5, y: monthRect.maxY - 4.5))
        }
    }
}
