import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// 文件暂存区：把文件拖到刘海上先放着，要用时再从刘海里拖出去。
/// 只记住文件的位置（不复制文件），退出浮屿后清空。
@MainActor
final class ShelfStore: ObservableObject {
    struct Item: Identifiable, Equatable {
        let url: URL
        let name: String
        let icon: NSImage
        var isAvailable: Bool
        var id: URL { url }
    }

    @Published private(set) var items: [Item] = []
    @Published var previewURL: URL?
    var onAdd: ((Int, BuddyDelivery.Kind) -> Void)?
    private var watchers: [URL: DispatchSourceFileSystemObject] = [:]

    deinit {
        for source in watchers.values { source.cancel() }
    }

    @discardableResult
    func add(_ urls: [URL], origin: BuddyDelivery.Kind = .dragged) -> Int {
        var known = Set(items.map(\.url))
        let new = urls.map(\.standardizedFileURL).filter { url in
            url.isFileURL && FileManager.default.fileExists(atPath: url.path) && known.insert(url).inserted
        }.map { url in
            Item(url: url, name: FileManager.default.displayName(atPath: url.path),
                 icon: NSWorkspace.shared.icon(forFile: url.path), isAvailable: true)
        }
        guard !new.isEmpty else { return 0 }
        withAnimation(NotchModel.openSpring) { items.append(contentsOf: new) }
        for item in new { watch(item.url) }
        onAdd?(new.count, origin)
        return new.count
    }

    func remove(_ item: Item) {
        watchers.removeValue(forKey: item.url)?.cancel()
        if previewURL == item.url { previewURL = nil }
        withAnimation(NotchModel.closeSpring) { items.removeAll { $0.id == item.id } }
    }

    func clear() {
        for source in watchers.values { source.cancel() }
        watchers.removeAll()
        previewURL = nil
        withAnimation(NotchModel.closeSpring) { items.removeAll() }
    }

    /// 展开和操作时补查；移动 / 删除则通过文件事件立即更新，无需定时扫描。
    func refreshAvailability() {
        for index in items.indices {
            let url = items[index].url
            let available = FileManager.default.fileExists(atPath: url.path)
            if items[index].isAvailable != available { items[index].isAvailable = available }
            if available { watch(url) }
            else {
                watchers.removeValue(forKey: url)?.cancel()
                if previewURL == url { previewURL = nil }
            }
        }
    }

    private func watch(_ url: URL) {
        guard watchers[url] == nil, watchers.count < 64 else { return }
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.delete, .rename, .revoke], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watchers.removeValue(forKey: url)?.cancel()
                self.refreshAvailability()
            }
        }
        source.setCancelHandler { close(fd) }
        watchers[url] = source
        source.resume()
    }

    func preview(_ item: Item) {
        refreshAvailability()
        guard items.contains(where: { $0.id == item.id && $0.isAvailable }) else { return }
        previewURL = item.url
    }

    func open(_ item: Item) {
        refreshAvailability()
        guard items.contains(where: { $0.id == item.id && $0.isAvailable }) else { return }
        NSWorkspace.shared.open(item.url)
    }

    /// 从拖放里取出文件地址
    func load(_ providers: [NSItemProvider]) {
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url, url.isFileURL else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { _ = self?.add([url]) }
                }
            }
        }
    }
}

struct ShelfView: View {
    @ObservedObject var shelf: ShelfStore
    let targeted: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(targeted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary))
            if shelf.items.isEmpty {
                Label("松开放进暂存区", systemImage: "tray.and.arrow.down")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 2) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(shelf.items) { item in
                                ShelfItemView(item: item, shelf: shelf)
                                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    Button { shelf.clear() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .frame(width: 24, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("清空暂存区")
                }
            }
        }
        .quickLookPreview($shelf.previewURL)
    }
}

/// 拖出去用（文件还在原处），双击打开，右键可移除或在访达中显示
struct ShelfItemView: View {
    let item: ShelfStore.Item
    @ObservedObject var shelf: ShelfStore
    @FocusState private var focused: Bool

    private var tile: some View {
        VStack(spacing: 2) {
            Image(nsImage: item.icon).resizable().frame(width: 26, height: 26)
                .opacity(item.isAvailable ? 1 : 0.35)
            Text(item.isAvailable ? item.name : "文件已失效")
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(item.isAvailable ? Color.secondary : Color.orange)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(width: 50, height: 44)
        .background(RoundedRectangle(cornerRadius: 6).fill(focused ? Color.primary.opacity(0.1) : .clear))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var draggableTile: some View {
        if item.isAvailable {
            tile.onDrag { NSItemProvider(object: item.url as NSURL) }
        } else {
            tile
        }
    }

    var body: some View {
        draggableTile
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onTapGesture(count: 2) { shelf.open(item) }
            .onTapGesture { focused = true }
            .onKeyPress(.space) {
                shelf.preview(item)
                return .handled
            }
            .contextMenu {
                Button("快速查看") { shelf.preview(item) }
                    .disabled(!item.isAvailable)
                Button("打开") { shelf.open(item) }
                    .disabled(!item.isAvailable)
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    .disabled(!item.isAvailable)
                if item.isAvailable {
                    ShareLink(item: item.url) { Label("共享…", systemImage: "square.and.arrow.up") }
                }
                Divider()
                Button("从暂存区移除") { shelf.remove(item) }
            }
            .help(item.isAvailable ? "\(item.name) · 单击选中，空格预览" : "\(item.name) · 文件已移动、删除或暂时无法访问")
    }
}
