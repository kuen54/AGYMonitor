import Foundation

// Craft preferences, haptic cadence, acoustic triggers/lifecycle, blueprint wallpaper & specimen exporter.
public enum BlueprintWallpaperStyle: String, Codable, CaseIterable, Sendable { case darkMonolith, lightGallery }
public enum SpecimenAspect: String, Codable, CaseIterable, Sendable { case portrait4x5, landscape16x9 }
public enum AcousticCue: String, Equatable, Sendable { case waitingPing, turnDoneChord }

public struct CraftPreferences: Codable, Equatable, Sendable {
    public var hapticsEnabled, acousticChimesEnabled, dailyWallpaperEnabled: Bool
    public var wallpaperStyle: BlueprintWallpaperStyle
    public var lastWallpaperDateKey, previousWallpaperPath: String?
    public static let `default` = CraftPreferences()

    public init(
        hapticsEnabled: Bool = true, acousticChimesEnabled: Bool = false, dailyWallpaperEnabled: Bool = false,
        wallpaperStyle: BlueprintWallpaperStyle = .darkMonolith, lastWallpaperDateKey: String? = nil, previousWallpaperPath: String? = nil
    ) {
        (self.hapticsEnabled, self.acousticChimesEnabled, self.dailyWallpaperEnabled, self.wallpaperStyle, self.lastWallpaperDateKey, self.previousWallpaperPath) =
            (hapticsEnabled, acousticChimesEnabled, dailyWallpaperEnabled, wallpaperStyle, lastWallpaperDateKey, previousWallpaperPath)
    }

    enum CodingKeys: String, CodingKey {
        case hapticsEnabled, acousticChimesEnabled, dailyWallpaperEnabled, wallpaperStyle, lastWallpaperDateKey, previousWallpaperPath
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ k: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil }
        (hapticsEnabled, acousticChimesEnabled, dailyWallpaperEnabled) = (opt(.hapticsEnabled) ?? true, opt(.acousticChimesEnabled) ?? false, opt(.dailyWallpaperEnabled) ?? false)
        (wallpaperStyle, lastWallpaperDateKey, previousWallpaperPath) = (opt(.wallpaperStyle) ?? .darkMonolith, opt(.lastWallpaperDateKey), opt(.previousWallpaperPath))
    }
}

public enum InstrumentHapticCue: CaseIterable, Equatable, Sendable {
    case tabDetent, modeEngage, costRidgeDay, costRidgePeak, costStrataShift
    case tokenStreamLock, tokenMatrixCell, tokenMatrixPeak
    case chronometerCrown, chronometerPin, chronometerUnpin, contourRidgeStep, contourPeakLock
    case radarBeaconLock, radarAlertLock, radarJumpEngage, orbitalDialInspect, orbitalDeficitWarn, creditsTick
}
public enum HapticPatternKind: Equatable, Sendable { case alignment, levelChange, generic }

public struct HapticFollowUp: Equatable, Sendable {
    public let pattern: HapticPatternKind
    public let delay: Double
    public init(pattern: HapticPatternKind, delay: Double) { (self.pattern, self.delay) = (pattern, delay) }
}

public struct HapticRecipe: Equatable, Sendable {
    public let primary: HapticPatternKind
    public let followUp: HapticFollowUp?
    public let minInterval: Double
    public let isSalient: Bool
    public init(primary: HapticPatternKind, followUp: HapticFollowUp? = nil, minInterval: Double, isSalient: Bool) {
        (self.primary, self.followUp, self.minInterval, self.isSalient) = (primary, followUp, minInterval, isSalient)
    }
}

public struct HapticCadenceState: Equatable, Sendable {
    public var lastFiredAt: Double?
    public var lastCue: InstrumentHapticCue?
    public var cadenceGeneration: UInt64
    public init(lastFiredAt: Double? = nil, lastCue: InstrumentHapticCue? = nil, cadenceGeneration: UInt64 = 0) {
        (self.lastFiredAt, self.lastCue, self.cadenceGeneration) = (lastFiredAt, lastCue, cadenceGeneration)
    }
}

