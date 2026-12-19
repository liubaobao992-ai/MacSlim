import QuickLook
import SlimCore
import SwiftUI

func sizeText(_ bytes: Int64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB", "PB"]
    var index = 0, value = Double(bytes)
    while value >= 1000 && index < units.count - 1 {
        value /= 1000
        index += 1
    }
    return value.formatted(.number.precision(.fractionLength(0...1))) + " " + units[index]
}

struct CapacityBar: View {
    let used: Int64
    let total: Int64
    var color = Color.indigo
    var height: CGFloat = 6
    private var fraction: Double {
        total > 0 ? min(1, max(0, Double(used) / Double(total))) : 0
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.17))
                Capsule().fill(color).frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct MainView: View {
    @Bindable var store: Store
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if store.busy && !store.moving {
                WorkProgress(store: store)
            } else if let snapshot = store.snapshot, !store.choosingLocation {
                ResultsView(store: store, snapshot: snapshot)
            } else {
                Welcome(store: store)
            }
        }
        .frame(minWidth: 930, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .background(.background)
        .alert("清空这次勾选？", isPresented: Binding(
            get: { store.pendingNavigation != nil },
            set: { if !$0 { store.pendingNavigation = nil } }
        ), presenting: store.pendingNavigation) { navigation in
            Button("保留勾选", role: .cancel) {}
            Button("清空并继续") { store.confirm(navigation) }
        } message: { navigation in
            switch navigation {
            case .scan(let url, _):
                Text("扫描 \(url.path) 会清空已勾选的 \(store.selected.count) 项。文件会留在原处。")
            case .previousScan:
                Text("返回上次扫描会清空已勾选的 \(store.selected.count) 项。文件会留在原处。")
            }
        }
        .quickLookPreview($store.preview)
        .sheet(isPresented: Binding(get: { store.showReview || store.showReceipt }, set: { shown in
            if !shown && !store.moving {
                store.cancelReview()
                store.showReceipt = false
            }
        })) {
            Group {
                if store.showReceipt { ReceiptView(store: store) }
                else { ReviewView(store: store) }
            }
            .interactiveDismissDisabled(store.moving)
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { store.capacity = Capacity.startup() }
        }
    }
}

struct Notice: View {
    let store: Store
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.indigo)
            Text(text).lineLimit(3).truncationMode(.middle).help(text)
            Spacer()
            Button("关闭提示", systemImage: "xmark") { store.message = nil }
                .labelStyle(.iconOnly).buttonStyle(.plain)
        }
    }
}

struct WorkProgress: View {
    let store: Store
    private var title: String {
        switch store.operation {
        case .scan: return "正在只读扫描"
        case .check: return "正在逐一核对本地文件"
        case .move: return store.stopping ? "正在停止后续处理" : "正在移到废纸篓"
        case nil: return "准备中"
        }
    }
    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.title2.bold())
            Text(store.root.path).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            ProgressView().progressViewStyle(.linear).padding(.vertical, 6)
            if store.operation == .scan && store.progress.isEmpty {
                Text("正在检查文件夹访问权限和保护规则…")
            } else {
                Text(store.progress.isEmpty ? "正在准备…" : store.progress).monospacedDigit()
            }
            Text(store.progressPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .frame(height: 20)
            if store.operation == .scan {
                Text("""
                    为保护项目和备份，扫描时可能需要核对上级文件夹的名称。
                    若 macOS 询问访问权限，请在系统提示中选择。
                    拒绝后可能跳过部分位置或无法扫描。你可以随时取消。
                    """)
                    .font(.callout).multilineTextAlignment(.center).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            } else if store.moving {
                Text("停止后，已移走的项目会留在废纸篓中。").font(.callout)
            }
            Button(store.moving ? "停止后续处理" : "取消", action: store.cancel)
                .keyboardShortcut(.cancelAction).disabled(store.stopping).padding(.top, 10)
        }
        .frame(width: 420)
    }
}

