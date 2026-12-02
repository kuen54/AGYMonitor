import SwiftUI

// Archival Specimen Card Snapshot & View (ImageRenderer-Safe: ZERO SwiftUI Buttons)

struct SpecimenModelEntry: Equatable {
    let code: String
    let name: String
    let share: Double
    let modelClass: ModelClass
}

struct SpecimenCardSnapshot: Equatable {
    let year: Int
    let month: Int
    let periodLabel: String
    let generatedDateKey: String
    let themePreset: TelemetryThemePreset
    let isDark: Bool
    let language: AppLanguage
    let totalTokens: Int
    let totalCost: Double
    let activeHours: Double
    let activeDays: Int
    let longestStreakDays: Int
    let archetype: OperatorArchetype
    let polarArcs: [PolarArc]
    let weekDayKeys: [String]
    let todayKey: String
    let yearContourField: ContourFieldResult
    let yearMonthlyHours: [Double]
    let yearLabel: Int
    let topModels: [SpecimenModelEntry]

    @MainActor
    static func from(store: UsageStore, isDark: Bool) -> SpecimenCardSnapshot {
        let now = Date(), todayKey = AppDate.dayKey(now)
        let year = store.viewingYear, month = store.viewingMonth
        let monthPrefix = String(format: "%04d-%02d-", year, month)
        let activePeriod = store.month ?? store.currentMonthData ?? store.week ?? store.today
        let models = activePeriod?.models ?? []

        let positive = models.filter { $0.totalTokens > 0 }.sorted { $0.totalTokens > $1.totalTokens }
        let tokSum = Double(max(1, positive.reduce(0) { $0 + $1.totalTokens }))
        let topModels = positive.prefix(4).map { m in
            SpecimenModelEntry(code: m.shortCode, name: m.name, share: Double(m.totalTokens) / tokSum, modelClass: m.modelClass)
        }

        let monthDaysMap = (store.viewingTimeData ?? store.currentTimeData)?.days ?? [:]
        let monthKeys = monthDaysMap.keys.filter { $0.hasPrefix(monthPrefix) }
        let monthSeconds = TimeLogic.totalSeconds(in: monthDaysMap, dayKeys: monthKeys)
        let yearPrefix = String(format: "%04d-", year)
        let yearDays: [String: Int] = (store.viewingTimeYear == year && !(store.yearTimeDays ?? [:]).isEmpty)
            ? (store.yearTimeDays ?? [:])
            : Dictionary(uniqueKeysWithValues: monthDaysMap.compactMap { k, d in
                (k.hasPrefix(yearPrefix) && d.totalSeconds > 0) ? (k, d.totalSeconds) : nil
            })

        let yearSeconds = yearDays.reduce(0) { $0 + ($1.key.hasPrefix(yearPrefix) ? max(0, $1.value) : 0) }
        let yearActive = yearDays.reduce(0) { $0 + (($1.key.hasPrefix(yearPrefix) && $1.value > 0) ? 1 : 0) }
        let monthActive = monthKeys.reduce(0) { $0 + ((monthDaysMap[$1]?.totalSeconds ?? 0) > 0 ? 1 : 0) }
        let displayHours = Double(monthSeconds > 0 ? monthSeconds : yearSeconds) / 3600.0
        let yearSummary = TimeLogic.yearSummary(days: yearDays, year: year)
        let diurnal = InstrumentMath.buildMonthDiurnalProfile(days: monthDaysMap, year: year, month: month, binCount: 48, peakWindowBins: 4)
        let archetype = SpecimenLogic.classifyArchetype(
            diurnalProfile: diurnal, activeHours: displayHours,
            totalInputTokens: models.reduce(0) { $0 + max(0, $1.inputTokens) },
            totalCacheReadTokens: models.reduce(0) { $0 + max(0, $1.cacheRead) }
        )
        let weekDayKeys = store.resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
        let polarArcs = InstrumentMath.buildPolarWeekArcs(dayKeys: weekDayKeys, days: monthDaysMap, monthPrefix: monthPrefix, minAngularSeconds: 420)
        let cutoffKey = (year == AppDate.gregorian.component(.year, from: now)) ? todayKey : nil
        let contourField = YearContourFieldCache.field(days: yearDays, year: year, totalSeconds: yearSummary.totalSeconds, cutoffDayKey: cutoffKey)

        return SpecimenCardSnapshot(
            year: year, month: month, periodLabel: String(format: "%04d.%02d", year, month), generatedDateKey: todayKey,
            themePreset: store.themePreset, isDark: isDark, language: store.language,
            totalTokens: activePeriod?.totalTokens ?? 0, totalCost: activePeriod?.cost ?? 0,
            activeHours: displayHours, activeDays: monthActive > 0 ? monthActive : yearActive,
            longestStreakDays: yearSummary.longestStreakDays, archetype: archetype,
            polarArcs: polarArcs, weekDayKeys: weekDayKeys, todayKey: todayKey,
            yearContourField: contourField, yearMonthlyHours: InstrumentMath.yearMonthlyHours(days: yearDays, year: year),
            yearLabel: year, topModels: topModels
        )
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

// MARK: - Archival Specimen Card View

struct ArchivalSpecimenCardView: View {
    let snapshot: SpecimenCardSnapshot
    let aspect: SpecimenAspect

    private var theme: AGYTheme { AGYTheme(preset: snapshot.themePreset, colorScheme: snapshot.isDark ? .dark : .light, isNotch: false) }
    private var loc: Localizer { Localizer(language: snapshot.language) }
    private var specimenRule: some View { Rectangle().fill(theme.hairline).frame(height: 1) }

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
                        plate("01", loc("specimenPolarLabel"), snapshot.archetype.peakWindowLabel, spacing: 6, padH: 16, padV: 12, fixedH: nil) { polarCanvas }
                            .frame(width: 304)
                        Rectangle().fill(theme.hairline).frame(width: 1)
                        VStack(spacing: 0) {
                            kpiStrip(compact: true)
                            specimenRule
                            plate("02", "\(loc("specimenTopographyLabel")) // \(snapshot.yearLabel)",
                                  String(format: "%@ %dD", loc("timeStreak").uppercased(), snapshot.longestStreakDays),
                                  spacing: 8, padH: 16, padV: 12, fixedH: nil) { contourCanvas }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    kpiStrip(compact: false)
                    specimenRule
                    plate("01", loc("specimenPolarLabel"), "\(loc("specimenPeakWindow").uppercased()) \(snapshot.archetype.peakWindowLabel)",
                          spacing: 8, padH: 18, padV: 14, fixedH: 256) { polarCanvas }
                    specimenRule
                    plate("02", "\(loc("specimenTopographyLabel")) // \(snapshot.yearLabel)",
                          String(format: "%@ %dD", loc("timeStreak").uppercased(), snapshot.longestStreakDays),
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
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                LogoShape().fill(theme.accent).frame(width: compact ? 16 : 19, height: compact ? 16 : 19)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        monoText("AGY // TELEMETRY SPECIMEN", compact ? 10 : 11, weight: .bold, color: theme.inkPrimary, tracking: 1.6)
                        monoText(snapshot.periodLabel, compact ? 9.5 : 10.5, weight: .semibold, color: theme.accent)
                    }
                    monoText("\(loc("specimenSubtitle")) · \(snapshot.generatedDateKey)", compact ? 7.5 : 8, color: theme.inkMuted, tracking: 0.9)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Rectangle().fill(theme.accent).frame(width: 4.5, height: 4.5).rotationEffect(.degrees(45))
                monoText(snapshot.archetype.kind.localizedTitle(loc).uppercased(), compact ? 8.5 : 9.5,
                         weight: .bold, color: theme.invertedInk, tracking: 1.1)
            }
            .padding(.horizontal, compact ? 9 : 11).padding(.vertical, compact ? 5 : 6).background(theme.invertedBg)
        }
        .padding(.horizontal, compact ? 16 : 18).padding(.vertical, compact ? 11 : 14)
    }