public enum HapticCadenceEvent: Equatable, Sendable {
    case perform(cue: InstrumentHapticCue, enabled: Bool, now: Double)
    case followUpFired(generation: UInt64, pattern: HapticPatternKind), cancel
}
public enum HapticCadenceEffect: Equatable, Sendable {
    case trigger(HapticPatternKind), scheduleFollowUp(generation: UInt64, pattern: HapticPatternKind, delay: Double), cancelFollowUp
}

public enum HapticCadenceMachine {
    public static let salientInterruptFloor = 0.018

    public static func recipe(for cue: InstrumentHapticCue) -> HapticRecipe {
        switch cue {
        case .tabDetent:          .init(primary: .alignment,   minInterval: 0.040, isSalient: true)
        case .modeEngage:         .init(primary: .levelChange, minInterval: 0.080, isSalient: true)
        case .costRidgeDay:       .init(primary: .alignment,   minInterval: 0.038, isSalient: false)
        case .costRidgePeak:      .init(primary: .levelChange, minInterval: 0.075, isSalient: true)
        case .costStrataShift:    .init(primary: .levelChange, minInterval: 0.055, isSalient: true)
        case .tokenStreamLock:    .init(primary: .generic,     minInterval: 0.050, isSalient: false)
        case .tokenMatrixCell:    .init(primary: .alignment,   minInterval: 0.042, isSalient: false)
        case .tokenMatrixPeak:    .init(primary: .levelChange, minInterval: 0.075, isSalient: true)
        case .chronometerCrown:   .init(primary: .alignment,   minInterval: 0.035, isSalient: false)
        case .chronometerPin:     .init(primary: .levelChange, minInterval: 0.065, isSalient: true)
        case .chronometerUnpin:   .init(primary: .generic,     minInterval: 0.055, isSalient: false)
        case .contourRidgeStep:   .init(primary: .alignment,   minInterval: 0.075, isSalient: false)
        case .contourPeakLock:    .init(primary: .levelChange, minInterval: 0.085, isSalient: true)
        case .radarBeaconLock:    .init(primary: .alignment,   minInterval: 0.045, isSalient: false)
        case .radarAlertLock:     .init(primary: .alignment,   followUp: .init(pattern: .levelChange, delay: 0.055), minInterval: 0.120, isSalient: true)
        case .radarJumpEngage:    .init(primary: .levelChange, minInterval: 0.080, isSalient: true)
        case .orbitalDialInspect: .init(primary: .alignment,   minInterval: 0.055, isSalient: false)
        case .orbitalDeficitWarn: .init(primary: .levelChange, followUp: .init(pattern: .alignment, delay: 0.060), minInterval: 0.140, isSalient: true)
        case .creditsTick:        .init(primary: .generic,     minInterval: 0.050, isSalient: false)
        }
    }

    @discardableResult
    public static func reduce(_ state: inout HapticCadenceState, event: HapticCadenceEvent) -> [HapticCadenceEffect] {
        switch event {
        case .perform(let cue, let enabled, let now):
            guard enabled else {
                state.cadenceGeneration &+= 1
                return [.cancelFollowUp]
            }
            guard now.isFinite else { return [] }
            let spec = recipe(for: cue)
            if let last = state.lastFiredAt {
                let req = (spec.isSalient && state.lastCue != cue) ? min(spec.minInterval, salientInterruptFloor) : spec.minInterval
                guard (now - last) >= req else { return [] }
            }
            (state.lastFiredAt, state.lastCue) = (now, cue)
            state.cadenceGeneration &+= 1
            return [.cancelFollowUp, .trigger(spec.primary)] + (spec.followUp.map { [.scheduleFollowUp(generation: state.cadenceGeneration, pattern: $0.pattern, delay: $0.delay)] } ?? [])
        case .followUpFired(let gen, let pattern):
            guard gen > 0, gen == state.cadenceGeneration else { return [] }
            state.cadenceGeneration &+= 1
            return [.trigger(pattern)]
        case .cancel:
            state.cadenceGeneration &+= 1
            return [.cancelFollowUp]
        }
    }
}

