import AppKit
import CoreServices
import Darwin
import Foundation
import SQLite3

// MARK: - Short-Lived Process Runner (Watchdog SIGTERM -> SIGKILL)

enum ProcessRunner {
    static func run(_ launchPath: String, _ args: [String], timeout: TimeInterval = 5.0, environment: [String: String]? = nil) -> (status: Int32, output: String)? {
        runDetailed(launchPath, args, timeout: timeout, environment: environment).map { ($0.status, $0.output) }
    }

    static func runDetailed(
        _ launchPath: String, _ args: [String], timeout: TimeInterval = 5.0, environment: [String: String]? = nil,
        onStart: ((pid_t) -> Bool)? = nil, onExit: ((pid_t) -> Void)? = nil
    ) -> (status: Int32, output: String, timedOut: Bool)? {
        let task = Process(), outPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: launchPath)
        task.arguments = args
        if let env = environment { task.environment = env }
        task.standardOutput = outPipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }

        let pid = task.processIdentifier
        if let onStart = onStart, !onStart(pid) {
            if pid > 0 { kill(pid, SIGTERM) }
            _ = try? outPipe.fileHandleForReading.readToEnd()
            task.waitUntilExit()
            return nil
        }
        defer { onExit?(pid) }

        let lock = NSLock(), bg = DispatchQueue.global(qos: .utility)
        var finished = false, timedOut = false, killWork: DispatchWorkItem?
        let watchdog = DispatchWorkItem {
            guard lock.withLock({
                guard !finished else { return false }
                timedOut = true
                return true
            }), pid > 0 else { return }
            kill(pid, SIGTERM)
            let esc = DispatchWorkItem { if !lock.withLock({ finished }) && pid > 0 { kill(pid, SIGKILL) } }
            if lock.withLock({
                guard !finished else { return false }
                killWork = esc
                return true
            }) { bg.asyncAfter(deadline: .now() + 2.0, execute: esc) }
        }
        bg.asyncAfter(deadline: .now() + timeout, execute: watchdog)

        let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
        task.waitUntilExit()

        let (didTimeout, pendingKill) = lock.withLock { () -> (Bool, DispatchWorkItem?) in
            finished = true
            let k = killWork
            killWork = nil
            return (timedOut, k)
        }
        watchdog.cancel()
        pendingKill?.cancel()
        return String(data: data, encoding: .utf8).map { (task.terminationStatus, $0, didTimeout) }
    }
}

// MARK: - POSIX Stat & Bounded File I/O

private func posixStat(_ path: String, _ out: inout Darwin.stat) -> Int32 { stat(path, &out) }

enum AppFS {
    struct Stat: Equatable {
        let mtime, birthtime: Double
        let size: Int64
        let isDir: Bool
    }

    struct DBWalStamp: Equatable {
        let dbMtime, walMtime: Double
        let dbSize, walSize: Int64
        var activityMtime: Double { max(dbMtime, walMtime) }
    }

    static func stat(_ path: String) -> Stat? {
        var st = Darwin.stat()
        guard posixStat(path, &st) == 0 else { return nil }
        return Stat(
            mtime: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9,
            birthtime: Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) * 1e-9,
            size: st.st_size, isDir: (st.st_mode & S_IFMT) == S_IFDIR
        )
    }

    static func isDir(_ path: String) -> Bool { stat(path)?.isDir == true }

    static func dbWalStamp(at path: String) -> DBWalStamp? {
        guard let db = stat(path), !db.isDir else { return nil }
        let wal = stat(path + "-wal")
        return DBWalStamp(dbMtime: db.mtime, walMtime: wal?.mtime ?? 0, dbSize: db.size, walSize: wal?.size ?? 0)
    }

    static func newestExisting(in paths: [String], requireNonEmpty: Bool = false) -> (path: String, stat: Stat)? {
        var best: (path: String, stat: Stat)?
        for path in paths {
            guard let st = stat(path), !st.isDir, (!requireNonEmpty || st.size > 0) else { continue }
            if best == nil || st.mtime > best!.stat.mtime { best = (path, st) }
        }
        return best
    }

    static func readTailData(at path: String, maxBytes: UInt64) -> (data: Data, truncated: Bool)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        let truncated = size > maxBytes
        guard (try? handle.seek(toOffset: truncated ? size - maxBytes : 0)) != nil else { return nil }
        let data = (try? handle.read(upToCount: Int(truncated ? maxBytes : size))) ?? Data()
        return data.isEmpty ? nil : (data, truncated)
    }

    static func readTailText(at path: String, maxBytes: UInt64, alignLine: Bool = true) -> String? {
        guard let (data, truncated) = readTailData(at: path, maxBytes: maxBytes) else { return nil }
        if alignLine && truncated, let nl = data.firstIndex(of: 0x0A) {
            let next = data.index(after: nl)
            return next < data.endIndex ? String(decoding: data[next...], as: UTF8.self) : nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func readHeadTailData(at path: String, headBytes: Int, tailBytes: Int) -> (head: Data, tail: Data, size: UInt64)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        let head = ((try? handle.seek(toOffset: 0)) != nil ? (try? handle.read(upToCount: Int(min(UInt64(headBytes), size)))) : nil) ?? Data()
        let tailLen = Int(min(UInt64(tailBytes), size)), tailOffset = size - UInt64(tailLen)
        let tail: Data = (tailOffset == 0 && tailLen <= head.count) ? head
            : (((try? handle.seek(toOffset: tailOffset)) != nil ? (try? handle.read(upToCount: tailLen)) : nil) ?? Data())
        return (head, tail, size)
    }

    static func gitTopLevel(for cwd: String) -> String? {
        guard !cwd.isEmpty, !cwd.contains("/.git") else { return nil }
        var cur = (cwd as NSString).standardizingPath
        while cur.count > 1 {
            if Darwin.access((cur as NSString).appendingPathComponent(".git"), F_OK) == 0 { return cur }
            let parent = (cur as NSString).deletingLastPathComponent
            if parent == cur { break }
            cur = parent
        }
        return nil
    }
}

