import XCTest
import Darwin
@testable import NotchIsland

final class BehaviorTests: XCTestCase {
    /// 全屏判断：用 10-31 实测记下的窗口位置（屏幕 1408×881，菜单栏高 30）
    @MainActor
    func testFullscreenDetection() {
        let screen = CGSize(width: 1408, height: 881)
        // Edge 全屏：拆成标签栏、地址栏、工具条、网页内容，没有一个整屏大，但合起来铺满
        let edge: [(pid: pid_t, bounds: CGRect)] = [
            (1, CGRect(x: 0, y: 0, width: 1408, height: 41)),
            (1, CGRect(x: 0, y: 41, width: 1408, height: 40)),
            (1, CGRect(x: 0, y: 0, width: 1408, height: 117)),
            (1, CGRect(x: 0, y: 81, width: 1408, height: 800)),
        ]
        XCTAssertTrue(NotchController.coversScreen(edge, screen: screen))
        // 普通全屏应用：一个整屏大的窗口
        XCTAssertTrue(NotchController.coversScreen([(2, CGRect(x: 0, y: 0, width: 1408, height: 881))], screen: screen))
        // Edge 平时最大化：盖不到菜单栏那一条，不算全屏
        XCTAssertFalse(NotchController.coversScreen([(1, CGRect(x: 4, y: 30, width: 1400, height: 761))], screen: screen))
        // 分屏：两个应用各占一半，也是全屏空间
        XCTAssertTrue(NotchController.coversScreen([
            (1, CGRect(x: 0, y: 0, width: 704, height: 881)),
            (2, CGRect(x: 704, y: 0, width: 704, height: 881)),
        ], screen: screen))
        // 平时桌面上两个窗口并排摆满（菜单栏下面），不算
        XCTAssertFalse(NotchController.coversScreen([
            (1, CGRect(x: 0, y: 30, width: 704, height: 851)),
            (2, CGRect(x: 704, y: 30, width: 704, height: 851)),
        ], screen: screen))
    }

    /// iPhone 转发的通知来源是「iPhone镜像」，浮屿永远不能打开它；别的应用照常可以打开
    @MainActor
    func testNeverOpensIPhoneMirroring() {
        XCTAssertTrue(MessageMonitor.isBlocked(URL(fileURLWithPath: "/System/Applications/iPhone Mirroring.app")))
        XCTAssertFalse(MessageMonitor.isBlocked(URL(fileURLWithPath: "/System/Applications/Utilities/Script Editor.app")))
        XCTAssertFalse(MessageMonitor.isBlocked(URL(fileURLWithPath: "/System/Applications/Messages.app")))
    }

    func testInterruptedNoticeResumesBeforeWaitingMessages() {
        var queue = NoticeQueue<String>()
        queue.append("下一条消息", duration: 5)
        queue.append("被音量打断的消息", duration: 4, first: true)
        let resumed = queue.pop()
        XCTAssertEqual(resumed?.value, "被音量打断的消息")
        XCTAssertEqual(resumed?.duration, 4)
        XCTAssertEqual(queue.pop()?.value, "下一条消息")
        XCTAssertNil(queue.pop())
    }

    func testBacklogIsBoundedDeduplicatedAndExpires() {
        let now = Date(timeIntervalSince1970: 100)
        var queue = NoticeQueue<String>()
        for index in 0..<12 { queue.append("\(index)", duration: 5, now: now) }
        queue.append("11", duration: 3, now: now)
        XCTAssertEqual(queue.pop(now: now)?.value, "4")
        var remaining: [String] = []
        while let entry = queue.pop(now: now) { remaining.append(entry.value) }
        XCTAssertEqual(remaining, ["5", "6", "7", "8", "9", "10", "11"])
        queue.append("过时提示", duration: 5, now: now)
        XCTAssertNil(queue.pop(now: now.addingTimeInterval(30)))
        queue.append("已读", duration: 5)
        queue.clear()
        XCTAssertNil(queue.pop())
    }

