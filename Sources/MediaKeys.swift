import AppKit
import ApplicationServices

/// 拦截键盘上的音量、静音、亮度键，自己调节，这样系统自带的提示就不会出现。
/// 需要「辅助功能」权限；没授权时什么都不拦，系统照常处理。
@MainActor
final class MediaKeys {
    /// 调节完成后回调，让刘海立刻弹出提示
    var onChange: ((NotchModel.HUDKind, Float, Bool) -> Void)?
    /// 拦截装好后通知一次（之后亮度键由这里处理，不用再轮询亮度）
    var onActive: (() -> Void)?

    private var tap: CFMachPort?
    private var timer: Timer?

    // IOKit/hidsystem/ev_keymap.h 里的按键编号
    private enum Key: Int {
        case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    }

    init() {
        // 第一次启动时弹出系统的授权提示
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            installTap()
        } else {
            // 等用户去授权：授权后不用重启，自动装上，装好就停掉这个检查
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, AXIsProcessTrusted() else { return }
                    self.installTap()
                    if self.tap != nil {
                        self.timer?.invalidate()
                        self.timer = nil
                    }
                }
            }
        }
    }

    private func installTap() {
        let mask = CGEventMask(1 << NX_SYSDEFINED)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<MediaKeys>.fromOpaque(refcon).takeUnretainedValue()
            // 系统觉得处理太慢或用户输入被保护时会停用拦截，这里直接重新打开
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated { keys.reenable() }
                return Unmanaged.passUnretained(event)
            }
            guard type.rawValue == UInt32(NX_SYSDEFINED) else { return Unmanaged.passUnretained(event) }
            let handled = MainActor.assumeIsolated { keys.handle(event) }
            return handled ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        // 放到下一轮，确保外面已经设好回调
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onActive?() }
        }
    }

    private func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// 返回 true 表示这个按键由刘海岛处理了，不再交给系统
    private func handle(_ cgEvent: CGEvent) -> Bool {
        guard let event = NSEvent(cgEvent: cgEvent), event.subtype.rawValue == 8 else { return false }
        let data = event.data1
        guard let key = Key(rawValue: (data & 0xFFFF0000) >> 16) else { return false }
        let isDown = ((data & 0xFF00) >> 8) == 0xA
        // 按下时调节，松开的事件也吞掉，否则系统还会弹提示
        if isDown {
            // ⌥⇧ 一起按时细调（1/4 格），和系统习惯一致
            let fine = event.modifierFlags.contains([.option, .shift])
            let step: Float = fine ? 1.0 / 64 : 1.0 / 16
            switch key {
            case .soundUp: changeVolume(by: step)
            case .soundDown: changeVolume(by: -step)
            case .mute: toggleMute()
            case .brightnessUp: changeBrightness(by: step)
            case .brightnessDown: changeBrightness(by: -step)
            }
        }
        return true
    }

    private func changeVolume(by delta: Float) {
        guard let device = LevelMonitor.outputDevice(),
              let current = LevelMonitor.volume(of: device) else { return }
        // 和系统一样：对齐到格子上
        let steps: Float = abs(delta) < 1.0 / 16 ? 64 : 16
        let value = min(1, max(0, ((current + delta) * steps).rounded() / steps))
        LevelMonitor.setVolume(value, of: device)
        if value > 0 { LevelMonitor.setMuted(false, device) }
        onChange?(.volume, value, false)
    }

    private func toggleMute() {
        guard let device = LevelMonitor.outputDevice() else { return }
        let muted = !LevelMonitor.isMuted(device)
        LevelMonitor.setMuted(muted, device)
        onChange?(.volume, LevelMonitor.volume(of: device) ?? 0, muted)
    }

    private func changeBrightness(by delta: Float) {
        guard let current = LevelMonitor.brightness() else { return }
        let steps: Float = abs(delta) < 1.0 / 16 ? 64 : 16
        let value = min(1, max(0, ((current + delta) * steps).rounded() / steps))
        LevelMonitor.setBrightness(value)
        onChange?(.brightness, value, false)
    }
}
