import AppKit

/// Runtime-resolved SkyLight private-API wrappers for fullscreen notch float & detection.
private enum SkyLight {
    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW)

    static func sym<T>(_ name: String, _ type: T.Type) -> T? {
        guard let h = handle, let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    static func mainConnection() -> Int32? {
        typealias Fn = @convention(c) () -> Int32
        guard let c = sym("SLSMainConnectionID", Fn.self)?(), c != 0 else { return nil }
        return c
    }
}

final class FullscreenSpace {
    static let shared = FullscreenSpace()
    private typealias CGSSpaceID = UInt64
    private typealias F_Create = @convention(c) (Int32, Int32, CFDictionary?) -> CGSSpaceID
    private typealias F_Level = @convention(c) (Int32, CGSSpaceID, Int32) -> Int32
    private typealias F_Show = @convention(c) (Int32, CFArray) -> Int32
    private typealias F_Add = @convention(c) (Int32, CGSSpaceID, CFArray, Int32) -> Int32
    private typealias F_Remove = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private var conn: Int32 = 0
    private var space: CGSSpaceID = 0
    private var addFn: F_Add?
    private var removeFn: F_Remove?

    private init() {
        guard let c = SkyLight.mainConnection(),
              let create = SkyLight.sym("SLSSpaceCreate", F_Create.self),
              let setLevel = SkyLight.sym("SLSSpaceSetAbsoluteLevel", F_Level.self),
              let show = SkyLight.sym("SLSShowSpaces", F_Show.self),
              let add = SkyLight.sym("SLSSpaceAddWindowsAndRemoveFromSpaces", F_Add.self),
              let rem = SkyLight.sym("SLSRemoveWindowsFromSpaces", F_Remove.self) else { return }
        let sid = create(c, 1, nil)
        guard sid != 0 else { return }
        _ = setLevel(c, sid, Int32.max)
        _ = show(c, [NSNumber(value: sid)] as CFArray)
        conn = c
        space = sid
        addFn = add
        removeFn = rem
    }

    func add(_ window: NSWindow) {
        guard space != 0, window.windowNumber > 0 else { return }
        _ = addFn?(conn, space, [window.windowNumber] as CFArray, 7)
    }

    func remove(_ window: NSWindow) {
        guard space != 0, window.windowNumber > 0 else { return }
        _ = removeFn?(conn, [window.windowNumber] as CFArray, [NSNumber(value: space)] as CFArray)
    }
}

final class FullscreenDetector {
    static let shared = FullscreenDetector()
    private typealias F_CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private let conn: Int32
    private let copySpaces: F_CopySpaces?

    private init() {
        let c = SkyLight.mainConnection() ?? 0
        let copy = c != 0 ? (SkyLight.sym("SLSCopyManagedDisplaySpaces", F_CopySpaces.self) ?? SkyLight.sym("CGSCopyManagedDisplaySpaces", F_CopySpaces.self)) : nil
        conn = c
        copySpaces = copy
    }

    func isFullscreen(displayUUID: String) -> Bool {
        guard let displays = copySpaces?(conn)?.takeRetainedValue() as? [[String: Any]] else { return false }
        for d in displays where d["Display Identifier"] as? String == displayUUID {
            guard let cur = d["Current Space"] as? [String: Any],
                  let activeID = (cur["ManagedSpaceID"] as? NSNumber)?.uint64Value,
                  let spaces = d["Spaces"] as? [[String: Any]] else { return false }
            return spaces.first { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value == activeID }?["TileLayoutManager"] != nil
        }
        return false
    }
}
