import SwiftUI
import ServiceManagement

/// 刘海形状：顶部两侧向外的小弧 + 底部圆角
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        // 出场动画开始时高度接近 0，圆角要跟着收小，否则路径会交叉变形
        let t = min(topRadius, rect.height / 2)
        let b = max(0, min(bottomRadius, rect.height - t, rect.width / 2 - t))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t), control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY), control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b), control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct NotchRootView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var music: MusicMonitor
    @ObservedObject var system: SystemMonitor
    @ObservedObject var privacy: PrivacyMonitor
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var messages: MessageMonitor

    private var expanded: Bool { model.isExpanded }
    private var topRadius: CGFloat { expanded ? 10 : 5 }
    /// 消息提示更高，圆角跟着加大
    private var bottomRadius: CGFloat { expanded ? 20 : (model.notice?.isSummary == true ? 14 : 9) }
    /// 1 是系统默认的常规玻璃，越小越透
    private let glassOpacity: Double = 0.8

    var body: some View {
        let size = model.currentSize
        let shape = NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                background(shape)
                content
                    .padding(.horizontal, topRadius)
                    .clipShape(shape)
            }
            .frame(width: size.width, height: size.height)
            .opacity(model.isPresented ? 1 : 0)
            .contentShape(shape)
            .onTapGesture {
                if !expanded { model.tap() }
            }
            .contextMenu { menu }
            .onDrop(of: [.fileURL], isTargeted: Binding(
                get: { model.dropTargeted },
                set: { model.setDropTargeted($0) }
            )) { providers in
                shelf.load(providers)
                return true
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// 平时纯黑（像真刘海）；展开时黑色褪去，露出底下的液态玻璃。
    /// 玻璃不裁剪，保留边缘高光和折射。
    @ViewBuilder private func background(_ shape: NotchShape) -> some View {
        ZStack {
            if #available(macOS 26.0, *) {
                // 不加色调：常规玻璃会根据背后内容自动切换明暗，配合下面的自适应文字保证可读
                Color.clear
                    .glassEffect(.regular.interactive(), in: shape)
                    // 稍微降低玻璃的不透明度，让背后透出来多一点
                    .opacity(expanded ? glassOpacity : 0)
            } else {
                shape.fill(.ultraThinMaterial).opacity(expanded ? 1 : 0)
            }
            shape.fill(Color.black).opacity(expanded ? 0 : 1)
        }
        .shadow(color: .black.opacity(expanded ? 0.25 : 0), radius: 16, y: 8)
    }

    /// 动效顺序：展开时岛先变大，内容等岛差不多撑开（约 0.18 秒）再浮现；
    /// 收起时内容先迅速消失，岛再缩回去（缩的延迟在 NotchModel.setExpanded 里）
    @ViewBuilder private var content: some View {
        if expanded {
            // 玻璃上的文字用 .primary / .secondary 这类层级样式，系统会按玻璃明暗自动配色
            ExpandedView(model: model, music: music, system: system, shelf: shelf, messages: messages)
                .foregroundStyle(.primary)
                // 按展开后的最终尺寸排版，岛还在变大时文字不会被挤着重排
                .frame(width: model.expandedSize.width - 20, height: model.expandedSize.height, alignment: .top)
                .transition(.asymmetric(
                    insertion: .blurScale.animation(.easeOut(duration: 0.24).delay(0.18)),
                    removal: .blurScale.animation(.easeIn(duration: 0.1))
                ))
        } else if let kind = model.hud {
            HUDView(kind: kind, level: model.hudLevel, muted: model.hudMuted)
                .onBlack()
                .transition(.asymmetric(
                    insertion: .blurScale.animation(.easeOut(duration: 0.2).delay(0.12)),
                    removal: .blurScale.animation(.easeIn(duration: 0.1))
                ))
        } else if let notice = model.notice, notice.isSummary {
            // 消息提示的入场分几步（图标弹出、文字滑入）在视图里自己做，这里只管退场
            MessageNoticeView(notice: notice)
                .onBlack()
                .transition(.asymmetric(
                    insertion: .identity,
                    removal: .blurScale.animation(.easeIn(duration: 0.12))
                ))
        } else if let notice = model.notice {
            NoticeView(notice: notice)
                .onBlack()
                .id(notice.text)
                .transition(.asymmetric(
                    insertion: .blurScale.animation(.easeOut(duration: 0.2).delay(0.12)),
                    removal: .blurScale.animation(.easeIn(duration: 0.1))
                ))
        } else if model.slim {
            // 贴边细线：在放歌时中间亮一小段封面主色
            SlimLine(tint: music.showsInCollapsed ? Color(nsColor: music.artworkTint ?? .white) : nil)
                .transition(.opacity)
        } else {
            CollapsedView(music: music, privacy: privacy, shelf: shelf, messages: messages)
                .onBlack()
                .transition(.asymmetric(
                    insertion: .blurScale.animation(.easeOut(duration: 0.2).delay(0.2)),
                    removal: .blurScale.animation(.easeIn(duration: 0.1))
                ))
        }
    }

    @ViewBuilder private var menu: some View {
        Toggle("登录时启动", isOn: Binding(
            get: { SMAppService.mainApp.status == .enabled },
            set: { on in
                if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
            }
        ))
        Toggle("小克小剧场", isOn: Binding(
            get: { model.buddy.playful },
            set: { model.buddy.playful = $0 }
        ))
        Toggle("截图和下载自动暂存", isOn: Binding(
            get: { model.autoShelf },
            set: { model.autoShelf = $0 }
        ))
        Toggle("收起时贴边（不挡菜单栏图标）", isOn: Binding(
            get: { model.slim },
            set: { model.setSlim($0) }
        ))
        Divider()
        Button("退出浮屿") { NSApp.terminate(nil) }
    }
}

