import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 文件暂存区：把文件拖到刘海上先放着，要用时再从刘海里拖出去。
/// 只记住文件的位置（不复制文件），退出刘海岛后清空。
@MainActor
final class ShelfStore: ObservableObject {
    struct Item: Identifiable, Equatable {
        let url: URL
        let name: String
        let icon: NSImage
        var id: URL { url }
    }

    @Published private(set) var items: [Item] = []

    func add(_ urls: [URL]) {
        let new = urls.filter { url in !items.contains { $0.url == url } }.map { url in
            Item(url: url, name: FileManager.default.displayName(atPath: url.path), icon: NSWorkspace.shared.icon(forFile: url.path))
        }
        guard !new.isEmpty else { return }
        withAnimation(NotchModel.openSpring) { items.append(contentsOf: new) }
    }

    func remove(_ item: Item) {
        withAnimation(NotchModel.closeSpring) { items.removeAll { $0 == item } }
    }

    func clear() {
        withAnimation(NotchModel.closeSpring) { items.removeAll() }
    }

    /// 从拖放里取出文件地址
    func load(_ providers: [NSItemProvider]) {
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url, url.isFileURL else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.add([url]) }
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
    }
}

/// 拖出去用（文件还在原处），双击打开，右键可移除或在访达中显示
struct ShelfItemView: View {
    let item: ShelfStore.Item
    @ObservedObject var shelf: ShelfStore

    var body: some View {
        VStack(spacing: 2) {
            Image(nsImage: item.icon).resizable().frame(width: 26, height: 26)
            Text(item.name)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(width: 50, height: 44)
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(object: item.url as NSURL) }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(item.url) }
        .contextMenu {
            Button("打开") { NSWorkspace.shared.open(item.url) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Divider()
            Button("从暂存区移除") { shelf.remove(item) }
        }
        .help(item.name)
    }
}
