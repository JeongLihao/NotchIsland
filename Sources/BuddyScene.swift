import Foundation

/// 小克的短剧道具。绘制沿用原有像素画，不读取截图内容或系统声音。
enum BuddyScene: String, CaseIterable {
    case idle, parcel, photo, rain, sunshine, snow, cloud, night

    static func weather(code: Int, hour: Int) -> BuddyScene? {
        switch code {
        case 0, 1: return (6..<19).contains(hour) ? .sunshine : .night
        case 2, 3, 45, 48: return .cloud
        case 51...67, 80...82, 95...99: return .rain
        case 71...77, 85, 86: return .snow
        default: return nil
        }
    }

    var line: String {
        switch self {
        case .idle: return "我在这里～"
        case .parcel: return "接住啦！\n先替你抱一会儿 📦"
        case .photo: return "照片接住啦！\n放在暂存区了"
        case .rain: return "我把伞撑好啦\n出门也记得带一把"
        case .sunshine: return "墨镜戴好了\n今天有点闪 ☀️"
        case .snow: return "围巾裹紧一点\n小钳子可不能冻着"
        case .cloud: return "头顶飘过一朵云\n借它歇一小会儿"
        case .night: return "替你摘颗小星星\n今晚也温柔一点"
        }
    }
}

struct BuddyDelivery: Equatable {
    enum Kind: Equatable { case dragged, screenshot, download }

    let id = UUID()
    let kind: Kind
    let count: Int
    let date: Date

    init(kind: Kind, count: Int, date: Date = Date()) {
        self.kind = kind
        self.count = max(1, count)
        self.date = date
    }

    var scene: BuddyScene { kind == .screenshot ? .photo : .parcel }
    var line: String {
        if count > 1 { return "接住 \(count) 个文件！\n都放进暂存区啦" }
        return scene.line
    }

    func isRecent(at now: Date = Date()) -> Bool {
        (0..<20).contains(now.timeIntervalSince(date))
    }
}

struct BuddyCue: Equatable {
    let id: String
    let scene: BuddyScene
    let line: String

    static func select(enabled: Bool, delivery: BuddyDelivery?, weatherCode: Int?,
                       now: Date = Date(), hour: Int? = nil) -> BuddyCue? {
        guard enabled else { return nil }
        if let delivery, delivery.isRecent(at: now) {
            return BuddyCue(id: delivery.id.uuidString, scene: delivery.scene, line: delivery.line)
        }
        guard let weatherCode, let scene = BuddyScene.weather(code: weatherCode, hour: hour ?? Calendar.current.component(.hour, from: now)) else { return nil }
        return BuddyCue(id: "weather-\(scene.rawValue)", scene: scene, line: scene.line)
    }
}