/// 内容出现 / 消失时：模糊 + 缩放 + 淡入淡出，从刘海里「长」出来
private struct BlurScale: ViewModifier {
    let progress: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: (1 - progress) * 8)
            .scaleEffect(0.86 + 0.14 * progress, anchor: .top)
            .opacity(progress)
    }
}

extension View {
    /// 黑色刘海上的内容：固定白字
    func onBlack() -> some View {
        foregroundStyle(.white).environment(\.colorScheme, .dark)
    }
}

extension AnyTransition {
    static var blurScale: AnyTransition {
        .modifier(active: BlurScale(progress: 0), identity: BlurScale(progress: 1))
    }

    /// 收起状态里的小元素（封面、音柱）：出现时等岛变宽后带回弹「蹦」出来，
    /// 消失时先缩小模糊淡出，岛随后再收窄
    static var popInOut: AnyTransition {
        let pop = AnyTransition.modifier(active: Pop(progress: 0), identity: Pop(progress: 1))
        return .asymmetric(
            insertion: pop.animation(.spring(response: 0.35, dampingFraction: 0.62).delay(0.16)),
            removal: pop.animation(.easeIn(duration: 0.13))
        )
    }
}

private struct Pop: ViewModifier {
    let progress: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(0.35 + 0.65 * progress)
            .blur(radius: (1 - progress) * 3)
            .opacity(progress)
    }
}

// MARK: - 收起

/// 贴边模式收起时的细线：本身就是黑色的岛，放歌时中间亮一小段颜色
struct SlimLine: View {
    let tint: Color?

