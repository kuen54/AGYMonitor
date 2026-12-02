import Foundation
import Testing
@testable import AGYCore

@Suite("Core_Replay")
struct ReplayTests {

    // MARK: - Helpers

    private func baseEpoch() -> Double {
        // 2026-11-22T10:00:00Z
        AppDate.parseISO8601("2026-11-22T10:00:00Z")!.timeIntervalSince1970
    }

    // MARK: - 1. Enums & Value Types

    @Test("SessionTopologyKind badge codes and Codable round-trip cover all 5 topologies")
    func topologyBadgesAndCodable() throws {
        let expected: [(SessionTopologyKind, String)] = [
            (.swarm, "SWARM"),
            (.dynamicWorkflow, "WORKFLOW"),
            (.subagentTree, "SUBAGENT"),
            (.battle, "BATTLE"),
            (.solo, "SOLO"),
        ]
        #expect(SessionTopologyKind.allCases.count == 5)
        for (kind, badge) in expected {
            #expect(kind.badgeCode == badge)
            let data = try JSONEncoder().encode(kind)
            let decoded = try JSONDecoder().decode(SessionTopologyKind.self, from: data)
            #expect(decoded == kind)
        }
    }

    @Test("ReplaySegment durationSec clamps negative spans to zero")
    func segmentDurationClamp() {
        let normal = ReplaySegment(id: "s1", kind: .work, startSec: 10, endSec: 25, stepCount: 3)
        #expect(normal.durationSec == 15)

        let inverted = ReplaySegment(id: "s2", kind: .work, startSec: 30, endSec: 20, stepCount: 1)
        #expect(inverted.durationSec == 0)
    }

    // MARK: - 2. Parsers

    @Test("parseTranscriptSteps extracts steps, tokens, workflow descriptions, subagent targets, and skips sentinels")
    func parseTranscriptStepsComprehensive() {
        let jsonl = """
        {"step_index":0,"type":"USER_INPUT","status":"DONE","created_at":"0001-01-01T00:00:00Z"}
        not-valid-json
        {"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-22T10:00:15.123456789Z","model":"gemini-4-carbon-high","input_tokens":1000,"cache_read_tokens":5000,"cache_write_tokens":500,"output_tokens":250,"tool_calls":[{"name":"default_api:run_workflow","arguments":{"Description":"Build & verify shards"}},{"name":"invoke_subagent","args":{"Role":"qa-verifier"}}]}
        {"step_index":1,"type":"USER_INPUT","status":"DONE","created_at":"2026-11-22T18:00:05+08:00"}
        {"step_index":3,"type":"PLANNER_RESPONSE","status":"ERROR","created_at":"2026-11-22T10:00:30Z","model":"gemini-4-hydrogen-medium","input_tokens":800,"cache_read":200,"cache_write":100,"output_tokens":50,"tool_calls":[{"name":"invoke_subagent","arguments":"{\\"TypeName\\":\\"researcher\\"}"}]}
        """

        let steps = ReplayLogic.parseTranscriptSteps(jsonlText: jsonl)
        #expect(steps.count == 3)

        // Sorted chronologically: step 1 (10:00:05Z), step 2 (10:00:15.123Z), step 3 (10:00:30Z)
        #expect(steps[0].stepIndex == 1)
        #expect(steps[0].type == "USER_INPUT")
        #expect(steps[0].status == "DONE")

        #expect(steps[1].stepIndex == 2)
        #expect(steps[1].model == "gemini-4-carbon-high")
        #expect(steps[1].inputTokens == 1000)
        #expect(steps[1].cacheReadTokens == 5000)
        #expect(steps[1].cacheWriteTokens == 500)
        #expect(steps[1].outputTokens == 250)
        #expect(steps[1].toolNames == ["run_workflow", "invoke_subagent"])
        #expect(steps[1].workflowDescriptions == ["Build & verify shards"])
        #expect(steps[1].subagentTargets == ["qa-verifier"])

        #expect(steps[2].stepIndex == 3)
        #expect(steps[2].status == "ERROR")
        #expect(steps[2].cacheReadTokens == 200)
        #expect(steps[2].cacheWriteTokens == 100)
        #expect(steps[2].subagentTargets == ["researcher"])
    }

    @Test("parseSwarmBoard handles local yyyy-MM-dd HH:mm:ss, ISO-8601, and filters invalid timestamps")
    func parseSwarmBoardFormats() {
        let jsonl = """
        {"seq":2,"agent":"worker-a","text":"@coordinator [done] built parser","time":"2026-11-22 18:05:30"}
        {"seq":1,"agent":"coordinator","text":"@worker-a start core layer","time":"2026-11-22 18:00:00"}
        {"seq":3,"agent":"worker-b","text":"@all synced","time":"2026-11-22T10:10:00Z"}
        {"seq":4,"agent":"ghost","text":"sentinel","time":"0001-01-01 00:00:00"}
        {"seq":5,"agent":"ghost2","text":"bad calendar date","time":"2026-02-30 12:00:00"}
        {"seq":6,"agent":"","text":"missing agent","time":"2026-11-22 18:06:00"}
        bad json line
        """

        let events = ReplayLogic.parseSwarmBoard(jsonlText: jsonl)
        #expect(events.count == 3)

        // Verify local board timestamps differ by exact 330 seconds (5m30s)
        let e1 = events.first { $0.seq == 1 }!
        let e2 = events.first { $0.seq == 2 }!
        #expect(abs((e2.timestamp - e1.timestamp) - 330.0) < 0.001)
        #expect(e1.agent == "coordinator")
        #expect(e2.agent == "worker-a")
        #expect(events.contains { $0.seq == 3 && $0.agent == "worker-b" })
    }

    // MARK: - 3. Offline Cost Estimation

    @Test("estimateStepCostUSD matches standard list rates for all 7 ModelClass tiers")
    func costEstimationAllClasses() {
        // 1M of each token channel makes verification exact
        let million = 1_000_000
        #expect(abs(ReplayLogic.estimateStepCostUSD(modelClass: .carbon, inputTokens: million, cacheReadTokens: million, cacheWriteTokens: million, outputTokens: million) - (4.00 + 0.20 + 5.00 + 20.00)) < 1e-9)
        #expect(abs(ReplayLogic.estimateStepCostUSD(modelClass: .argon, inputTokens: million, cacheReadTokens: million, cacheWriteTokens: million, outputTokens: million) - (4.00 + 0.20 + 5.00 + 20.00)) < 1e-9)
        #expect(abs(ReplayLogic.estimateStepCostUSD(modelClass: .neon, inputTokens: million, cacheReadTokens: million, cacheWriteTokens: million, outputTokens: million) - (3.00 + 0.15 + 3.75 + 15.00)) < 1e-9)
        #expect(abs(ReplayLogic.estimateStepCostUSD(modelClass: .hydrogen, inputTokens: million, cacheReadTokens: million, cacheWriteTokens: million, outputTokens: million) - (1.50 + 0.075 + 1.875 + 7.50)) < 1e-9)
        #expect(abs(ReplayLogic.estimateStepCostUSD(modelClass: .flash, inputTokens: million, cacheReadTokens: million, cacheWriteTokens: million, outputTokens: million) - (1.50 + 0.15 + 1.875 + 7.50)) < 1e-9)
        #expect(abs(ReplayLogic.estimateStepCostUSD(modelClass: .claude, inputTokens: million, cacheReadTokens: million, cacheWriteTokens: million, outputTokens: million) - (3.00 + 0.30 + 3.75 + 15.00)) < 1e-9)
        #expect(abs(ReplayLogic.estimateStepCostUSD(modelClass: .other, inputTokens: million, cacheReadTokens: million, cacheWriteTokens: million, outputTokens: million) - (0.15 + 0.0375 + 0.1875 + 0.60)) < 1e-9)

        // Negative values clamp to 0
        #expect(ReplayLogic.estimateStepCostUSD(modelClass: .carbon, inputTokens: -500, cacheReadTokens: -100, cacheWriteTokens: -50, outputTokens: -10) == 0)
    }

    // MARK: - 4. Topology Classification Precedence

    @Test("classifyTopology enforces exact priority: battle > swarm > dynamicWorkflow > subagentTree > solo")
    func topologyClassificationPriority() {
        let t0 = baseEpoch()
        let wfStep = ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", toolNames: ["run_workflow"])
        let subStep = ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", toolNames: ["invoke_subagent"])
        let plainStep = ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", toolNames: ["read_file"])

        let board = [ReplayBoardInput(seq: 1, agent: "coordinator", text: "@w1 go", timestamp: t0)]
        let battleChild = ReplayChildInput(conversationId: "b1", name: "Branch A", roleLabel: "Model A", kind: .battleBranch, parentId: "root", depth: 1, steps: [plainStep])
        let swarmChild = ReplayChildInput(conversationId: "w1", name: "worker-1", roleLabel: "Worker", kind: .swarmWorker, parentId: "root", depth: 1, steps: [plainStep])
        let wfChild = ReplayChildInput(conversationId: "wf1", name: "stage-1", roleLabel: "Stage", kind: .workflowStage, parentId: "root", depth: 1, steps: [plainStep])
        let subChild = ReplayChildInput(conversationId: "sub1", name: "helper", roleLabel: "Subagent", kind: .subagent, parentId: "root", depth: 1, steps: [plainStep])

        // 1. battleId beats everything (even swarm + workflow + subagent)
        let battleMeta = ReplayMissionMeta(conversationId: "root", title: "T", workspaceLabel: "W", battleId: "battle-99", hasSwarmDir: true)
        #expect(ReplayLogic.classifyTopology(meta: battleMeta, rootSteps: [wfStep, subStep], children: [swarmChild], boardEvents: board) == .battle)

        // 1b. battleBranch child beats swarm
        let swarmMeta = ReplayMissionMeta(conversationId: "root", title: "T", workspaceLabel: "W", battleId: nil, hasSwarmDir: true)
        #expect(ReplayLogic.classifyTopology(meta: swarmMeta, rootSteps: [wfStep], children: [battleChild], boardEvents: board) == .battle)

        // 2. swarm beats dynamicWorkflow & subagentTree
        #expect(ReplayLogic.classifyTopology(meta: swarmMeta, rootSteps: [wfStep, subStep], children: [wfChild], boardEvents: []) == .swarm)
        let plainMeta = ReplayMissionMeta(conversationId: "root", title: "T", workspaceLabel: "W")
        #expect(ReplayLogic.classifyTopology(meta: plainMeta, rootSteps: [wfStep], children: [], boardEvents: board) == .swarm)
        #expect(ReplayLogic.classifyTopology(meta: plainMeta, rootSteps: [wfStep], children: [swarmChild], boardEvents: []) == .swarm)

        // 3. dynamicWorkflow beats subagentTree
        #expect(ReplayLogic.classifyTopology(meta: plainMeta, rootSteps: [wfStep, subStep], children: [subChild], boardEvents: []) == .dynamicWorkflow)
        #expect(ReplayLogic.classifyTopology(meta: plainMeta, rootSteps: [plainStep], children: [wfChild], boardEvents: []) == .dynamicWorkflow)

        // 4. subagentTree beats solo
        #expect(ReplayLogic.classifyTopology(meta: plainMeta, rootSteps: [subStep], children: [], boardEvents: []) == .subagentTree)
        #expect(ReplayLogic.classifyTopology(meta: plainMeta, rootSteps: [plainStep], children: [subChild], boardEvents: []) == .subagentTree)

        // 5. solo fallback
        #expect(ReplayLogic.classifyTopology(meta: plainMeta, rootSteps: [plainStep], children: [], boardEvents: []) == .solo)
    }

    // MARK: - 5. Timeline Building, Compression, Human Wait & Retry Loops