public struct AcousticTriggerState: Equatable, Sendable {
    public private(set) var hasBaseline: Bool
    public private(set) var lastWaitingIds, lastDoneUnseenIds: Set<String>
    public init(hasBaseline: Bool = false, lastWaitingIds: Set<String> = [], lastDoneUnseenIds: Set<String> = []) {
        (self.hasBaseline, self.lastWaitingIds, self.lastDoneUnseenIds) = (hasBaseline, lastWaitingIds, lastDoneUnseenIds)
    }
    public mutating func reset() {
        hasBaseline = false
        lastWaitingIds.removeAll()
        lastDoneUnseenIds.removeAll()
    }
    public mutating func update(waitingIds: Set<String>, doneUnseenIds: Set<String>, hasCompletedInitialScan: Bool = true) -> AcousticCue? {
        guard hasCompletedInitialScan else { return nil }
        if !hasBaseline {
            (hasBaseline, lastWaitingIds, lastDoneUnseenIds) = (true, waitingIds, doneUnseenIds)
            return nil
        }
        let (newW, newD) = (!waitingIds.subtracting(lastWaitingIds).isEmpty, !doneUnseenIds.subtracting(lastDoneUnseenIds).isEmpty)
        (lastWaitingIds, lastDoneUnseenIds) = (waitingIds, doneUnseenIds)
        return newW ? .waitingPing : (newD ? .turnDoneChord : nil)
    }
}

public enum AcousticEnginePhase: Equatable, Sendable { case idle, active(drainUntil: Double, generation: UInt64) }
public struct AcousticEngineState: Equatable, Sendable {
    public var phase: AcousticEnginePhase
    public var generationCounter: UInt64
    public init(phase: AcousticEnginePhase = .idle, generationCounter: UInt64 = 0) { (self.phase, self.generationCounter) = (phase, generationCounter) }
}
public enum AcousticEngineEvent: Equatable, Sendable {
    case play(cue: AcousticCue, bufferDuration: Double, now: Double), configurationChanged, disabled, teardownFired(generation: UInt64), terminate
}
public enum AcousticEngineEffect: Equatable, Sendable {
    case ensureGraphAndPlay(AcousticCue), scheduleTeardown(generation: UInt64, after: Double), cancelTeardown, teardownGraph
}

public enum AcousticEngineLifecycleMachine {
    public static let idleHoldSec = 0.50

    @discardableResult
    public static func reduce(_ state: inout AcousticEngineState, event: AcousticEngineEvent) -> [AcousticEngineEffect] {
        switch event {
        case .play(let cue, let bufDur, let now):
            guard now.isFinite else { return [] }
            let (curDrain, wasActive): (Double, Bool) = switch state.phase {
            case .idle: (now, false)
            case .active(let existing, _): (existing, true)
            }
            let newDrain = max(curDrain, now) + CoreKit.nonNeg(bufDur)
            state.generationCounter &+= 1
            let gen = state.generationCounter
            state.phase = .active(drainUntil: newDrain, generation: gen)
            return (wasActive ? [.cancelTeardown] : []) + [.ensureGraphAndPlay(cue), .scheduleTeardown(generation: gen, after: max(0, newDrain - now) + idleHoldSec)]
        case .teardownFired(let gen):
            guard case .active(_, let activeGen) = state.phase, activeGen == gen else { return [] }
            state.phase = .idle
            return [.teardownGraph]
        case .configurationChanged, .disabled, .terminate:
            state.generationCounter &+= 1
            state.phase = .idle
            return [.cancelTeardown, .teardownGraph]
        }
    }
}

public enum DailyWallpaperGate {
    public static func shouldRefresh(todayKey: String, preferences: CraftPreferences) -> Bool {
        guard let key = CoreKit.nonEmpty(todayKey), !AppDate.isSentinelDayKey(key) else { return false }
        return preferences.dailyWallpaperEnabled && preferences.lastWallpaperDateKey != key
    }
}

public enum BlueprintWallpaperPath {
    public static func isManagedPath(_ path: String, directoryPath: String) -> Bool {
        guard let tp = CoreKit.nonEmpty(path), let td = CoreKit.nonEmpty(directoryPath) else { return false }
        let normPath = URL(fileURLWithPath: tp).standardized.path
        let normDir = URL(fileURLWithPath: td).standardized.path
        let prefix = normDir.hasSuffix("/") ? normDir : (normDir + "/")
        guard normPath.hasPrefix(prefix) else { return false }
        let rel = normPath.dropFirst(prefix.count)
        return !rel.isEmpty && !rel.contains("/") && rel.hasPrefix("agy-blueprint-")
    }
}

