import Foundation
import Testing
@testable import AGYCore

@Suite("ReplayDigest")
struct ReplayDigestTests {

    // MARK: - Protobuf Test Helpers

    private func pbVarint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        while true {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
            if v == 0 { break }
        }
        return out
    }

    private func pbFieldVarint(_ field: UInt64, _ value: UInt64) -> Data {
        pbVarint((field << 3) | 0) + pbVarint(value)
    }

    private func pbFieldBytes(_ field: UInt64, _ payload: Data) -> Data {
        pbVarint((field << 3) | 2) + pbVarint(UInt64(payload.count)) + payload
    }

    private func pbFieldString(_ field: UInt64, _ text: String) -> Data {
        pbFieldBytes(field, Data(text.utf8))
    }

    private func pbTimestamp(sec: Int64, nanos: Int64 = 0) -> Data {
        var d = pbFieldVarint(1, UInt64(bitPattern: sec))
        if nanos != 0 { d.append(pbFieldVarint(2, UInt64(bitPattern: nanos))) }
        return d
    }

    private func pbToolCallWithSecretArgs(callId: String, toolName: String, argsJSON: String) -> Data {
        // Field 1 = call_id, Field 2 = tool_name, Field 3 = args_json (MUST NEVER be decoded!)
        pbFieldString(1, callId) + pbFieldString(2, toolName) + pbFieldString(3, argsJSON)
    }

    private func pbTransitions(_ items: [(Int, Int64)]) -> Data {
        var out = Data()
        for (code, sec) in items {
            let entry = pbFieldVarint(1, UInt64(code)) + pbFieldBytes(2, pbTimestamp(sec: sec))
            out.append(pbFieldBytes(1, entry))
        }
        return out
    }

    private func baseEpoch() -> Double {
        AppDate.parseISO8601("2026-12-03T10:00:00Z")!.timeIntervalSince1970
    }

    // MARK: - 1. sanitizeFilePath

    @Test("sanitizeFilePath strips workspace prefix, decodes file:// URLs, and never leaks home or system paths")
    func sanitizeFilePathCore() {
        let ws = "/Users/alice/Developer/AGYMonitor"
        let home = "/Users/alice"

        // Clean workspace-relative paths
        #expect(ReplayLogic.sanitizeFilePath("/Users/alice/Developer/AGYMonitor/Sources/QuotaService.swift", workspacePath: ws, homeDir: home) == "Sources/QuotaService.swift")
        #expect(ReplayLogic.sanitizeFilePath("file:///Users/alice/Developer/AGYMonitor/Sources/Core_Replay.swift", workspacePath: ws, homeDir: home) == "Sources/Core_Replay.swift")
        #expect(ReplayLogic.sanitizeFilePath("file://localhost/Users/alice/Developer/AGYMonitor/docs/My%20Spec.md", workspacePath: ws, homeDir: home) == "docs/My Spec.md")
        #expect(ReplayLogic.sanitizeFilePath("~/Developer/AGYMonitor/Tests/FooTests.swift", workspacePath: "file:///Users/alice/Developer/AGYMonitor/", homeDir: home) == "Tests/FooTests.swift")
        #expect(ReplayLogic.sanitizeFilePath("./Sources/Views_SessionReplay.swift", workspacePath: ws, homeDir: home) == "Sources/Views_SessionReplay.swift")

        // Outside workspace -> safe basename only (zero username leak)
        #expect(ReplayLogic.sanitizeFilePath("/Users/alice/Desktop/notes.txt", workspacePath: ws, homeDir: home) == "notes.txt")
        #expect(ReplayLogic.sanitizeFilePath("/home/bob/.config/app.toml", workspacePath: ws, homeDir: home) == "app.toml")
        #expect(ReplayLogic.sanitizeFilePath("/private/var/folders/ab/cdef1234/T/scratch.json", workspacePath: ws, homeDir: home) == "scratch.json")
        #expect(ReplayLogic.sanitizeFilePath("/var/folders/xx/yyyy/T/build.log") == "build.log")
        #expect(ReplayLogic.sanitizeFilePath("~/secrets/key.pem") == "key.pem")
        #expect(ReplayLogic.sanitizeFilePath("/etc/hosts") == "hosts")
        #expect(ReplayLogic.sanitizeFilePath("Users/alice/private/env.local") == "env.local")

        // Traversal escapes -> basename only, never `..`
        #expect(ReplayLogic.sanitizeFilePath("/Users/alice/Developer/AGYMonitor/Sources/../../../.ssh/id_rsa", workspacePath: ws, homeDir: home) == "id_rsa")
        #expect(ReplayLogic.sanitizeFilePath("../../etc/passwd") == "passwd")

        // Bare user roots / empty / traversal-only -> nil (MUST NOT leak username!)
        for bare in ["", "   ", "/", "~", "~/", ".", "..", "../..", "/Users", "/Users/secretuser", "/Users/secretuser/", "/home/bob", "/home/bob/", "file:///Users/secretuser", "/Users/alice/.."] {
            #expect(ReplayLogic.sanitizeFilePath(bare, workspacePath: ws, homeDir: home) == nil, "Expected nil for \(bare)")
        }

        // Unsafe workspace roots must not expose `Users/<name>/...`
        #expect(ReplayLogic.sanitizeFilePath("/Users/alice/secret/token.txt", workspacePath: "/", homeDir: home) == "token.txt")
        #expect(ReplayLogic.sanitizeFilePath("/Users/alice/secret/token.txt", workspacePath: "/Users", homeDir: home) == "token.txt")

        // Non-file URLs rejected (prevents credential leaks)
        #expect(ReplayLogic.sanitizeFilePath("https://user:pass@example.com/file.swift") == nil)

        // Control chars (raw and percent-encoded) rejected
        for bad in ["Sources/foo\0bar.swift", "Sources/foo\nbar.swift", "Sources/foo\rbar.swift", "Sources/foo\tbar.swift", "Sources/foo\u{0007}.swift", "file:///Users/alice/foo%00bar.swift", "file:///Users/alice/foo%0Abar.swift"] {
            #expect(ReplayLogic.sanitizeFilePath(bad, workspacePath: ws, homeDir: home) == nil, "Expected control-char rejection for \(bad.debugDescription)")
        }

        // Length cap <= 64 chars
        let deepRel = "/Users/alice/Developer/AGYMonitor/Sources/VeryLongSubdirectoryNameOne/VeryLongSubdirectoryNameTwo/QuotaService.swift"
        #expect(ReplayLogic.sanitizeFilePath(deepRel, workspacePath: ws, homeDir: home) == "QuotaService.swift")
        let hugeBase = String(repeating: "a", count: 100) + ".swift"
        let capped = ReplayLogic.sanitizeFilePath("/Users/alice/\(hugeBase)", workspacePath: ws, homeDir: home)
        #expect(capped != nil && capped!.count <= 64)
        #expect(capped!.hasSuffix("…"))
    }

    // MARK: - 2. sanitizeCommandHead

    @Test("sanitizeCommandHead handles wrappers, quoted cd paths, pipelines, inline code, and strips all secrets")
    func sanitizeCommandHeadCore() {
        // Basic commands
        #expect(ReplayLogic.sanitizeCommandHead("swift test") == "swift test")
        #expect(ReplayLogic.sanitizeCommandHead("git status") == "git status")
        #expect(ReplayLogic.sanitizeCommandHead("bash scripts/check.sh") == "bash scripts/check.sh")
        #expect(ReplayLogic.sanitizeCommandHead("python3 -m unittest") == "python3 -m unittest")

        // Leading wrappers skipped (including quoted cd with spaces & secrets in env/export)
        #expect(ReplayLogic.sanitizeCommandHead("cd /Users/alice/Developer/AGYMonitor && swift test") == "swift test")
        #expect(ReplayLogic.sanitizeCommandHead("cd \"/Users/alice/my dir\" && git status") == "git status")
        #expect(ReplayLogic.sanitizeCommandHead("cd '/Users/bob/space dir'; bash scripts/check.sh") == "bash scripts/check.sh")
        #expect(ReplayLogic.sanitizeCommandHead("export GH_TOKEN=ghp_abc123456 && git status") == "git status")
        #expect(ReplayLogic.sanitizeCommandHead("OPENAI_API_KEY=sk-proj-secret123 swift test") == "swift test")
        #expect(ReplayLogic.sanitizeCommandHead("FOO=\"bar baz\" git diff") == "git diff")
        #expect(ReplayLogic.sanitizeCommandHead("/usr/bin/env -u SECRET API_KEY=AIzaSy12345 /usr/bin/python3 -m unittest") == "python3 -m unittest")
        #expect(ReplayLogic.sanitizeCommandHead("cd \"/Users/alice/repo\" && export TOKEN=ya29.abc && FOO=1 bash /Users/alice/repo/scripts/check.sh") == "bash check.sh")

        // Standalone wrappers produce nil
        #expect(ReplayLogic.sanitizeCommandHead("cd /Users/alice/secret") == nil)
        #expect(ReplayLogic.sanitizeCommandHead("export API_KEY=sk-secret") == nil)
        #expect(ReplayLogic.sanitizeCommandHead("SECRET=ghp_12345") == nil)

        // Truncation at shell operators, redirects, substitutions, and inline-code flags
        #expect(ReplayLogic.sanitizeCommandHead("git log --oneline | grep secret") == "git log --oneline")
        #expect(ReplayLogic.sanitizeCommandHead("swift build && rm -rf /tmp/foo") == "swift build")
        #expect(ReplayLogic.sanitizeCommandHead("swift test || echo failed") == "swift test")
        #expect(ReplayLogic.sanitizeCommandHead("git status; cat /etc/passwd") == "git status")
        #expect(ReplayLogic.sanitizeCommandHead("swift test > /Users/alice/out.log") == "swift test")
        #expect(ReplayLogic.sanitizeCommandHead("cat < /Users/alice/in.txt") == "cat")
        #expect(ReplayLogic.sanitizeCommandHead("cat <<EOF\nSECRET=sk-123\nEOF") == "cat")
        #expect(ReplayLogic.sanitizeCommandHead("swift test 2>&1 | tail -n 20") == "swift test")
        #expect(ReplayLogic.sanitizeCommandHead("echo `whoami`") == "echo")
        #expect(ReplayLogic.sanitizeCommandHead("echo $(cat /Users/alice/.env)") == "echo")
        #expect(ReplayLogic.sanitizeCommandHead("python3 -c 'import os; print(os.environ)'") == "python3")
        #expect(ReplayLogic.sanitizeCommandHead("node -e \"console.log('sk-secret')\"") == "node")
        #expect(ReplayLogic.sanitizeCommandHead("bash -lc \"curl -H 'Bearer tok' https://x\"") == "bash")

        // Secret-bearing flags & token values
        #expect(ReplayLogic.sanitizeCommandHead("curl -s -H 'Authorization: Bearer sk-12345' https://api.example.com/v1") == "curl -s")
        #expect(ReplayLogic.sanitizeCommandHead("curl --header 'X-Key: AIzaSy123' --token ghp_abc123 --user alice:pass https://example.com") == "curl")
        #expect(ReplayLogic.sanitizeCommandHead("mysql -u root -psupersecret mydb") == "mysql mydb")
        #expect(ReplayLogic.sanitizeCommandHead("gh auth --password mypass --secret mysec --api-key mykey --auth myauth --cookie sid=1 -b sid=2 status") == "gh auth status")
        #expect(ReplayLogic.sanitizeCommandHead("tool gho_secret123 ya29.oauth_token subcmd") == "tool subcmd")

        // Absolute path stripping
        #expect(ReplayLogic.sanitizeCommandHead("/usr/bin/python3 --version") == "python3 --version")
        #expect(ReplayLogic.sanitizeCommandHead("/Users/alice/dev/scripts/check.sh --build") == "check.sh --build")
        #expect(ReplayLogic.sanitizeCommandHead("ls /Users/alice") == "ls")
    }

    @Test("sanitizeCommandHead adversarial privacy corpus emits zero secrets, paths, or >44-char strings")
    func sanitizeCommandHeadAdversarialCorpus() {
        let payloads = [
            "cd \"/Users/jdoe/Private Client\" && Bearer sk-ant-99999",
            "curl -H \"Authorization: Bearer eyJhbGciOiJIUzI1NiJ9\" https://secret.internal/api?token=ghp_123456",
            "API_KEY=AIzaSyDummyKey12345678901234567890 python3 -c \"print('ya29.a0AfH6SM')\"",
            "export GH_TOKEN=gho_abcdef123456; git clone https://alice:hunter2@github.com/org/private.git",
            "/Users/jdoe/bin/deploy --token=supersecret --password topsecret --secret xyz --api-key abc",
            "/home/victim/run.sh /private/var/folders/12/34/T/secret.key",
            "~/evil/script.sh --cookie session=deadbeef -b c=1",
            "very_long_executable_name_that_exceeds_forty_four_characters_easily arg1 arg2 arg3",
            "cmd\0with_nul",
            "# just a comment\n   ",
        ]
        let forbidden = ["/Users/", "/users/", "/home/", "/private/var/folders/", "~/", "Bearer", "bearer", "sk-", "ghp_", "gho_", "AIza", "ya29.", "://", "=", "hunter2", "topsecret", "supersecret", "jdoe", "victim"]
        for raw in payloads {
            guard let clean = ReplayLogic.sanitizeCommandHead(raw) else { continue }
            #expect(clean.count <= 44, "Exceeded 44 chars: \(clean)")
            #expect(!clean.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F })
            for needle in forbidden {
                #expect(!clean.contains(needle), "Leaked '\(needle)' from '\(raw)' into '\(clean)'")
            }
        }
    }

    // MARK: - 3. sanitizeErrorCategory & sanitizeSessionTitle

    @Test("sanitizeErrorCategory maps strictly to safe constant tokens without leaking text or misclassifying ports")
    func sanitizeErrorCategoryClassification() {
        let allowed: Set<String> = ["HTTP 429", "HTTP 5XX", "HTTP 4XX", "TIMEOUT", "PERMISSION", "NOT_FOUND", "EXIT_ERROR", "STEP_ERROR"]
        #expect(ReplayLogic.sanitizeErrorCategory(nil) == nil)
        #expect(ReplayLogic.sanitizeErrorCategory("   \n\t ") == nil)

        #expect(ReplayLogic.sanitizeErrorCategory("HTTP 429 Too Many Requests: Bearer sk-secret") == "HTTP 429")
        #expect(ReplayLogic.sanitizeErrorCategory("RESOURCE_EXHAUSTED: quota exceeded") == "HTTP 429")
        #expect(ReplayLogic.sanitizeErrorCategory("HTTP 503 Service Unavailable") == "HTTP 5XX")
        #expect(ReplayLogic.sanitizeErrorCategory("502 Bad Gateway from /Users/alice/proxy") == "HTTP 5XX")
        #expect(ReplayLogic.sanitizeErrorCategory("status=500 internal server error") == "HTTP 5XX")
        #expect(ReplayLogic.sanitizeErrorCategory("HTTP 400 Bad Request") == "HTTP 4XX")
        #expect(ReplayLogic.sanitizeErrorCategory("HTTP 403 Forbidden") == "HTTP 4XX")
        #expect(ReplayLogic.sanitizeErrorCategory("Request timed out after 30s (DEADLINE_EXCEEDED)") == "TIMEOUT")
        #expect(ReplayLogic.sanitizeErrorCategory("EACCES: permission denied opening /Users/alice/.ssh/id_rsa") == "PERMISSION")
        #expect(ReplayLogic.sanitizeErrorCategory("ENOENT: no such file or directory: /Users/alice/foo.swift") == "NOT_FOUND")
        #expect(ReplayLogic.sanitizeErrorCategory("Command failed with exit code 1") == "EXIT_ERROR")
        #expect(ReplayLogic.sanitizeErrorCategory("Unexpected crash on http://localhost:5000 with key sk-429") == "STEP_ERROR")

        for raw in ["random prompt leak /Users/alice sk-123", "429", "504", "404", "timeout", "denied", "not_found", "exited with 2"] {
            let token = ReplayLogic.sanitizeErrorCategory(raw)!
            #expect(allowed.contains(token))
        }
    }

    @Test("sanitizeSessionTitle collapses whitespace, redacts user/home paths including CJK contexts, and caps at 72 chars")
    func sanitizeSessionTitleRedaction() {
        let home = "/Users/alice"
        #expect(ReplayLogic.sanitizeSessionTitle("  Fix\n  bug\tin /Users/alice/Developer/AGYMonitor/Sources/Views.swift  ", homeDir: home) == "Fix bug in Views.swift")
        #expect(ReplayLogic.sanitizeSessionTitle("Inspect /Users/alice and /home/bob/app.py", homeDir: home) == "Inspect ~ and app.py")
        #expect(ReplayLogic.sanitizeSessionTitle("修复 /Users/alice/Developer/AGYMonitor/Sources/Core_Replay.swift，验证通过", homeDir: home) == "修复 Core_Replay.swift，验证通过")
        #expect(ReplayLogic.sanitizeSessionTitle("Open file:///Users/alice/docs/Spec.md (private)", homeDir: home) == "Open Spec.md (private)")
        #expect(ReplayLogic.sanitizeSessionTitle("Temp /private/var/folders/aa/bb/T/dump.log", homeDir: home) == "Temp dump.log")
        #expect(ReplayLogic.sanitizeSessionTitle("Check /users/secret/key.txt") == "Check key.txt")
        #expect(ReplayLogic.sanitizeSessionTitle("Bare /home/secretuser/") == "Bare ~")
        #expect(ReplayLogic.sanitizeSessionTitle("Debug auth Bearer eyJsecret sk-ant-99999 ghp_abc123 ya29.tok AIzaKey123 ok") == "Debug auth ok")

        let longTitle = "Refactor " + String(repeating: "very-long-module-", count: 8)
        let capped = ReplayLogic.sanitizeSessionTitle(longTitle, homeDir: home)
        #expect(capped.count == 72)
        #expect(capped.hasSuffix("…"))
        #expect(!capped.contains("/Users/"))
    }

    // MARK: - 4. JSONL Transcript Digest Extraction

    @Test("parseTranscriptSteps extracts sanitized edited/read files, commands, errors, and gate waits")
    func parseTranscriptStepsDigestExtraction() {
        let ws = "/Users/alice/Developer/AGYMonitor"
        let home = "/Users/alice"
        let jsonl = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-03T10:00:00Z","model":"gemini-4-neon-xhigh","input_tokens":500,"output_tokens":100,"tool_calls":[{"name":"default_api:edit_file","arguments":{"Path":"/Users/alice/Developer/AGYMonitor/Sources/QuotaService.swift"}},{"name":"write_to_file","args":{"TargetFile":"/Users/alice/Developer/AGYMonitor/Sources/New.swift"}},{"name":"replace_file_content","arguments":{"AbsolutePath":"/Users/alice/Desktop/outside.swift"}},{"name":"read_file","arguments":{"path":"/Users/alice/Developer/AGYMonitor/README.md"}},{"name":"grep_search","arguments":{"SearchPath":"/Users/alice/Developer/AGYMonitor/Sources"}},{"name":"list_dir","arguments":{"DirectoryPath":"/home/bob/secret_dir/sub"}},{"name":"run_command","arguments":{"CommandLine":"cd \\"/Users/alice/Developer/AGYMonitor\\" && API_KEY=sk-secret swift test | tail -n 5"}},{"name":"run_command","arguments":{"cmd":"curl -H 'Authorization: Bearer tok' https://api.example.com"}}]}
        {"step_index":2,"type":"PLANNER_RESPONSE","status":"WAITING","created_at":"2026-12-03T10:00:10Z","tool_calls":[{"name":"default_api:run_command","arguments":{"command":"bash scripts/check.sh"}}]}
        {"step_index":3,"type":"ERROR_MESSAGE","status":"ERROR","created_at":"2026-12-03T10:00:20Z","error":{"code":429,"message":"Too many requests with key sk-123"}}
        {"step_index":4,"type":"PLANNER_RESPONSE","status":"ERROR","created_at":"2026-12-03T10:00:30Z","content":"Command exited with status 1"}
        """
        let steps = ReplayLogic.parseTranscriptSteps(jsonlText: jsonl, workspacePath: ws, homeDir: home)
        #expect(steps.count == 4)

        #expect(steps[0].editedFiles == ["Sources/QuotaService.swift", "Sources/New.swift", "outside.swift"])
        #expect(steps[0].readFiles == ["README.md", "Sources", "sub"])
        #expect(steps[0].commands == ["swift test", "curl"])
        #expect(steps[0].errorCategory == nil)
        #expect(steps[0].gateToolName == nil)

        #expect(steps[1].gateToolName == "run_command")
        #expect(steps[1].commands == ["bash scripts/check.sh"])

        #expect(steps[2].errorCategory == "HTTP 429")
        #expect(steps[3].errorCategory == "EXIT_ERROR")
    }

    // MARK: - 5. SQLite-Only ToolCall.f2 Fallback (ToolCall.f3 NEVER decoded)

    @Test("SQLite decode/buildRawSteps uses ToolCall.f2 only, ignores f3 args_json, and populates gate/error metadata")
    func sqliteToolCallF2OnlyNeverDecodesF3() {
        let t0: Int64 = 1_796_292_000
        let secretArgs = "{\"Path\":\"/Users/alice/private.pem\",\"CommandLine\":\"curl -H 'Bearer sk-SUPERSECRET'\"}"

        var s1 = pbFieldBytes(1, pbTimestamp(sec: t0))
        s1.append(pbFieldBytes(4, pbToolCallWithSecretArgs(callId: "c1", toolName: "default_api:edit_file", argsJSON: secretArgs)))
        s1.append(pbFieldBytes(26, pbTransitions([(2, t0), (3, t0 + 4)])))

        // status == 9 approval gate with ToolCall.f2 = run_command and secret in f3
        var s2 = pbFieldBytes(1, pbTimestamp(sec: t0 + 10))
        s2.append(pbFieldBytes(4, pbToolCallWithSecretArgs(callId: "c2", toolName: "run_command", argsJSON: secretArgs)))
        s2.append(pbFieldBytes(26, pbTransitions([(9, t0 + 10), (2, t0 + 25), (3, t0 + 28)])))

        // stepType == 17 ERROR_MESSAGE
        let s3 = pbFieldBytes(1, pbTimestamp(sec: t0 + 40))
        // status == 7 ERROR with errorDetails blob
        let s4 = pbFieldBytes(1, pbTimestamp(sec: t0 + 55))

        let rows = [
            ReplaySQLiteStepRow(index: 0, stepType: 132, status: 3, metadata: s1),
            ReplaySQLiteStepRow(index: 1, stepType: 132, status: 9, metadata: s2),
            ReplaySQLiteStepRow(index: 2, stepType: 17, status: 3, metadata: s3),
            ReplaySQLiteStepRow(index: 3, stepType: 132, status: 7, metadata: s4, errorDetails: Data("secret error payload".utf8)),
        ]

        let track = ReplayLogic.buildTrackFromSQLite(
            id: "db-only", name: "session", roleLabel: "Solo Agent", kind: .root,
            stepRows: rows, genMetaRows: []
        )
        #expect(track != nil)
        let workSeg = track!.segments.first { $0.kind == .work }
        #expect(workSeg?.digest != nil)
        // f3 args_json MUST NOT be decoded into editedFiles/readFiles/commands!
        #expect(workSeg!.digest!.editedFiles.isEmpty)
        #expect(workSeg!.digest!.readFiles.isEmpty)
        #expect(workSeg!.digest!.commands.isEmpty)
        // f2 tool_name populated in toolCounts + gateToolName populated for status==9 / gateWaitSec>0
        #expect(workSeg!.digest!.toolCounts == [
            ReplayToolCallCount(name: "edit_file", count: 1),
            ReplayToolCallCount(name: "run_command", count: 1),
        ])
        #expect(workSeg!.digest!.gateToolName == "run_command")

        let retrySeg = track!.segments.first { $0.kind == .retryLoop }
        #expect(retrySeg?.digest?.errorCategory == "STEP_ERROR")
        #expect(retrySeg?.errorCount == 2)

        // mergeRawSteps preserves JSONL files/commands & specific errorCategory while inheriting SQLite gateToolName
        let jsonl = [
            ReplayRawStep(stepIndex: 0, timestamp: Double(t0), type: "PLANNER_RESPONSE", status: "DONE", toolNames: ["edit_file"], editedFiles: ["Sources/A.swift"]),
            ReplayRawStep(stepIndex: 1, timestamp: Double(t0 + 10), type: "GENERIC", status: "DONE", toolNames: ["run_command"], commands: ["swift test"]),
            ReplayRawStep(stepIndex: 2, timestamp: Double(t0 + 40), type: "ERROR_MESSAGE", status: "ERROR", errorCategory: "HTTP 5XX"),
        ]
        let sqData = ReplayLogic.decodeSQLiteTrackData(stepRows: rows, genMetaRows: [])
        let merged = ReplayLogic.mergeRawSteps(jsonl, sqliteData: sqData)
        #expect(merged.count == 4)
        #expect(merged[0].editedFiles == ["Sources/A.swift"])
        #expect(merged[1].gateToolName == "run_command")
        #expect(merged[1].commands == ["swift test"])
        #expect(merged[2].errorCategory == "HTTP 5XX") // specific beats generic STEP_ERROR
        #expect(merged[3].errorCategory == "STEP_ERROR") // recovered DB-only error step
    }

    // MARK: - 6. buildTrack Digest Aggregation, Deduplication & Bounds

    @Test("buildTrack deduplicates preserving order, enforces 12/12/8 bounds, and sorts toolCounts by count desc then name asc")
    func buildTrackDigestAggregationAndBounds() {
        let t0 = baseEpoch()
        let edits1 = (1...10).map { "Sources/E\($0).swift" }
        let edits2 = ["Sources/E2.swift", "Sources/E1.swift"] + (11...16).map { "Sources/E\($0).swift" }
        let reads = (1...15).map { "Docs/R\($0).md" } + ["Docs/R1.md"]
        let cmds = (1...11).map { "tool cmd\($0)" } + ["tool cmd1"]

        let steps = [
            ReplayRawStep(
                stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE",
                toolNames: ["read_file", "edit_file", "swarm_wait", "edit_file", "run_command"],
                editedFiles: edits1, readFiles: reads, commands: Array(cmds.prefix(5))
            ),
            ReplayRawStep(
                stepIndex: 1, timestamp: t0 + 15, type: "PLANNER_RESPONSE", status: "DONE",
                toolNames: ["read_file", "grep_search", "edit_file", "run_command"],
                editedFiles: edits2, readFiles: ["Docs/R3.md"], commands: Array(cmds.dropFirst(5)),
                gateToolName: "run_command"
            ),
            // Human wait (120s) after step 1 which had gateToolName = "run_command"
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 135, type: "USER_INPUT", status: "DONE"),
            // Retry loop: generic STEP_ERROR then specific HTTP 429 -> prefers HTTP 429
            ReplayRawStep(stepIndex: 3, timestamp: t0 + 145, type: "ERROR_MESSAGE", status: "ERROR", errorCategory: "STEP_ERROR"),
            ReplayRawStep(stepIndex: 4, timestamp: t0 + 160, type: "ERROR_MESSAGE", status: "ERROR", errorCategory: "HTTP 429"),
        ]

        let tl = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "agg-1", title: "Agg", workspaceLabel: "AGYMonitor"),
            rootSteps: steps, children: [], boardEvents: []
        )
        let segs = tl.tracks[0].segments
        let work = segs[0]
        #expect(work.kind == .work)
        guard let d = work.digest else {
            Issue.record("Expected digest on work segment")
            return
        }
        #expect(d.editedFiles.count == 12)
        #expect(d.editedFiles == (1...12).map { "Sources/E\($0).swift" })
        #expect(d.readFiles.count == 12)
        #expect(d.readFiles == (1...12).map { "Docs/R\($0).md" })
        #expect(d.commands.count == 8)
        #expect(d.commands == (1...8).map { "tool cmd\($0)" })
        // Counts: edit_file=3, read_file=2, run_command=2 (tie -> alpha), grep_search=1; swarm_wait excluded
        #expect(d.toolCounts == [
            ReplayToolCallCount(name: "edit_file", count: 3),
            ReplayToolCallCount(name: "read_file", count: 2),
            ReplayToolCallCount(name: "run_command", count: 2),
            ReplayToolCallCount(name: "grep_search", count: 1),
        ])
        #expect(d.totalToolCalls == 8)

        let waitSeg = segs.first { $0.kind == .humanWait }
        #expect(waitSeg?.digest?.gateToolName == "run_command")

        let retrySeg = segs.first { $0.kind == .retryLoop }
        #expect(retrySeg?.digest?.errorCategory == "HTTP 429")

        // Pure reasoning segment without tools/errors/gate has nil digest
        let plainTL = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: "plain", title: "Plain", workspaceLabel: "WS"),
            rootSteps: [ReplayRawStep(stepIndex: 0, timestamp: t0, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 100, outputTokens: 50)],
            children: [], boardEvents: []
        )
        #expect(plainTL.tracks[0].segments.first?.digest == nil)
    }

    // MARK: - 7. inspectedSegment Hover vs Playhead Priority

    @Test("inspectedSegment enforces retryLoop > humanWait > verify > work for both hover and playhead")
    func inspectedSegmentPriorityAndHover() {
        let workSeg = ReplaySegment(id: "t1-work", kind: .work, startSec: 0, endSec: 50, stepCount: 2)
        let verifySeg = ReplaySegment(id: "t2-verify", kind: .verify, startSec: 10, endSec: 50, stepCount: 2)
        let waitSeg = ReplaySegment(id: "t3-wait", kind: .humanWait, startSec: 20, endSec: 40, stepCount: 0)
        let retrySeg = ReplaySegment(id: "t4-retry", kind: .retryLoop, startSec: 25, endSec: 35, stepCount: 2, errorCount: 2)

        // Track with overlapping segments to test intra-track priority too
        let multiTrack = ReplayTrack(
            id: "multi", name: "multi", roleLabel: "Worker", kind: .swarmWorker, parentTrackId: "t1", depth: 1,
            modelClass: .neon,
            segments: [
                ReplaySegment(id: "m-work", kind: .work, startSec: 0, endSec: 60, stepCount: 2),
                ReplaySegment(id: "m-verify", kind: .verify, startSec: 10, endSec: 60, stepCount: 2),
                ReplaySegment(id: "m-wait", kind: .humanWait, startSec: 20, endSec: 60, stepCount: 0),
                ReplaySegment(id: "m-retry", kind: .retryLoop, startSec: 30, endSec: 40, stepCount: 2, errorCount: 2),
            ],
            totalTokens: 100, outputTokens: 20, estimatedCostUSD: 0.01, retryCount: 2, retryWasteUSD: 0.01
        )

        let tl = ReplayTimeline(
            id: "tl-1", title: "Priority", workspaceLabel: "WS", topology: .swarm, dateLabel: "2026-12-03",
            totalDurationSec: 100,
            tracks: [
                ReplayTrack(id: "t1", name: "root", roleLabel: "Root", kind: .root, parentTrackId: nil, depth: 0, modelClass: .carbon, segments: [workSeg], totalTokens: 0, outputTokens: 0, estimatedCostUSD: 0, retryCount: 0, retryWasteUSD: 0),
                ReplayTrack(id: "t2", name: "qa", roleLabel: "QA", kind: .swarmWorker, parentTrackId: "t1", depth: 1, modelClass: .hydrogen, segments: [verifySeg], totalTokens: 0, outputTokens: 0, estimatedCostUSD: 0, retryCount: 0, retryWasteUSD: 0),
                ReplayTrack(id: "t3", name: "gate", roleLabel: "Worker", kind: .swarmWorker, parentTrackId: "t1", depth: 1, modelClass: .neon, segments: [waitSeg], totalTokens: 0, outputTokens: 0, estimatedCostUSD: 0, retryCount: 0, retryWasteUSD: 0),
                ReplayTrack(id: "t4", name: "flaky", roleLabel: "Worker", kind: .swarmWorker, parentTrackId: "t1", depth: 1, modelClass: .neon, segments: [retrySeg], totalTokens: 0, outputTokens: 0, estimatedCostUSD: 0, retryCount: 2, retryWasteUSD: 0.2),
                multiTrack,
            ],
            beams: [], totalCostUSD: 0.21, totalTokens: 100, retryWasteUSD: 0.21, retryWastePercent: 100,
            humanWaitSec: 20, humanWaitPercent: 20, totalRetryLoops: 2
        )

        // Playhead priority across tracks (no hover)
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 5, hoveredTrackId: nil, hoveredSec: nil)?.segment.id == "t1-work")
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 15, hoveredTrackId: nil, hoveredSec: nil)?.segment.id == "t2-verify")
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 22, hoveredTrackId: nil, hoveredSec: nil)?.segment.id == "t3-wait")
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 28, hoveredTrackId: nil, hoveredSec: nil)?.segment.id == "t4-retry")
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 80, hoveredTrackId: nil, hoveredSec: nil) == nil)

        // Hovering a specific track overrides playhead priority across other tracks
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 28, hoveredTrackId: "t1", hoveredSec: 12)?.segment.id == "t1-work")
        // Hovering intra-track overlapping segments obeys retryLoop > humanWait > verify > work
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 5, hoveredTrackId: "multi", hoveredSec: 5)?.segment.id == "m-work")
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 5, hoveredTrackId: "multi", hoveredSec: 15)?.segment.id == "m-verify")
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 5, hoveredTrackId: "multi", hoveredSec: 25)?.segment.id == "m-wait")
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 5, hoveredTrackId: "multi", hoveredSec: 35)?.segment.id == "m-retry")

        // Hovering empty gap on a track bar returns nil instead of snapping to playhead on another track
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 28, hoveredTrackId: "t1", hoveredSec: 85) == nil)

        // Hovering track label (hoveredSec == nil) prefers that track at currentSec
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 28, hoveredTrackId: "t2", hoveredSec: nil)?.segment.id == "t2-verify")

        // Stale/unknown hoveredTrackId falls back to playhead
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 28, hoveredTrackId: "missing", hoveredSec: 5)?.segment.id == "t4-retry")

        // Non-finite inputs handled safely
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: .nan, hoveredTrackId: nil, hoveredSec: nil) == nil)
        #expect(ReplayLogic.inspectedSegment(in: tl, currentSec: 28, hoveredTrackId: "t1", hoveredSec: .infinity)?.segment.id == "t1-work")
    }

    // MARK: - 8. resolveWorkspaceDisplayName

    @Test("resolveWorkspaceDisplayName matches analyze_usage.py semantics")
    func workspaceDisplayNameParity() {
        let home = "/Users/alice"
        #expect(ReplayLogic.resolveWorkspaceDisplayName("", homeDir: home) == "unknown")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("   ", homeDir: home) == "unknown")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("/Users/alice", homeDir: home) == "~")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("/Users/alice/", homeDir: home) == "~")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("~", homeDir: home) == "~")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("/Users/alice/Developer/AGYMonitor", homeDir: home) == "AGYMonitor")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("/Users/alice/Developer/AGYMonitor/", homeDir: home) == "AGYMonitor")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("file:///Users/alice/Developer/AGYMonitor", homeDir: home) == "AGYMonitor")
        #expect(ReplayLogic.resolveWorkspaceDisplayName("/", homeDir: home) == "/")
    }
}
