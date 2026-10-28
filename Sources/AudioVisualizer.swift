import Accelerate
import AppKit
import AudioToolbox
import CoreAudio

/// 实时电平：音频线程写，界面读。最近半秒内有声音才算「活的」，否则界面退回假动画
final class AudioLevels: @unchecked Sendable {
    static let shared = AudioLevels()
    private let lock = NSLock()
    private var bands: [Float] = [0, 0, 0, 0]
    private var lastSound: CFAbsoluteTime = 0

    func update(_ new: [Float], audible: Bool) {
        lock.lock()
        bands = new
        if audible { lastSound = CFAbsoluteTimeGetCurrent() }
        lock.unlock()
    }

    func live() -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        return CFAbsoluteTimeGetCurrent() - lastSound < 0.5 ? bands : nil
    }
}

/// 把一段段音频切成 4 个频段（低音 → 高音）的跳动幅度。在音频队列上运行，不碰界面
final class SpectrumAnalyzer {
    private static let log2n: vDSP_Length = 10
    private static let size = 1 << Int(log2n)   // 1024 点 FFT
    private static let hop = size / 2           // 每攒够 512 个新样本算一次（48kHz 下约 94 次 / 秒）
    /// 4 根音柱各管的频率范围（Hz）
    private static let edges: [Float] = [45, 180, 700, 2600, 9000]

    private let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
    private var window = [Float](repeating: 0, count: size)
    private var ring = [Float](repeating: 0, count: size)
    private var filled = 0
    private var sinceLast = 0
    private var sampleRate: Float = 48000
    /// 每个频段最近的峰值（自动增益：声音大小不同的歌都能跳满）
    private var peakDB: [Float] = [-30, -30, -30, -30]
    private var shown: [Float] = [0, 0, 0, 0]

    init() {
        vDSP_hann_window(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func setSampleRate(_ rate: Double) { sampleRate = Float(rate) }

    /// 收一段单声道样本，攒够了就分析一次并写进 AudioLevels
    func consume(_ samples: UnsafePointer<Float>, count: Int) {
        for i in 0..<count {
            ring[filled % Self.size] = samples[i]
            filled += 1
            sinceLast += 1
            if sinceLast >= Self.hop, filled >= Self.size {
                sinceLast = 0
                analyze()
            }
        }
        if filled > Self.size * 1000 { filled = filled % Self.size + Self.size }
    }

    private func analyze() {
        let n = Self.size
        // 环形缓冲按时间顺序摆好，加窗
        var frame = [Float](repeating: 0, count: n)
        let start = filled % n
        for i in 0..<n { frame[i] = ring[(start + i) % n] * window[i] }

        var rms: Float = 0
        vDSP_rmsqv(frame, 1, &rms, vDSP_Length(n))
        let audible = rms > 0.0005

        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var power = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                frame.withUnsafeBufferPointer { f in
                    f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
            }
        }

        let binWidth = sampleRate / Float(n)
        var levels = [Float](repeating: 0, count: 4)
        for band in 0..<4 {
            let lo = max(1, Int(Self.edges[band] / binWidth))
            let hi = min(n / 2 - 1, max(lo + 1, Int(Self.edges[band + 1] / binWidth)))
            var sum: Float = 0
            vDSP_sve(Array(power[lo..<hi]), 1, &sum, vDSP_Length(hi - lo))
            let db = 10 * log10(sum / Float(hi - lo) + 1e-12)
            // 峰值慢慢回落（约每秒 6dB），新的响声立刻顶上去
            peakDB[band] = max(db, peakDB[band] - 0.065)
            // 以最近峰值为满格，往下 26dB 为空
            let level = audible ? min(1, max(0, 1 - (peakDB[band] - db) / 26)) : 0
            // 上升立刻跟上，下落慢一点，看起来更有弹性
            shown[band] = max(level, shown[band] - 0.035)
            levels[band] = shown[band]
        }
        AudioLevels.shared.update(levels, audible: audible)
    }
}

/// 用系统音频抽头（macOS 14.2+）听「这台 Mac 正在放的声音」，只算电平，不录音、不保存。
/// 只在有东西在放、刘海看得见时运行；停了就整个拆掉，不占资源。
/// 建 / 拆抽头都在后台队列上做：第一次会等用户点系统的录音授权，不能卡住刘海。
final class AudioVisualizer: @unchecked Sendable {
    // 下面这些只在 control 队列上读写
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var wanted = false
    private var generation = 0

    private let control = DispatchQueue(label: "notch.audio.control")
    private let queue = DispatchQueue(label: "notch.audio", qos: .userInteractive)
    private let analyzer = SpectrumAnalyzer()

    var isRunning: Bool { control.sync { ioProc != nil } }

    /// 播放状态变了就调；暂停后等 3 秒再拆，避免切歌时反复建拆
    func setActive(_ active: Bool) {
        control.async { [self] in
            wanted = active
            generation += 1
            if active {
                if ioProc == nil { start() }
            } else if ioProc != nil {
                let mine = generation
                control.asyncAfter(deadline: .now() + 3) { [self] in
                    guard generation == mine, !wanted else { return }
                    stop()
                }
            }
        }
    }

    /// 输出设备换了（插耳机等），抽头要跟着重建
    func restart() {
        control.async { [self] in
            guard ioProc != nil else { return }
            stop()
            start()
        }
    }

    private func start() {
        guard #available(macOS 14.2, *) else { return }
        // 听所有进程的声音（刘海岛自己不出声，不用排除）
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return cleanup() }

        guard let output = Self.defaultOutputUID() else { return cleanup() }
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "刘海岛音柱",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        guard AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate) == noErr else { return cleanup() }

        // 抽头的格式（通常是 48kHz 双声道 Float32）
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(tap, &formatAddress, 0, nil, &size, &format) == noErr,
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return cleanup() }
        analyzer.setSampleRate(format.mSampleRate)
        let channels = Int(max(1, format.mChannelsPerFrame))
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0

        let analyzer = self.analyzer
        var mono = [Float](repeating: 0, count: 4096)
        let status = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, queue) { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = buffers.first, let data = first.mData else { return }
            let floats = data.assumingMemoryBound(to: Float.self)
            // 混成单声道：交错格式隔几个取一个，非交错直接用第一个声道
            let frames: Int
            if interleaved {
                frames = min(mono.count, Int(first.mDataByteSize) / (4 * channels))
                for i in 0..<frames { mono[i] = floats[i * channels] }
            } else {
                frames = min(mono.count, Int(first.mDataByteSize) / 4)
                for i in 0..<frames { mono[i] = floats[i] }
            }
            mono.withUnsafeBufferPointer { analyzer.consume($0.baseAddress!, count: frames) }
        }
        guard status == noErr, let ioProc, AudioDeviceStart(aggregate, ioProc) == noErr else { return cleanup() }
    }

    private func stop() {
        cleanup()
        AudioLevels.shared.update([0, 0, 0, 0], audible: false)
    }

    private func cleanup() {
        if let ioProc {
            AudioDeviceStop(aggregate, ioProc)
            AudioDeviceDestroyIOProcID(aggregate, ioProc)
        }
        ioProc = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        if #available(macOS 14.2, *), tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    private static func defaultOutputUID() -> String? {
        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(0)
        var deviceSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &defaultAddress, 0, nil, &deviceSize, &device
        ) == noErr else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }
}
