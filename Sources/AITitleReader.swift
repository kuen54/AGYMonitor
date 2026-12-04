import Darwin
import Foundation

/// Bounded transcript tail & companion metadata reader for Antigravity sessions.
enum AITitleReader {
    static let minValidEpochSec = 946_684_800.0

    static func latestAITitle(sessionId: String, home: String = NSHomeDirectory()) -> String? {
        if let ann = annotationTitle(sessionId: sessionId, home: home), !ann.isEmpty { return ann }
        guard let path = transcriptPath(sessionId: sessionId, home: home) else { return nil }
        return summary(inFileAt: path, needInstruction: false).title
    }

    static func transcriptPath(sessionId: String, home: String = NSHomeDirectory(), envDataDir: String? = nil) -> String? {
        guard AGYLocator.isSafeConversationId(sessionId) else { return nil }
        return AppFS.newestExisting(in: AGYLocator.candidateTranscriptPaths(home: home, conversationId: sessionId, envDataDir: envDataDir))?.path
    }

    static func summary(
        inFileAt path: String, needInstruction: Bool = true,
        fileMtime: TimeInterval? = nil, maxWindowBytes: UInt64 = 4 * 1024 * 1024
    ) -> TranscriptSummary {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return .empty }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { return .empty }
        let mtime = fileMtime ?? (Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9)
        let end = UInt64(st.st_size)
        let cap = max(maxWindowBytes, 256 * 1024)

        let totalLen = Int(min(end, UInt64(Int.max)))
        let mapped = Darwin.mmap(nil, totalLen, PROT_READ, MAP_PRIVATE, fd, 0)
        if mapped != MAP_FAILED, let rawPtr = mapped {
            defer { _ = Darwin.munmap(rawPtr, totalLen) }
            let base = rawPtr.assumingMemoryBound(to: UInt8.self)
            var result = TranscriptSummary.empty
            var scanned: UInt64 = 0
            for target: UInt64 in [256 * 1024, 1024 * 1024, 4 * 1024 * 1024] where target <= cap {
                let len = min(target, UInt64(totalLen))
                if len <= scanned { break }
                scanned = len
                let offset = totalLen &- Int(len)
                result = autoreleasepool {
                    TranscriptParse.scanBuffer(UnsafeBufferPointer(start: base.advanced(by: offset), count: Int(len)), fileMtime: mtime)
                }
                if (!needInstruction && result.title != nil) || (needInstruction && result.instruction != nil) || Int(len) >= totalLen { break }
            }
            return result
        }

        // Fallback when mmap is unavailable on exotic filesystems
        guard let handle = FileHandle(forReadingAtPath: path) else { return .empty }
        defer { try? handle.close() }
        var result = TranscriptSummary.empty, scanned: UInt64 = 0
        for target: UInt64 in [256 * 1024, 1024 * 1024, 4 * 1024 * 1024] where target <= cap {
            let len = min(target, end)
            if len <= scanned || (try? handle.seek(toOffset: end - len)) == nil { break }
            scanned = len
            result = autoreleasepool {
                TranscriptParse.scan((try? handle.read(upToCount: Int(len))) ?? Data(), fileMtime: mtime)
            }
            if (!needInstruction && result.title != nil) || (needInstruction && result.instruction != nil) || len >= end { break }
        }
        return result
    }

    static func annotationTitle(sessionId: String, home: String = NSHomeDirectory(), envDataDir: String? = nil) -> String? {
        guard AGYLocator.isSafeConversationId(sessionId) else { return nil }
        return AGYLocator.candidateAnnotationPaths(home: home, conversationId: sessionId, envDataDir: envDataDir)
            .lazy.compactMap { (try? String(contentsOfFile: $0, encoding: .utf8)).flatMap(TranscriptParse.parseAnnotationTitle) }
            .first { !$0.isEmpty }
    }

    static func resolveTitle(annotation: String?, dbTitle: String?, swarmTitle: String?, fallbacks: [String?]) -> String? {
        if let a = annotation, !a.isEmpty { return a }
        if let st = swarmTitle, !st.isEmpty, (dbTitle == nil || dbTitle!.isEmpty || dbTitle == "Casual Greeting") { return st }
        return ([dbTitle, swarmTitle] + fallbacks).compactMap { $0 }.first { !$0.isEmpty }
    }

    static func parseEpochSec(_ raw: String?) -> Double? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if let s = AppDate.parseISO8601(t)?.timeIntervalSince1970 { return s > minValidEpochSec ? s : nil }
        if let n = Double(t), n.isFinite, n > minValidEpochSec { return n > 10_000_000_000 ? n / 1000.0 : n }
        return nil
    }
}