    var body: some View {
        ZStack {
            if let tint {
                Capsule().fill(tint.opacity(0.9)).frame(width: 36, height: 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 平时什么都不显示：有歌在放时露出封面和音柱，暂存区有文件时显示个数，
/// 麦克风 / 摄像头在用时右边亮小点
struct CollapsedView: View {
    @ObservedObject var music: MusicMonitor
    @ObservedObject var privacy: PrivacyMonitor
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var messages: MessageMonitor

    var body: some View {
        // 暂停后也保持这个样子，只是音柱停住；暂停久了（10 分钟）才缩回去
        let playing = music.showsInCollapsed
        HStack(spacing: 5) {
            if playing {
                ArtworkView(image: music.artwork, size: 14, radius: 4)
                    .transition(.popInOut)
            } else if !shelf.items.isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "tray.full.fill").font(.system(size: 8.5))
                    Text("\(shelf.items.count)").font(.system(size: 9, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.white.opacity(0.7))
            }
            Spacer(minLength: 0)
            if playing {
                AudioBars(tint: music.artworkTint, isPlaying: music.track?.isPlaying == true)
                    .frame(width: 14, height: 9)
                    .transition(.popInOut)
            }
            if privacy.micActive || privacy.cameraActive || messages.unread > 0 {
                HStack(spacing: 3) {
                    if messages.unread > 0 { Circle().fill(.blue).frame(width: 5, height: 5) }
                    if privacy.cameraActive { Circle().fill(.green).frame(width: 5, height: 5) }
                    if privacy.micActive { Circle().fill(.orange).frame(width: 5, height: 5) }
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 跳动的音柱，颜色取封面主色（像 iPhone 灵动岛）；暂停时停住。
/// 跟真实声音跳需要录音权限，系统会一直亮紫色指示灯，用户不要，所以用循环动画。
/// 用 Core Animation 做：动画交给系统的渲染进程，浮屿自己不用每帧重画。
struct AudioBars: NSViewRepresentable {
    var tint: NSColor?
    var isPlaying = true

    func makeNSView(context: Context) -> AudioBarsView { AudioBarsView(playing: isPlaying) }
    func updateNSView(_ view: AudioBarsView, context: Context) {
        view.tint = tint ?? .white
        view.isPlaying = isPlaying
    }
}

final class AudioBarsView: NSView {
    private let bars: [CALayer] = (0..<4).map { _ in CALayer() }
    /// 暂停时停住的样子：高低错落的一排，看得出是音柱
    private static let restHeights: [CGFloat] = [0.45, 0.75, 0.55, 0.35]

    /// 暂停时音柱平滑落到静止的高度
    var isPlaying = true {
        didSet {
            guard isPlaying != oldValue else { return }
            if isPlaying { startFakeAnimation() } else { freeze(animated: true) }
        }
    }

    var tint: NSColor = .white {
        didSet {
            guard tint != oldValue else { return }
            for bar in bars { bar.backgroundColor = tint.withAlphaComponent(0.92).cgColor }
        }
    }

    init(playing: Bool) {
        isPlaying = playing
        super.init(frame: .zero)
        wantsLayer = true
        for bar in bars {
            bar.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
            bar.cornerRadius = 1
            layer?.addSublayer(bar)
        }
        if playing { startFakeAnimation() } else { freeze(animated: false) }
    }

    /// 从当前跳到的位置平滑落到静止高度，不会「咔」地一下跳过去
    private func freeze(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars {
            let current = bar.presentation()?.transform ?? bar.transform
            bar.removeAnimation(forKey: "bounce")
            bar.transform = current
        }
        CATransaction.commit()
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.35)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        for (bar, height) in zip(bars, Self.restHeights) {
            bar.transform = CATransform3DMakeScale(1, height, 1)
        }
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func startFakeAnimation() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.transform = CATransform3DIdentity
            // 每根柱子节奏不同，看起来像随机跳动
            let animation = CABasicAnimation(keyPath: "transform.scale.y")
            animation.fromValue = 0.3
            animation.toValue = 1.0
            animation.duration = [0.42, 0.31, 0.47, 0.36][i]
            animation.beginTime = CACurrentMediaTime() - [0, 0.2, 0.1, 0.3][i]
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bar.add(animation, forKey: "bounce")
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width: CGFloat = 2
        let gap = (bounds.width - width * CGFloat(bars.count)) / CGFloat(bars.count - 1)
        for (i, bar) in bars.enumerated() {
            bar.frame = CGRect(x: CGFloat(i) * (width + gap), y: 0, width: width, height: bounds.height)
        }
        CATransaction.commit()
    }
}

// MARK: - 音量 / 亮度提示

struct HUDView: View {
    let kind: NotchModel.HUDKind
    let level: Float
    let muted: Bool

    private var shown: Double { muted ? 0 : Double(level) }

    private var icon: String {
        switch kind {
        case .volume:
            if muted || level == 0 { return "speaker.slash.fill" }
            if level < 0.34 { return "speaker.wave.1.fill" }
            if level < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 16)
                .contentTransition(.symbolEffect(.replace))
            Spacer()
            LevelBar(fraction: shown).frame(width: 80, height: 4)
            Text("\(Int((shown * 100).rounded()))")
                .font(.system(size: 9.5, weight: .medium, design: .rounded).monospacedDigit())
                .frame(width: 20, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NoticeView: View {
    let notice: NotchModel.Notice

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let icon = notice.icon {
                    Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).frame(width: 14, height: 14)
                } else if let badge = notice.badge {
                    Text(badge).font(.system(size: 10.5, weight: .bold))
                } else if let symbol = notice.symbol {
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                }
            }
            .foregroundStyle(notice.tint ?? .white)
            .frame(width: 16)
            Spacer(minLength: 4)
            Text(notice.text)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 展开

struct ExpandedView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var music: MusicMonitor
    @ObservedObject var system: SystemMonitor
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var messages: MessageMonitor

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                MusicSection(music: music, buddy: model.buddy, system: system, notes: model.notes).frame(maxWidth: .infinity)
                Rectangle().fill(.quaternary).frame(width: 1).padding(.vertical, 4)
                StatsSection(system: system).frame(width: 108)
            }
            .frame(height: 92)
            if model.showsMessages {
                MessagesView(messages: messages)
                    .frame(height: 22)
                    .transition(.opacity)
            }
            if model.showsShelf {
                ShelfView(shelf: shelf, targeted: model.dropTargeted)
                    .frame(height: 52)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MusicSection: View {
    @ObservedObject var music: MusicMonitor
    let buddy: BuddyStore
    let system: SystemMonitor
    let notes: NotesStore
    @State private var showsBuddy = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            section
            if music.track != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showsBuddy.toggle() }
                } label: {
                    Image(systemName: showsBuddy ? "music.note" : "bubble.left")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help(showsBuddy ? "返回播放器" : "看看小克")
                .accessibilityLabel(showsBuddy ? "返回播放器" : "看看小克")
            }
        }
        .onChange(of: music.track == nil) { _, empty in
            if empty { showsBuddy = false }
        }
    }

    @ViewBuilder private var section: some View {
        if let track = music.track, !showsBuddy {
            HStack(spacing: 9) {
                ArtworkView(image: music.artwork, size: 50, radius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).padding(.trailing, 24)
                    Text(track.subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        let pos = music.position(at: context.date)
                        VStack(spacing: 2) {
                            LevelBar(fraction: track.duration > 0 ? pos / track.duration : 0).frame(height: 3)
                            HStack {
                                Text(formatTime(pos))
                                Spacer()
                                Text("-" + formatTime(max(0, track.duration - pos)))
                            }
                            .font(.system(size: 9, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.top, 3)
                    HStack(spacing: 16) {
                        ControlButton("backward.fill") { music.send(.previous) }
                        ControlButton(track.isPlaying ? "pause.fill" : "play.fill", size: 15) { music.send(.playPause) }
                        ControlButton("forward.fill") { music.send(.next) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        } else {
            // 不放歌时左边不空着：小克报天气、日程，心情跟着电脑走
            BuddySection(buddy: buddy, system: system, notes: notes).padding(.trailing, music.track != nil ? 24 : 0)
        }
    }
}

struct StatsSection: View {
    @ObservedObject var system: SystemMonitor

    var body: some View {
        let memFraction = system.memTotal > 0 ? Double(system.memUsed) / Double(system.memTotal) : 0
        VStack(alignment: .leading, spacing: 8) {
            StatRow(icon: "cpu", title: "CPU", value: percent(system.cpu), fraction: system.cpu)
            StatRow(
                icon: "memorychip", title: "内存",
                value: String(format: "%.1f/%.0fG", gigabytes(system.memUsed), gigabytes(system.memTotal)),
                fraction: memFraction
            )
            HStack(spacing: 2) {
                Image(systemName: "arrow.down")
                Text(formatRate(system.downRate))
                Spacer()
                Image(systemName: "arrow.up")
                Text(formatRate(system.upRate))
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

struct StatRow: View {
    let icon: String
    let title: String
    let value: String
    let fraction: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 9)).frame(width: 11)
                Text(title)
                Spacer()
                Text(value).monospacedDigit()
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            LevelBar(fraction: fraction, color: usageColor(fraction)).frame(height: 3)
        }
    }
}

/// 消息提示的动效：岛先舒展开，图标带回弹地「蹦」出来，文字随后从左侧带模糊滑入；
/// 提示还没收时又来新消息，旧文字往上推走、新文字从下面顶上来
struct MessageNoticeView: View {
    let notice: NotchModel.Notice
    @State private var iconIn = false
    @State private var textIn = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let delivery = notice.delivery {
                    BuddyCharacter(mood: .normal, scene: delivery.scene) {}
                        .accessibilityLabel("小克接住了文件")
                } else if let icon = notice.icon {
                    Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: notice.delivery != nil ? 32 : 20, height: notice.delivery != nil ? 30 : 20)
            .scaleEffect(iconIn ? 1 : 0.3)
            .opacity(iconIn ? 1 : 0)
            ZStack(alignment: .leading) {
                Text(notice.text)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .id(notice.text)
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .blur(radius: textIn ? 0 : 4)
            .offset(x: textIn ? 0 : -10)
            .opacity(textIn ? 1 : 0)
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.55).delay(0.14)) { iconIn = true }
            withAnimation(.easeOut(duration: 0.3).delay(0.22)) { textIn = true }
        }
    }
}

/// 展开后显示最后一条消息：点一下打开对应应用，右键清空；新消息来时从下面顶上来
struct MessagesView: View {
    @ObservedObject var messages: MessageMonitor

    var body: some View {
        ZStack {
            if let message = messages.messages.first {
                Button { messages.jump(to: message) {} } label: {
                    HStack(spacing: 6) {
                        Group {
                            if let icon = message.icon {
                                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
                            } else {
                                Image(systemName: "bell.fill").font(.system(size: 9))
                            }
                        }
                        .frame(width: 14, height: 14)
                        Text(message.summary)
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(message.date, style: .time)
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(message.app)：\(message.summary)")
                .contextMenu { Button("清空消息") { messages.clear() } }
                .id(message.id)
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

// MARK: - 小组件

struct LevelBar: View {
    var fraction: Double
    /// 不指定颜色时跟随文字颜色（黑底是白，玻璃上自动适配）
    var color: Color?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .animation(.easeOut(duration: 0.15), value: fraction)
    }
}

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.4, weight: .semibold))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct ControlButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void

    init(_ symbol: String, size: CGFloat = 14, action: @escaping () -> Void) {
        self.symbol = symbol
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 格式化

func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

func gigabytes(_ bytes: UInt64) -> Double { Double(bytes) / 1_073_741_824 }

func formatTime(_ seconds: Double) -> String {
    let s = Int(seconds)
    return String(format: "%d:%02d", s / 60, s % 60)
}

func formatRate(_ bytes: Double) -> String {
    if bytes < 1024 { return "\(Int(bytes))B" }
    let k = bytes / 1024
    if k < 1024 { return String(format: k < 10 ? "%.1fK" : "%.0fK", k) }
    let m = k / 1024
    return String(format: m < 10 ? "%.1fM" : "%.0fM", m)
}

func usageColor(_ fraction: Double) -> Color {
    if fraction < 0.6 { return .green }
    if fraction < 0.85 { return .orange }
    return .red
}
