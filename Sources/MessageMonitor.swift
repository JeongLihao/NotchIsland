import AppKit
import ApplicationServices
import SwiftUI

/// 消息提醒：系统通知横幅弹出时，用辅助功能读出它的内容（应用、标题、正文），在刘海里显示。
/// macOS 不让普通应用直接读别的应用的通知，所以只能「看」横幅；横幅本身照常弹出。
/// 消息只放在内存里，退出就没了。
@MainActor
final class MessageMonitor: ObservableObject {
    struct Message: Identifiable, Equatable {
        let id: String
        let app: String
        let appURL: URL?
        let icon: NSImage?
        let title: String
        let body: String
        let date: Date

        static func == (a: Message, b: Message) -> Bool { a.id == b.id }

        /// 一行摘要：「张三：晚上吃什么」
        var summary: String {
            if title.isEmpty { return body }
            if body.isEmpty { return title }
            return "\(title)：\(body)"
        }
    }

    @Published private(set) var messages: [Message] = []
    @Published private(set) var unread = 0

    var onMessage: ((Message) -> Void)?

    private var observer: AXObserver?
    private var root: AXUIElement?
    private var seen: Set<String> = []
    private var scanPending = false

    private static let bundleID = "com.apple.notificationcenterui"
    private static let keep = 6

    init() {
        attach()
        // 通知中心进程重启后（比如系统更新、被杀掉）重新挂上
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleID else { return }
            MainActor.assumeIsolated { self?.attach() }
        }
    }

    /// 展开刘海看过之后清掉未读
    func markRead() {
        if unread != 0 { unread = 0 }
    }

    func clear() {
        withAnimation(NotchModel.closeSpring) {
            messages.removeAll()
            unread = 0
        }
    }

    /// 跳到消息对应的地方：
    /// - Mac 上装了这个应用：直接打开 Mac 版。不去「点」系统横幅——iPhone 转发来的通知，
    ///   点横幅会打开「iPhone 镜像」，而用户明明可以在 Mac 上回复。
    /// - Mac 上没有这个应用：说明通知来自 iPhone，也不开 iPhone 镜像，调用 fallback（展开刘海）。
    /// - 永远不打开「iPhone镜像」：iPhone 转发来的通知来源就是它，打开会去连 iPhone，用户不要。
    func jump(to message: Message, fallback: @escaping () -> Void) {
        guard let url = message.appURL, !Self.isBlocked(url) else { return fallback() }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            guard error != nil else { return }
            DispatchQueue.main.async { fallback() }
        }
    }

    // MARK: 监听横幅

    func attach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else {
            // 还没授权辅助功能或进程不在：授权后会随着通知中心重启 / 浮屿重启生效
            return
        }
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<MessageMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.scheduleScan() }
        }
        var created: AXObserver?
        guard AXObserverCreate(app.processIdentifier, callback, &created) == .success, let created else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let me = Unmanaged.passUnretained(self).toOpaque()
        // 横幅出现时窗口里的布局会变
        for name in [kAXWindowCreatedNotification, kAXLayoutChangedNotification] {
            AXObserverAddNotification(created, root, name as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        self.root = root
        // 已经在屏幕上的算旧的，不提醒
        for banner in banners() { seen.insert(banner.id) }
    }

    /// 一次横幅会连着来好几个事件，合并成一次扫描
    private func scheduleScan() {
        guard !scanPending else { return }
        scanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scanPending = false
                self.scan()
            }
        }
    }

    private func scan() {
        for banner in banners() where !seen.contains(banner.id) {
            seen.insert(banner.id)
            guard let message = Self.message(from: banner) else { continue }
            withAnimation(NotchModel.openSpring) {
                messages.insert(message, at: 0)
                if messages.count > Self.keep { messages.removeLast(messages.count - Self.keep) }
                unread += 1
            }
            onMessage?(message)
        }
        if seen.count > 500 { seen = Set(seen.suffix(200)) }
    }

    // MARK: 读辅助功能结构

    private struct Banner {
        let id: String
        let element: AXUIElement
    }

    /// 通知中心窗口里所有的横幅（子角色 AXNotificationCenterBanner）
    private func banners() -> [Banner] {
        guard let root else { return [] }
        var found: [Banner] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 10 else { return }
            if Self.attribute(element, kAXSubroleAttribute) == "AXNotificationCenterBanner" {
                let id = Self.attribute(element, kAXIdentifierAttribute)
                    ?? Self.attribute(element, kAXDescriptionAttribute) ?? ""
                if !id.isEmpty { found.append(Banner(id: id, element: element)) }
                return
            }
            for child in Self.children(element) { walk(child, depth + 1) }
        }
        walk(root, 0)
        return found
    }

    private static func message(from banner: Banner) -> Message? {
        var title = "", subtitle = "", body = ""
        for child in children(banner.element) {
            let value = attribute(child, kAXValueAttribute) ?? ""
            switch attribute(child, kAXIdentifierAttribute) {
            case "title": title = value
            case "subtitle": subtitle = value
            case "body": body = value
            default: break
            }
        }
        guard !(title.isEmpty && body.isEmpty) else { return nil }
        // 描述是「应用名 标题, 副标题, 正文」，应用名在标题前面
        let description = attribute(banner.element, kAXDescriptionAttribute) ?? ""
        var app = ""
        if !title.isEmpty, let range = description.range(of: " " + title) {
            app = String(description[..<range.lowerBound])
        } else {
            app = description.components(separatedBy: " ").first ?? ""
        }
        let running = NSWorkspace.shared.runningApplications.first { $0.localizedName == app }
        // 应用没在运行时按名字找安装位置（「脚本编辑器」这类系统应用也能找到）
        let found = running?.bundleURL ?? installedApp(named: app)
        // 来源是「iPhone镜像」（iPhone 转发的通知）时不记应用，点了就展开浮屿；图标照用，一看就知道来自 iPhone
        let appURL = found.flatMap { isBlocked($0) ? nil : $0 }
        // 有副标题时（聊天软件常把发送人放这里）拼到标题后面
        let fullTitle = subtitle.isEmpty ? title : (title.isEmpty ? subtitle : "\(title) · \(subtitle)")
        return Message(
            id: banner.id,
            app: app,
            appURL: appURL,
            icon: running?.icon ?? found.map { NSWorkspace.shared.icon(forFile: $0.path) },
            title: fullTitle,
            body: body,
            date: Date()
        )
    }

    /// 按显示名（会是中文，如「脚本编辑器」）找已安装的应用；只在应用没运行时用，结果缓存
    private static var installed: [String: URL]?
    private static func installedApp(named name: String) -> URL? {
        if installed == nil {
            var map: [String: URL] = [:]
            let fm = FileManager.default
            for dir in ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"] {
                for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where item.hasSuffix(".app") {
                    let path = dir + "/" + item
                    let url = URL(fileURLWithPath: path)
                    map[fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")] = url
                    map[String(item.dropLast(4))] = url
                }
            }
            installed = map
        }
        return installed?[name]
    }

    /// 永远不替用户打开的应用
    private static let neverOpen: Set<String> = ["com.apple.ScreenContinuity"]  // iPhone镜像

    static func isBlocked(_ url: URL) -> Bool {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return false }
        return neverOpen.contains(id)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return (value as? String)?.replacingOccurrences(of: "\n", with: " ")
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }
}