public enum BlueprintWallpaperTrigger: Equatable, Sendable { case dailyAuto, manualApply, styleChange }
public enum BlueprintWallpaperPhase: Equatable, Sendable {
    case idle
    case awaitingYearData(trigger: BlueprintWallpaperTrigger, style: BlueprintWallpaperStyle, dateKey: String, generation: UInt64)
    case applying(trigger: BlueprintWallpaperTrigger, style: BlueprintWallpaperStyle, dateKey: String, generation: UInt64)
}

public struct BlueprintWallpaperState: Equatable, Sendable {
    public var phase: BlueprintWallpaperPhase
    public var lastAppliedDateKey: String?
    public var lastAppliedStyle: BlueprintWallpaperStyle?
    public var lastFailureAt: Double?
    public var previousWallpaperPath: String?
    public var generationCounter: UInt64
    public var yearFetchGeneration: UInt64?
    public var isBusy: Bool { phase != .idle }
    public var canRestorePrevious: Bool { CoreKit.nonEmpty(previousWallpaperPath) != nil }

    public init(
        phase: BlueprintWallpaperPhase = .idle, lastAppliedDateKey: String? = nil, lastAppliedStyle: BlueprintWallpaperStyle? = nil,
        lastFailureAt: Double? = nil, previousWallpaperPath: String? = nil, generationCounter: UInt64 = 0, yearFetchGeneration: UInt64? = nil
    ) {
        (self.phase, self.lastAppliedDateKey, self.lastAppliedStyle, self.lastFailureAt, self.previousWallpaperPath, self.generationCounter, self.yearFetchGeneration) =
            (phase, lastAppliedDateKey, lastAppliedStyle, lastFailureAt, previousWallpaperPath, generationCounter, yearFetchGeneration)
    }
}

public enum BlueprintWallpaperEvent: Equatable, Sendable {
    case dailyCheck(enabled: Bool, todayKey: String, style: BlueprintWallpaperStyle, hasYearCache: Bool, now: Double)
    case manualApply(todayKey: String, style: BlueprintWallpaperStyle, hasYearCache: Bool, now: Double)
    case styleChanged(enabled: Bool, todayKey: String, style: BlueprintWallpaperStyle, hasYearCache: Bool, now: Double)
    case yearDataReady(todayKey: String, generation: UInt64? = nil), yearDataFailed(generation: UInt64, now: Double)
    case applyCompleted(generation: UInt64, succeeded: Bool, dateKey: String, style: BlueprintWallpaperStyle, capturedPreviousPath: String?, now: Double)
    case restoreRequested, restoreCompleted(succeeded: Bool, fileMissing: Bool)
}
public enum BlueprintWallpaperEffect: Equatable, Sendable {
    case fetchYearDataSilently(generation: UInt64), renderAndApply(generation: UInt64, style: BlueprintWallpaperStyle, dateKey: String)
    case restoreDesktop(path: String), persistPreferences
}

public enum BlueprintWallpaperMachine {
    public static let failureBackoffSeconds = 300.0