// MARK: - Shared Read-Only SQLite Helpers (WAL + immutable=1 fallback)

enum AppSQLite {
    struct ConversationSummaryRow {
        let id, title, preview, lastModifiedRaw, workspacePath, status, agentName: String
        let parentId, battleId, winningId, rawAppDataDir, source: String
        let stepCount, nestingDepth: Int
        let notFullyIdle, killed: Bool
    }

    static func openReadOnly(at path: String) -> OpaquePointer? {
        guard AppFS.stat(path) != nil else { return nil }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        for (idx, uri) in AGYLocator.sqliteReadOnlyURIs(forPath: path).enumerated() {
            var db: OpaquePointer?
            if sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let opened = db {
                if idx == 0 { sqlite3_busy_timeout(opened, 200) }
                _ = sqlite3_exec(opened, "PRAGMA cache_size = -256; PRAGMA temp_store = MEMORY; PRAGMA mmap_size = 0;", nil, nil, nil)
                var probe: OpaquePointer?
                let ok = sqlite3_prepare_v2(opened, "SELECT 1 FROM sqlite_master LIMIT 1", -1, &probe, nil) == SQLITE_OK
                sqlite3_finalize(probe)
                if ok { return opened }
                sqlite3_close_v2(opened)
            } else if let opened = db { sqlite3_close_v2(opened) }
        }
        return nil
    }

    static func withReadOnly<T>(at path: String, _ body: (OpaquePointer) -> T?) -> T? {
        guard let db = openReadOnly(at: path) else { return nil }
        defer {
            sqlite3_close_v2(db)
            _ = sqlite3_release_memory(Int32.max)
        }
        return body(db)
    }

    static func tableColumns(in db: OpaquePointer, table: String) -> Set<String>? {
        var cols = Set<String>()
        let rc = stepEach(db, sql: "PRAGMA table_info(\(table))") { s in
            if let ptr = sqlite3_column_text(s, 1) { cols.insert(String(cString: ptr)) }
        }
        return rc == SQLITE_DONE ? cols : nil
    }

