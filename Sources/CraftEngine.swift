import AppKit
import Foundation
import SwiftUI

private struct CraftHapticsEnabledKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var craftHapticsEnabled: Bool {
        get { self[CraftHapticsEnabledKey.self] }
        set { self[CraftHapticsEnabledKey.self] = newValue }
    }
}

/// Force Touch cadence & synthesized PCM WAV acoustic chimes (backed by Core_CraftState).
@MainActor
final class CraftEngine {
    static let shared = CraftEngine()
    private static let sampleRate = 44_100.0

    private var hapticState = HapticCadenceState()
    private var pendingCadenceWork: DispatchWorkItem?
    private var triggerState = AcousticTriggerState()
    private var acousticState = AcousticEngineState()
    private var activeSounds: [NSSound] = []
    private var cachedWAVs: [AcousticCue: Data] = [:]
    private var teardownWork: DispatchWorkItem?

    private init() {}

    func tickDetent(enabled: Bool) { perform(.chronometerCrown, enabled: enabled) }
    func cancelPendingHapticCadence() { dispatchHaptic(.cancel) }
    func perform(_ cue: InstrumentHapticCue, enabled: Bool) {
        dispatchHaptic(.perform(cue: cue, enabled: enabled, now: ProcessInfo.processInfo.systemUptime))
    }

    private func dispatchHaptic(_ event: HapticCadenceEvent) {
        for effect in HapticCadenceMachine.reduce(&hapticState, event: event) {
            switch effect {
            case .trigger(let kind):
                let pat: NSHapticFeedbackManager.FeedbackPattern = kind == .alignment ? .alignment : (kind == .levelChange ? .levelChange : .generic)
                NSHapticFeedbackManager.defaultPerformer.perform(pat, performanceTime: .default)
            case .scheduleFollowUp(let gen, let pat, let delay):
                pendingCadenceWork.schedule(after: delay) { [weak self] in
                    self?.pendingCadenceWork = nil
                    self?.dispatchHaptic(.followUpFired(generation: gen, pattern: pat))
                }
            case .cancelFollowUp:
                pendingCadenceWork.cancelAndClear()
            }
        }
    }

    func resetAcousticBaseline() { triggerState.reset() }
    func teardownAudioEngine() { dispatchAcoustic(.disabled) }

    func handleSessionTransition(waitingIds: Set<String>, doneUnseenIds: Set<String>, hasCompletedInitialScan: Bool = true, enabled: Bool) {
        if let cue = triggerState.update(waitingIds: waitingIds, doneUnseenIds: doneUnseenIds, hasCompletedInitialScan: hasCompletedInitialScan), enabled {
            playCue(cue, enabled: true)
        }
    }

    func playCue(_ cue: AcousticCue, enabled: Bool) {
        guard enabled else { return }
        dispatchAcoustic(.play(cue: cue, bufferDuration: cue == .waitingPing ? 0.18 : 0.24, now: ProcessInfo.processInfo.systemUptime))
    }

    func shutdown() {
        cancelPendingHapticCadence()
        dispatchAcoustic(.terminate)
    }

    private func dispatchAcoustic(_ event: AcousticEngineEvent) {
        var playFailed = false
        for effect in AcousticEngineLifecycleMachine.reduce(&acousticState, event: event) {
            switch effect {
            case .cancelTeardown:
                teardownWork.cancelAndClear()
            case .ensureGraphAndPlay(let cue):
                if !playCueWAV(for: cue) { playFailed = true }
            case .scheduleTeardown(let gen, let delay):
                guard !playFailed else { continue }
                teardownWork.schedule(after: delay) { [weak self] in
                    self?.teardownWork = nil
                    self?.dispatchAcoustic(.teardownFired(generation: gen))
                }
            case .teardownGraph:
                teardownWork.cancelAndClear()
                activeSounds.forEach { $0.stop() }
                activeSounds.removeAll()
            }
        }
        if playFailed { dispatchAcoustic(.configurationChanged) }
    }

    private func playCueWAV(for cue: AcousticCue) -> Bool {
        let wav = cachedWAVs[cue] ?? {
            let d = Self.synthesizePCM16WAV(for: cue)
            if !d.isEmpty { cachedWAVs[cue] = d }
            return d
        }()
        guard !wav.isEmpty, let sound = NSSound(data: wav) else { return false }
        activeSounds.removeAll { !$0.isPlaying }
        guard sound.play() else { return false }
        activeSounds.append(sound)
        return true
    }

    private static func synthesizePCM16WAV(for cue: AcousticCue) -> Data {
        let dur = cue == .waitingPing ? 0.18 : 0.24
        let n = Int((dur * sampleRate).rounded())
        guard n > 1 else { return Data() }
        func ramp(_ x: Double, _ w: Double) -> Double { x < w ? 0.5 * (1.0 - cos(.pi * max(0.0, x) / w)) : 1.0 }

        let twoPi = 2.0 * Double.pi, sr = UInt32(sampleRate), dataBytes = UInt32(n * 2)
        var wav = Data(capacity: 44 + Int(dataBytes))
        func put<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        put(36 + dataBytes)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16))
        [UInt16(1), 1].forEach(put)
        [sr, sr * 2].forEach(put)
        [UInt16(2), 16].forEach(put)
        wav.append(contentsOf: "data".utf8)
        put(dataBytes)

        for i in 0..<n {
            var s = 0.0
            if i > 0 && i < n - 1 {
                let t = Double(i) / sampleRate, rem = dur - t
                if cue == .waitingPing {
                    let env = ramp(t, 0.0045) * exp(-t / 0.056) * ramp(rem, 0.014)
                    s = 0.08 * env * (0.72 * sin(twoPi * 440.0 * t) + 0.28 * sin(twoPi * 880.0 * t) * exp(-t / 0.036))
                } else {
                    let v1 = ramp(t, 0.005) * exp(-t / 0.078) * sin(twoPi * 523.25 * t)
                    let t2 = t - 0.018
                    let v2 = t2 > 0 ? ramp(t2, 0.005) * exp(-t2 / 0.085) * sin(twoPi * 659.25 * t2) : 0.0
                    s = 0.07 * ramp(rem, 0.018) * (0.56 * v1 + 0.44 * v2)
                }
            }
            put(Int16(((s.isFinite ? max(-1.0, min(1.0, s)) : 0.0) * 32767.0).rounded()))
        }
        return wav
    }
}
