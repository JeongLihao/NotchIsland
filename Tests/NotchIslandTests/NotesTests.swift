import XCTest
@testable import NotchIsland

@MainActor
final class NotesTests: XCTestCase {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString).json")
    }

    func testAddTrimsIgnoresBlankAndSurvivesRestart() {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let store = NotesStore(file: file)
        store.add("  回王老师邮件 \n")
        store.add("   ")
        store.add("买牛奶")
        XCTAssertEqual(store.pending.map(\.text), ["回王老师邮件", "买牛奶"])
        // 重启后还在
        XCTAssertEqual(NotesStore(file: file).pending.map(\.text), ["回王老师邮件", "买牛奶"])
    }

    func testCompleteMarksDoneThenRemovesAndIsNotSaved() async throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let store = NotesStore(file: file)
        store.add("回邮件")
        store.add("买牛奶")
        let id = store.notes[0].id
        store.complete(id)
        XCTAssertTrue(store.notes[0].done)
        XCTAssertEqual(store.pending.map(\.text), ["买牛奶"])
        // 划掉的不写进文件
        XCTAssertEqual(NotesStore(file: file).pending.map(\.text), ["买牛奶"])
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(store.notes.map(\.text), ["买牛奶"])
    }

    func testBuddyMentionsPendingNotes() {
        XCTAssertEqual(BuddyLines.noteLines(pending: []), [])
        XCTAssertEqual(BuddyLines.noteLines(pending: ["回邮件"]), ["别忘了：\n回邮件"])
        let many = BuddyLines.noteLines(pending: ["下午三点前回王老师的邮件别忘了", "买牛奶"])
        XCTAssertEqual(many.first, "还有 2 件事没做哦\n点 ✏️ 看看")
        XCTAssertEqual(many.last, "别忘了：\n下午三点前回王老师的邮件…")
    }
}