private struct ResultsView: View {
    @Bindable var store: Store
    let snapshot: Snapshot
    private var report: Report { snapshot.report }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(store: store, snapshot: snapshot).frame(width: 184)
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill").font(.system(size: 30))
                        .symbolRenderingMode(.hierarchical).foregroundStyle(.blue)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(report.root.path == store.home.path ? "主目录" : report.root.lastPathComponent)
                                .font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                            Text("占用 " + sizeText(report.allocatedBytes)).monospacedDigit()
                                .foregroundStyle(.secondary).fixedSize()
                        }
                        HStack(spacing: 8) {
                            Text(report.root.path).lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled).help(report.root.path)
                            Text("·  " + snapshot.scannedAt.formatted(date: .omitted, time: .shortened) + " 扫描")
                                .fixedSize()
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("重新扫描", systemImage: "arrow.clockwise") { store.requestScan(report.root) }
                        .keyboardShortcut("r")
                        .help("重新只读扫描，会清空勾选")
                    Button("选择文件夹…", systemImage: "folder", action: store.chooseFolder)
                        .help("换一个位置扫描，会清空勾选")
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                if let message = store.message {
                    Notice(store: store, text: message).padding(.horizontal, 18).padding(.bottom, 10)
                }
                Divider()
                HStack(spacing: 0) {
                    Browser(store: store, snapshot: snapshot)
                    Divider()
                    Group {
                        if let id = store.focused, let entry = snapshot.index.byPath[id] {
                            DetailView(store: store, entry: entry).id(id)
                        } else {
                            ScanSummary(store: store, snapshot: snapshot)
                        }
                    }
                    .frame(width: 282)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
                Divider()
                HStack(spacing: 12) {
                    if store.selected.isEmpty {
                        Label("勾选文件后可在这里复核，带锁的项目仅供查看。", systemImage: "checklist")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("已勾选 \(store.selected.count) 项", systemImage: "checkmark.circle.fill") {
                            store.change(.selected)
                        }
                        .buttonStyle(.link).font(.headline).help("查看所有分类中的勾选项")
                        Text("占用 " + sizeText(store.selectedBytes)).foregroundStyle(.secondary)
                        Button("取消全部勾选", action: store.clearSelection).buttonStyle(.borderless)
                    }
                    Spacer()
                    Button("复核勾选项…", systemImage: "checklist", action: store.reviewSelection)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(store.selected.isEmpty)
                        .help("先复核所有分类中的勾选项，确认后移到废纸篓")
                }
                .monospacedDigit().padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
    }
}

private struct Sidebar: View {
    let store: Store
    let snapshot: Snapshot

    var body: some View {
        VStack(spacing: 0) {
            if let capacity = store.capacity {
                VStack(alignment: .leading, spacing: 8) {
                    Label("启动盘", systemImage: "internaldrive.fill").font(.headline)
                    CapacityBar(used: capacity.total - capacity.free, total: capacity.total)
                    Text("可用 " + sizeText(capacity.free)).font(.callout).monospacedDigit()
                }
                .help("总容量 " + sizeText(capacity.total))
                .padding(16)
            }
            GeometryReader { available in
                ScrollViewReader { proxy in
                    List(selection: Binding<Query.Category?>(get: { store.query.category }, set: {
                        if let category = $0 { store.change(category) }
                    })) {
                        Section("本次扫描") { items([.folders, .files, .selected, .skipped]) }
                        Section("查找文件") { items([.large, .recent, .old, .packages, .duplicates]) }
                        Section("专项查看") { items([.models, .projects, .cache, .protected, .trash]) }
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 26)
                    .onChange(of: store.query.category, initial: true) { _, category in
                        proxy.scrollTo(category)
                    }
                    .onChange(of: available.size.height) { old, new in
                        if new < old { proxy.scrollTo(store.query.category) }
                    }
                }
            }
            Button("扫描位置", systemImage: "house") {
                store.preview = nil
                store.choosingLocation = true
            }
            .padding(.vertical, 14)
            .help("查看常用位置，可返回本次扫描")
        }
        .background(Color.indigo.opacity(0.045))
    }

    private func items(_ categories: [Query.Category]) -> some View {
        ForEach(categories, id: \.self) { item in
            Label(item.rawValue, systemImage: item.symbol)
                .badge(item == .skipped ? snapshot.skipCount : item == .selected ? store.selected.count : 0)
                .tag(item)
                .id(item)
        }
    }
}

extension Query.Category {
    var symbol: String {
        switch self {
        case .folders: "folder"
        case .files: "doc.on.doc"
        case .large: "externaldrive"
        case .recent: "clock.arrow.circlepath"
        case .old: "clock"
        case .packages: "shippingbox"
        case .duplicates: "square.on.square"
        case .models: "cube"
        case .projects: "chevron.left.forwardslash.chevron.right"
        case .cache: "hammer"
        case .protected: "lock"
        case .trash: "trash"
        case .selected: "checkmark.circle"
        case .skipped: "list.bullet.rectangle"
        }
    }
}
