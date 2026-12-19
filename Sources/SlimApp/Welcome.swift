import SwiftUI

/// Each arc encodes an actual share of the same total. Tiny shares keep their
/// proportions, and the text legend carries the values independently of color.
struct StorageRing: View {
    let sizes: [Int64]
    let colors: [Color]
    let thickness: CGFloat

    var body: some View {
        Canvas { context, size in
            let inset = thickness / 2
            let radius = min(size.width, size.height) / 2 - inset
            guard radius > 0 else { return }
            let total = sizes.reduce(0.0) { $0 + Double(max(0, $1)) }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            guard total > 0 else {
                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
                context.stroke(Path(ellipseIn: bounds), with: .color(.secondary.opacity(0.16)), lineWidth: thickness)
                return
            }
            let multiple = sizes.filter { $0 > 0 }.count > 1
            var angle = -Double.pi / 2
            for (amount, color) in zip(sizes, colors) where amount > 0 {
                let sweep = Double(amount) / total * 2 * Double.pi
                let gap = multiple ? min(sweep / 8, 1.4 / radius) : 0
                var arc = Path()
                arc.addArc(center: center, radius: radius, startAngle: .radians(angle + gap),
                           endAngle: .radians(angle + sweep - gap), clockwise: false)
                context.stroke(arc, with: .color(color), lineWidth: thickness)
                angle += sweep
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct Welcome: View {
    let store: Store
    @State private var choice: URL?
    private var target: URL { choice ?? store.root }
    private var locations: [(url: URL, title: String, symbol: String)] {
        let home = store.home
        var items = [(home, "主目录", "house.fill"),
                     (home.appending(path: "Downloads", directoryHint: .isDirectory), "下载", "arrow.down.circle.fill"),
                     (home.appending(path: "Desktop", directoryHint: .isDirectory), "桌面", "desktopcomputer"),
                     (home.appending(path: "Documents", directoryHint: .isDirectory), "文稿", "doc.text.fill")]
        if !items.contains(where: { $0.0.path == store.root.path }) {
            items.insert((store.root, store.root.lastPathComponent.isEmpty ? "/" : store.root.lastPathComponent,
                          "folder.fill"), at: 0)
        }
        return items
    }

    var body: some View {
        GeometryReader { bounds in
            HStack(spacing: 0) {
                disk
                    .frame(width: bounds.size.width * 0.44, height: bounds.size.height)
                    .background(Color.indigo.opacity(0.045))
                Divider()
                ScrollView {
                    chooser
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 44).padding(.vertical, 32)
                        .frame(maxWidth: .infinity, minHeight: bounds.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private var disk: some View {
        VStack(spacing: 30) {
            Label("启动盘", systemImage: "internaldrive.fill")
                .font(.title2.weight(.semibold))
            if let capacity = store.capacity {
                let used = capacity.total - capacity.free
                ZStack {
                    StorageRing(sizes: [used, capacity.free], colors: [.indigo, .teal], thickness: 24)
                    VStack(spacing: 6) {
                        Text(sizeText(capacity.free))
                            .font(.system(size: 36, weight: .semibold, design: .rounded))
                            .minimumScaleFactor(0.7).lineLimit(1).monospacedDigit()
                        Text("可用空间").font(.title3).foregroundStyle(.secondary)
                    }
                    .frame(width: 190)
                }
                .frame(width: 272, height: 272)
                HStack(spacing: 28) {
                    Label("已用 " + sizeText(used), systemImage: "circle.fill")
                        .labelStyle(DiskLegendStyle(color: .indigo))
                    Label("可用 " + sizeText(capacity.free), systemImage: "circle.fill")
                        .labelStyle(DiskLegendStyle(color: .teal))
                }
                .monospacedDigit()
                Text("总容量 " + sizeText(capacity.total)).foregroundStyle(.secondary)
            } else {
                Image(systemName: "internaldrive").font(.system(size: 60)).foregroundStyle(.indigo)
                Text("暂时无法读取容量，仍可扫描文件夹。").foregroundStyle(.secondary)
            }
        }
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.choosingLocation {
                Button("返回扫描结果", systemImage: "chevron.left") { store.choosingLocation = false }
                    .buttonStyle(.link).keyboardShortcut(.cancelAction).padding(.bottom, 16)
            }
            Text("选择扫描位置").font(.largeTitle.weight(.semibold))
            Text("按占用大小查看文件和文件夹。").foregroundStyle(.secondary).padding(.top, 8)
            VStack(spacing: 4) {
                ForEach(locations, id: \.url) { item in
                    LocationRow(url: item.url, title: item.title, symbol: item.symbol,
                                selected: target.path == item.url.path) { choice = item.url }
                }
            }
            .padding(.vertical, 22)
            if let message = store.message {
                Notice(store: store, text: message).padding(.bottom, 16)
            }
            HStack(spacing: 12) {
                Button {
                    store.requestScan(target)
                } label: {
                    Text(target.path == store.home.path ? "扫描主目录" : "开始扫描")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                Button("选择其他文件夹…", action: store.chooseFolder)
            }
            .controlSize(.large)
            Label("只读扫描。只有复核并确认后，才会移到废纸篓。", systemImage: "checkmark.shield")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 18)
                .fixedSize(horizontal: false, vertical: true)
            if !store.outcomes.isEmpty {
                Button("查看处理结果") { store.showReceipt = true }.padding(.top, 12)
            } else if store.canBack && !store.choosingLocation {
                Button("返回上次扫描", action: store.back).padding(.top, 12)
            }
        }
    }
}

private struct DiskLegendStyle: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 9)).foregroundStyle(color)
            configuration.title
        }
    }
}

private struct LocationRow: View {
    let url: URL
    let title: String
    let symbol: String
    let selected: Bool
    let choose: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).frame(width: 24).foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(url.path).font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1).truncationMode(.middle)
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 14)
            .background(selected ? Color.accentColor.opacity(0.11) : Color.secondary.opacity(hovered ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(url.path)
        .accessibilityLabel(title + "，" + url.path)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