    @discardableResult
    static func stepEach(_ db: OpaquePointer, sql: String, onRow: (OpaquePointer) -> Void) -> Int32 {
        var stmt: OpaquePointer?
        let prep = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prep == SQLITE_OK, let s = stmt else {
            sqlite3_finalize(stmt)
            return prep
        }
        defer { sqlite3_finalize(s) }
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW { onRow(s) } else { return rc }
        }
    }

    static func text(_ stmt: OpaquePointer, _ col: Int32) -> String { sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? "" }

    static func bytes(_ stmt: OpaquePointer, _ col: Int32) -> Data? {
        let count = Int(sqlite3_column_bytes(stmt, col))
        guard count > 0 else { return nil }
        switch sqlite3_column_type(stmt, col) {
        case SQLITE_BLOB: return sqlite3_column_blob(stmt, col).map { Data(bytes: $0, count: count) }
        case SQLITE_TEXT: return sqlite3_column_text(stmt, col).map { Data(bytes: $0, count: count) }
        default: return nil
        }
    }

    static func readConversationSummaries(at dbPath: String) -> [ConversationSummaryRow]? {
        autoreleasepool {
            withReadOnly(at: dbPath) { db in
                guard let cols = tableColumns(in: db, table: "conversation_summaries"), cols.contains("conversation_id") else { return nil }
                func c(_ name: String, _ fb: String) -> String { cols.contains(name) ? name : fb }
                let previewExpr = cols.contains("preview") ? "SUBSTR(preview, 1, 512)" : "''"
                let sql = "SELECT conversation_id, \(c("title", "''")), \(previewExpr), \(c("step_count", "0")), \(c("last_modified_time", "''")), \(c("workspace_uris", "''")), \(c("status", "''")), \(c("agent_name", "''")), \(c("parent_conversation_id", "''")), \(c("nesting_depth", "0")), \(c("battle_id", "''")), \(c("winning_conversation_id", "''")), \(c("not_fully_idle", "0")), \(c("killed", "0")), \(c("app_data_dir", "''")), \(c("source", "''")) FROM conversation_summaries"
                var rows: [ConversationSummaryRow] = []
                let rc = stepEach(db, sql: sql) { s in
                    let cid = text(s, 0).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cid.isEmpty else { return }
                    rows.append(ConversationSummaryRow(
                        id: cid, title: text(s, 1), preview: text(s, 2), lastModifiedRaw: text(s, 4),
                        workspacePath: SessionLogic.parseWorkspaceURIsJSON(text(s, 5)).first ?? "",
                        status: text(s, 6), agentName: text(s, 7), parentId: text(s, 8),
                        battleId: text(s, 10), winningId: text(s, 11), rawAppDataDir: text(s, 14), source: text(s, 15),
                        stepCount: max(0, Int(sqlite3_column_int(s, 3))), nestingDepth: max(0, Int(sqlite3_column_int(s, 9))),
                        notFullyIdle: sqlite3_column_int(s, 12) != 0, killed: sqlite3_column_int(s, 13) != 0
                    ))
                }
                return rc == SQLITE_DONE ? rows : nil
            }
        }
    }
}

// MARK: - Shared FSEvents Watcher, Work-Item Scheduler, Overlay Panel & Menu Helpers

final class FSWatcher {
    private final class Box {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
    }
    private var stream: FSEventStreamRef?

    @discardableResult
    func start(paths: [String], latency: CFTimeInterval, flags: FSEventStreamCreateFlags, queue: DispatchQueue, onEvent: @escaping () -> Void) -> Bool {
        stop()
        guard !paths.isEmpty else { return false }
        let box = Box(onEvent)
        var ctx = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { ptr in
                guard let p = ptr else { return nil }
                _ = Unmanaged<Box>.fromOpaque(p).retain()
                return p
            },
            release: { ptr in if let p = ptr { Unmanaged<Box>.fromOpaque(p).release() } }, copyDescription: nil
        )
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in if let p = info { Unmanaged<Box>.fromOpaque(p).takeUnretainedValue().handler() } }
        guard let s = withExtendedLifetime(box, {
            FSEventStreamCreate(kCFAllocatorDefault, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        }) else { return false }
        FSEventStreamSetDispatchQueue(s, queue)
        if FSEventStreamStart(s) {
            stream = s
            return true
        }
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        return false
    }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        Self.teardown(s)
    }

    func stopAsync(on queue: DispatchQueue) {
        guard let s = stream else { return }
        stream = nil
        queue.async { Self.teardown(s) }
    }

    private static func teardown(_ s: FSEventStreamRef) {
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }
}

extension Optional where Wrapped == DispatchWorkItem {
    mutating func cancelAndClear() {
        self?.cancel()
        self = nil
    }

    mutating func schedule(after delay: TimeInterval, on queue: DispatchQueue = .main, onlyIfNil: Bool = false, _ block: @escaping () -> Void) {
        if onlyIfNil && self != nil { return }
        self?.cancel()
        let item = DispatchWorkItem(block: block)
        self = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

class FloatingOverlayPanel: NSPanel {
    var onCancelOperation: (() -> Void)?

    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        isMovable = false
        isMovableByWindowBackground = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
    }

    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancelOperation?() }
}

final class MenuActionTarget: NSObject {
    static let shared = MenuActionTarget()
    @objc func invoke(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }
}

extension NSApplication {
    func activateCompat() { if #available(macOS 14.0, *) { activate() } else { activate(ignoringOtherApps: true) } }
}

extension NSRunningApplication {
    @discardableResult
    func activateCompat() -> Bool { if #available(macOS 14.0, *) { return activate() } else { return activate(options: .activateIgnoringOtherApps) } }
}
