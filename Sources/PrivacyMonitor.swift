import AppKit
import CoreAudio
import CoreMediaIO
import SwiftUI

/// 有应用在用麦克风或摄像头时，刘海上亮小点（麦克风橙色、摄像头绿色），刚打开时提示一下是谁在用。
/// 麦克风：CoreAudio 的「进程对象」能精确知道哪个进程在录音（只放音乐不会误报）；
/// 摄像头：CoreMediaIO 的「设备正在被使用」。两者都是变化通知，不轮询。
@MainActor
final class PrivacyMonitor: ObservableObject {
    @Published private(set) var micActive = false
    @Published private(set) var cameraActive = false

    /// 刚开始使用时回调：(是不是摄像头, 使用者的名字)
    var onStart: ((Bool, String?) -> Void)?

    private var processes: Set<AudioObjectID> = []
    private var cameras: Set<CMIOObjectID> = []
    private var micListener: AudioObjectPropertyListenerBlock?
    private var cameraListener: CMIOObjectPropertyListenerBlock?

    private static var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private static var runningInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunningInput,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private static var cameraListAddress = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
    )
    private static var cameraRunningAddress = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
    )

    init() {
        micListener = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateMic(announce: true) }
        }
        cameraListener = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateCamera(announce: true) }
        }
        // 有进程开始 / 停止使用音频、插拔摄像头时，重新挂监听
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &Self.processListAddress, DispatchQueue.main
        ) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachProcesses() }
        }
        CMIOObjectAddPropertyListenerBlock(
            CMIOObjectID(kCMIOObjectSystemObject), &Self.cameraListAddress, DispatchQueue.main
        ) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachCameras() }
        }
        attachProcesses(announce: false)
        attachCameras(announce: false)
    }

    // MARK: 麦克风

    private func attachProcesses(announce: Bool = true) {
        guard let micListener else { return }
        let current = Set(Self.audioObjects(AudioObjectID(kAudioObjectSystemObject), &Self.processListAddress))
        for gone in processes.subtracting(current) {
            AudioObjectRemovePropertyListenerBlock(gone, &Self.runningInputAddress, DispatchQueue.main, micListener)
        }
        for new in current.subtracting(processes) {
            AudioObjectAddPropertyListenerBlock(new, &Self.runningInputAddress, DispatchQueue.main, micListener)
        }
        processes = current
        updateMic(announce: announce)
    }

    private func updateMic(announce: Bool) {
        // 浮屿自己不算：现在它不录任何声音，留着这道过滤是保险
        // （以前读系统声音做音柱时，系统会把浮屿算作在录入，一放歌就亮橙点）
        let me = ProcessInfo.processInfo.processIdentifier
        let recording = processes.filter {
            Self.uint32(of: $0, &Self.runningInputAddress) != 0 && Self.pid(of: $0) != me
        }
        let active = !recording.isEmpty
        guard active != micActive else { return }
        withAnimation(NotchModel.hoverSpring) { micActive = active }
        if active, announce { onStart?(false, recording.lazy.compactMap(Self.appName).first) }
    }

    /// 进程的应用名。浏览器之类的辅助进程（com.google.Chrome.helper）往上找到主应用
    private static func appName(of process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr,
              let bundleID = value?.takeRetainedValue() as String?, !bundleID.isEmpty else { return nil }
        var parts = bundleID.split(separator: ".")
        while parts.count >= 2 {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: parts.joined(separator: ".")) {
                return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            }
            parts.removeLast()
        }
        return nil
    }

    // MARK: 摄像头

    private func attachCameras(announce: Bool = true) {
        guard let cameraListener else { return }
        let current = Set(Self.cameraObjects())
        for gone in cameras.subtracting(current) {
            CMIOObjectRemovePropertyListenerBlock(gone, &Self.cameraRunningAddress, DispatchQueue.main, cameraListener)
        }
        for new in current.subtracting(cameras) {
            CMIOObjectAddPropertyListenerBlock(new, &Self.cameraRunningAddress, DispatchQueue.main, cameraListener)
        }
        cameras = current
        updateCamera(announce: announce)
    }

    private func updateCamera(announce: Bool) {
        let active = cameras.contains { camera in
            var value: UInt32 = 0
            var used: UInt32 = 0
            let status = CMIOObjectGetPropertyData(
                camera, &Self.cameraRunningAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value
            )
            return status == 0 && value != 0
        }
        guard active != cameraActive else { return }
        withAnimation(NotchModel.hoverSpring) { cameraActive = active }
        if active, announce { onStart?(true, nil) }
    }

    // MARK: 读属性

    private static func audioObjects(_ object: AudioObjectID, _ address: inout AudioObjectPropertyAddress) -> [AudioObjectID] {
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func pid(of process: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr ? value : -1
    }

    private static func uint32(of object: AudioObjectID, _ address: inout AudioObjectPropertyAddress) -> UInt32 {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func cameraObjects() -> [CMIOObjectID] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &cameraListAddress, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &cameraListAddress, 0, nil, size, &used, &ids) == 0 else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }
}
