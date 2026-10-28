import SwiftUI

/// 不放歌时展开面板左边：小克 + 对话气泡
struct BuddySection: View {
    @ObservedObject var buddy: BuddyStore
    @ObservedObject var system: SystemMonitor
    /// 彩蛋：2 秒内连戳 5 次，小克会抗议一下
    @State private var pokes: [Date] = []
    @State private var protest: String?

    private var mood: BuddyMood {
        let memory = system.memTotal > 0 ? Double(system.memUsed) / Double(system.memTotal) : 0
        return BuddyMood.from(cpu: system.cpu, memory: memory)
    }

    var body: some View {
        let lines = BuddyLines.lines(
            now: Date(), weather: buddy.weather, event: buddy.nextEvent, mood: mood,
            calendarDenied: buddy.calendarDenied, locationDenied: buddy.locationDenied
        )
        let line = protest ?? lines[buddy.lineIndex % lines.count]
        HStack(spacing: 8) {
            BuddyCharacter(mood: mood) { poke() }
            .frame(width: 56, height: 52)
            SpeechBubble {
                Text(line)
                    .font(.system(size: 11, weight: .medium))
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(line)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
            Spacer(minLength: 0)
        }
    }

    private func poke() {
        let now = Date()
        pokes = pokes.filter { now.timeIntervalSince($0) < 2 } + [now]
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            if pokes.count >= 5 {
                pokes = []
                protest = BuddyLines.pokeLines.randomElement()
            } else {
                protest = nil
                buddy.lineIndex += 1
            }
        }
        // 抗议几秒后消气
        if protest != nil {
            let current = protest
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if protest == current { withAnimation { protest = nil } }
            }
        }
    }
}

/// 气泡：左边一个小尖角指向小克
private struct SpeechBubble<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                BubbleShape()
                    .fill(.primary.opacity(0.08))
            )
    }
}

private struct BubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let tail: CGFloat = 5
        var p = Path(roundedRect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
                     cornerRadius: 10, style: .continuous)
        let y = rect.midY
        p.move(to: CGPoint(x: rect.minX + 1, y: y - 5))
        p.addLine(to: CGPoint(x: rect.minX - tail, y: y))
        p.addLine(to: CGPoint(x: rect.minX + 1, y: y + 5))
        p.closeSubpath()
        return p
    }
}

/// 小克（Clawd）：Claude Code 终端里那只像素小螃蟹。
/// 原图是终端字符画（每个字符 2×2 小格，小格是竖长的 1:2）：
///      ▐▛███▜▌
///     ▝▜█████▛▘
///       ▘▘ ▝▝
/// 解成 16×5 的像素：第 2 行的两个缺口是眼睛，第 3 行两头伸出去的是钳子，最下面是四条腿。
struct BuddyCharacter: View {
    let mood: BuddyMood
    let onTap: () -> Void

    @State private var floating = false
    @State private var blinking = false
    @State private var step = false
    @State private var waving = false
    @State private var hop = false
    @State private var tasks: [Task<Void, Never>] = []

    /// 官方配色
    private static let skin = Color(red: 215 / 255, green: 119 / 255, blue: 87 / 255)
    private static let ink = Color(red: 0.12, green: 0.07, blue: 0.05)
    private static let sweat = Color(red: 0.45, green: 0.75, blue: 1)

    var body: some View {
        GeometryReader { geo in
            // 16 个小格宽，每格竖长 1:2
            let unit = geo.size.width / 16
            Canvas { context, _ in
                draw(in: &context, unit: unit)
            }
            .frame(width: geo.size.width, height: unit * 2 * 5)
            .offset(y: hop ? -unit * 2.5 : (floating ? -unit * 0.5 : unit * 0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.spring(response: 0.18, dampingFraction: 0.45)) { hop = true; waving = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { hop = false }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { waving = false }
            onTap()
        }
        .onAppear(perform: start)
        .onDisappear {
            tasks.forEach { $0.cancel() }
            tasks = []
        }
    }

    /// 只在面板展开、小克看得见时动：浮动、踏步、眨眼
    private func start() {
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { floating = true }
        tasks = [
            Task { @MainActor in
                while !Task.isCancelled {
                    // 打瞌睡时不踏步；紧张时腿抖得快
                    let interval: Double = mood == .nervous ? 0.12 : 0.45
                    try? await Task.sleep(for: .seconds(interval))
                    if mood != .sleepy { step.toggle() }
                }
            },
            Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Double.random(in: 2.5...5)))
                    blinking = true
                    try? await Task.sleep(for: .seconds(0.13))
                    blinking = false
                }
            },
        ]
    }

    private func draw(in context: inout GraphicsContext, unit u: CGFloat) {
        let h = u * 2
        func cell(_ x: Int, _ y: Int, _ color: Color, height: CGFloat = 1, dy: CGFloat = 0) {
            // 原图从第 1 列到第 16 列，整体左移一列放进 16 格宽的画布
            let rect = CGRect(x: CGFloat(x - 1) * u, y: (CGFloat(y) + dy) * h + h * (1 - height) / 2,
                              width: u + 0.5, height: h * height + 0.5)
            context.fill(Path(rect), with: .color(color))
        }

        // 身体
        for x in 3...14 { cell(x, 0, Self.skin) }
        for x in [3, 4, 6, 7, 8, 9, 10, 11, 13, 14] { cell(x, 1, Self.skin) }
        for x in 3...14 { cell(x, 2, Self.skin) }
        for x in 3...14 { cell(x, 3, Self.skin) }
        // 钳子：点它时往上挥
        let lift: CGFloat = waving ? -0.5 : 0
        for x in [1, 2] { cell(x, 2, Self.skin, dy: lift) }
        for x in [15, 16] { cell(x, 2, Self.skin, dy: lift) }
        // 腿：两对轮流抬起来，像在原地踏步
        let up: CGFloat = 0.35
        cell(4, 4, Self.skin, height: step ? 1 - up : 1, dy: step ? -up / 2 : 0)
        cell(6, 4, Self.skin, height: step ? 1 : 1 - up, dy: step ? 0 : -up / 2)
        cell(11, 4, Self.skin, height: step ? 1 - up : 1, dy: step ? -up / 2 : 0)
        cell(13, 4, Self.skin, height: step ? 1 : 1 - up, dy: step ? 0 : -up / 2)

        // 眼睛：眨眼、打瞌睡、用力时变成一条缝
        let squint = blinking || mood == .sleepy || mood == .sweating
        for x in [5, 12] {
            if squint {
                cell(x, 1, Self.skin)
                cell(x, 1, Self.ink, height: 0.3, dy: 0.15)
            } else {
                cell(x, 1, Self.ink)
            }
        }

        // 心情的小装饰
        switch mood {
        case .sleepy:
            let z = Text("z").font(.system(size: u * 3, weight: .heavy, design: .monospaced)).foregroundStyle(.secondary)
            context.draw(z, at: CGPoint(x: u * 16, y: floating ? -h * 0.9 : -h * 0.4))
        case .sweating, .nervous:
            let y: CGFloat = floating ? -0.6 : -0.3
            cell(16, 0, Self.sweat, height: 0.6, dy: y)
            cell(16, 0, Self.sweat, dy: y + 0.5)
        case .normal:
            break
        }
    }
}
