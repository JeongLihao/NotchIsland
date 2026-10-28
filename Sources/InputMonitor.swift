import AppKit
import Carbon

/// 切换输入法、开关大写锁定时让刘海闪一下当前状态。
/// 输入法用系统的分布式通知，大写锁定用修饰键变化事件，都不轮询。
@MainActor
final class InputMonitor {
    var onNotice: ((NotchModel.Notice) -> Void)?

    private var lastSource: String?
    private var capsOn = NSEvent.modifierFlags.contains(.capsLock)
    private var monitors: [Any] = []

    init() {
        lastSource = Self.currentSource()?.name
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sourceChanged() }
        }

        // 在别的应用里按走全局监听，刘海是活动窗口时走本地监听
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
            return event
        }) { monitors.append(m) }
    }

    private func sourceChanged() {
        guard let source = Self.currentSource(), source.name != lastSource else { return }
        lastSource = source.name
        onNotice?(NotchModel.Notice(badge: source.badge, text: source.name))
    }

    private func flagsChanged(_ event: NSEvent) {
        let on = event.modifierFlags.contains(.capsLock)
        guard on != capsOn else { return }
        capsOn = on
        onNotice?(NotchModel.Notice(
            symbol: on ? "capslock.fill" : "capslock",
            text: on ? "大写锁定 已开启" : "大写锁定 已关闭",
            tint: on ? .green : nil
        ))
    }

    /// 当前输入法的名字，以及按语言显示的小字（中 / あ / 한 / A）
    private static func currentSource() -> (name: String, badge: String)? {
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard let namePointer = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) else { return nil }
        let name = Unmanaged<CFString>.fromOpaque(namePointer).takeUnretainedValue() as String
        var language = ""
        if let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages),
           let languages = Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue() as? [String] {
            language = languages.first ?? ""
        }
        let badge: String
        if language.hasPrefix("zh") { badge = "中" }
        else if language.hasPrefix("ja") { badge = "あ" }
        else if language.hasPrefix("ko") { badge = "한" }
        else { badge = "A" }
        // 系统拼音叫「Pinyin – Simplified」之类，去掉后半截更短
        let short = name.components(separatedBy: " – ").first ?? name
        return (short, badge)
    }
}