    @Test("buildTimeline compresses overnight >1800s gaps to 60s while preserving 60s..1800s human waits")
    func idleCompressionAndHumanWait() {
        let t0 = baseEpoch()
        let meta = ReplayMissionMeta(conversationId: "solo-1", title: "Long Session", workspaceLabel: "AGYMonitor")
        let steps: [ReplayRawStep] = [
            // Turn 1: 0s -> 20s
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "USER_INPUT", status: "DONE"),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 20, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 1000, outputTokens: 200),
            // Human Wait of 300s (5 minutes, preserved 1:1): 20s -> 320s
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 320, type: "USER_INPUT", status: "DONE"),
            ReplayRawStep(stepIndex: 3, timestamp: t0 + 340, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 1000, outputTokens: 200),
            // Overnight sleep of 7200s (2 hours > 1800s -> compressed to 60s!): 340s -> 400s
            ReplayRawStep(stepIndex: 4, timestamp: t0 + 340 + 7200, type: "USER_INPUT", status: "DONE"),
            ReplayRawStep(stepIndex: 5, timestamp: t0 + 340 + 7200 + 20, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 1000, outputTokens: 200),
        ]

        let timeline = ReplayLogic.buildTimeline(meta: meta, rootSteps: steps, children: [], boardEvents: [])
        #expect(timeline.topology == .solo)
        #expect(timeline.dateLabel == AppDate.dayKey(Date(timeIntervalSince1970: t0)))
        // Expected warped total duration: 20 + 300 + 20 + 60 + 20 = 420s (NOT 7560s)
        #expect(abs(timeline.totalDurationSec - 420.0) < 0.01)
        // Human wait is strictly the 300s pause (not the 7200s overnight sleep!)
        #expect(abs(timeline.humanWaitSec - 300.0) < 0.01)
        #expect(timeline.humanWaitPercent == 71) // 300 / 420 = 71.4%

        let root = timeline.tracks[0]
        let waitSegs = root.segments.filter { $0.kind == .humanWait }
        #expect(waitSegs.count == 1)
        #expect(abs(waitSegs[0].startSec - 20.0) < 0.01)
        #expect(abs(waitSegs[0].endSec - 320.0) < 0.01)
    }

    @Test("buildTimeline detects retry loops (>=2 errors within 180s), computes waste, and ignores isolated single error")
    func retryLoopDetectionAndCostWaste() {
        let t0 = baseEpoch()
        let meta = ReplayMissionMeta(conversationId: "retry-1", title: "Flaky Build", workspaceLabel: "AGYMonitor")
        let steps: [ReplayRawStep] = [
            // Normal work: $0.04 + $0.20 = $0.24
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 10_000, outputTokens: 10_000),
            // Retry loop: 3 errors within 120s (3 * ($0.04 + $0.20) = $0.72)
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 30, type: "PLANNER_RESPONSE", status: "ERROR", model: "gemini-4-carbon", inputTokens: 10_000, outputTokens: 10_000),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 80, type: "ERROR_MESSAGE", status: "ERROR", model: "gemini-4-carbon", inputTokens: 10_000, outputTokens: 10_000),
            ReplayRawStep(stepIndex: 3, timestamp: t0 + 130, type: "PLANNER_RESPONSE", status: "ERROR", model: "gemini-4-carbon", inputTokens: 10_000, outputTokens: 10_000),
            // Isolated single error 400s later (> 180s from previous error) -> NOT a retry loop!
            ReplayRawStep(stepIndex: 4, timestamp: t0 + 530, type: "PLANNER_RESPONSE", status: "ERROR", model: "gemini-4-carbon", inputTokens: 10_000, outputTokens: 10_000),
        ]

        let timeline = ReplayLogic.buildTimeline(meta: meta, rootSteps: steps, children: [], boardEvents: [])
        #expect(timeline.totalRetryLoops == 1)
        #expect(timeline.tracks.count == 1)

        let track = timeline.tracks[0]
        #expect(track.retryCount == 3)
        // Total cost = 5 * 0.24 = 1.20; retry waste = 3 * 0.24 = 0.72 -> 60%
        #expect(abs(timeline.totalCostUSD - 1.20) < 1e-6)
        #expect(abs(timeline.retryWasteUSD - 0.72) < 1e-6)
        #expect(timeline.retryWastePercent == 60)

        let retrySegs = track.segments.filter { $0.kind == .retryLoop }
        #expect(retrySegs.count == 1)
        #expect(retrySegs[0].errorCount == 3)
        #expect(abs(retrySegs[0].startSec - 30.0) < 0.01)
        #expect(abs(retrySegs[0].endSec - 130.0) < 0.01)
    }

    @Test("buildTimeline differentiates verify tracks (qa/verify/test/audit/review) and builds swarm board beams")
    func swarmWithVerifyTrackAndBoardBeams() {
        let t0 = baseEpoch()
        let meta = ReplayMissionMeta(conversationId: "coord-1", title: "Release Swarm", workspaceLabel: "AGYMonitor", hasSwarmDir: true)

        let rootSteps = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "USER_INPUT", status: "DONE"),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 10, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 2000, outputTokens: 500),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 120, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 2000, outputTokens: 500),
        ]
        let workerCore = ReplayChildInput(
            conversationId: "w-core",
            name: "replay-core",
            roleLabel: "Builder",
            kind: .swarmWorker,
            parentId: "coord-1",
            depth: 1,
            steps: [
                ReplayRawStep(stepIndex: 0, timestamp: t0 + 15, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-argon", inputTokens: 3000, outputTokens: 1000),
                ReplayRawStep(stepIndex: 1, timestamp: t0 + 60, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-argon", inputTokens: 3000, outputTokens: 1000),
            ]
        )
        let workerQA = ReplayChildInput(
            conversationId: "w-qa",
            name: "v19-polish-qa",
            roleLabel: "QA Verifier",
            kind: .swarmWorker,
            parentId: "coord-1",
            depth: 1,
            steps: [
                ReplayRawStep(stepIndex: 0, timestamp: t0 + 65, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-hydrogen", inputTokens: 1500, outputTokens: 400),
                ReplayRawStep(stepIndex: 1, timestamp: t0 + 110, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-hydrogen", inputTokens: 1500, outputTokens: 400),
            ]
        )
        let board = [
            ReplayBoardInput(seq: 1, agent: "coordinator", text: "@replay-core build core engine", timestamp: t0 + 12),
            ReplayBoardInput(seq: 2, agent: "replay-core", text: "@v19-polish-qa ready for QA", timestamp: t0 + 62),
            ReplayBoardInput(seq: 3, agent: "v19-polish-qa", text: "@all PASS all gates", timestamp: t0 + 112),
        ]

        let timeline = ReplayLogic.buildTimeline(meta: meta, rootSteps: rootSteps, children: [workerCore, workerQA], boardEvents: board)
        #expect(timeline.topology == .swarm)
        #expect(timeline.tracks.count == 3)

        let qaTrack = timeline.tracks.first { $0.id == "w-qa" }!
        #expect(qaTrack.modelClass == .hydrogen)
        #expect(qaTrack.segments.allSatisfy { $0.kind == .verify })

        let coreTrack = timeline.tracks.first { $0.id == "w-core" }!
        #expect(coreTrack.modelClass == .argon)
        #expect(coreTrack.segments.allSatisfy { $0.kind == .work })

        // Verify beams: 2 spawns + board seq 1 (coord->core) + seq 2 (core->qa) + seq 3 (@all -> coord & core) = 6
        let boardBeams = timeline.beams.filter { $0.kind == .boardPost }
        #expect(boardBeams.count == 4)
        #expect(boardBeams.contains { $0.fromTrackId == "coord-1" && $0.toTrackId == "w-core" })
        #expect(boardBeams.contains { $0.fromTrackId == "w-core" && $0.toTrackId == "w-qa" })
        #expect(boardBeams.filter { $0.fromTrackId == "w-qa" }.count == 2)
        #expect(timeline.beams.filter { $0.kind == .spawn }.count == 2)
    }

    @Test("buildTimeline synthesizes workflowStage tracks from run_workflow calls when no child workflow tracks exist")
    func syntheticWorkflowStages() {
        let t0 = baseEpoch()
        let meta = ReplayMissionMeta(conversationId: "wf-root", title: "Pipeline", workspaceLabel: "AGYMonitor")
        let rootSteps = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-neon", toolNames: ["run_workflow"], workflowDescriptions: ["Fan-out lint"]),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 40, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-neon", toolNames: ["run_workflow"], workflowDescriptions: ["Audit & verify"]),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 90, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-neon"),
        ]

        let timeline = ReplayLogic.buildTimeline(meta: meta, rootSteps: rootSteps, children: [], boardEvents: [])
        #expect(timeline.topology == .dynamicWorkflow)
        #expect(timeline.tracks.count == 3) // root + 2 synthesized stages

        let stages = timeline.tracks.filter { $0.kind == .workflowStage }
        #expect(stages.count == 2)
        #expect(stages[0].segments.first?.kind == .work)
        #expect(stages[1].segments.first?.kind == .verify) // "Audit & verify" triggers .verify!
        #expect(timeline.beams.filter { $0.kind == .workflowStage }.count == 2)
    }

    @Test("buildTimeline attaches explicit workflowStage children without duplicating synthetic tracks")
    func explicitWorkflowChildrenNoDuplication() {
        let t0 = baseEpoch()
        let meta = ReplayMissionMeta(conversationId: "wf-root", title: "Explicit WF", workspaceLabel: "AGYMonitor")
        let rootSteps = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", toolNames: ["run_workflow"], workflowDescriptions: ["Stage A"]),
        ]
        let child = ReplayChildInput(
            conversationId: "wf-c1",
            name: "stage-a",
            roleLabel: "Workflow Stage",
            kind: .workflowStage,
            parentId: "wf-root",
            depth: 1,
            steps: [ReplayRawStep(stepIndex: 0, timestamp: t0 + 5, type: "PLANNER_RESPONSE", status: "DONE")]
        )

        let timeline = ReplayLogic.buildTimeline(meta: meta, rootSteps: rootSteps, children: [child], boardEvents: [])
        #expect(timeline.topology == .dynamicWorkflow)
        #expect(timeline.tracks.count == 2)
        #expect(timeline.tracks.filter { $0.kind == .workflowStage }.count == 1)
    }

    @Test("buildTimeline handles multi-depth subagent tree and send_message beams")
    func subagentTreeWithSendMessage() {
        let t0 = baseEpoch()
        let meta = ReplayMissionMeta(conversationId: "root", title: "Subagent Tree", workspaceLabel: "AGYMonitor")
        let rootSteps = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", model: "claude-sonnet-4", toolNames: ["invoke_subagent"], subagentTargets: ["lead"]),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 50, type: "PLANNER_RESPONSE", status: "DONE", model: "claude-sonnet-4", toolNames: ["send_message"], subagentTargets: ["lead"]),
        ]
        let lead = ReplayChildInput(
            conversationId: "sub-lead",
            name: "lead",
            roleLabel: "Subagent Lead",
            kind: .subagent,
            parentId: "root",
            depth: 1,
            steps: [
                ReplayRawStep(stepIndex: 0, timestamp: t0 + 4, type: "PLANNER_RESPONSE", status: "DONE", model: "claude-sonnet-4", toolNames: ["invoke_subagent"], subagentTargets: ["leaf"]),
                ReplayRawStep(stepIndex: 1, timestamp: t0 + 60, type: "PLANNER_RESPONSE", status: "DONE", model: "claude-sonnet-4"),
            ]
        )
        let leaf = ReplayChildInput(
            conversationId: "sub-leaf",
            name: "leaf",
            roleLabel: "Leaf Investigator",
            kind: .subagent,
            parentId: "sub-lead",
            depth: 2,
            steps: [
                ReplayRawStep(stepIndex: 0, timestamp: t0 + 12, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-flash"),
                ReplayRawStep(stepIndex: 1, timestamp: t0 + 35, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-flash"),
            ]
        )

        let timeline = ReplayLogic.buildTimeline(meta: meta, rootSteps: rootSteps, children: [lead, leaf], boardEvents: [])
        #expect(timeline.topology == .subagentTree)
        #expect(timeline.tracks.count == 3)
        #expect(timeline.tracks.first { $0.id == "sub-leaf" }?.depth == 2)
        #expect(timeline.tracks.first { $0.id == "sub-leaf" }?.parentTrackId == "sub-lead")
        #expect(timeline.beams.contains { $0.kind == .subagentMessage && $0.fromTrackId == "root" && $0.toTrackId == "sub-lead" })
    }

    @Test("buildTimeline handles empty input gracefully")
    func emptyTimeline() {
        let meta = ReplayMissionMeta(conversationId: "empty", title: "Empty", workspaceLabel: "WS")
        let timeline = ReplayLogic.buildTimeline(meta: meta, rootSteps: [], children: [], boardEvents: [])
        #expect(timeline.tracks.isEmpty)
        #expect(timeline.beams.isEmpty)
        #expect(timeline.totalDurationSec == 0)
        #expect(ReplayLogic.radarLayout(timeline: timeline).isEmpty)
    }

    // MARK: - 6. Five-Topology Radar Layout Invariants

    @Test("radarLayout keeps all nodes within [0.14...0.86] and overlap-free even with 10+ tracks across all 5 topologies")
    func radarLayoutAllFiveTopologies() {
        let t0 = baseEpoch()

        func makeSteps(_ offset: Double, model: String = "gemini-4-carbon") -> [ReplayRawStep] {
            [
                ReplayRawStep(stepIndex: 0, timestamp: t0 + offset, type: "PLANNER_RESPONSE", status: "DONE", model: model, inputTokens: 1000, outputTokens: 200),
                ReplayRawStep(stepIndex: 1, timestamp: t0 + offset + 20, type: "PLANNER_RESPONSE", status: "DONE", model: model, inputTokens: 1000, outputTokens: 200),
            ]
        }

        // 1. Solo
        let soloTL = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "s", title: "Solo", workspaceLabel: "W"),
            rootSteps: makeSteps(0), children: [], boardEvents: []
        )
        let soloNodes = ReplayLogic.radarLayout(timeline: soloTL)
        #expect(soloNodes.count == 1)
        #expect(soloNodes[0].normX == 0.50 && soloNodes[0].normY == 0.50)

        // 2. Swarm with 10 workers (11 total tracks -> dual concentric ring)
        let swarmChildren = (1...10).map { i in
            ReplayChildInput(conversationId: "w\(i)", name: "worker-\(i)", roleLabel: "Worker", kind: .swarmWorker, parentId: "sw", depth: 1, steps: makeSteps(Double(i * 5)))
        }
        let swarmTL = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "sw", title: "Big Swarm", workspaceLabel: "W", hasSwarmDir: true),
            rootSteps: makeSteps(0), children: swarmChildren, boardEvents: []
        )
        verifyRadarNodes(ReplayLogic.radarLayout(timeline: swarmTL), expectedCount: 11, minSeparation: 0.08)

        // 3. Dynamic Workflow with 9 stages across 3 temporal waves
        let wfChildren = (0..<9).map { i in
            let waveOffset = Double((i / 3) * 30)
            return ReplayChildInput(conversationId: "wf\(i)", name: "stage-\(i)", roleLabel: "Stage", kind: .workflowStage, parentId: "wfr", depth: 1, steps: makeSteps(waveOffset + Double(i % 3)))
        }
        let wfTL = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "wfr", title: "WF", workspaceLabel: "W"),
            rootSteps: makeSteps(0), children: wfChildren, boardEvents: []
        )
        verifyRadarNodes(ReplayLogic.radarLayout(timeline: wfTL), expectedCount: 10, minSeparation: 0.08)

        // 4. Subagent Tree with 3 depths (1 + 3 + 6 = 10 tracks)
        var subChildren: [ReplayChildInput] = []
        for i in 1...3 {
            subChildren.append(ReplayChildInput(conversationId: "d1-\(i)", name: "mid-\(i)", roleLabel: "Mid", kind: .subagent, parentId: "st", depth: 1, steps: makeSteps(Double(i * 4))))
            for j in 1...2 {
                subChildren.append(ReplayChildInput(conversationId: "d2-\(i)-\(j)", name: "leaf-\(i)-\(j)", roleLabel: "Leaf", kind: .subagent, parentId: "d1-\(i)", depth: 2, steps: makeSteps(Double(i * 4 + j * 2))))
            }
        }
        let subTL = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "st", title: "SubTree", workspaceLabel: "W"),
            rootSteps: makeSteps(0), children: subChildren, boardEvents: []
        )
        verifyRadarNodes(ReplayLogic.radarLayout(timeline: subTL), expectedCount: 10, minSeparation: 0.08)

        // 5. Battle with 2 head-to-head branches AND 8 multi-model branches
        let battle2 = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "bt2", title: "Duel", workspaceLabel: "W", battleId: "b-2"),
            rootSteps: makeSteps(0),
            children: [
                ReplayChildInput(conversationId: "br-a", name: "Carbon", roleLabel: "Branch A", kind: .battleBranch, parentId: "bt2", depth: 1, steps: makeSteps(2, model: "gemini-4-carbon")),
                ReplayChildInput(conversationId: "br-b", name: "Claude", roleLabel: "Branch B", kind: .battleBranch, parentId: "bt2", depth: 1, steps: makeSteps(2, model: "claude-opus-4")),
            ],
            boardEvents: []
        )
        let b2Nodes = ReplayLogic.radarLayout(timeline: battle2)
        verifyRadarNodes(b2Nodes, expectedCount: 3, minSeparation: 0.20)
        // Left vs right symmetry around 0.50
        let leftBranch = b2Nodes.first { $0.id == "br-a" }!
        let rightBranch = b2Nodes.first { $0.id == "br-b" }!
        #expect(abs((leftBranch.normX + rightBranch.normX) - 1.0) < 1e-6)

        let battle8Children = (1...8).map { i in
            ReplayChildInput(conversationId: "br-\(i)", name: "Model \(i)", roleLabel: "Branch", kind: .battleBranch, parentId: "bt8", depth: 1, steps: makeSteps(Double(i)))
        }
        let battle8 = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "bt8", title: "Arena 8", workspaceLabel: "W", battleId: "b-8"),
            rootSteps: makeSteps(0), children: battle8Children, boardEvents: []
        )
        verifyRadarNodes(ReplayLogic.radarLayout(timeline: battle8), expectedCount: 9, minSeparation: 0.08)
    }

    private func verifyRadarNodes(_ nodes: [ReplayRadarNode], expectedCount: Int, minSeparation: Double) {
        #expect(nodes.count == expectedCount)
        for n in nodes {
            #expect(n.normX >= 0.14 && n.normX <= 0.86)
            #expect(n.normY >= 0.14 && n.normY <= 0.86)
        }
        for i in 0..<nodes.count {
            for j in (i + 1)..<nodes.count {
                let d = hypot(nodes[i].normX - nodes[j].normX, nodes[i].normY - nodes[j].normY)
                #expect(d >= minSeparation, "Nodes \(nodes[i].id) and \(nodes[j].id) overlapped (dist=\(d))")
            }
        }
    }

    // MARK: - 7. Playhead Frame Evaluation

    @Test("evaluateFrame computes live track states, traveling beam progress, activeFault, and sweepAngleDeg")
    func evaluateFrameStatesBeamsAndFaults() {
        let rootTrack = ReplayTrack(
            id: "root",
            name: "coordinator",
            roleLabel: "Coordinator",
            kind: .root,
            parentTrackId: nil,
            depth: 0,
            modelClass: .carbon,
            segments: [
                ReplaySegment(id: "r0", kind: .work, startSec: 0, endSec: 30, stepCount: 2),
                ReplaySegment(id: "r1", kind: .humanWait, startSec: 30, endSec: 80, stepCount: 0),
                ReplaySegment(id: "r2", kind: .work, startSec: 80, endSec: 100, stepCount: 2),
            ],
            totalTokens: 1000,
            outputTokens: 200,
            estimatedCostUSD: 0.20,
            retryCount: 0,
            retryWasteUSD: 0
        )
        let qaTrack = ReplayTrack(
            id: "qa",
            name: "qa-verifier",
            roleLabel: "QA",
            kind: .swarmWorker,
            parentTrackId: "root",
            depth: 1,
            modelClass: .hydrogen,
            segments: [
                ReplaySegment(id: "q0", kind: .retryLoop, startSec: 40, endSec: 60, stepCount: 3, errorCount: 3, estimatedCostUSD: 0.45),
                ReplaySegment(id: "q1", kind: .verify, startSec: 65, endSec: 85, stepCount: 2),
            ],
            totalTokens: 2000,
            outputTokens: 400,
            estimatedCostUSD: 0.60,
            retryCount: 3,
            retryWasteUSD: 0.45
        )
        let beam = ReplayBeamEvent(
            id: "b1",
            timestampSec: 50,
            fromTrackId: "root",
            toTrackId: "qa",
            kind: .boardPost,
            summary: "@qa-verifier check failure"
        )
        let timeline = ReplayTimeline(
            id: "root",
            title: "Test",
            workspaceLabel: "W",
            topology: .swarm,
            dateLabel: "2026-11-22",
            totalDurationSec: 100,
            tracks: [rootTrack, qaTrack],
            beams: [beam],
            totalCostUSD: 0.80,
            totalTokens: 3000,
            retryWasteUSD: 0.45,
            retryWastePercent: 56,
            humanWaitSec: 50,
            humanWaitPercent: 50,
            totalRetryLoops: 1
        )

        // Frame at t = 10s (progress 0.10): root working, qa idle, no fault, no beam
        let f10 = ReplayLogic.evaluateFrame(timeline: timeline, progress: 0.10)
        #expect(f10.trackStates["root"] == .working)
        #expect(f10.trackStates["qa"] == .idle)
        #expect(f10.activeFault == nil)
        #expect(f10.activeBeams.isEmpty)
        #expect(abs(f10.sweepAngleDeg - 72.0) < 1e-6)

        // Frame at t = 52s (progress 0.52): root waiting, qa retrying, fault active,
        // beam mid-flight (playback-normalized window = max(2.0, 100 * 0.95 / 20) = 4.75 -> progress = 2 / 4.75)
        let f52 = ReplayLogic.evaluateFrame(timeline: timeline, progress: 0.52)
        #expect(f52.trackStates["root"] == .waiting)
        #expect(f52.trackStates["qa"] == .retrying)
        #expect(f52.activeFault == ReplayFaultCallout(trackId: "qa", trackName: "qa-verifier", retryCount: 3, wasteUSD: 0.45))
        #expect(f52.activeBeams.count == 1)
        #expect(abs(f52.activeBeams[0].progress - (2.0 / 4.75)) < 1e-6)

        // Frame at t = 75s (progress 0.75): qa in verify state, fault cleared
        let f75 = ReplayLogic.evaluateFrame(timeline: timeline, progress: 0.75)
        #expect(f75.trackStates["qa"] == .verify)
        #expect(f75.activeFault == nil)
        #expect(f75.activeBeams.isEmpty)

        // Frame at t = 95s (progress 0.95): root working, qa done
        let f95 = ReplayLogic.evaluateFrame(timeline: timeline, progress: 0.95)
        #expect(f95.trackStates["root"] == .working)
        #expect(f95.trackStates["qa"] == .done)

        // Out-of-bounds / NaN progress clamps cleanly
        let fNaN = ReplayLogic.evaluateFrame(timeline: timeline, progress: .nan)
        #expect(fNaN.progress == 0.0)
        let fOver = ReplayLogic.evaluateFrame(timeline: timeline, progress: 2.5)
        #expect(fOver.progress == 1.0)
    }

    @Test("evaluateFrame normalizes beam windows to ~0.95s of 1x playback and supports independent radar sweep")
    func playbackNormalizedBeamWindowAndIndependentSweep() {
        // 5-hour session (18,000s) -> effectivePlaybackDurationSec = 20s -> beamWindow = 855s (= 0.95s of 1x playback)
        let fiveHours = 18_000.0
        let expectedWindow = ReplayLogic.beamWindowSec(timelineDurationSec: fiveHours)
        #expect(abs(expectedWindow - 855.0) < 1e-9)

        let beam = ReplayBeamEvent(
            id: "b-5h",
            timestampSec: 5000.0,
            fromTrackId: "root",
            toTrackId: "w1",
            kind: .boardPost,
            summary: "@w1 sync"
        )
        let longTL = ReplayTimeline(
            id: "long", title: "5h Swarm", workspaceLabel: "W", topology: .swarm, dateLabel: "2026-11-22",
            totalDurationSec: fiveHours, tracks: [], beams: [beam],
            totalCostUSD: 10.0, totalTokens: 1_000_000, retryWasteUSD: 0, retryWastePercent: 0,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0
        )

        // Halfway through the 855s beam window (t = 5427.5s) -> active beam progress == 0.5
        let midProgress = (5000.0 + expectedWindow * 0.5) / fiveHours
        let midFrame = ReplayLogic.evaluateFrame(timeline: longTL, progress: midProgress)
        #expect(midFrame.activeBeams.count == 1)
        #expect(abs(midFrame.activeBeams[0].progress - 0.5) < 1e-6)

        // Short 30s session -> 30 * (0.95 / 20) = 1.425 -> clamped to floor 2.0s
        #expect(abs(ReplayLogic.beamWindowSec(timelineDurationSec: 30.0) - 2.0) < 1e-9)
        // Mini 12s session -> baseDur = 12 -> 12 * (0.95 / 12) = 0.95 -> clamped to floor 2.0s
        #expect(abs(ReplayLogic.beamWindowSec(timelineDurationSec: 12.0) - 2.0) < 1e-9)

        // Independent radar sweep phase overrides deterministic fallback and normalizes to [0, 360)
        #expect(abs(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.25, sweepPhaseDeg: nil).sweepAngleDeg - 180.0) < 1e-9)
        #expect(abs(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.50, sweepPhaseDeg: nil).sweepAngleDeg - 0.0) < 1e-9)
        #expect(abs(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.75, sweepPhaseDeg: nil).sweepAngleDeg - 180.0) < 1e-9)
        #expect(abs(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.10, sweepPhaseDeg: 123.5).sweepAngleDeg - 123.5) < 1e-9)
        #expect(abs(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.10, sweepPhaseDeg: 405.0).sweepAngleDeg - 45.0) < 1e-9)
        #expect(abs(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.10, sweepPhaseDeg: -45.0).sweepAngleDeg - 315.0) < 1e-9)
        #expect(abs(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.10, sweepPhaseDeg: 360.0).sweepAngleDeg - 0.0) < 1e-9)
        #expect(ReplayLogic.evaluateFrame(timeline: longTL, progress: 0.10, sweepPhaseDeg: .nan).sweepAngleDeg == 0.0)
    }

    // MARK: - 8. Clock Formatter

    @Test("formatClock formats MM:SS under an hour and H:MM:SS for an hour or more")
    func formatClockEdgeCases() {
        #expect(ReplayLogic.formatClock(-5) == "00:00")
        #expect(ReplayLogic.formatClock(.nan) == "00:00")
        #expect(ReplayLogic.formatClock(0) == "00:00")
        #expect(ReplayLogic.formatClock(9.9) == "00:09")
        #expect(ReplayLogic.formatClock(65) == "01:05")
        #expect(ReplayLogic.formatClock(3599) == "59:59")
        #expect(ReplayLogic.formatClock(3600) == "1:00:00")
        #expect(ReplayLogic.formatClock(3661) == "1:01:01")
        #expect(ReplayLogic.formatClock(36_005) == "10:00:05")
    }

    // MARK: - 9. Adaptive Pacing, Smart Idle Skip, Key Event Stepping & Playback State Machine

    @Test("Adaptive target-duration pacing scales long timelines to 20s and preserves short sessions 1:1")
    func adaptiveTargetDurationPacing() {
        #expect(ReplayLogic.targetBasePlaybackSec == 20.0)
        #expect(ReplaySpeed.allCases == [.x0_5, .x1, .x2, .x4])
        #expect(ReplaySpeed.x0_5.label == "0.5x")
        #expect(ReplaySpeed.x1.label == "1x")
        #expect(ReplaySpeed.x2.label == "2x")
        #expect(ReplaySpeed.x4.label == "4x")

        // Short & degenerate durations
        #expect(ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: -10.0) == 1.0)
        #expect(ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: 0.0) == 1.0)
        #expect(ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: .nan) == 1.0)
        #expect(ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: 12.0) == 12.0)
        #expect(ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: 20.0) == 20.0)
        // 40m & 5h timelines both normalize to 20s at 1x
        #expect(ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: 2400.0) == 20.0)
        #expect(ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: 18_000.0) == 20.0)

        // Real-time multipliers
        #expect(abs(ReplayLogic.effectiveRealTimeMultiplier(timelineDurationSec: 3600.0, speed: .x1) - 180.0) < 1e-9)
        #expect(abs(ReplayLogic.effectiveRealTimeMultiplier(timelineDurationSec: 3600.0, speed: .x2) - 360.0) < 1e-9)
        #expect(abs(ReplayLogic.effectiveRealTimeMultiplier(timelineDurationSec: 3600.0, speed: .x0_5) - 90.0) < 1e-9)
        #expect(abs(ReplayLogic.effectiveRealTimeMultiplier(timelineDurationSec: 12.0, speed: .x1) - 1.0) < 1e-9)
        #expect(abs(ReplayLogic.effectiveRealTimeMultiplier(timelineDurationSec: 12.0, speed: .x4) - 4.0) < 1e-9)
        #expect(ReplayLogic.effectiveRealTimeMultiplier(timelineDurationSec: 0.0, speed: .x1) == 0.0)
        #expect(ReplayLogic.effectiveRealTimeMultiplier(timelineDurationSec: .nan, speed: .x1) == 0.0)
    }

    @Test("ReplayPlaybackState transitions, speed cycling, adaptive step, scrubbing, and auto-pause at 1.0")
    func playbackStateMachine() {
        var state = ReplayPlaybackState()
        #expect(state.progress == 0.0)
        #expect(state.isPlaying == false)
        #expect(state.speed == .x1)
        #expect(state.isSkippingIdle == false)

        // Stepping while paused is a no-op
        state.step(deltaWallSec: 1.0, timelineDurationSec: 100.0)
        #expect(state.progress == 0.0)

        // Toggle play & step at 1x on 100s timeline (effective baseDur = 20s -> 1s wall = +0.05)
        state.togglePlay()
        #expect(state.isPlaying == true)
        state.step(deltaWallSec: 1.0, timelineDurationSec: 100.0)
        #expect(abs(state.progress - 0.05) < 1e-9)

        // Cycle speeds: x1 -> x2 -> x4 -> x0_5 -> x1
        state.cycleSpeed()
        #expect(state.speed == .x2)
        state.step(deltaWallSec: 1.0, timelineDurationSec: 100.0)
        #expect(abs(state.progress - 0.15) < 1e-9)

        state.cycleSpeed()
        #expect(state.speed == .x4)
        state.step(deltaWallSec: 1.0, timelineDurationSec: 100.0)
        #expect(abs(state.progress - 0.35) < 1e-9)

        state.cycleSpeed()
        #expect(state.speed == .x0_5)
        state.step(deltaWallSec: 2.0, timelineDurationSec: 100.0)
        #expect(abs(state.progress - 0.40) < 1e-9)

        state.cycleSpeed()
        #expect(state.speed == .x1)

        // Mini 12s session plays 1:1 (6s wall = +0.50 -> 0.90)
        state.step(deltaWallSec: 6.0, timelineDurationSec: 12.0)
        #expect(abs(state.progress - 0.90) < 1e-9)

        // Auto-pauses cleanly at 1.0
        state.step(deltaWallSec: 5.0, timelineDurationSec: 100.0)
        #expect(state.progress == 1.0)
        #expect(state.isPlaying == false)
        #expect(state.isSkippingIdle == false)

        // Toggling play when already at 1.0 restarts from 0.0 and plays
        state.togglePlay()
        #expect(state.progress == 0.0)
        #expect(state.isPlaying == true)

        // Pause & scrub clamping clear isSkippingIdle
        state.isSkippingIdle = true
        state.pause()
        #expect(state.isPlaying == false)
        #expect(state.isSkippingIdle == false)

        state.isSkippingIdle = true
        state.scrub(to: 0.75)
        #expect(state.progress == 0.75)
        #expect(state.isSkippingIdle == false)
        state.scrub(to: -0.5)
        #expect(state.progress == 0.0)
        state.togglePlay()
        state.scrub(to: 1.5)
        #expect(state.progress == 1.0)
        #expect(state.isPlaying == false)

        // jumpToStart & reset clear isSkippingIdle
        state.isSkippingIdle = true
        state.jumpToStart()
        #expect(state.progress == 0.0)
        #expect(state.isSkippingIdle == false)

        state.togglePlay()
        state.isSkippingIdle = true
        state.reset(initialProgress: 0.42)
        #expect(state.progress == 0.42)
        #expect(state.isPlaying == false)
        #expect(state.isSkippingIdle == false)
    }

    @Test("Smart Skip Idle detects pure dead air, accelerates 3.2x, and clamps cleanly onto next non-idle boundary")
    func smartSkipIdleAndBoundaryClamping() {
        let rootTrack = ReplayTrack(
            id: "root", name: "coordinator", roleLabel: "Coordinator", kind: .root,
            parentTrackId: nil, depth: 0, modelClass: .carbon,
            segments: [
                ReplaySegment(id: "r0", kind: .work, startSec: 0, endSec: 20, stepCount: 2),
                ReplaySegment(id: "r1", kind: .humanWait, startSec: 20, endSec: 60, stepCount: 0),
                ReplaySegment(id: "r2", kind: .work, startSec: 80, endSec: 100, stepCount: 2),
            ],
            totalTokens: 1000, outputTokens: 200, estimatedCostUSD: 0.2, retryCount: 0, retryWasteUSD: 0
        )
        let workerTrack = ReplayTrack(
            id: "w1", name: "qa-worker", roleLabel: "QA", kind: .swarmWorker,
            parentTrackId: "root", depth: 1, modelClass: .hydrogen,
            segments: [
                ReplaySegment(id: "w0", kind: .retryLoop, startSec: 60, endSec: 75, stepCount: 3, errorCount: 3, estimatedCostUSD: 0.3),
                ReplaySegment(id: "w1", kind: .verify, startSec: 85, endSec: 95, stepCount: 2),
            ],
            totalTokens: 800, outputTokens: 150, estimatedCostUSD: 0.4, retryCount: 3, retryWasteUSD: 0.3
        )
        let midWaitBeam = ReplayBeamEvent(
            id: "b-wait", timestampSec: 40, fromTrackId: "root", toTrackId: "w1",
            kind: .boardPost, summary: "@qa-worker wake up"
        )
        let tl = ReplayTimeline(
            id: "root", title: "Smart Skip Test", workspaceLabel: "W", topology: .swarm,
            dateLabel: "2026-11-22", totalDurationSec: 100,
            tracks: [rootTrack, workerTrack], beams: [midWaitBeam],
            totalCostUSD: 0.6, totalTokens: 1800, retryWasteUSD: 0.3, retryWastePercent: 50,
            humanWaitSec: 40, humanWaitPercent: 40, totalRetryLoops: 1
        )

        // isIdleDeadAir truth table across every segment kind + active beam window (4.75s)
        #expect(ReplayLogic.isIdleDeadAir(timeline: tl, progress: 0.10) == false) // .work
        #expect(ReplayLogic.isIdleDeadAir(timeline: tl, progress: 0.30) == true)  // pure .humanWait
        #expect(ReplayLogic.isIdleDeadAir(timeline: tl, progress: 0.42) == false) // .humanWait but beam active [40..44.75]
        #expect(ReplayLogic.isIdleDeadAir(timeline: tl, progress: 0.50) == true)  // pure .humanWait after beam
        #expect(ReplayLogic.isIdleDeadAir(timeline: tl, progress: 0.65) == false) // .retryLoop
        #expect(ReplayLogic.isIdleDeadAir(timeline: tl, progress: 0.77) == true)  // empty dead air [75..80]
        #expect(ReplayLogic.isIdleDeadAir(timeline: tl, progress: 0.90) == false) // .work + .verify

        // 1. Inside .work -> normal 1x pacing (baseDur = 20s -> 1s wall = +0.05)
        var state = ReplayPlaybackState(progress: 0.05, isPlaying: true, speed: .x1)
        state.step(deltaWallSec: 1.0, timeline: tl, smartSkipIdle: true)
        #expect(abs(state.progress - 0.10) < 1e-9)
        #expect(state.isSkippingIdle == false)

        // 2. Inside pure .humanWait -> 3.2x acceleration (0.5s wall -> 0.025 * 3.2 = +0.08)
        state.scrub(to: 0.25)
        state.step(deltaWallSec: 0.5, timeline: tl, smartSkipIdle: true)
        #expect(abs(state.progress - 0.33) < 1e-9)
        #expect(state.isSkippingIdle == true)

        // 3. Approaching beam at t=40 (p=0.40): big 1s step (+0.16 raw) clamps cleanly onto 0.40!
        state.scrub(to: 0.38)
        state.step(deltaWallSec: 1.0, timeline: tl, smartSkipIdle: true)
        #expect(abs(state.progress - 0.40) < 1e-9)
        #expect(state.isSkippingIdle == true)
        // Next tick lands inside active beam window -> resumes normal 1x pacing!
        state.step(deltaWallSec: 0.2, timeline: tl, smartSkipIdle: true)
        #expect(abs(state.progress - 0.41) < 1e-9)
        #expect(state.isSkippingIdle == false)

        // 4. Approaching .retryLoop at t=60 (p=0.60): clamps cleanly onto retry boundary!
        state.scrub(to: 0.55)
        state.step(deltaWallSec: 1.0, timeline: tl, smartSkipIdle: true)
        #expect(abs(state.progress - 0.60) < 1e-9)
        // Next tick inside .retryLoop resumes normal 1x pacing!
        state.step(deltaWallSec: 1.0, timeline: tl, smartSkipIdle: true)
        #expect(abs(state.progress - 0.65) < 1e-9)
        #expect(state.isSkippingIdle == false)

        // 5. smartSkipIdle = false disables idle acceleration
        state.scrub(to: 0.25)
        state.step(deltaWallSec: 1.0, timeline: tl, smartSkipIdle: false)
        #expect(abs(state.progress - 0.30) < 1e-9)
        #expect(state.isSkippingIdle == false)
    }

    @Test("keyEvents extracts prioritized, deduplicated moments and stepToNext/PreviousEvent navigates cleanly")
    func keyEventsAndStepping() {
        let rootTrack = ReplayTrack(
            id: "root", name: "coordinator", roleLabel: "Coordinator", kind: .root,
            parentTrackId: nil, depth: 0, modelClass: .carbon,
            segments: [
                ReplaySegment(id: "r0", kind: .work, startSec: 0, endSec: 35, stepCount: 2),
                ReplaySegment(id: "r1", kind: .retryLoop, startSec: 40, endSec: 52, stepCount: 3, errorCount: 3, estimatedCostUSD: 0.5, label: "3x retry loop"),
            ],
            totalTokens: 1000, outputTokens: 200, estimatedCostUSD: 0.7, retryCount: 3, retryWasteUSD: 0.5
        )
        let workerA = ReplayTrack(
            id: "w-a", name: "core-builder", roleLabel: "Worker", kind: .swarmWorker,
            parentTrackId: "root", depth: 1, modelClass: .argon,
            segments: [ReplaySegment(id: "wa0", kind: .work, startSec: 15, endSec: 35, stepCount: 2)],
            totalTokens: 500, outputTokens: 100, estimatedCostUSD: 0.1, retryCount: 0, retryWasteUSD: 0
        )
        // Worker B starts at t=41 (within 0.02 of retryLoop at 0.40) -> deduplicated in favor of .retryStart
        let workerB = ReplayTrack(
            id: "w-b", name: "near-retry", roleLabel: "Worker", kind: .swarmWorker,
            parentTrackId: "root", depth: 1, modelClass: .hydrogen,
            segments: [ReplaySegment(id: "wb0", kind: .work, startSec: 41, endSec: 55, stepCount: 1)],
            totalTokens: 200, outputTokens: 40, estimatedCostUSD: 0.05, retryCount: 0, retryWasteUSD: 0
        )
        let stageTrack = ReplayTrack(
            id: "wf-1", name: "QA Wave", roleLabel: "Stage", kind: .workflowStage,
            parentTrackId: "root", depth: 1, modelClass: .neon,
            segments: [ReplaySegment(id: "wf0", kind: .verify, startSec: 65, endSec: 80, stepCount: 2)],
            totalTokens: 300, outputTokens: 60, estimatedCostUSD: 0.08, retryCount: 0, retryWasteUSD: 0
        )
        let beams = [
            // At t=15: within 0.02 of workerA spawn -> deduplicated
            ReplayBeamEvent(id: "b0", timestampSec: 15, fromTrackId: "root", toTrackId: "w-a", kind: .spawn, summary: "Spawn core-builder"),
            // At t=25: kept
            ReplayBeamEvent(id: "b1", timestampSec: 25, fromTrackId: "root", toTrackId: "w-a", kind: .boardPost, summary: "@core-builder spec"),
            // At t=26.5: only 0.015 after b1 (< 0.03) -> deduplicated
            ReplayBeamEvent(id: "b2", timestampSec: 26.5, fromTrackId: "w-a", toTrackId: "root", kind: .boardPost, summary: "ack"),
            // At t=29: 0.04 after b1 (>= 0.03) -> kept
            ReplayBeamEvent(id: "b3", timestampSec: 29, fromTrackId: "w-a", toTrackId: "root", kind: .boardPost, summary: "@coordinator update"),
            // At t=66: within 0.02 of workflowWave at 0.65 -> deduplicated
            ReplayBeamEvent(id: "b4", timestampSec: 66, fromTrackId: "root", toTrackId: "wf-1", kind: .workflowStage, summary: "Dispatch QA"),
            // At t=85: kept
            ReplayBeamEvent(id: "b5", timestampSec: 85, fromTrackId: "wf-1", toTrackId: "root", kind: .boardPost, summary: "@coordinator PASS"),
        ]
        let tl = ReplayTimeline(
            id: "root", title: "Key Events", workspaceLabel: "W", topology: .swarm,
            dateLabel: "2026-11-22", totalDurationSec: 100,
            tracks: [rootTrack, workerA, workerB, stageTrack], beams: beams,
            totalCostUSD: 0.93, totalTokens: 2000, retryWasteUSD: 0.5, retryWastePercent: 54,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 1
        )

        let events = ReplayLogic.keyEvents(for: tl)
        #expect(events.count == 6)
        #expect(events.map(\.kind) == [.workerSpawn, .beamBurst, .beamBurst, .retryStart, .workflowWave, .beamBurst])
        #expect(abs(events[0].progress - 0.15) < 1e-9)
        #expect(abs(events[1].progress - 0.25) < 1e-9)
        #expect(abs(events[2].progress - 0.29) < 1e-9)
        #expect(abs(events[3].progress - 0.40) < 1e-9)
        #expect(abs(events[4].progress - 0.65) < 1e-9)
        #expect(abs(events[5].progress - 0.85) < 1e-9)

        // Forward stepping from 0.0 walks every event, clears isSkippingIdle, then reaches 1.0 and pauses
        var state = ReplayPlaybackState(progress: 0.0, isPlaying: true, speed: .x1, isSkippingIdle: true)
        for expected in events {
            let jumped = state.stepToNextEvent(in: tl)
            #expect(jumped == expected)
            #expect(abs(state.progress - expected.progress) < 1e-9)
            #expect(state.isSkippingIdle == false)
            #expect(state.isPlaying == true)
        }
        let endJump = state.stepToNextEvent(in: tl)
        #expect(endJump == nil)
        #expect(state.progress == 1.0)
        #expect(state.isPlaying == false)

        // Backward stepping from 1.0 walks back in reverse order, then jumps to 0.0
        for expected in events.reversed() {
            state.isSkippingIdle = true
            let jumped = state.stepToPreviousEvent(in: tl)
            #expect(jumped == expected)
            #expect(abs(state.progress - expected.progress) < 1e-9)
            #expect(state.isSkippingIdle == false)
        }
        let startJump = state.stepToPreviousEvent(in: tl)
        #expect(startJump == nil)
        #expect(state.progress == 0.0)
    }

    @Test("ReplayPlaybackState.suggestedInitialProgress focuses first retry loop or beam")
    func suggestedInitialProgressHelper() {
        let retryTrack = ReplayTrack(
            id: "t1", name: "w1", roleLabel: "W", kind: .root, parentTrackId: nil, depth: 0,
            modelClass: .carbon,
            segments: [
                ReplaySegment(id: "s0", kind: .work, startSec: 0, endSec: 20, stepCount: 1),
                ReplaySegment(id: "s1", kind: .retryLoop, startSec: 40, endSec: 60, stepCount: 2, errorCount: 2, estimatedCostUSD: 0.5),
            ],
            totalTokens: 100, outputTokens: 20, estimatedCostUSD: 0.5, retryCount: 2, retryWasteUSD: 0.5
        )
        let tl = ReplayTimeline(
            id: "t1", title: "T", workspaceLabel: "W", topology: .solo, dateLabel: "2026-11-22",
            totalDurationSec: 100, tracks: [retryTrack], beams: [],
            totalCostUSD: 0.5, totalTokens: 100, retryWasteUSD: 0.5, retryWastePercent: 100,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 1
        )
        #expect(abs(ReplayPlaybackState.suggestedInitialProgress(for: tl) - 0.50) < 1e-6)
    }

    // MARK: - 10. ReplayStoreMachine (Anti-Split-Brain & Generation Invariants)

    private func makeMissionSummary(id: String, title: String = "Mission") -> ReplayMissionSummary {
        ReplayMissionSummary(
            id: id,
            title: title,
            workspaceLabel: "AGYMonitor",
            topology: .swarm,
            startedAt: 1_700_000_000,
            lastActiveAt: 1_700_000_100,
            durationSec: 100,
            trackCount: 2,
            stepCount: 10,
            isLive: false
        )
    }

    private func makeSimpleTimeline(id: String, durationSec: Double = 100) -> ReplayTimeline {
        let rootTrack = ReplayTrack(
            id: "\(id)-root", name: "coordinator", roleLabel: "Coordinator", kind: .root,
            parentTrackId: nil, depth: 0, modelClass: .carbon,
            segments: [
                ReplaySegment(id: "\(id)-s0", kind: .work, startSec: 0, endSec: 25, stepCount: 2),
                ReplaySegment(id: "\(id)-s1", kind: .humanWait, startSec: 25, endSec: 50, stepCount: 0),
                ReplaySegment(id: "\(id)-s2", kind: .retryLoop, startSec: 50, endSec: 70, stepCount: 3, errorCount: 3, estimatedCostUSD: 0.4),
                ReplaySegment(id: "\(id)-s3", kind: .work, startSec: 70, endSec: max(70, durationSec), stepCount: 2),
            ],
            totalTokens: 1000, outputTokens: 200, estimatedCostUSD: 0.6, retryCount: 3, retryWasteUSD: 0.4
        )
        return ReplayTimeline(
            id: id,
            title: "Timeline \(id)",
            workspaceLabel: "AGYMonitor",
            topology: .swarm,
            dateLabel: "2026-11-22",
            totalDurationSec: durationSec,
            tracks: [rootTrack],
            beams: [],
            totalCostUSD: 0.6,
            totalTokens: 1000,
            retryWasteUSD: 0.4,
            retryWastePercent: 67,
            humanWaitSec: 25,
            humanWaitPercent: 25,
            totalRetryLoops: 1
        )
    }

    @Test("ReplayStoreMachine openBlackBox(preferredMissionId:) NEVER queues throwaway parse of missions.first")
    func replayStorePreferredMissionNeverParsesFirst() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let m1 = makeMissionSummary(id: "m1")
        let m2 = makeMissionSummary(id: "m2")

        // 1. Cold start with preferredMissionId "m2"
        var state = ReplayStoreState()
        let openEff = ReplayStoreMachine.reduce(
            &state,
            event: .openBlackBox(preferredMissionId: "m2", force: false, now: t0)
        )
        #expect(openEff == [.scanIndex(generation: 1), .loadTimeline(missionId: "m2", generation: 1)])
        #expect(state.selectedMissionId == "m2")
        #expect(state.pendingPreferredMissionId == "m2")
        #expect(state.isIndexLoading)
        #expect(state.isTimelineLoading)
        #expect(state.activeReplay == nil)

        // Concurrent non-forced openBlackBox while index is loading does NOT start duplicate scan
        let dupOpen = ReplayStoreMachine.reduce(
            &state,
            event: .openBlackBox(preferredMissionId: "m2", force: false, now: t0.addingTimeInterval(0.5))
        )
        #expect(dupOpen.isEmpty)

        // When indexLoaded arrives with [m1, m2], m2 is already loading -> zero duplicate or throwaway m1 load!
        let idxEff = ReplayStoreMachine.reduce(
            &state,
            event: .indexLoaded(generation: 1, missions: [m1, m2], now: t0.addingTimeInterval(1.0))
        )
        #expect(idxEff.isEmpty)
        #expect(state.pendingPreferredMissionId == nil)
        #expect(state.selectedMissionId == "m2")
        #expect(state.missions == [m1, m2])
        #expect(!state.isIndexLoading)

        // 2. Fresh index (< 5s TTL) with cleared selection + preferredMissionId "m2" -> loads m2 directly, never m1!
        ReplayStoreMachine.reduce(&state, event: .clearSelection)
        #expect(state.selectedMissionId == nil)
        let freshEff = ReplayStoreMachine.reduce(
            &state,
            event: .openBlackBox(preferredMissionId: "m2", force: false, now: t0.addingTimeInterval(3.0))
        )
        #expect(freshEff == [.loadTimeline(missionId: "m2", generation: 3)])
        #expect(state.selectedMissionId == "m2")

        // 3. Stale index (>= 5s TTL) triggers background scan while preserving cached missions
        let staleEff = ReplayStoreMachine.reduce(
            &state,
            event: .openBlackBox(preferredMissionId: nil, force: false, now: t0.addingTimeInterval(10.0))
        )
        #expect(staleEff == [.scanIndex(generation: 2)])
        #expect(state.isIndexLoading)
        #expect(state.missions == [m1, m2])
    }

    @Test("ReplayStoreMachine prevents cross-mission split-brain, deduplicates selection, reconciles vanished/empty index, and handles unavailable")
    func replayStoreAntiSplitBrainAndReconciliation() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let mA = makeMissionSummary(id: "mA")
        let mB = makeMissionSummary(id: "mB")
        let tlA = makeSimpleTimeline(id: "mA")
        let tlB = makeSimpleTimeline(id: "mB")

        var state = ReplayStoreState()
        let e1 = ReplayStoreMachine.reduce(&state, event: .openBlackBox(preferredMissionId: nil, force: false, now: t0))
        #expect(e1 == [.scanIndex(generation: 1)])

        // Stale index generation is ignored
        #expect(ReplayStoreMachine.reduce(&state, event: .indexLoaded(generation: 99, missions: [mA], now: t0)).isEmpty)
        #expect(state.isIndexLoading)

        // Valid indexLoaded selects first mission mA
        let e2 = ReplayStoreMachine.reduce(&state, event: .indexLoaded(generation: 1, missions: [mA, mB], now: t0))
        #expect(e2 == [.loadTimeline(missionId: "mA", generation: 1)])
        #expect(state.selectedMissionId == "mA")

        // Re-selecting already-loading mA (force: false) is a strict no-op
        #expect(ReplayStoreMachine.reduce(&state, event: .selectMission(id: "mA", force: false)).isEmpty)
        #expect(state.timelineGeneration == 1)

        // Timeline A loads cleanly
        ReplayStoreMachine.reduce(&state, event: .timelineLoaded(generation: 1, missionId: "mA", timeline: tlA))
        #expect(state.activeReplay == tlA)
        #expect(!state.isTimelineLoading)
        #expect(!state.isTimelineUnavailable)

        // Re-selecting already-loaded mA (force: false) is a strict no-op; force: true reloads
        #expect(ReplayStoreMachine.reduce(&state, event: .selectMission(id: "mA", force: false)).isEmpty)
        let forcedReload = ReplayStoreMachine.reduce(&state, event: .selectMission(id: "mA", force: true))
        #expect(forcedReload == [.loadTimeline(missionId: "mA", generation: 2)])
        #expect(state.activeReplay == nil)

        // Restore mA loaded, then switch to mB -> activeReplay MUST immediately become nil (zero split-brain!)
        ReplayStoreMachine.reduce(&state, event: .timelineLoaded(generation: 2, missionId: "mA", timeline: tlA))
        #expect(state.activeReplay == tlA)
        let selB = ReplayStoreMachine.reduce(&state, event: .selectMission(id: "mB", force: false))
        #expect(selB == [.loadTimeline(missionId: "mB", generation: 3)])
        #expect(state.selectedMissionId == "mB")
        #expect(state.activeReplay == nil)
        #expect(state.timelinePhase == .loading(missionId: "mB", generation: 3))

        // Stale completion for mA (gen 2) and mismatched timeline ID for gen 3 are both ignored
        ReplayStoreMachine.reduce(&state, event: .timelineLoaded(generation: 2, missionId: "mA", timeline: tlA))
        #expect(state.timelinePhase == .loading(missionId: "mB", generation: 3))
        ReplayStoreMachine.reduce(&state, event: .timelineLoaded(generation: 3, missionId: "mB", timeline: tlA))
        #expect(state.timelinePhase == .loading(missionId: "mB", generation: 3))

        // Nil timeline transitions to .unavailable(missionId: "mB")
        ReplayStoreMachine.reduce(&state, event: .timelineLoaded(generation: 3, missionId: "mB", timeline: nil))
        #expect(state.timelinePhase == .unavailable(missionId: "mB"))
        #expect(state.isTimelineUnavailable)
        #expect(state.activeReplay == nil)

        // Selecting an unavailable mission retries loading
        let retryB = ReplayStoreMachine.reduce(&state, event: .selectMission(id: "mB", force: false))
        #expect(retryB == [.loadTimeline(missionId: "mB", generation: 4)])
        ReplayStoreMachine.reduce(&state, event: .timelineLoaded(generation: 4, missionId: "mB", timeline: tlB))
        #expect(state.activeReplay == tlB)

        // Forced refresh where mB disappeared reconciles selection to remaining mission mA
        let refresh = ReplayStoreMachine.reduce(&state, event: .openBlackBox(preferredMissionId: nil, force: true, now: t0.addingTimeInterval(2)))
        #expect(refresh == [.scanIndex(generation: 2), .loadTimeline(missionId: "mB", generation: 5)])
        let reconcileA = ReplayStoreMachine.reduce(&state, event: .indexLoaded(generation: 2, missions: [mA], now: t0.addingTimeInterval(3)))
        #expect(reconcileA == [.loadTimeline(missionId: "mA", generation: 6)])
        #expect(state.selectedMissionId == "mA")

        // Index returning empty clears selection and invalidates in-flight load
        _ = ReplayStoreMachine.reduce(&state, event: .openBlackBox(preferredMissionId: nil, force: true, now: t0.addingTimeInterval(4)))
        let emptyIdx = ReplayStoreMachine.reduce(&state, event: .indexLoaded(generation: 3, missions: [], now: t0.addingTimeInterval(5)))
        #expect(emptyIdx.isEmpty)
        #expect(state.selectedMissionId == nil)
        #expect(state.timelinePhase == .idle)
        #expect(state.missions.isEmpty)
    }

    // MARK: - 11. ReplayPlaybackMachine (Phase, Sweep Continuity, Scrubbing & Gates)

    @Test("ReplayPlaybackMachine enforces duration/active gates, allows Reduce Motion playback with stationary sweep, and holds sweepAngleDeg without teleport")
    func replayPlaybackGatesAndSweepContinuity() {
        let tl = makeSimpleTimeline(id: "m1", durationSec: 100)
        let zeroTL = makeSimpleTimeline(id: "m0", durationSec: 0)
        var state = ReplayPlaybackState()

        // Sync timeline m1 at suggested progress 0.10
        let syncEff = ReplayPlaybackMachine.reduce(
            &state,
            event: .syncTimeline(id: "m1", durationSec: 100, suggestedProgress: 0.10, pinnedMissionId: "m1")
        )
        #expect(syncEff.isEmpty)
        #expect(state.loadedTimelineId == "m1")
        #expect(abs(state.progress - 0.10) < 1e-9)
        #expect(abs(state.sweepAngleDeg - 72.0) < 1e-9)
        #expect(state.playPhase == .paused)

        // Mismatched pinnedMissionId is ignored
        ReplayPlaybackMachine.reduce(
            &state,
            event: .syncTimeline(id: "m-other", durationSec: 50, suggestedProgress: 0.5, pinnedMissionId: "m1")
        )
        #expect(state.loadedTimelineId == "m1")

        // Zero duration NEVER enters .playing or starts timer
        let zeroToggle = ReplayPlaybackMachine.reduce(
            &state,
            event: .togglePlay(durationSec: 0, isActive: true, reduceMotion: false)
        )
        #expect(zeroToggle.isEmpty)
        #expect(state.playPhase == .paused)
        #expect(!state.isTimerRunning)

        // Inactive NEVER enters .playing or starts timer
        #expect(ReplayPlaybackMachine.reduce(&state, event: .togglePlay(durationSec: 100, isActive: false, reduceMotion: false)).isEmpty)
        #expect(state.playPhase == .paused)
        #expect(ReplayPlaybackMachine.reduce(&state, event: .togglePlay(durationSec: 100, isActive: false, reduceMotion: true)).isEmpty)
        #expect(state.playPhase == .paused)

        // Valid togglePlay enters .playing and emits .startTimer + .playToggle haptic
        let playEff = ReplayPlaybackMachine.reduce(
            &state,
            event: .togglePlay(durationSec: 100, isActive: true, reduceMotion: false)
        )
        #expect(playEff == [.startTimer, .haptic(.playToggle)])
        #expect(state.playPhase == .playing)
        #expect(state.isPlaying)
        #expect(state.isTimerRunning)

        // Tick 1.0s advances sweepAngleDeg by exactly 90°/s (72 + 90 = 162°)
        let tickEff = ReplayPlaybackMachine.reduce(
            &state,
            event: .tick(dt: 1.0, timeline: tl, isActive: true, reduceMotion: false)
        )
        #expect(tickEff.isEmpty)
        #expect(abs(state.sweepAngleDeg - 162.0) < 1e-9)
        #expect(abs(state.progress - 0.15) < 1e-9)

        // Pausing holds exact sweepAngleDeg (162°, NOT teleporting to 0.15 * 720 = 108°!)
        let pauseEff = ReplayPlaybackMachine.reduce(
            &state,
            event: .togglePlay(durationSec: 100, isActive: true, reduceMotion: false)
        )
        #expect(pauseEff == [.stopTimer, .haptic(.playToggle)])
        #expect(state.playPhase == .paused)
        #expect(!state.isTimerRunning)
        #expect(abs(state.sweepAngleDeg - 162.0) < 1e-9)

        // Resume + setActive(false) pauses and stops timer immediately
        _ = ReplayPlaybackMachine.reduce(&state, event: .togglePlay(durationSec: 100, isActive: true, reduceMotion: false))
        let hideEff = ReplayPlaybackMachine.reduce(&state, event: .setActive(false, reduceMotion: false))
        #expect(hideEff == [.stopTimer])
        #expect(state.playPhase == .paused)
        #expect(!state.isTimerRunning)

        // Under Reduce Motion, playback IS allowed and advances progress while keeping sweepAngleDeg stationary
        let rmPlayEff = ReplayPlaybackMachine.reduce(
            &state,
            event: .togglePlay(durationSec: 100, isActive: true, reduceMotion: true)
        )
        #expect(rmPlayEff == [.startTimer, .haptic(.playToggle)])
        #expect(state.playPhase == .playing)
        #expect(state.isTimerRunning)

        // setActive(true, reduceMotion: true) keeps playback running
        let rmKeepActive = ReplayPlaybackMachine.reduce(&state, event: .setActive(true, reduceMotion: true))
        #expect(rmKeepActive.isEmpty)
        #expect(state.playPhase == .playing)

        // tick under Reduce Motion advances progress without rotating sweepAngleDeg
        let progBeforeRM = state.progress
        let sweepBeforeRM = state.sweepAngleDeg
        let rmTick = ReplayPlaybackMachine.reduce(&state, event: .tick(dt: 1.0, timeline: tl, isActive: true, reduceMotion: true))
        #expect(rmTick.isEmpty)
        #expect(state.playPhase == .playing)
        #expect(state.progress > progBeforeRM)
        #expect(abs(state.sweepAngleDeg - sweepBeforeRM) < 1e-9)

        // beginScrub -> endScrub under Reduce Motion resumes .playing and restarts timer
        #expect(ReplayPlaybackMachine.reduce(&state, event: .beginScrub) == [.stopTimer])
        let rmEndScrub = ReplayPlaybackMachine.reduce(&state, event: .endScrub(isActive: true, reduceMotion: true))
        #expect(rmEndScrub == [.startTimer])
        #expect(state.playPhase == .playing)
        #expect(state.isTimerRunning)

        // Tick on zero-duration timeline stops timer & pauses
        let zeroTick = ReplayPlaybackMachine.reduce(&state, event: .tick(dt: 0.1, timeline: zeroTL, isActive: true, reduceMotion: false))
        #expect(zeroTick == [.stopTimer])
        #expect(state.playPhase == .paused)
    }

    @Test("ReplayPlaybackMachine scrubbing suspends/resumes playback, emits anomaly/detent haptics, and resets scrub trackers")
    func replayPlaybackScrubLifecycleAndHaptics() {
        let tl = makeSimpleTimeline(id: "m1", durationSec: 100)
        var state = ReplayPlaybackState()
        ReplayPlaybackMachine.reduce(&state, event: .syncTimeline(id: "m1", durationSec: 100, suggestedProgress: 0.05))
        _ = ReplayPlaybackMachine.reduce(&state, event: .togglePlay(durationSec: 100, isActive: true, reduceMotion: false))
        #expect(state.playPhase == .playing)

        // beginScrub while playing -> .scrubbing(wasPlaying: true) + .stopTimer
        let beginEff = ReplayPlaybackMachine.reduce(&state, event: .beginScrub)
        #expect(beginEff == [.stopTimer])
        #expect(state.playPhase == .scrubbing(wasPlaying: true))
        #expect(!state.isTimerRunning)

        // Scrub into normal work bucket 2 (p = 0.12 -> bucket 2) -> .scrubDetent
        let s1 = ReplayPlaybackMachine.reduce(&state, event: .scrub(progress: 0.12, timeline: tl))
        #expect(s1 == [.haptic(.scrubDetent)])
        #expect(state.lastScrubBucket == 2)
        #expect(state.wasInsideAnomaly == false)

        // Scrub within same bucket (p = 0.13 -> bucket 2) -> no duplicate haptic
        let s2 = ReplayPlaybackMachine.reduce(&state, event: .scrub(progress: 0.13, timeline: tl))
        #expect(s2.isEmpty)

        // Scrub into retryLoop anomaly (50..70s -> p = 0.55) -> .anomalyEnter (not scrubDetent)
        let s3 = ReplayPlaybackMachine.reduce(&state, event: .scrub(progress: 0.55, timeline: tl))
        #expect(s3 == [.haptic(.anomalyEnter)])
        #expect(state.wasInsideAnomaly == true)
        #expect(state.lastScrubBucket == 11)

        // Staying inside anomaly across another bucket emits scrubDetent (not repeated anomalyEnter)
        let s4 = ReplayPlaybackMachine.reduce(&state, event: .scrub(progress: 0.62, timeline: tl))
        #expect(s4 == [.haptic(.scrubDetent)])
        #expect(state.wasInsideAnomaly == true)

        // endScrub while active & !reduceMotion & progress < 1 -> resumes .playing + .startTimer and resets trackers
        let endEff = ReplayPlaybackMachine.reduce(&state, event: .endScrub(isActive: true, reduceMotion: false))
        #expect(endEff == [.startTimer])
        #expect(state.playPhase == .playing)
        #expect(state.isTimerRunning)
        #expect(state.lastScrubBucket == -1)
        #expect(state.wasInsideAnomaly == false)

        // Scrub to 1.0 then endScrub stays paused (does NOT emit .startTimer)
        _ = ReplayPlaybackMachine.reduce(&state, event: .beginScrub)
        _ = ReplayPlaybackMachine.reduce(&state, event: .scrub(progress: 1.0, timeline: tl))
        let endAtOne = ReplayPlaybackMachine.reduce(&state, event: .endScrub(isActive: true, reduceMotion: false))
        #expect(endAtOne.isEmpty)
        #expect(state.playPhase == .paused)
        #expect(!state.isTimerRunning)
        #expect(state.lastScrubBucket == -1)
        #expect(state.wasInsideAnomaly == false)

        // syncTimeline to new mission also resets scrub trackers and stops timer if running
        _ = ReplayPlaybackMachine.reduce(&state, event: .scrub(progress: 0.55, timeline: tl))
        #expect(state.wasInsideAnomaly == true)
        #expect(state.lastScrubBucket == 11)
        _ = ReplayPlaybackMachine.reduce(&state, event: .togglePlay(durationSec: 100, isActive: true, reduceMotion: false))
        let switchEff = ReplayPlaybackMachine.reduce(
            &state,
            event: .syncTimeline(id: "m2", durationSec: 80, suggestedProgress: 0.25)
        )
        #expect(switchEff == [.stopTimer])
        #expect(state.loadedTimelineId == "m2")
        #expect(state.playPhase == .paused)
        #expect(state.lastScrubBucket == -1)
        #expect(state.wasInsideAnomaly == false)

        // stepPrev / stepNext / cycleSpeed / setSpeed effects
        #expect(ReplayPlaybackMachine.reduce(&state, event: .cycleSpeed) == [.haptic(.speedChange)])
        #expect(state.speed == .x2)
        #expect(ReplayPlaybackMachine.reduce(&state, event: .setSpeed(.x2)).isEmpty)
        #expect(ReplayPlaybackMachine.reduce(&state, event: .setSpeed(.x4)) == [.haptic(.speedChange)])
        #expect(ReplayPlaybackMachine.reduce(&state, event: .stepNext(timeline: tl)) == [.haptic(.stepEvent)])
        #expect(ReplayPlaybackMachine.reduce(&state, event: .stepPrev(timeline: tl)) == [.haptic(.stepEvent)])
    }

    // MARK: - 12. SQLite Protobuf Wire Decoder, Phase Anatomy, DB-Only Synthesis & Opus 5.5 Pricing

    private func pbVarint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        while v >= 0x80 {
            out.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        out.append(UInt8(v))
        return out
    }

    private func pbFieldVarint(_ field: Int, _ value: UInt64) -> Data {
        var d = pbVarint(UInt64((field << 3) | 0))
        d.append(pbVarint(value))
        return d
    }

    private func pbFieldBytes(_ field: Int, _ payload: Data) -> Data {
        var d = pbVarint(UInt64((field << 3) | 2))
        d.append(pbVarint(UInt64(payload.count)))
        d.append(payload)
        return d
    }

    private func pbFieldString(_ field: Int, _ text: String) -> Data {
        pbFieldBytes(field, Data(text.utf8))
    }

    private func pbTimestamp(sec: Int64, nanos: Int64 = 0) -> Data {
        var d = pbFieldVarint(1, UInt64(bitPattern: sec))
        if nanos != 0 { d.append(pbFieldVarint(2, UInt64(bitPattern: nanos))) }
        return d
    }

    private func pbDuration(sec: Int64, nanos: Int64 = 0) -> Data {
        var d = Data()
        if sec != 0 { d.append(pbFieldVarint(1, UInt64(bitPattern: sec))) }
        if nanos != 0 { d.append(pbFieldVarint(2, UInt64(bitPattern: nanos))) }
        return d
    }

    private func pbUsage(
        modelEnum: Int = 0, inp: Int = 0, out: Int = 0, cw: Int = 0, cr: Int = 0, think: Int = 0, resp: Int = 0
    ) -> Data {
        var d = Data()
        if modelEnum > 0 { d.append(pbFieldVarint(1, UInt64(modelEnum))) }
        if inp > 0 { d.append(pbFieldVarint(2, UInt64(inp))) }
        if out > 0 { d.append(pbFieldVarint(3, UInt64(out))) }
        if cw > 0 { d.append(pbFieldVarint(4, UInt64(cw))) }
        if cr > 0 { d.append(pbFieldVarint(5, UInt64(cr))) }
        if think > 0 { d.append(pbFieldVarint(9, UInt64(think))) }
        if resp > 0 { d.append(pbFieldVarint(10, UInt64(resp))) }
        return d
    }

    private func pbToolCall(callId: String, toolName: String, argsJson: String? = nil) -> Data {
        var d = pbFieldString(1, callId)
        d.append(pbFieldString(2, toolName))
        if let args = argsJson { d.append(pbFieldString(3, args)) }
        return d
    }

    private func pbTransitions(_ entries: [(Int, Int64, Int64)]) -> Data {
        var d = Data()
        for (code, sec, nanos) in entries {
            var entry = pbFieldVarint(1, UInt64(code))
            entry.append(pbFieldBytes(2, pbTimestamp(sec: sec, nanos: nanos)))
            d.append(pbFieldBytes(1, entry))
        }
        return d
    }

    private func pbGenMetadata(
        stepIndices: [Int], packed: Bool = true, usage: Data? = nil, ttft: Data? = nil, decode: Data? = nil, modelId: String? = nil
    ) -> Data {
        var chat = Data()
        if let usage { chat.append(pbFieldBytes(4, usage)) }
        if let ttft { chat.append(pbFieldBytes(11, ttft)) }
        if let decode { chat.append(pbFieldBytes(12, decode)) }
        if let modelId { chat.append(pbFieldString(19, modelId)) }
        var outer = pbFieldBytes(1, chat)
        if packed && !stepIndices.isEmpty {
            var packedBuf = Data()
            for idx in stepIndices { packedBuf.append(pbVarint(UInt64(idx))) }
            outer.append(pbFieldBytes(2, packedBuf))
        } else {
            for idx in stepIndices { outer.append(pbFieldVarint(2, UInt64(idx))) }
        }
        return outer
    }

    @Test("SQLite steps.metadata decoder extracts timestamps, Usage, ToolCall (skipping field 3 args_json), and status=9 gateWaitSec")
    func sqliteStepMetadataAndGateWaitDecoding() {
        let t0: Int64 = 1_794_900_000
        // Build a tool step (step_type = 132) with huge args_json in field 3 + multi-transition status 9 WAITING gate
        let hugeArgs = "{\"Content\":\"" + String(repeating: "A", count: 8192) + "\"}"
        var toolMeta = Data()
        toolMeta.append(pbFieldBytes(1, pbTimestamp(sec: t0, nanos: 100_000_000)))
        toolMeta.append(pbFieldBytes(4, pbToolCall(callId: "call_42", toolName: "default_api:run_command", argsJson: hugeArgs)))
        toolMeta.append(pbFieldBytes(6, pbTimestamp(sec: t0, nanos: 500_000_000)))
        toolMeta.append(pbFieldBytes(7, pbTimestamp(sec: t0, nanos: 500_000_000)))
        toolMeta.append(pbFieldBytes(8, pbTimestamp(sec: t0 + 20, nanos: 0)))
        // PENDING 0..3.5s, RUNNING 3.5..5.0s (1.5s), WAITING 5.0..17.5s (12.5s), RUNNING 17.5..19.0s (1.5s), DONE at 19.0s
        toolMeta.append(pbFieldBytes(26, pbTransitions([
            (1, t0, 0),
            (2, t0 + 3, 500_000_000),
            (9, t0 + 5, 0),
            (2, t0 + 17, 500_000_000),
            (3, t0 + 19, 0),
        ])))

        let decoded = ReplayLogic.decodeSQLiteStepRow(ReplaySQLiteStepRow(
            index: 2, stepType: 132, status: 3, metadata: toolMeta, errorDetails: nil
        ))
        #expect(decoded.index == 2)
        #expect(decoded.stepType == 132)
        #expect(decoded.toolCallId == "call_42")
        #expect(decoded.toolName == "run_command") // default_api: prefix stripped
        #expect(abs((decoded.createdAt ?? 0) - (Double(t0) + 0.1)) < 1e-6)
        #expect(abs(decoded.gateWaitSec - 12.5) < 1e-6)
        #expect(abs(decoded.toolActiveSec - 3.0) < 1e-6) // 1.5s + 1.5s active execution, excludes PENDING & WAITING
        #expect(decoded.transitions.count == 5)
        #expect(decoded.hasErrorDetails == false)

        // Malformed / truncated / sentinel bytes never crash and produce clean defaults
        let badMeta = Data([0x0A, 0xFF, 0xFF, 0x01, 0x99])
        let badDecoded = ReplayLogic.decodeSQLiteStepRow(ReplaySQLiteStepRow(
            index: 99, stepType: 15, status: 7, metadata: badMeta, errorDetails: Data("boom".utf8)
        ))
        #expect(badDecoded.createdAt == nil)
        #expect(badDecoded.gateWaitSec == 0)
        #expect(badDecoded.hasErrorDetails == true)
    }

    @Test("SQLite gen_metadata decoder handles packed & unpacked step_indices, sub-second durations, thinkingTokens, and avoids double-counting")
    func sqliteGenMetadataAndPhaseAnatomy() {
        let t0: Int64 = 1_794_900_100
        let u1 = pbUsage(modelEnum: 1402, inp: 10_000, out: 1_000, cw: 500, cr: 4_000, think: 650, resp: 350)
        var s1Meta = pbFieldBytes(1, pbTimestamp(sec: t0))
        s1Meta.append(pbFieldBytes(6, pbTimestamp(sec: t0 + 6)))
        s1Meta.append(pbFieldBytes(7, pbTimestamp(sec: t0 + 18)))
        s1Meta.append(pbFieldBytes(9, u1))

        var s2Meta = pbFieldBytes(1, pbTimestamp(sec: t0 + 18))
        s2Meta.append(pbFieldBytes(4, pbToolCall(callId: "c1", toolName: "edit_file")))
        s2Meta.append(pbFieldBytes(26, pbTransitions([(2, t0 + 18, 0), (3, t0 + 22, 0)])))

        // swarm_wait parked step must NOT inflate toolSec or steal dominantToolName
        var s3Meta = pbFieldBytes(1, pbTimestamp(sec: t0 + 22))
        s3Meta.append(pbFieldBytes(4, pbToolCall(callId: "c2", toolName: "swarm_wait")))
        s3Meta.append(pbFieldBytes(26, pbTransitions([(2, t0 + 22, 0), (3, t0 + 222, 0)])))

        // Checkpoint step (step_type = 23) with its own Usage
        var cpMeta = pbFieldBytes(1, pbTimestamp(sec: t0 + 225))
        cpMeta.append(pbFieldBytes(9, pbUsage(modelEnum: 1669, inp: 5_000, out: 500, think: 100, resp: 400)))

        // Error step (step_type = 17)
        let errMeta = pbFieldBytes(1, pbTimestamp(sec: t0 + 230))

        // Second planner turn using unpacked step_indices + sub-second TTFT (field 1 omitted, only nanos!)
        let u2 = pbUsage(modelEnum: 1535, inp: 2_000, out: 500, think: 250, resp: 0) // responseTokens omitted -> derived 500 - 250 = 250!
        let s5Meta = pbFieldBytes(1, pbTimestamp(sec: t0 + 235))

        let stepRows = [
            ReplaySQLiteStepRow(index: 1, stepType: 15, status: 3, metadata: s1Meta),
            ReplaySQLiteStepRow(index: 2, stepType: 132, status: 3, metadata: s2Meta),
            ReplaySQLiteStepRow(index: 3, stepType: 132, status: 3, metadata: s3Meta),
            ReplaySQLiteStepRow(index: 4, stepType: 23, status: 3, metadata: cpMeta),
            ReplaySQLiteStepRow(index: 5, stepType: 17, status: 7, metadata: errMeta, errorDetails: Data([1])),
            ReplaySQLiteStepRow(index: 6, stepType: 15, status: 3, metadata: s5Meta),
        ]
        let genRows = [
            // Packed step_indices [1, 2, 3] links ONLY to primary step 1 (no 3x multiplication!)
            ReplaySQLiteGenMetaRow(index: 0, data: pbGenMetadata(
                stepIndices: [1, 2, 3], packed: true,
                usage: u1,
                ttft: pbDuration(sec: 6, nanos: 250_000_000),
                decode: pbDuration(sec: 12, nanos: 500_000_000),
                modelId: "claude-opus-5-5-thinking"
            )),
            // Unpacked step_indices [6] with sub-second TTFT (0.45s) and 3.0s decode
            ReplaySQLiteGenMetaRow(index: 1, data: pbGenMetadata(
                stepIndices: [6], packed: false,
                usage: u2,
                ttft: pbDuration(sec: 0, nanos: 450_000_000),
                decode: pbDuration(sec: 3, nanos: 0),
                modelId: "gemini-4-neon-xhigh"
            )),
        ]

        let trackData = ReplayLogic.decodeSQLiteTrackData(stepRows: stepRows, genMetaRows: genRows)
        let a = trackData.anatomy
        // TTFT = 6.25 + 0.45 = 6.70s; Decode = 12.50 + 3.00 = 15.50s; Tool = 4.0s (swarm_wait 200s excluded!)
        #expect(abs(a.ttftSec - 6.70) < 1e-6)
        #expect(abs(a.decodeSec - 15.50) < 1e-6)
        #expect(abs(a.toolSec - 4.0) < 1e-6)
        #expect(a.gateWaitSec == 0)
        // Thinking = 650 (turn 1) + 100 (checkpoint) + 250 (turn 2) = 1000
        // Response = 350 (turn 1) + 400 (checkpoint) + 250 (derived turn 2) = 1000 -> share = 0.50!
        #expect(a.thinkingTokens == 1_000)
        #expect(a.responseTokens == 1_000)
        #expect(abs(a.thinkingShare - 0.50) < 1e-6)
        #expect(a.dominantToolName == "edit_file")
        #expect(a.errorStepCount == 1)
        #expect(a.checkpointCount == 1)
    }

    @Test("DB-only track synthesis builds full ReplayTrack & ReplayTimeline without transcript.jsonl")
    func dbOnlyTrackSynthesisAndTimeline() {
        let t0: Int64 = 1_794_900_200
        let userMeta = pbFieldBytes(1, pbTimestamp(sec: t0))
        let u1 = pbUsage(modelEnum: 1402, inp: 1_000_000, out: 1_000_000, cw: 1_000_000, cr: 1_000_000, think: 400_000, resp: 600_000)
        let p1Meta = pbFieldBytes(1, pbTimestamp(sec: t0 + 2)) + pbFieldBytes(9, u1)
        var toolMeta = pbFieldBytes(1, pbTimestamp(sec: t0 + 15))
        toolMeta.append(pbFieldBytes(4, pbToolCall(callId: "c1", toolName: "run_command")))
        toolMeta.append(pbFieldBytes(26, pbTransitions([(2, t0 + 15, 0), (9, t0 + 20, 0), (2, t0 + 25, 0), (3, t0 + 28, 0)])))
        let errMeta = pbFieldBytes(1, pbTimestamp(sec: t0 + 30))

        let stepRows = [
            ReplaySQLiteStepRow(index: 0, stepType: 14, status: 3, metadata: userMeta),
            ReplaySQLiteStepRow(index: 1, stepType: 15, status: 3, metadata: p1Meta),
            ReplaySQLiteStepRow(index: 2, stepType: 132, status: 3, metadata: toolMeta),
            ReplaySQLiteStepRow(index: 3, stepType: 17, status: 7, metadata: errMeta, errorDetails: Data([1])),
        ]
        let genRows = [
            ReplaySQLiteGenMetaRow(index: 0, data: pbGenMetadata(
                stepIndices: [1, 2], packed: true, usage: u1,
                ttft: pbDuration(sec: 5), decode: pbDuration(sec: 8), modelId: "claude-opus-5-5-thinking"
            )),
        ]

        // Empty DB returns nil
        #expect(ReplayLogic.buildTrackFromSQLite(id: "empty", name: "empty", roleLabel: "Solo", kind: .root, stepRows: [], genMetaRows: []) == nil)

        // Standalone track synthesis
        let track = ReplayLogic.buildTrackFromSQLite(
            id: "db-only-1", name: "session", roleLabel: "Solo Agent", kind: .root,
            stepRows: stepRows, genMetaRows: genRows
        )
        #expect(track != nil)
        guard let track else { return }
        #expect(track.modelClass == .claude)
        #expect(track.totalTokens == 4_000_000)
        #expect(track.outputTokens == 1_000_000)
        // Calibrated Opus 5.5 cost: $4.00 inp + $0.20 cr + $5.00 cw + $20.00 out = $29.20!
        #expect(abs(track.estimatedCostUSD - 29.20) < 1e-6)
        #expect(track.anatomy != nil)
        #expect(abs((track.anatomy?.ttftSec ?? 0) - 5.0) < 1e-6)
        #expect(abs((track.anatomy?.decodeSec ?? 0) - 8.0) < 1e-6)
        #expect(abs((track.anatomy?.toolSec ?? 0) - 8.0) < 1e-6) // 5s + 3s RUNNING
        #expect(abs((track.anatomy?.gateWaitSec ?? 0) - 5.0) < 1e-6) // 5s WAITING
        #expect(abs((track.anatomy?.thinkingShare ?? 0) - 0.40) < 1e-6)
        #expect(track.anatomy?.dominantToolName == "run_command")
        #expect(track.anatomy?.errorStepCount == 1)

        // Segment carries span-level thinkingTokens, ttftSec, decodeSec, toolName, isError
        #expect(track.segments.count == 1)
        let seg: ReplayTurnSpan = track.segments[0]
        #expect(seg.thinkingTokens == 400_000)
        #expect(abs(seg.ttftSec - 5.0) < 1e-6)
        #expect(abs(seg.decodeSec - 8.0) < 1e-6)
        #expect(seg.toolName == "run_command")
        #expect(seg.isError == true)

        // Full timeline synthesis from DB-only rows
        let sqData = ReplayLogic.decodeSQLiteTrackData(stepRows: stepRows, genMetaRows: genRows)
        let rawSteps = ReplayLogic.buildRawSteps(fromSQLite: sqData)
        let tl = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "db-only-1", title: "DB Only", workspaceLabel: "mia"),
            rootSteps: rawSteps, children: [], boardEvents: [], rootSQLiteData: sqData
        )
        #expect(tl.anatomy == track.anatomy)
        #expect(abs(tl.totalCostUSD - 29.20) < 1e-6)
    }

    @Test("enrichTrack and mergeRawSteps enrich JSONL tracks with SQLite anatomy and recover omitted error/checkpoint steps")
    func jsonlEnrichmentAndMerge() {
        let t0: Int64 = 1_794_901_000
        let jsonlSteps = [
            ReplayRawStep(
                stepIndex: 1, timestamp: Double(t0), type: "PLANNER_RESPONSE", status: "DONE",
                model: "gemini-4-neon-xhigh", inputTokens: 10_000, outputTokens: 800,
                toolNames: ["run_workflow"], workflowDescriptions: ["Build pipeline"]
            ),
            ReplayRawStep(
                stepIndex: 2, timestamp: Double(t0 + 25), type: "GENERIC", status: "DONE",
                toolNames: ["read_file"]
            ),
        ]
        let baseTL = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "m-enrich", title: "Enrich", workspaceLabel: "WS"),
            rootSteps: jsonlSteps, children: [], boardEvents: []
        )
        #expect(baseTL.anatomy == nil) // Pure JSONL has no SQLite anatomy
        #expect(baseTL.tracks[0].anatomy == nil)

        // SQLite rows for the same session + an omitted step_type=23 checkpoint!
        let u1 = pbUsage(modelEnum: 1535, inp: 10_000, out: 800, think: 320, resp: 480)
        let s1Meta = pbFieldBytes(1, pbTimestamp(sec: t0)) + pbFieldBytes(9, u1)
        var s2Meta = pbFieldBytes(1, pbTimestamp(sec: t0 + 25))
        s2Meta.append(pbFieldBytes(4, pbToolCall(callId: "c1", toolName: "read_file")))
        s2Meta.append(pbFieldBytes(26, pbTransitions([(2, t0 + 25, 0), (3, t0 + 27, 0)])))
        let cpMeta = pbFieldBytes(1, pbTimestamp(sec: t0 + 30)) + pbFieldBytes(9, pbUsage(modelEnum: 1669, inp: 4_000, out: 200, think: 80, resp: 120))

        let stepRows = [
            ReplaySQLiteStepRow(index: 1, stepType: 15, status: 3, metadata: s1Meta),
            ReplaySQLiteStepRow(index: 2, stepType: 132, status: 3, metadata: s2Meta),
            ReplaySQLiteStepRow(index: 3, stepType: 23, status: 3, metadata: cpMeta),
        ]
        let genRows = [
            ReplaySQLiteGenMetaRow(index: 0, data: pbGenMetadata(
                stepIndices: [1, 2], packed: true, usage: u1,
                ttft: pbDuration(sec: 4, nanos: 500_000_000), decode: pbDuration(sec: 9, nanos: 500_000_000),
                modelId: "gemini-4-neon-xhigh"
            )),
        ]

        // 1. Standalone enrichTrack on JSONL-built track
        let enrichedTrack = ReplayLogic.enrichTrack(baseTL.tracks[0], stepRows: stepRows, genMetaRows: genRows, originTimestamp: Double(t0))
        #expect(enrichedTrack.anatomy != nil)
        #expect(abs((enrichedTrack.anatomy?.ttftSec ?? 0) - 4.5) < 1e-6)
        #expect(abs((enrichedTrack.anatomy?.decodeSec ?? 0) - 9.5) < 1e-6)
        #expect(abs((enrichedTrack.anatomy?.toolSec ?? 0) - 2.0) < 1e-6)
        #expect(enrichedTrack.anatomy?.thinkingTokens == 400) // 320 + 80
        #expect(enrichedTrack.anatomy?.checkpointCount == 1)
        #expect(enrichedTrack.segments[0].thinkingTokens == 400)
        #expect(abs(enrichedTrack.segments[0].ttftSec - 4.5) < 1e-6)
        #expect(abs(enrichedTrack.segments[0].decodeSec - 9.5) < 1e-6)
        #expect(enrichedTrack.segments[0].toolName == "read_file")

        // 2. mergeRawSteps preserves JSONL workflowDescriptions while recovering omitted checkpoint step 3
        let sqData = ReplayLogic.decodeSQLiteTrackData(stepRows: stepRows, genMetaRows: genRows)
        let merged = ReplayLogic.mergeRawSteps(jsonlSteps, sqliteData: sqData)
        #expect(merged.count == 3)
        #expect(merged[0].workflowDescriptions == ["Build pipeline"])
        #expect(merged[0].thinkingTokens == 320)
        #expect(abs(merged[0].ttftSec - 4.5) < 1e-6)
        #expect(merged[2].type == "CHECKPOINT")
        #expect(merged[2].thinkingTokens == 80)

        // 3. enrichTimeline aggregates mission-level anatomy
        let enrichedTL = ReplayLogic.enrichTimeline(baseTL, sqliteByTrackId: ["m-enrich": (stepRows, genRows)], originTimestamp: Double(t0))
        #expect(enrichedTL.anatomy == enrichedTrack.anatomy)
    }

    @Test("estimateStepCostUSD calibrates claude-opus-5-5* ($4/$20/$5/$0.20) ahead of generic Opus 4 ($5/$25/$6.25/$0.50)")
    func claudeOpus55CalibratedPricing() {
        let m = 1_000_000
        // Opus 5.5 variants: $4.00 inp + $0.20 cr + $5.00 cw + $20.00 out = $29.20
        for variant in ["claude-opus-5-5-high", "claude-opus-5-5-medium", "claude-opus-5-5-thinking", "Claude Opus 5.5 (Medium)"] {
            let cost = ReplayLogic.estimateStepCostUSD(
                modelClass: .claude, inputTokens: m, cacheReadTokens: m, cacheWriteTokens: m, outputTokens: m, model: variant
            )
            #expect(abs(cost - 29.20) < 1e-9, "Unexpected Opus 5.5 cost \(cost) for \(variant)")
        }
        // Generic Opus 4: $5.00 inp + $0.50 cr + $6.25 cw + $25.00 out = $36.75
        let opus4 = ReplayLogic.estimateStepCostUSD(
            modelClass: .claude, inputTokens: m, cacheReadTokens: m, cacheWriteTokens: m, outputTokens: m, model: "claude-opus-4-1"
        )
        #expect(abs(opus4 - 36.75) < 1e-9)
        // Sonnet stays at $3.00 + $0.30 + $3.75 + $15.00 = $22.05
        let sonnet = ReplayLogic.estimateStepCostUSD(
            modelClass: .claude, inputTokens: m, cacheReadTokens: m, cacheWriteTokens: m, outputTokens: m, model: "claude-sonnet-4"
        )
        #expect(abs(sonnet - 22.05) < 1e-9)
        // Haiku: $1.00 + $0.10 + $1.25 + $5.00 = $7.35
        let haiku = ReplayLogic.estimateStepCostUSD(
            modelClass: .claude, inputTokens: m, cacheReadTokens: m, cacheWriteTokens: m, outputTokens: m, model: "claude-haiku-4"
        )
        #expect(abs(haiku - 7.35) < 1e-9)
    }

    @Test("Multi-track aggregateAnatomy, unlinked gen_metadata, and timestamp fallback TTFT/Decode work without loss")
    func multiTrackAnatomyAggregationAndFallback() {
        let t0: Int64 = 1_794_902_000
        // Track A: no gen_metadata -> falls back to createdAt/streamStartedAt/completedAt for TTFT (3.0s) & Decode (7.0s)
        var sA1 = pbFieldBytes(1, pbTimestamp(sec: t0))
        sA1.append(pbFieldBytes(6, pbTimestamp(sec: t0 + 3)))
        sA1.append(pbFieldBytes(7, pbTimestamp(sec: t0 + 10)))
        sA1.append(pbFieldBytes(9, pbUsage(modelEnum: 1427, inp: 1000, out: 400, think: 100, resp: 300)))
        var sA2 = pbFieldBytes(1, pbTimestamp(sec: t0 + 10))
        sA2.append(pbFieldBytes(4, pbToolCall(callId: "a1", toolName: "read_file")))
        sA2.append(pbFieldBytes(26, pbTransitions([(2, t0 + 10, 0), (3, t0 + 12, 0)]))) // 2s read_file

        let sqA = ReplayLogic.decodeSQLiteTrackData(
            stepRows: [
                ReplaySQLiteStepRow(index: 0, stepType: 15, status: 3, metadata: sA1),
                ReplaySQLiteStepRow(index: 1, stepType: 132, status: 3, metadata: sA2),
            ],
            genMetaRows: []
        )
        #expect(abs(sqA.anatomy.ttftSec - 3.0) < 1e-6)
        #expect(abs(sqA.anatomy.decodeSec - 7.0) < 1e-6)
        #expect(abs(sqA.anatomy.toolSec - 2.0) < 1e-6)

        // Track B: has an unlinked gen_metadata row (empty step_indices) + 5s run_command
        var sB1 = pbFieldBytes(1, pbTimestamp(sec: t0 + 5))
        sB1.append(pbFieldBytes(4, pbToolCall(callId: "b1", toolName: "run_command")))
        sB1.append(pbFieldBytes(26, pbTransitions([(2, t0 + 5, 0), (3, t0 + 10, 0)]))) // 5s run_command
        let unlinkedGen = ReplaySQLiteGenMetaRow(index: 0, data: pbGenMetadata(
            stepIndices: [], packed: true,
            usage: pbUsage(inp: 500, out: 600, think: 450, resp: 150),
            ttft: pbDuration(sec: 2), decode: pbDuration(sec: 4), modelId: "gemini-4-carbon-high"
        ))
        let sqB = ReplayLogic.decodeSQLiteTrackData(
            stepRows: [ReplaySQLiteStepRow(index: 0, stepType: 132, status: 3, metadata: sB1)],
            genMetaRows: [unlinkedGen]
        )
        #expect(abs(sqB.anatomy.ttftSec - 2.0) < 1e-6)
        #expect(abs(sqB.anatomy.decodeSec - 4.0) < 1e-6)
        #expect(sqB.anatomy.thinkingTokens == 450)
        #expect(sqB.anatomy.responseTokens == 150)

        let tl = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "coord", title: "Multi", workspaceLabel: "WS", hasSwarmDir: true),
            rootSteps: ReplayLogic.buildRawSteps(fromSQLite: sqA),
            children: [
                ReplayChildInput(
                    conversationId: "w1", name: "worker-1", roleLabel: "Worker", kind: .swarmWorker,
                    parentId: "coord", depth: 1, steps: ReplayLogic.buildRawSteps(fromSQLite: sqB)
                ),
            ],
            boardEvents: [],
            rootSQLiteData: sqA,
            childSQLiteData: ["w1": sqB]
        )
        guard let agg = tl.anatomy else {
            Issue.record("Expected aggregated mission ReplayPhaseAnatomy")
            return
        }
        #expect(abs(agg.ttftSec - 5.0) < 1e-6)   // 3 + 2
        #expect(abs(agg.decodeSec - 11.0) < 1e-6) // 7 + 4
        #expect(abs(agg.toolSec - 7.0) < 1e-6)    // 2 + 5
        #expect(agg.thinkingTokens == 550)        // 100 + 450
        #expect(agg.responseTokens == 450)        // 300 + 150
        #expect(abs(agg.thinkingShare - 0.55) < 1e-6)
        #expect(agg.dominantToolName == "run_command") // 5s beats 2s read_file
    }
}
