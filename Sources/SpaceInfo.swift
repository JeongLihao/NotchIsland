import AppKit

/// 读系统的「空间」信息（私有框架 SkyLight，Mission Control 用的那套）：
/// 每块屏幕当前在哪个空间、这个空间是普通桌面（0）还是全屏 / 分屏（4）。
/// 只读，不改任何东西；系统哪天改了接口，就返回 nil，由调用方退回别的判断。
enum SpaceInfo {
    static let fullscreenType = 4

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static let mainConnection: MainConnection? = {
        guard let symbol = dlsym(skyLight, "SLSMainConnectionID") ?? dlsym(skyLight, "CGSMainConnectionID") else { return nil }
        return unsafeBitCast(symbol, to: MainConnection.self)
    }()

    private static let copyDisplaySpaces: CopyDisplaySpaces? = {
        guard let symbol = dlsym(skyLight, "SLSCopyManagedDisplaySpaces")
                ?? dlsym(skyLight, "CGSCopyManagedDisplaySpaces") else { return nil }
        return unsafeBitCast(symbol, to: CopyDisplaySpaces.self)
    }()

    /// 这块屏幕当前空间的类型；拿不到就返回 nil
    static func currentSpaceType(of screen: NSScreen) -> Int? {
        guard let mainConnection, let copyDisplaySpaces,
              let displays = copyDisplaySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]],
              !displays.isEmpty else { return nil }
        let uuid = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            .map { CFUUIDCreateString(nil, $0) as String }
        // 「显示器使用独立空间」关掉时只有一条，标识是 Main
        let display = displays.first { ($0["Display Identifier"] as? String) == uuid }
            ?? (displays.count == 1 ? displays[0] : nil)
        guard let current = display?["Current Space"] as? [String: Any] else { return nil }
        return current["type"] as? Int
    }
}