    @discardableResult
    public static func reduce(_ state: inout BlueprintWallpaperState, event: BlueprintWallpaperEvent) -> [BlueprintWallpaperEffect] {
        switch event {
        case .dailyCheck(let enabled, let todayKey, let style, let hasYearCache, let now):
            guard enabled, let dayKey = validDayKey(todayKey), now.isFinite, state.phase == .idle else { return [] }
            if state.lastAppliedDateKey == dayKey, (state.lastAppliedStyle == nil || state.lastAppliedStyle == style) { return [] }
            if let failedAt = state.lastFailureAt, now >= failedAt, (now - failedAt) < failureBackoffSeconds { return [] }
            return beginPipeline(&state, trigger: .dailyAuto, style: style, dayKey: dayKey, hasYearCache: hasYearCache)
        case .manualApply(let todayKey, let style, let hasYearCache, let now):
            guard let dayKey = validDayKey(todayKey), now.isFinite else { return [] }
            state.lastFailureAt = nil
            return beginPipeline(&state, trigger: .manualApply, style: style, dayKey: dayKey, hasYearCache: hasYearCache)
        case .styleChanged(let enabled, let todayKey, let style, let hasYearCache, let now):
            guard enabled else {
                switch state.phase {
                case .awaitingYearData(let t, _, _, _) where t != .manualApply,
                     .applying(let t, _, _, _) where t != .manualApply:
                    state.generationCounter &+= 1
                    state.phase = .idle
                    state.yearFetchGeneration = nil
                default: break
                }
                return []
            }
            guard let dayKey = validDayKey(todayKey), now.isFinite else { return [] }
            state.lastFailureAt = nil
            return beginPipeline(&state, trigger: .styleChange, style: style, dayKey: dayKey, hasYearCache: hasYearCache)
        case .yearDataReady(let todayKey, let gen):
            guard case .awaitingYearData(let trigger, let style, let pending, _) = state.phase else { return [] }
            if let g = gen, g != state.yearFetchGeneration { return [] }
            state.yearFetchGeneration = nil
            let resolved = validDayKey(todayKey) ?? pending
            state.generationCounter &+= 1
            let nextGen = state.generationCounter
            state.phase = .applying(trigger: trigger, style: style, dateKey: resolved, generation: nextGen)
            return [.renderAndApply(generation: nextGen, style: style, dateKey: resolved)]
        case .yearDataFailed(let gen, let now):
            guard case .awaitingYearData = state.phase, state.yearFetchGeneration == gen else { return [] }
            state.phase = .idle
            state.yearFetchGeneration = nil
            if now.isFinite { state.lastFailureAt = now }
            return []
        case .applyCompleted(let gen, let succeeded, let dateKey, let style, let prevPath, let now):
            guard case .applying(_, _, _, let activeGen) = state.phase, activeGen == gen else { return [] }
            state.phase = .idle
            guard succeeded else {
                if now.isFinite { state.lastFailureAt = now }
                return []
            }
            if let norm = validDayKey(dateKey) { state.lastAppliedDateKey = norm }
            (state.lastAppliedStyle, state.lastFailureAt) = (style, nil)
            if let captured = prevPath, CoreKit.nonEmpty(captured) != nil { state.previousWallpaperPath = captured }
            return [.persistPreferences]
        case .restoreRequested:
            guard let path = state.previousWallpaperPath, CoreKit.nonEmpty(path) != nil else { return [] }
            if state.phase != .idle {
                state.generationCounter &+= 1
                state.phase = .idle
                state.yearFetchGeneration = nil
            }
            return [.restoreDesktop(path: path)]
        case .restoreCompleted(let succeeded, let fileMissing):
            if succeeded {
                (state.previousWallpaperPath, state.lastAppliedDateKey, state.lastAppliedStyle, state.lastFailureAt, state.phase, state.yearFetchGeneration) = (nil, nil, nil, nil, .idle, nil)
                return [.persistPreferences]
            }
            if fileMissing {
                state.previousWallpaperPath = nil
                return [.persistPreferences]
            }
            return []
        }
    }

    private static func beginPipeline(_ state: inout BlueprintWallpaperState, trigger: BlueprintWallpaperTrigger, style: BlueprintWallpaperStyle, dayKey: String, hasYearCache: Bool) -> [BlueprintWallpaperEffect] {
        let alreadyAwaiting: Bool = if case .awaitingYearData = state.phase, state.yearFetchGeneration != nil { true } else { false }
        state.generationCounter &+= 1
        let gen = state.generationCounter
        if hasYearCache {
            state.yearFetchGeneration = nil
            state.phase = .applying(trigger: trigger, style: style, dateKey: dayKey, generation: gen)
            return [.renderAndApply(generation: gen, style: style, dateKey: dayKey)]
        }
        state.phase = .awaitingYearData(trigger: trigger, style: style, dateKey: dayKey, generation: gen)
        if alreadyAwaiting { return [] }
        state.yearFetchGeneration = gen
        return [.fetchYearDataSilently(generation: gen)]
    }
    private static func validDayKey(_ raw: String) -> String? {
        CoreKit.nonEmpty(raw).flatMap { AppDate.isSentinelDayKey($0) ? nil : $0 }
    }
}

