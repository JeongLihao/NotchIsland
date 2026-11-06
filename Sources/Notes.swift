import Foundation
import SwiftUI

/// 小克随手记：几行「今天别忘了」的小事。存在本机，不联网、不同步；只有点开浮屿时小克才会提起。
@MainActor
final class NotesStore: ObservableObject {
    struct Note: Codable, Identifiable, Equatable {
        var id = UUID()
        var text: String
        var done = false
    }

    @Published private(set) var notes: [Note] = []
    /// 正在输入：这时鼠标移开不收起，免得写到一半的话丢了（Esc / 点外面照样收）
    @Published var isEditing = false

    var pending: [Note] { notes.filter { !$0.done } }

    private static let limit = 20
    private let file: URL

    init(file: URL? = nil) {
        if let file {
            self.file = file
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.file = support.appendingPathComponent("com.jeong.NotchIsland/notes.json")
        }
        if let data = try? Data(contentsOf: self.file),
           let saved = try? JSONDecoder().decode([Note].self, from: data) {
            notes = saved.filter { !$0.done }
        }
    }

    func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        withAnimation(NotchModel.openSpring) {
            notes.append(Note(text: trimmed))
            if notes.count > Self.limit { notes.removeFirst(notes.count - Self.limit) }
        }
        save()
    }

    /// 划掉：先打勾、划线停一会儿，再从列表里消失
    func complete(_ id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }), !notes[index].done else { return }
        withAnimation(.easeOut(duration: 0.2)) { notes[index].done = true }
        save()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            MainActor.assumeIsolated {
                withAnimation(NotchModel.closeSpring) { self?.notes.removeAll { $0.id == id } }
            }
        }
    }

    private func save() {
        let keep = notes.filter { !$0.done }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(keep).write(to: file, options: .atomic)
        } catch {
            // 存不了也不影响这次用，下次启动只是看不到
        }
    }
}

extension BuddyLines {
    /// 还有没做的事时小克多说的话（放在最前面）
    static func noteLines(pending: [String]) -> [String] {
        guard let first = pending.first else { return [] }
        let short = first.count > 12 ? String(first.prefix(12)) + "…" : first
        var lines = ["别忘了：\n\(short)"]
        if pending.count > 1 { lines.insert("还有 \(pending.count) 件事没做哦\n点 ✏️ 看看", at: 0) }
        return lines
    }

    /// 划掉一件事时
    static let doneLines = ["搞定一件 🎉", "漂亮！\n又少一件", "划掉啦 ✅", "效率不错嘛 🦀"]
}
