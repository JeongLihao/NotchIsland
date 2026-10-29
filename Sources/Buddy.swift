import AppKit
import CoreLocation
import EventKit
import SwiftUI

/// 小克：不放歌时住在展开面板左边，按时间、天气、日程和电脑的状态说话。
/// 日程读系统日历（变化通知，不轮询）；天气只在点开浮屿时查，30 分钟内不重复查。
@MainActor
final class BuddyStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    struct Weather {
        var temperature: Double
        var high: Double
        var low: Double
        var code: Int
        var rainChance: Int
        var fetchedAt: Date
    }

    struct Event {
        var title: String
        var start: Date
        var isTomorrow: Bool
    }

    @Published private(set) var weather: Weather?
    @Published private(set) var nextEvent: Event?
    @Published private(set) var calendarDenied = false
    @Published private(set) var locationDenied = false
    /// 点小克换一句
    @Published var lineIndex = 0
    @Published private(set) var delivery: BuddyDelivery?
    @Published var playful = UserDefaults.standard.object(forKey: "buddyPlayful") as? Bool ?? true {
        didSet { UserDefaults.standard.set(playful, forKey: "buddyPlayful") }
    }

    func receive(_ delivery: BuddyDelivery) { self.delivery = delivery }

    private let store = EKEventStore()
    private let location = CLLocationManager()
    private var coordinate: CLLocationCoordinate2D?
    private var locatedAt = Date.distantPast
    private var fetching = false

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyKilometer
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadEvents() }
        }
    }

    /// 每次点开浮屿时调用
    func refresh() {
        lineIndex = Int.random(in: 0..<100)
        refreshCalendar()
        refreshWeather()
    }

    // MARK: 日程

    private func refreshCalendar() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            loadEvents()
        case .notDetermined:
            store.requestFullAccessToEvents { [weak self] granted, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.calendarDenied = !granted
                        if granted { self?.loadEvents() }
                    }
                }
            }
        default:
            calendarDenied = true
        }
    }

    /// 接下来的一个日程：今天剩下的，没有就看明天（全天日程不算）
    private func loadEvents() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let calendar = Calendar.current
        let now = Date()
        let endOfTomorrow = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now))!
        let predicate = store.predicateForEvents(withStart: now, end: endOfTomorrow, calendars: nil)
        let upcoming = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate > now }
            .sorted { $0.startDate < $1.startDate }
        calendarDenied = false
        nextEvent = upcoming.first.map {
            Event(title: $0.title ?? "日程", start: $0.startDate, isTomorrow: !calendar.isDateInToday($0.startDate))
        }
    }

    // MARK: 天气（Open-Meteo，免费、不用注册）

    private func refreshWeather() {
        if let weather, Date().timeIntervalSince(weather.fetchedAt) < 1800 { return }
        switch location.authorizationStatus {
        case .notDetermined:
            location.requestWhenInUseAuthorization()
        case .denied, .restricted:
            locationDenied = true
        default:
            locationDenied = false
            // 位置 3 小时内有效，不用每次都重新定位
            if let coordinate, Date().timeIntervalSince(locatedAt) < 10800 {
                fetchWeather(at: coordinate)
            } else {
                location.requestLocation()
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let status = manager.authorizationStatus
            locationDenied = status == .denied || status == .restricted
            if status == .authorizedAlways || status == .authorized { manager.requestLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        MainActor.assumeIsolated {
            coordinate = last.coordinate
            locatedAt = Date()
            fetchWeather(at: last.coordinate)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    private func fetchWeather(at coordinate: CLLocationCoordinate2D) {
        guard !fetching else { return }
        fetching = true
        // 坐标只保留两位小数（约 1 公里），够查天气，也不暴露精确位置
        let lat = String(format: "%.2f", coordinate.latitude)
        let lon = String(format: "%.2f", coordinate.longitude)
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)"
            + "&current=temperature_2m,weather_code"
            + "&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max"
            + "&timezone=auto&forecast_days=1")!
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let parsed = data.flatMap(Self.parse)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.fetching = false
                    if let parsed { self?.weather = parsed }
                }
            }
        }.resume()
    }

    nonisolated private static func parse(_ data: Data) -> Weather? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any],
              let daily = json["daily"] as? [String: Any],
              let temperature = current["temperature_2m"] as? Double,
              let code = current["weather_code"] as? Int else { return nil }
        let high = (daily["temperature_2m_max"] as? [Double])?.first ?? temperature
        let low = (daily["temperature_2m_min"] as? [Double])?.first ?? temperature
        let rain = (daily["precipitation_probability_max"] as? [Int])?.first ?? 0
        return Weather(temperature: temperature, high: high, low: low, code: code, rainChance: rain, fetchedAt: Date())
    }
}

// MARK: - 心情和话

enum BuddyMood {
    case normal, sleepy, sweating, nervous

    /// 跟着电脑走：内存快满紧张，CPU 很忙冒汗，很闲就打瞌睡
    static func from(cpu: Double, memory: Double) -> BuddyMood {
        if memory > 0.88 { return .nervous }
        if cpu > 0.7 { return .sweating }
        if cpu < 0.06 { return .sleepy }
        return .normal
    }
}

