import AppKit
import SwiftUI

struct Track: Equatable {
    var bundleID: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var position: Double
    var isPlaying: Bool
    var fetchedAt: Date

    var key: String { "\(bundleID)|\(title)|\(artist)|\(album)" }

    /// 没有歌手时（比如浏览器里的视频）显示来源应用的名字
    var subtitle: String {
        if !artist.isEmpty { return artist }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return "" }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

enum PlayerCommand: Int {
    // MediaRemote 的命令编号
    case playPause = 2
    case next = 4
    case previous = 5
}

/// 读取系统「正在播放」，任何应用（浏览器、网易云、QQ 音乐……）都能显示。
/// macOS 15.4 起只有 Apple 的进程能读 MediaRemote，所以让系统自带的 /usr/bin/perl
/// 加载 Resources/NowPlaying.dylib 来读，每秒输出一行 JSON。
@MainActor
final class MusicMonitor: ObservableObject {
    @Published private(set) var track: Track? {
        didSet { updatePauseTimer(old: oldValue) }
    }
    /// 暂停超过 10 分钟：收起的刘海不再显示这首歌，缩回小黑条
    @Published private(set) var pauseExpired = false
    private var pauseTimer: DispatchWorkItem?
    private static let pauseLinger: TimeInterval = 600

    /// 收起时是否显示封面和音柱：在放，或者暂停了还不到 10 分钟（音柱静止）
    var showsInCollapsed: Bool { track != nil && !pauseExpired }
    @Published private(set) var artwork: NSImage? {
        didSet { artworkTint = artwork.flatMap(Self.tint(of:)) }
    }
    /// 封面的主色，给音柱上色（像 iPhone 灵动岛）
    @Published private(set) var artworkTint: NSColor?

    private var artworkKey: String?
    private var process: Process?
    private var buffer = Data()

    nonisolated private static let library = Bundle.main.url(forResource: "NowPlaying", withExtension: "dylib")

    init() {
        startStream()
    }

    /// 开始播放、换歌时重新计时；刚暂停时开始数 10 分钟
    private func updatePauseTimer(old: Track?) {
        guard let track, !track.isPlaying else {
            pauseTimer?.cancel()
            pauseTimer = nil
            if pauseExpired { withAnimation(NotchModel.openSpring) { pauseExpired = false } }
            return
        }
        // 已经在数了（同一首歌一直暂停着）就不重置
        if old?.isPlaying == false, old?.key == track.key, pauseTimer != nil || pauseExpired { return }
        pauseTimer?.cancel()
        if pauseExpired { pauseExpired = false }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                withAnimation(NotchModel.closeSpring.delay(0.1)) { self?.pauseExpired = true }
            }
        }
        pauseTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseLinger, execute: work)
    }

    func position(at date: Date) -> Double {
        guard let t = track else { return 0 }
        let p = t.position + (t.isPlaying ? date.timeIntervalSince(t.fetchedAt) : 0)
        return t.duration > 0 ? min(max(0, p), t.duration) : max(0, p)
    }

    func send(_ command: PlayerCommand) {
        if command == .playPause, var current = track {
            current.position = position(at: Date())
            current.fetchedAt = Date()
            current.isPlaying.toggle()
            track = current
        }
        guard let process = Self.perl(function: "np_command") else { return }
        process.environment = ["NP_COMMAND": String(command.rawValue)]
        try? process.run()
    }

    private func startStream() {
        guard let process = Self.perl(function: "np_stream") else { return }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(data) }
            }
        }
        process.terminationHandler = { [weak self] _ in
            pipe.fileHandleForReading.readabilityHandler = nil
            // 意外退出就 2 秒后重启
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { self?.startStream() }
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            self.process = nil
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                apply(object)
            }
        }
    }

    private func apply(_ object: [String: Any]) {
        guard let title = object["title"] as? String, !title.isEmpty else {
            // 歌曲 / 视频关掉了：封面和音柱先淡出（过渡写在 CollapsedView 里），岛稍后再收窄
            if track != nil || artwork != nil {
                withAnimation(NotchModel.closeSpring.delay(0.1)) {
                    track = nil
                    artwork = nil
                }
            }
            artworkKey = nil
            return
        }
        let new = Track(
            bundleID: object["bundle"] as? String ?? "",
            title: title,
            artist: object["artist"] as? String ?? "",
            album: object["album"] as? String ?? "",
            duration: object["duration"] as? Double ?? 0,
            position: object["elapsed"] as? Double ?? 0,
            isPlaying: object["playing"] as? Bool ?? false,
            fetchedAt: Date()
        )
        // 辅助进程每秒报一次，但界面只在真有变化时才刷新：
        // 换歌、播放/暂停、时长变了，或进度和按时间推算的差了 1.5 秒以上（拖动了进度条）
        if let old = track,
           old.key == new.key,
           old.isPlaying == new.isPlaying,
           old.duration == new.duration,
           abs(position(at: new.fetchedAt) - new.position) < 1.5 {
            // 没变化，不刷新
        } else if track == nil {
            // 从没有到有：岛先变宽，封面和音柱随后弹出来
            withAnimation(NotchModel.openSpring) { track = new }
        } else {
            track = new
        }

        if let base64 = object["artwork"] as? String,
           let data = Data(base64Encoded: base64),
           let image = NSImage(data: data) {
            artwork = image
            artworkKey = new.key
        } else if new.key != artworkKey, artwork != nil {
            // 换歌了但新封面还没到
            artwork = nil
        }
    }

    /// 封面缩到 8×8 取平均色，再提亮、加一点饱和度，保证在黑色刘海上看得清
    private static func tint(of image: NSImage) -> NSColor? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        NSGraphicsContext.restoreGraphicsState()
        // 按饱和度加权，让鲜艳的颜色比灰白背景更有分量
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, weight: CGFloat = 0
        for x in 0..<8 {
            for y in 0..<8 {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let w = 0.15 + c.saturationComponent
                r += c.redComponent * w; g += c.greenComponent * w; b += c.blueComponent * w
                weight += w
            }
        }
        guard weight > 0 else { return nil }
        let average = NSColor(deviceRed: r / weight, green: g / weight, blue: b / weight, alpha: 1)
        return NSColor(
            deviceHue: average.hueComponent,
            saturation: min(1, average.saturationComponent * 1.3),
            brightness: max(0.85, average.brightnessComponent),
            alpha: 1
        )
    }

    nonisolated private static func perl(function: String) -> Process? {
        guard let library else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [
            "-e",
            """
            require DynaLoader;
            my $h = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
            my $s = DynaLoader::dl_find_symbol($h, $ARGV[1]) or die "no symbol";
            DynaLoader::dl_install_xsub("main::run", $s);
            run();
            """,
            library.path,
            function,
        ]
        return process
    }
}