public enum SpecimenAppearanceChoice: String, CaseIterable, Equatable, Sendable {
    case system, light, dark
    public func resolvedIsDark(systemIsDark: Bool) -> Bool {
        switch self {
        case .system: systemIsDark
        case .light: false
        case .dark: true
        }
    }
}
public enum SpecimenExportPhase: Equatable, Sendable { case idle, saving }
public enum SpecimenFeedbackKind: Equatable, Sendable {
    case copied, saved, renderFailed, saveFailed
    public var bannerKey: String {
        switch self {
        case .copied: "specimenCopied"
        case .saved: "specimenSaved"
        case .renderFailed: "specimenRenderFailed"
        case .saveFailed: "specimenSaveFailed"
        }
    }
}

public struct SpecimenExporterState: Equatable, Sendable {
    public var isPresented: Bool
    public var aspect: SpecimenAspect
    public var appearance: SpecimenAppearanceChoice
    public var exportPhase: SpecimenExportPhase
    public var feedback: TransientBannerState
    public var feedbackKind: SpecimenFeedbackKind?
    public init(
        isPresented: Bool = false, aspect: SpecimenAspect = .portrait4x5, appearance: SpecimenAppearanceChoice = .system,
        exportPhase: SpecimenExportPhase = .idle, feedback: TransientBannerState = TransientBannerState(), feedbackKind: SpecimenFeedbackKind? = nil
    ) {
        (self.isPresented, self.aspect, self.appearance, self.exportPhase, self.feedback, self.feedbackKind) =
            (isPresented, aspect, appearance, exportPhase, feedback, feedbackKind)
    }
}

public enum SpecimenExporterEvent: Equatable, Sendable {
    case present, dismiss, setAspect(SpecimenAspect), setAppearance(SpecimenAppearanceChoice)
    case copySucceeded, copyFailed, beginSave, saveCompleted(succeeded: Bool), saveCancelled, dismissFeedback(token: UInt64)
}
public enum SpecimenExporterEffect: Equatable, Sendable {
    case scheduleFeedbackDismiss(token: UInt64, after: Double), cancelFeedbackDismiss, showSavePanel
}

public enum SpecimenExporterMachine {
    public static let feedbackDuration = 1.8

    @discardableResult
    public static func reduce(_ state: inout SpecimenExporterState, event: SpecimenExporterEvent) -> [SpecimenExporterEffect] {
        switch event {
        case .present:
            if !state.isPresented { (state.isPresented, state.exportPhase) = (true, .idle) }
            return []
        case .dismiss:
            (state.isPresented, state.exportPhase) = (false, .idle)
            let had = state.feedbackKind != nil || state.feedback.messageKey != nil
            _ = state.feedback.show(nil)
            state.feedbackKind = nil
            return had ? [.cancelFeedbackDismiss] : []
        case .setAspect(let a):
            state.aspect = a
            return []
        case .setAppearance(let a):
            state.appearance = a
            return []
        case .copySucceeded: return presentFeedback(&state, kind: .copied)
        case .copyFailed: return presentFeedback(&state, kind: .renderFailed)
        case .beginSave:
            guard state.exportPhase == .idle else { return [] }
            state.exportPhase = .saving
            return [.showSavePanel]
        case .saveCompleted(let ok):
            guard state.exportPhase == .saving else { return [] }
            state.exportPhase = .idle
            return presentFeedback(&state, kind: ok ? .saved : .saveFailed)
        case .saveCancelled:
            guard state.exportPhase == .saving else { return [] }
            state.exportPhase = .idle
            return []
        case .dismissFeedback(let token):
            if let t = Int(exactly: token), state.feedback.expire(generation: t) { state.feedbackKind = nil }
            return []
        }
    }
    private static func presentFeedback(_ state: inout SpecimenExporterState, kind: SpecimenFeedbackKind) -> [SpecimenExporterEffect] {
        let had = state.feedbackKind != nil || state.feedback.messageKey != nil
        state.feedbackKind = kind
        guard let gen = state.feedback.show(kind.bannerKey) else { return [] }
        return (had ? [.cancelFeedbackDismiss] : []) + [.scheduleFeedbackDismiss(token: UInt64(gen), after: feedbackDuration)]
    }
}

public enum OperatorArchetypeKind: String, Codable, Equatable, Sendable {
    case nocturnalArchitect, dawnSynthesizer, daylightCraftsman, marathonOperator, steadyPilot
}
public struct OperatorArchetype: Equatable, Sendable {
    public let kind: OperatorArchetypeKind
    public let peakWindowLabel, cacheGrade: String
    public let cacheHitPercent: Int?
    public init(kind: OperatorArchetypeKind, peakWindowLabel: String, cacheGrade: String, cacheHitPercent: Int?) {
        (self.kind, self.peakWindowLabel, self.cacheGrade, self.cacheHitPercent) = (kind, peakWindowLabel, cacheGrade, cacheHitPercent)
    }
}

