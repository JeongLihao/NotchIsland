import Foundation

/// 短提示的有限队列。只保存近期提示，避免很久以后重放已经过时的消息。
struct NoticeQueue<Value: Equatable> {
    struct Entry {
        let value: Value
        let duration: TimeInterval
        let createdAt: Date
    }

    private var entries: [Entry] = []
    private let capacity = 8
    private let lifetime: TimeInterval = 30

    mutating func append(_ value: Value, duration: TimeInterval, now: Date = Date(), first: Bool = false) {
        entries.removeAll { $0.value == value || now.timeIntervalSince($0.createdAt) >= lifetime }
        let entry = Entry(value: value, duration: duration, createdAt: now)
        if first {
            entries.insert(entry, at: 0)
            if entries.count > capacity { entries.removeLast() }
        } else {
            entries.append(entry)
            if entries.count > capacity { entries.removeFirst() }
        }
    }

    mutating func pop(now: Date = Date()) -> Entry? {
        entries.removeAll { now.timeIntervalSince($0.createdAt) >= lifetime }
        return entries.isEmpty ? nil : entries.removeFirst()
    }

    mutating func clear() { entries.removeAll() }
}
