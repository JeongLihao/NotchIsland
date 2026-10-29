import AppKit
import ImageIO

/// 刚截的图、刚下载完的文件：自动放进暂存区。
/// 只在截图文件夹和「下载」文件夹有变化时检查（目录变化事件），不轮询。
/// 截图认系统打的「屏幕截图」标记，下载认浏览器写的「下载来源」标记，不靠文件名猜。
@MainActor
final class ArrivalWatcher {
    enum Kind { case screenshot, download }

    var onArrival: ((URL, Kind) -> Void)?

    private var sources: [DispatchSourceFileSystemObject] = []
    private var known: [URL: Set<String>] = [:]
    private var pending: Set<URL> = []
    private struct Candidate {
        var attempts = 0
        var size: Int64?
        var modified: Date?
    }
    private var candidates: [URL: Candidate] = [:]
    private var retry: DispatchWorkItem?

    /// 浏览器下载到一半的临时文件
    private static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "tmp", "opdownload"]

    init(folders suppliedFolders: [URL]? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let downloads = home.appendingPathComponent("Downloads")
        var folders = [downloads, Self.screenshotFolder(home: home)]
        if folders[0].standardizedFileURL == folders[1].standardizedFileURL { folders.removeLast() }
        for folder in suppliedFolders ?? folders { watch(folder) }
    }

    deinit {
        retry?.cancel()
        for source in sources { source.cancel() }
    }

    /// 截图保存位置：用户在「截屏」里改过就用改过的，默认是桌面
    private static func screenshotFolder(home: URL) -> URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return home.appendingPathComponent("Desktop")
    }

    private func watch(_ folder: URL) {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        // 已经在的文件不算新来的
        known[folder] = Set(Self.names(in: folder))
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleScan(folder) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        sources.append(source)
    }

    /// 截图和下载落盘时会连着改好几次（临时文件、改名、写标记），等 0.6 秒再看
    private func scheduleScan(_ folder: URL) {
        guard !pending.contains(folder) else { return }
        pending.insert(folder)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                self?.pending.remove(folder)
                self?.scan(folder)
            }
        }
    }

    private func scan(_ folder: URL) {
        let now = Set(Self.names(in: folder))
        let added = now.subtracting(known[folder] ?? [])
        known[folder] = now
        for name in added.sorted() {
            let url = folder.appendingPathComponent(name)
            guard !Self.partialExtensions.contains(url.pathExtension.lowercased()) else { continue }
            if candidates[url] == nil { candidates[url] = Candidate() }
        }
        if retry == nil { checkCandidates() }
    }

    /// 来源标记可能晚于文件出现；只对新文件有限重试，并等待大小和修改时间稳定。
    private func checkCandidates() {
        retry?.cancel()
        retry = nil
        for url in Array(candidates.keys) {
            guard var candidate = candidates[url] else { continue }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else {
                candidates.removeValue(forKey: url)
                continue
            }
            let size = (attributes[.size] as? NSNumber)?.int64Value
            let modified = attributes[.modificationDate] as? Date
            let stable = candidate.attempts > 0 && size == candidate.size && modified == candidate.modified
            candidate.attempts += 1
            candidate.size = size
            candidate.modified = modified
            let kind: Kind?
            if Self.hasAttribute(url, "com.apple.metadata:kMDItemIsScreenCapture") {
                kind = .screenshot
            } else if Self.hasAttribute(url, "com.apple.metadata:kMDItemWhereFroms") {
                kind = .download
            } else {
                kind = nil
            }
            if stable, let kind {
                candidates.removeValue(forKey: url)
                onArrival?(url, kind)
            } else if candidate.attempts >= 10 {
                candidates.removeValue(forKey: url)
            } else {
                candidates[url] = candidate
            }
        }
        guard !candidates.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.checkCandidates() }
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    private static func hasAttribute(_ url: URL, _ name: String) -> Bool {
        getxattr(url.path, name, nil, 0, 0, 0) >= 0
    }

    /// 提示里用的小缩略图：图片按 64 像素缩小读（5K 截图也不会整张载入内存），其他文件用图标
    static func thumbnail(for url: URL) -> NSImage {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceThumbnailMaxPixelSize: 64,
               kCGImageSourceCreateThumbnailWithTransform: true,
           ] as CFDictionary) {
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