    func testMediaKeyFailurePassesBothEdgesToSystem() {
        var routing = MediaKeyRouting()
        XCTAssertFalse(routing.route(code: 0, isDown: true, handled: false))
        XCTAssertFalse(routing.route(code: 0, isDown: false))
        XCTAssertTrue(routing.route(code: 2, isDown: true, handled: true))
        XCTAssertTrue(routing.route(code: 2, isDown: false))
        XCTAssertFalse(routing.route(code: 2, isDown: false))
    }

    func testMediaKeyRepeatFailureAndIndependentKeys() {
        var routing = MediaKeyRouting()
        XCTAssertTrue(routing.route(code: 0, isDown: true, handled: true))
        XCTAssertTrue(routing.route(code: 2, isDown: true, handled: true))
        XCTAssertFalse(routing.route(code: 0, isDown: true, handled: false))
        XCTAssertFalse(routing.route(code: 0, isDown: false))
        XCTAssertTrue(routing.route(code: 2, isDown: false))
    }

    @MainActor
    func testDownloadWithLateMetadataIsCollectedOnce() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // 启动前已有文件不应收入。
        let existing = folder.appendingPathComponent("existing.pdf")
        try Data("existing".utf8).write(to: existing)
        try markDownload(existing)
        let watcher = ArrivalWatcher(folders: [folder])
        let arrived = expectation(description: "迟到的来源标记仍能识别")
        arrived.assertForOverFulfill = true
        let download = folder.appendingPathComponent("new.pdf")
        watcher.onArrival = { url, kind in
            XCTAssertEqual(url, download)
            guard case .download = kind else { return XCTFail("应识别为下载") }
            arrived.fulfill()
        }
        try Data("download".utf8).write(to: download)
        // 晚于原来唯一一次 0.6 秒扫描，不创建任何新文件触发目录通知。
        try await Task.sleep(for: .milliseconds(1300))
        try markDownload(download)
        await fulfillment(of: [arrived], timeout: 5)
        try await Task.sleep(for: .milliseconds(1200))
        withExtendedLifetime(watcher) {}
    }

    @MainActor
    func testPartialDownloadIsIgnoredAndCompletedRenameIsCollected() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let watcher = ArrivalWatcher(folders: [folder])
        let arrived = expectation(description: "只收入改名后的成品")
        let partial = folder.appendingPathComponent("file.pdf.crdownload")
        let completed = folder.appendingPathComponent("file.pdf")
        watcher.onArrival = { url, _ in
            XCTAssertEqual(url, completed)
            arrived.fulfill()
        }
        try Data("partial".utf8).write(to: partial)
        try markDownload(partial)
        try Data("ordinary".utf8).write(to: folder.appendingPathComponent("ordinary.txt"))
        try await Task.sleep(for: .milliseconds(1200))
        try FileManager.default.moveItem(at: partial, to: completed)
        await fulfillment(of: [arrived], timeout: 5)
        withExtendedLifetime(watcher) {}
    }

    @MainActor
    func testShelfTracksMovedFilesAndCanRecoverOriginalPath() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.txt")
        let moved = folder.appendingPathComponent("moved.txt")
        try Data("test".utf8).write(to: file)
        let shelf = ShelfStore()
        shelf.add([file, file])
        XCTAssertEqual(shelf.items.count, 1)
        XCTAssertTrue(shelf.items[0].isAvailable)
        try FileManager.default.moveItem(at: file, to: moved)
        // 不调用 refreshAvailability，确认文件事件本身就能更新。
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(shelf.items[0].isAvailable)
        shelf.preview(shelf.items[0])
        XCTAssertNil(shelf.previewURL)
        try FileManager.default.moveItem(at: moved, to: file)
        shelf.refreshAvailability()
        XCTAssertTrue(shelf.items[0].isAvailable)
        shelf.clear()
        XCTAssertTrue(shelf.items.isEmpty)
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func markDownload(_ url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["https://example.com/file"], format: .binary, options: 0)
        let status = data.withUnsafeBytes {
            setxattr(url.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, $0.count, 0, 0)
        }
        guard status == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}