public struct SpecimenCacheRating: Equatable, Sendable {
    public let cacheGrade: String
    public let cacheHitPercent: Int?
    public init(cacheGrade: String, cacheHitPercent: Int?) {
        self.cacheGrade = cacheGrade
        self.cacheHitPercent = cacheHitPercent
    }
}

public enum SpecimenLogic {
    /// Independently computes cache efficiency grade & hit percentage purely from token counts,
    /// without requiring monthly active time data.
    public static func classifyCacheGrade(totalInputTokens: Int, totalCacheReadTokens: Int) -> SpecimenCacheRating {
        let (inp, cr) = (Double(max(0, totalInputTokens)), Double(max(0, totalCacheReadTokens)))
        let denom = inp + cr
        guard denom > 0 else { return SpecimenCacheRating(cacheGrade: "--", cacheHitPercent: nil) }
        let pct = min(100, max(0, Int((cr / denom * 100.0).rounded())))
        let grade = pct >= 90 ? "A+" : pct >= 80 ? "A" : pct >= 65 ? "B+" : pct >= 45 ? "B" : "C"
        return SpecimenCacheRating(cacheGrade: grade, cacheHitPercent: pct)
    }

    /// Returns a time-dependent operator craft archetype ONLY when monthly time data is genuinely available
    /// (`hasTimeData == true`, including valid 0h periods). Returns `nil` when monthly time is missing/unknown
    /// so we never fabricate `steadyPilot` from absent time data.
    public static func classifyArchetypeIfTimeAvailable(
        diurnalProfile: MonthDiurnalProfile,
        activeHours: Double,
        totalInputTokens: Int,
        totalCacheReadTokens: Int,
        hasTimeData: Bool
    ) -> OperatorArchetype? {
        guard hasTimeData else { return nil }
        return classifyArchetype(
            diurnalProfile: diurnalProfile,
            activeHours: activeHours,
            totalInputTokens: totalInputTokens,
            totalCacheReadTokens: totalCacheReadTokens
        )
    }

    public static func classifyArchetype(diurnalProfile: MonthDiurnalProfile, activeHours: Double, totalInputTokens: Int, totalCacheReadTokens: Int) -> OperatorArchetype {
        let hours = CoreKit.nonNeg(activeHours)
        let bins = diurnalProfile.bins.isEmpty ? 48 : diurnalProfile.bins.count
        let (peakLabel, peakHour): (String, Int?) = {
            guard let rawStart = diurnalProfile.peakWindowStartBin, bins > 0 else { return ("--", nil) }
            let sb = ((rawStart % bins) + bins) % bins
            let eb = diurnalProfile.peakWindowEndBin ?? (sb + max(1, bins / 12))
            let (sMin, eMin) = (minutesOfDay(forBin: sb, binCount: bins), minutesOfDay(forBin: eb, binCount: bins))
            return ("\(formatHHMM(sMin))–\(formatHHMM(eMin))", sMin / 60)
        }()
        let kind: OperatorArchetypeKind =
            hours >= 120 ? .marathonOperator :
            (peakHour.map { $0 >= 21 || $0 < 5 } == true) ? .nocturnalArchitect :
            (peakHour.map { (5..<9).contains($0) } == true) ? .dawnSynthesizer :
            hours >= 20 ? .daylightCraftsman : .steadyPilot

        let rating = classifyCacheGrade(totalInputTokens: totalInputTokens, totalCacheReadTokens: totalCacheReadTokens)
        return OperatorArchetype(kind: kind, peakWindowLabel: peakLabel, cacheGrade: rating.cacheGrade, cacheHitPercent: rating.cacheHitPercent)
    }
    private static func minutesOfDay(forBin bin: Int, binCount: Int) -> Int {
        ((Int((Double(bin) * 1440.0 / Double(max(1, binCount))).rounded()) % 1440) + 1440) % 1440
    }
    private static func formatHHMM(_ minutes: Int) -> String {
        let c = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", c / 60, c % 60)
    }
}
