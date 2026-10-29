import AppKit
import AudioToolbox
import CoreAudio

/// 音量或亮度变了就通知刘海弹提示。
/// 音量用 CoreAudio 的变化通知，不轮询；亮度没有公开的通知，只在没接管亮度键时低频轮询。
@MainActor
final class LevelMonitor {
    var onChange: ((NotchModel.HUDKind, Float, Bool) -> Void)?
    /// 输出设备变了（连上耳机、切到外接音箱……）：(图标, 设备名)
    var onRouteChange: ((String, String) -> Void)?

    /// 亮度键由 MediaKeys 接管后就不用轮询亮度了
    var pollsBrightness = true {
        didSet { updateBrightnessTimer() }
    }

    private var device: AudioDeviceID?
    private var lastVolume: Float?
    private var lastMuted: Bool?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var sourceListener: AudioObjectPropertyListenerBlock?
    private var lastRoute: String?
    /// 换设备后音量会跳到新设备的值，这段时间不弹音量提示，免得盖掉设备提示
    private var quietUntil = Date.distantPast

    private var brightnessTimer: Timer?
    private var lastBrightness: Float?
    private var brightnessActiveUntil = Date.distantPast

    private static var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    private static var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    /// 内置输出的「数据源」：扬声器 / 插了线的耳机
    private static var dataSourceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDataSource,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    init() {
        // 切换输出设备（比如连上耳机）时重新挂监听，并提示换到了哪个设备
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &Self.defaultDeviceAddress, DispatchQueue.main
        ) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachOutputDevice(announce: true) }
        }
        attachOutputDevice(announce: false)
        updateBrightnessTimer()
    }

    // MARK: 音量

    private func attachOutputDevice(announce: Bool) {
        if let old = device, let listener = volumeListener {
            AudioObjectRemovePropertyListenerBlock(old, &Self.volumeAddress, DispatchQueue.main, listener)
            AudioObjectRemovePropertyListenerBlock(old, &Self.muteAddress, DispatchQueue.main, listener)
        }
        if let old = device, let listener = sourceListener {
            AudioObjectRemovePropertyListenerBlock(old, &Self.dataSourceAddress, DispatchQueue.main, listener)
        }
        guard let new = Self.outputDevice() else { return }
        device = new
        lastVolume = Self.volume(of: new)
        lastMuted = Self.isMuted(new)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.volumeChanged() }
        }
        volumeListener = listener
        AudioObjectAddPropertyListenerBlock(new, &Self.volumeAddress, DispatchQueue.main, listener)
        AudioObjectAddPropertyListenerBlock(new, &Self.muteAddress, DispatchQueue.main, listener)
        if AudioObjectHasProperty(new, &Self.dataSourceAddress) {
            let source: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.announceRoute(true) }
            }
            sourceListener = source
            AudioObjectAddPropertyListenerBlock(new, &Self.dataSourceAddress, DispatchQueue.main, source)
        } else {
            sourceListener = nil
        }
        announceRoute(announce)
    }

    private func volumeChanged() {
        guard let device, let volume = Self.volume(of: device) else { return }
        let muted = Self.isMuted(device)
        guard volume != lastVolume || muted != lastMuted else { return }
        lastVolume = volume
        lastMuted = muted
        guard Date() >= quietUntil else { return }
        onChange?(.volume, volume, muted)
    }

    // MARK: 输出设备

    /// 系统有时会连发两次变化通知，同一个设备只提示一次
    private func announceRoute(_ announce: Bool) {
        guard let device else { return }
        let source = Self.uint32(of: device, &Self.dataSourceAddress)
        let route = "\(device)-\(source)"
        guard route != lastRoute else { return }
        lastRoute = route
        guard announce else { return }
        quietUntil = Date().addingTimeInterval(0.6)
        lastVolume = Self.volume(of: device)
        lastMuted = Self.isMuted(device)
        let isHeadphoneJack = source == 0x6864_706E // 'hdpn'
        let name = isHeadphoneJack ? "耳机" : (Self.name(of: device) ?? "扬声器")
        onRouteChange?(Self.symbol(for: device, name: name, headphoneJack: isHeadphoneJack), name)
    }

    private static func symbol(for device: AudioDeviceID, name: String, headphoneJack: Bool) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") { return "beats.headphones" }
        if headphoneJack || lower.contains("耳机") || lower.contains("headphone") { return "headphones" }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        switch uint32(of: device, &address) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        default: return "hifispeaker.fill"
        }
    }

    private static func name(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func uint32(of device: AudioDeviceID, _ address: inout AudioObjectPropertyAddress) -> UInt32 {
        guard AudioObjectHasProperty(device, &address) else { return 0 }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    static func outputDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultDeviceAddress, 0, nil, &size, &id)
        return status == noErr ? id : nil
    }

    static func volume(of device: AudioDeviceID) -> Float? {
        guard AudioObjectHasProperty(device, &volumeAddress) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    static func isMuted(_ device: AudioDeviceID) -> Bool { mutedState(device) ?? false }

    static func mutedState(_ device: AudioDeviceID) -> Bool? {
        guard AudioObjectHasProperty(device, &muteAddress) else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &value)
        return status == noErr ? value != 0 : nil
    }

    @discardableResult
    static func setVolume(_ value: Float, of device: AudioDeviceID) -> Bool {
        var value = Float32(value)
        return AudioObjectSetPropertyData(device, &volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    @discardableResult
    static func setMuted(_ muted: Bool, _ device: AudioDeviceID) -> Bool {
        guard AudioObjectHasProperty(device, &muteAddress) else { return false }
        var value = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(device, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    // MARK: 亮度（私有框架 DisplayServices）

    private func updateBrightnessTimer() {
        brightnessTimer?.invalidate()
        brightnessTimer = nil
        lastBrightness = nil
        guard pollsBrightness else { return }
        brightnessTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBrightness() }
        }
        brightnessTimer?.tolerance = 0.1
    }

    private func checkBrightness() {
        guard let brightness = Self.brightness() else { return }
        if let old = lastBrightness {
            let delta = abs(brightness - old)
            // 自动亮度是缓慢变化的，用阈值把它挡掉；按键触发后的渐变过程照常跟随
            if delta > 0.02 || (delta > 0.0005 && Date() < brightnessActiveUntil) {
                brightnessActiveUntil = Date().addingTimeInterval(1.5)
                onChange?(.brightness, brightness, false)
            }
        }
        lastBrightness = brightness
    }

    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (UInt32, Float) -> Int32

    private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)

    private static let getBrightness: GetBrightness? = {
        guard let symbol = dlsym(displayServices, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: GetBrightness.self)
    }()

    private static let setBrightnessFn: SetBrightness? = {
        guard let symbol = dlsym(displayServices, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: SetBrightness.self)
    }()

    static func brightness() -> Float? {
        guard let getBrightness else { return nil }
        var value: Float = 0
        return getBrightness(CGMainDisplayID(), &value) == 0 ? value : nil
    }

    @discardableResult
    static func setBrightness(_ value: Float) -> Bool {
        guard let setBrightnessFn else { return false }
        return setBrightnessFn(CGMainDisplayID(), value) == 0
    }
}