    private func kpiStrip(compact: Bool) -> some View {
        let hrs = String(format: snapshot.activeHours >= 10 ? "%.0fH" : "%.1fH", snapshot.activeHours)
        let cells: [(String, String, String, Bool)] = [
            (loc("specimenTokensLabel"), formatTokensShort(snapshot.totalTokens).uppercased(), formatCost(snapshot.totalCost), false),
            (loc("specimenHoursLabel"), hrs, snapshot.archetype.peakWindowLabel, false),
            (loc("specimenDaysLabel"), "\(snapshot.activeDays)D", "\(snapshot.longestStreakDays)D MAX", false),
            (loc("specimenCacheLabel"), snapshot.archetype.cacheGrade, snapshot.archetype.cacheHitPercent.map { "\($0)% HIT" } ?? "--", true),
        ]
        return DividedRow(items: cells) { _, c in
            VStack(alignment: .leading, spacing: compact ? 2 : 3) {
                monoText(c.0.uppercased(), compact ? 7.2 : 7.8, weight: .medium, color: theme.inkMuted, tracking: 0.9).lineLimit(1)
                monoText(c.1, compact ? 22 : 27, weight: .ultraLight, color: c.3 ? theme.accent : theme.inkPrimary, tabular: true)
                    .lineLimit(1).minimumScaleFactor(0.75)
                monoText(c.2.uppercased(), compact ? 7.2 : 7.8, weight: .medium, color: theme.inkSecondary, tabular: true).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, compact ? 12 : 16).padding(.vertical, compact ? 9 : 12)
        }
        .environment(\.agyTheme, theme)
    }

    private func colophonBar(compact: Bool) -> some View {
        HStack(spacing: 8) {
            if !snapshot.topModels.isEmpty {
                HStack(spacing: 7) {
                    monoText(loc("specimenModelMixLabel").uppercased(), 7.4, weight: .semibold, color: theme.inkMuted, tracking: 0.7).fixedSize()
                    ForEach(Array(snapshot.topModels.prefix(3).enumerated()), id: \.offset) { _, e in
                        HStack(spacing: 3.5) {
                            Rectangle().fill(theme.modelColor(e.modelClass)).frame(width: 5.5, height: 5.5)
                            monoText("\(e.code) \(Int((e.share * 100).rounded()))%", 7.8, weight: .medium, color: theme.inkSecondary, tabular: true).fixedSize()
                        }
                    }
                }
            }
            Spacer(minLength: 6)
            monoText("\(snapshot.themePreset.rawValue.uppercased()) · AGYMONITOR", 7.6, weight: .medium, color: theme.inkMuted, tracking: 0.8).fixedSize()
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
            let peakArc = snapshot.polarArcs.filter(\.inMonth).max { $0.interval.durationSeconds < $1.interval.durationSeconds }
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
            ctx.fillCircle(at: center, radius: hubR, color: theme.canvas.opacity(0.95))
            ctx.strokeCircle(at: center, radius: hubR, color: theme.hairlineStrong, lineWidth: 0.75)
            ctx.drawMono("24H", size: 8.5, weight: .bold, color: theme.accent, at: CGPoint(x: center.x, y: center.y - 4.5))
            let pw = snapshot.archetype.peakWindowLabel
            ctx.drawMono(pw == "--" ? "MON–SUN" : pw, size: 6.6, weight: .medium, color: theme.inkMuted, at: CGPoint(x: center.x, y: center.y + 5.5))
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
        let field = snapshot.yearContourField, monthly = snapshot.yearMonthlyHours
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