enum BuddyLines {
    /// 当前情况下能说的几句话，点小克时轮着换
    static func lines(now: Date, weather: BuddyStore.Weather?, event: BuddyStore.Event?, mood: BuddyMood,
                      calendarDenied: Bool, locationDenied: Bool) -> [String] {
        let hour = Calendar.current.component(.hour, from: now)
        let greetings: [String]
        switch hour {
        case 5..<9: greetings = [
            "早～", "早上好！", "新的一天开始啦",
            "吃早饭了吗？", "早起的螃蟹\n有虫吃 🦀", "今天也请多指教",
        ]
        case 9..<12: greetings = [
            "上午好", "上午效率最高，冲！", "喝口水再继续",
            "专注模式启动", "眼睛累了就\n看看远处", "今天的待办\n清掉几个了？",
        ]
        case 12..<14: greetings = [
            "吃午饭了吗？", "午休时间～", "吃饱了才有力气",
            "中午想吃什么？", "眯一会儿吧\n我帮你看着", "饭后散散步\n消消食",
        ]
        case 14..<18: greetings = [
            "下午好", "下午茶时间？", "撑住，快下班了",
            "犯困了？\n起来伸个懒腰", "来杯咖啡续命 ☕️", "下午也要\n保持好心情",
        ]
        case 18..<23: greetings = [
            "晚上好", "今天辛苦啦", "晚上也别太累",
            "晚饭吃了吗？", "今天过得怎么样？", "放首歌\n放松一下 🎵",
        ]
        default: greetings = [
            "这么晚还没睡？", "夜深了，早点休息", "熬夜伤身哦",
            "我都困了…\n你也睡吧", "明天的事\n明天再说", "睡前别刷手机啦",
        ]
        }

        // 气泡一行大约 13 个字，每句话只说一件事，最多两行
        var result: [String] = []

        switch mood {
        case .sleepy: result.append("电脑闲得我都困了…\nzZ")
        case .sweating: result.append("CPU 好忙\n我在冒汗 💦")
        case .nervous: result.append("内存快满了\n有点紧张…")
        case .normal: break
        }

        if let weather {
            let t = Int(weather.temperature.rounded())
            let range = "\(Int(weather.low.rounded()))～\(Int(weather.high.rounded()))°"
            result.append("\(greetings[0])\n现在 \(t)° \(describe(weather.code))，\(range)")
            let advice: String
            if weather.rainChance >= 50 || (51...99).contains(weather.code) {
                advice = "今天可能下雨\n出门带伞 ☂️"
            } else if weather.high >= 32 {
                advice = "今天好热\n注意防暑 🥵"
            } else if weather.low <= 5 {
                advice = "今天很冷\n多穿点 🧣"
            } else if weather.high - weather.low >= 10 {
                advice = "早晚温差大\n带件外套"
            } else {
                advice = "天气不错\n适合出去走走"
            }
            result.append(advice)
        } else if locationDenied {
            result.append("想知道天气？\n去设置里允许定位")
        } else {
            result.append(greetings[0])
        }

        if let event {
            let time = event.start.formatted(date: .omitted, time: .shortened)
            if event.isTomorrow {
                result.append("明天 \(time)\n「\(event.title)」")
            } else {
                let minutes = max(1, Int(event.start.timeIntervalSince(now) / 60))
                let left = minutes < 60 ? "\(minutes) 分钟后" : "\(minutes / 60) 小时后"
                result.append("\(left)\n「\(event.title)」")
            }
        } else if calendarDenied {
            result.append("我看不到\n你的日历哦")
        } else {
            result.append(hour >= 18 ? "今明两天\n都没有日程 🎉" : "接下来\n没有日程啦")
        }

        result.append(contentsOf: greetings.dropFirst())

        // 按星期说话（1 是周日）
        switch Calendar.current.component(.weekday, from: now) {
        case 2: result.append("周一啦\n新的一周，一起加油")
        case 4: result.append("周三了\n这周已经过半啦")
        case 6: result.append("周五了！\n周末就在眼前 🎉")
        case 7, 1: result.append("周末愉快\n今天不写代码也行")
        default: break
        }

        result.append(contentsOf: claudeLines)
        return result
    }

    /// 小克作为 Claude Code 里的小螃蟹会说的话
    private static let claudeLines = [
        "我是小克\nClaude Code 里的小螃蟹 🦀",
        "有 bug？\n我们一起修",
        "记得\ngit commit 哦",
        "今天想做点\n什么好玩的？",
        "Hello, world!",
        "我的钳子\n敲键盘可快了",
        "想不通的时候\n就多想一会儿",
        "写累了就休息\n代码不会跑掉的",
        "上下文太长了？\n试试 /compact",
        "先读懂代码\n再动手改",
        "小步提交\n出错好回头",
        "你写的代码\n比昨天更好了",
    ]

    /// 连戳小克时的抗议
    static let pokeLines = [
        "别戳啦！🦀",
        "好痒…\n别戳了",
        "再戳我就\n钻回终端里了",
        "钳子要\n夹你了哦 ✂️",
        "我要生气了！\n（并没有）",
    ]

    /// WMO 天气代码
    private static func describe(_ code: Int) -> String {
        switch code {
        case 0: return "晴"
        case 1: return "晴间多云"
        case 2: return "多云"
        case 3: return "阴"
        case 45, 48: return "有雾"
        case 51...57: return "毛毛雨"
        case 61...67: return "下雨"
        case 71...77: return "下雪"
        case 80...82: return "阵雨"
        case 85, 86: return "阵雪"
        case 95...99: return "雷雨"
        default: return "天气多变"
        }
    }
}
