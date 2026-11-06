import SwiftUI

/// 不放歌时展开面板左边：小克 + 对话气泡
struct BuddySection: View {
    @ObservedObject var buddy: BuddyStore
    @ObservedObject var system: SystemMonitor
    @ObservedObject var notes: NotesStore
    /// 随手记：点 ✏️ 后气泡换成输入框和待办列表
    @State private var writing = false
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var cheer: String?
    /// 彩蛋：2 秒内连戳 5 次，小克会抗议一下
    @State private var pokes: [Date] = []
    @State private var protest: String?
    @State private var scene: BuddyScene = .idle
    @State private var sceneLine: String?

    private var cue: BuddyCue? {
        BuddyCue.select(enabled: buddy.playful, delivery: buddy.delivery, weatherCode: buddy.weather?.code)
    }

    private var mood: BuddyMood {
        let memory = system.memTotal > 0 ? Double(system.memUsed) / Double(system.memTotal) : 0
        return BuddyMood.from(cpu: system.cpu, memory: memory)
    }

    var body: some View {
        // 还有没做的事时，小克先提这个
        let lines = BuddyLines.noteLines(pending: notes.pending.map(\.text)) + BuddyLines.lines(
            now: Date(), weather: buddy.weather, event: buddy.nextEvent, mood: mood,
            calendarDenied: buddy.calendarDenied, locationDenied: buddy.locationDenied
        )
        let line = protest ?? cheer ?? sceneLine ?? lines[buddy.lineIndex % lines.count]
        HStack(alignment: .center, spacing: 8) {
            BuddyCharacter(mood: mood, scene: scene) { poke() }
            .frame(width: 56, height: 52)
            if writing {
                notesPanel
                    .transition(.opacity.combined(with: .offset(y: 4)))
            } else {
                SpeechBubble {
                    Text(line)
                        .font(.system(size: 11, weight: .medium))
                        .lineSpacing(2)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(line)
                        .transition(.opacity.combined(with: .offset(y: 4)))
                }
                .transition(.opacity.combined(with: .offset(y: 4)))
            }
            Spacer(minLength: 0)
            pencil
        }
        .onChange(of: focused) { _, value in notes.isEditing = value }
        .onDisappear { notes.isEditing = false }
        .task(id: cue?.id) {
            guard let cue else {
                scene = .idle
                sceneLine = nil
                return
            }
            scene = cue.scene
            withAnimation(.easeOut(duration: 0.15)) { sceneLine = cue.line }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                scene = .idle
                sceneLine = nil
            }
        }
    }

    /// ✏️：点一下打开随手记，再点一下回到小克说话；有没做的事时右上角显示件数
    private var pencil: some View {
        Button(action: toggleWriting) {
            Image(systemName: writing ? "checkmark" : "square.and.pencil")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if !writing, !notes.pending.isEmpty {
                        Text("\(notes.pending.count)")
                            .font(.system(size: 7.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(minWidth: 11, minHeight: 11)
                            .background(Circle().fill(Color(red: 215 / 255, green: 119 / 255, blue: 87 / 255)))
                            .offset(x: 3, y: -2)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(writing ? "回到小克" : "随手记")
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// 输入框 + 最多 3 条没做的事，点圆圈划掉
    private var notesPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            // 面板窄，提示只写「记一件事」，右边放个 ↩︎ 表示回车保存（原来整句会被截掉）
            HStack(spacing: 4) {
                TextField("记一件事", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .focused($focused)
                    .onSubmit {
                        notes.add(draft)
                        draft = ""
                    }
                Image(systemName: "return")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .help("回车保存")
            }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.08)))
            if notes.notes.isEmpty {
                Text("还没有要记的事").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            ForEach(notes.notes.prefix(3)) { note in
                Button {
                    notes.complete(note.id)
                    cheerUp()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: note.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 10))
                            .foregroundStyle(note.done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                        Text(note.text)
                            .font(.system(size: 10.5))
                            .lineLimit(1)
                            .strikethrough(note.done)
                            .foregroundStyle(note.done ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
            if notes.notes.count > 3 {
                Text("还有 \(notes.notes.count - 3) 条…").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleWriting() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { writing.toggle() }
        if writing {
            DispatchQueue.main.async { focused = true }
        } else {
            focused = false
            notes.isEditing = false
            draft = ""
        }
    }

    /// 划掉一件事，小克夸一句（回到说话时能看到）
    private func cheerUp() {
        let line = BuddyLines.doneLines.randomElement()
        withAnimation { cheer = line }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if cheer == line { withAnimation { cheer = nil } }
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

private extension BuddyCharacter {
    func drawScenery(in context: inout GraphicsContext, unit u: CGFloat) {
        let h = u * 2
        let drift: CGFloat = propMoving ? u : 0
        func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
            context.fill(Path(CGRect(x: x * u, y: y * h, width: width * u, height: height * h)), with: .color(color))
        }
        func star(_ x: CGFloat, _ y: CGFloat) {
            block(x - 0.5, y, 2, 0.5, .yellow)
            block(x, y - 0.5, 1, 1.5, .yellow)
        }
        switch scene {
        case .rain:
            for (index, x) in [1.0, 5, 10, 15].enumerated() {
                let y = CGFloat(index % 2) * h + drift
                var drop = Path()
                drop.move(to: CGPoint(x: x * u, y: y - h))
                drop.addLine(to: CGPoint(x: x * u - u * 0.5, y: y - h * 0.3))
                context.stroke(drop, with: .color(.cyan.opacity(0.7)), lineWidth: u * 0.45)
            }
            // 阶梯状伞面与伞杆，保留像素轮廓。
            block(10, -2, 2, 0.4, .blue)
            block(8, -1.6, 6, 0.4, .blue)
            block(7, -1.2, 8, 0.4, .cyan)
            block(6, -0.8, 10, 0.4, .cyan)
        case .sunshine:
            block(12, -1.5, 2, 1, .yellow)
            block(11, -1.2, 4, 0.4, .yellow)
            block(12.5, -2, 1, 0.4, .yellow.opacity(0.7))
            block(15.5, -1.1, 0.7, 0.4, .yellow.opacity(0.7))
        case .snow:
            for (x, y) in [(2.0, -0.6), (9, -1.4), (15, -0.5)] {
                let dy = drift / h
                block(x, y + dy, 0.6, 1, .cyan)
                block(x - 0.7, y + 0.35 + dy, 2, 0.3, .cyan)
            }
        case .cloud:
            let dx = drift / u
            block(4 + dx, -1.7, 5, 0.5, .gray.opacity(0.6))
            block(2 + dx, -1.2, 10, 0.7, .gray.opacity(0.5))
            block(3 + dx, -0.5, 8, 0.3, .gray.opacity(0.35))
        case .night:
            star(2, -0.7)
            star(13, -1.6 + drift / h)
        case .idle, .parcel, .photo:
            break
        }
    }

    func drawProp(in context: inout GraphicsContext, unit u: CGFloat) {
        let h = u * 2
        let lift: CGFloat = propMoving ? -u * 0.4 : 0
        func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
            let yOffset = (scene == .parcel || scene == .photo) ? lift : 0
            context.fill(Path(CGRect(x: x * u, y: y * h + yOffset, width: width * u, height: height * h)), with: .color(color))
        }
        switch scene {
        case .parcel:
            block(4, 2.2, 8, 2, Color(red: 0.66, green: 0.40, blue: 0.19))
            block(4, 2.2, 8, 0.4, Color(red: 0.84, green: 0.62, blue: 0.34))
            block(7.4, 2.2, 1.2, 2, Color(red: 0.98, green: 0.83, blue: 0.52))
            block(9.5, 3, 1.5, 0.5, .white.opacity(0.85))
        case .photo:
            block(4, 2, 8, 2.5, .white)
            block(4.6, 2.3, 6.8, 1.5, Color(red: 0.4, green: 0.72, blue: 0.9))
            block(9.3, 2.5, 1, 0.5, .yellow)
            var mountain = Path()
            mountain.move(to: CGPoint(x: 4.6 * u, y: 3.8 * h + lift))
            mountain.addLine(to: CGPoint(x: 7 * u, y: 2.7 * h + lift))
            mountain.addLine(to: CGPoint(x: 9.5 * u, y: 3.8 * h + lift))
            mountain.closeSubpath()
            context.fill(mountain, with: .color(.green.opacity(0.85)))
        case .sunshine:
            block(3, 0.9, 3, 0.9, Self.ink)
            block(10, 0.9, 3, 0.9, Self.ink)
            block(6, 1.1, 4, 0.25, Self.ink)
            block(2, 1, 1, 0.25, Self.ink)
            block(13, 1, 1, 0.25, Self.ink)
            block(3.6, 1.05, 0.7, 0.25, .cyan.opacity(0.7))
            block(10.6, 1.05, 0.7, 0.25, .cyan.opacity(0.7))
        case .snow:
            block(2, 2.9, 12, 0.65, Color(red: 0.8, green: 0.19, blue: 0.21))
            block(11, 3.4, 2, 1.4, Color(red: 0.9, green: 0.27, blue: 0.25))
            block(11, 4.4, 2, 0.2, .white.opacity(0.75))
        case .rain:
            var handle = Path()
            handle.move(to: CGPoint(x: 12.5 * u, y: -0.4 * h))
            handle.addLine(to: CGPoint(x: 15 * u, y: 1.6 * h))
            handle.addLine(to: CGPoint(x: 15 * u, y: 2.5 * h))
            context.stroke(handle, with: .color(.gray), lineWidth: u * 0.6)
        case .idle, .cloud, .night:
            break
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
    var scene: BuddyScene = .idle
    var animates = true
    let onTap: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motionsAllowed: Bool { animates && !reduceMotion }
    @State private var propMoving = false

    @State private var floating = false
    @State private var blinking = false
    @State private var step = false
    @State private var waving = false
    @State private var hop = false

    /// 官方配色
    private static let skin = Color(red: 215 / 255, green: 119 / 255, blue: 87 / 255)
    private static let ink = Color(red: 0.12, green: 0.07, blue: 0.05)
    private static let sweat = Color(red: 0.45, green: 0.75, blue: 1)

    var body: some View {
        GeometryReader { geo in
            // 16 个小格宽，每格竖长 1:2
            let unit = geo.size.width / 16
            Canvas { context, _ in
                let headroom = max(0, geo.size.height - unit * 10)
                context.translateBy(x: 0, y: headroom * (scene == .idle ? 0.5 : 0.85))
                draw(in: &context, unit: unit)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .offset(y: hop ? -unit * 2.5 : (floating ? -unit * 0.5 : unit * 0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard motionsAllowed else { return onTap() }
            withAnimation(.spring(response: 0.18, dampingFraction: 0.45)) { hop = true; waving = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { hop = false }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { waving = false }
            onTap()
        }
        // 踏步、眨眼交给 .task：小克消失时 SwiftUI 自动取消，心情变了自动重来。
        // 以前手动开关，收起的瞬间心情一变就会重新开起来、再也没人关
        .task(id: "\(mood)-\(motionsAllowed)") { await animate() }
        .task(id: "\(scene.rawValue)-\(motionsAllowed)") {
            propMoving = false
            guard scene != .idle, motionsAllowed else { return }
            // 道具只轻轻摆动一小段，结束后停止；视图消失时自动取消。
            for _ in 0..<8 {
                withAnimation(.easeInOut(duration: 0.3)) { propMoving.toggle() }
                do { try await Task.sleep(for: .seconds(0.3)) } catch { return }
            }
            propMoving = false
        }
    }

    /// 只在小克看得见时动：浮动、踏步、眨眼。
    /// 不用 repeatForever：无限动画会让收起时正在消失的面板永远「消失不完」，在后台一直重画（CPU 6～8%）。
    /// 改成循环里每 1.6 秒触发一次有限的浮动动画，小克一消失循环就被取消，最多 1.6 秒内收尾。
    private func animate() async {
        step = false
        blinking = false
        guard motionsAllowed else {
            floating = false
            return
        }
        // 打瞌睡时不踏步；紧张时腿抖得快
        let interval: Double = mood == .nervous ? 0.12 : 0.45
        let floatPeriod = 1.6
        var nextBlink = Date().addingTimeInterval(.random(in: 2.5...5))
        var nextFloat = Date()
        while !Task.isCancelled {
            if Date() >= nextFloat {
                withAnimation(.easeInOut(duration: floatPeriod)) { floating.toggle() }
                nextFloat = Date().addingTimeInterval(floatPeriod)
            }
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            if mood != .sleepy { step.toggle() }
            if Date() >= nextBlink {
                blinking = true
                do { try await Task.sleep(for: .seconds(0.13)) } catch { return }
                blinking = false
                nextBlink = Date().addingTimeInterval(.random(in: 2.5...5))
            }
        }
    }

    private func draw(in context: inout GraphicsContext, unit u: CGFloat) {
        let h = u * 2
        func cell(_ x: Int, _ y: Int, _ color: Color, height: CGFloat = 1, dy: CGFloat = 0) {
            // 原图从第 1 列到第 16 列，整体左移一列放进 16 格宽的画布
            let rect = CGRect(x: CGFloat(x - 1) * u, y: (CGFloat(y) + dy) * h + h * (1 - height) / 2,
                              width: u + 0.5, height: h * height + 0.5)
            context.fill(Path(rect), with: .color(color))
        }

        drawScenery(in: &context, unit: u)

        // 身体
        for x in 3...14 { cell(x, 0, Self.skin) }
        for x in [3, 4, 6, 7, 8, 9, 10, 11, 13, 14] { cell(x, 1, Self.skin) }
        for x in 3...14 { cell(x, 2, Self.skin) }
        for x in 3...14 { cell(x, 3, Self.skin) }
        // 钳子：点它时往上挥
        let lift: CGFloat = waving || scene == .parcel || scene == .photo ? -0.5 : 0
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

        drawProp(in: &context, unit: u)

        // 小剧场时让道具当主角，心情装饰在演完后回来。
        guard scene == .idle else { return }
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
