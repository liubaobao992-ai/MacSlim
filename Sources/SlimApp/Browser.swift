import SlimCore
import SwiftUI

struct Browser: View {
    @Bindable var store: Store
    let snapshot: Snapshot
    @FocusState private var searching: Bool
    private var category: Query.Category { store.query.category }
    private var activeDirectory: Entry? {
        guard let dir = store.query.directory else { return nil }
        return snapshot.index.byPath[dir]
    }
    private var checkingNeeded: Bool { category == .duplicates && snapshot.checked == nil }
    private var resultCount: String {
        if store.filtering { return "筛选中…" }
        if category == .selected && store.results.count != store.selected.count {
            return "显示 \(store.results.count.formatted()) / \(store.selected.count.formatted()) 项"
        }
        return "\(store.results.count.formatted()) 项"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if store.canBack {
                        Button("返回", systemImage: "chevron.left", action: store.back)
                            .labelStyle(.iconOnly).help("返回").keyboardShortcut("[")
                    }
                    Text(activeDirectory?.name ?? category.rawValue)
                        .font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    if category != .skipped && !checkingNeeded {
                        Text(resultCount)
                            .foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    Spacer(minLength: 0)
                    if store.query.hasCustomFilters && !store.results.isEmpty {
                        Button("重置筛选", systemImage: "arrow.counterclockwise") {
                            store.query.resetFilters()
                        }
                        .buttonStyle(.borderless).labelStyle(.iconOnly).help("重置筛选")
                    }
                    if let activeDirectory {
                        Button("扫描此文件夹") { store.requestScan(activeDirectory.url, keepPrevious: true) }
                            .fixedSize().help("单独扫描以查看折叠内容，会清空勾选")
                    }
                    if category != .skipped && category != .duplicates {
                        Picker("排序", selection: $store.query.sort) {
                            ForEach(Query.Sort.allCases, id: \.self) { sort in
                                Text(sort.rawValue).tag(sort)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize().help("列表排序")
                    }
                }
                if category == .skipped, snapshot.skipCount > 0 {
                    Text("共跳过 \(snapshot.skipCount.formatted()) 项。扫描时每种原因最多列出 \(SlimCore.Scanner.skipDetailsPerReason) 个位置，其余合并计数。")
                        .foregroundStyle(.secondary).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else if category != .skipped && !checkingNeeded {
                    filters
                    if let note {
                        Text(note).foregroundStyle(.secondary).font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            if category == .skipped {
                SkippedList(snapshot: snapshot)
            } else if checkingNeeded {
                ContentUnavailableView {
                    Label("核对重复文件", systemImage: "square.on.square")
                } description: {
                    Text("只读取本次扫描中大小相同、可处理的本地文件，逐字节比对内容。访达标签、权限等信息不参与比对。每组至少保留一份。")
                        .frame(maxWidth: 320)
                } actions: {
                    Button("开始核对", action: store.check).buttonStyle(.borderedProminent)
                }
            } else if store.filtering {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.results.isEmpty {
                empty
            } else {
                rows
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var note: String? {
        if category == .selected && !store.selected.isEmpty {
            let hidden = store.selected.count - store.results.count
            let scope = !store.filtering && hidden > 0
                ? "筛选隐藏了 \(hidden) 项，复核时仍会包含全部 \(store.selected.count) 项。"
                : "这里汇总所有分类中的勾选。复核时会包含筛选隐藏的项目。"
            return scope + (store.query.filterAge ? "修改时间不能说明最近是否用过。" : "")
        }
        if category == .duplicates, let checked = snapshot.checked {
            return "\(checked.groups.count) 组内容相同的文件，至少保留每组中的一份。" +
                (checked.skipped.isEmpty ? "" : "部分未核对，请看跳过记录。")
        }
        if category == .recent { return "按扫描时的最后修改时间筛选。近期修改不代表新增占用。" }
        if category == .folders && store.query.hasFilters {
            return "已包含下级目录，父子目录占用有重叠。" +
                (store.query.filterAge ? "修改时间不能说明是否用过。" : "")
        }
        if [.models, .projects, .cache, .protected, .trash].contains(category) {
            var text = "文件夹占用已包含其中的文件，不能直接相加。"
            if category == .cache { text += "只有能确认可重建的编译产物可勾选。" }
            if category == .trash { text += "仅统计扫描范围内可读取的废纸篓内容。" }
            if store.query.filterAge { text += "修改时间不能说明是否用过。" }
            return text
        }
        if store.query.filterAge || category == .old { return "按最后修改时间筛选，不能据此判断是否用过。" }
        if category == .files && snapshot.report.omittedCount > 0 { return "已折叠的小文件仍计入占用。可单独扫描文件夹查看。" }
        return nil
    }

    private var filters: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Button("搜索名称或路径", systemImage: "magnifyingglass") { searching = true }
                    .keyboardShortcut("f").buttonStyle(.plain).labelStyle(.iconOnly)
                    .foregroundStyle(.secondary).help("搜索名称或路径 (⌘F)")
                TextField("搜索名称或路径", text: $store.query.search)
                    .textFieldStyle(.plain).focused($searching)
                    .onKeyPress(.escape) {
                        if store.query.search.isEmpty { searching = false }
                        else { store.query.search = "" }
                        return .handled
                    }
                if !store.query.search.isEmpty {
                    Button("清除搜索", systemImage: "xmark.circle.fill") { store.query.search = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke(searching ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: searching ? 2 : 1))
            .onTapGesture { searching = true }
            Menu {
                if !category.requiresSize { Button("不限大小") { store.query.filterSize = false } }
                ForEach([10, 100, 500, 1000, 5000], id: \.self) { mb in
                    Button("至少 " + sizeText(Int64(mb) * 1_000_000)) {
                        var updated = store.query
                        updated.largeBytes = Int64(mb) * 1_000_000
                        updated.filterSize = !category.requiresSize
                        store.query = updated
                    }
                }
            } label: {
                Text(category.requiresSize || store.query.filterSize ? "≥ " + sizeText(store.query.largeBytes) : "不限大小")
            }
            .fixedSize().help("按本地占用筛选")
            if category == .recent {
                Picker("最后修改", selection: $store.query.recentDays) {
                    Text("近 24 小时").tag(1)
                    Text("近 7 天").tag(7)
                    Text("近 30 天").tag(30)
                }
                .pickerStyle(.menu).labelsHidden().fixedSize().help("截至扫描时的修改时间范围")
            } else {
                Menu {
                    if category != .old { Button("不限时间") { store.query.filterAge = false } }
                    ForEach([30, 90, 180, 365], id: \.self) { days in
                        Button("\(days) 天未修改") {
                            var updated = store.query
                            updated.minimumAgeDays = days
                            updated.filterAge = category != .old
                            store.query = updated
                        }
                    }
                } label: {
                    Text(category == .old || store.query.filterAge ? "\(store.query.minimumAgeDays) 天未修改" : "不限时间")
                }
                .fixedSize().help("按最后修改时间筛选")
            }
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(store.query.hasCustomFilters ? "没有符合条件的项目" :
                    category == .selected ? "还没有勾选项目" : "没有可列出的项目", systemImage: category.symbol)
        } description: {
            Text(emptyNote).frame(maxWidth: 320)
        } actions: {
            if store.query.hasCustomFilters {
                Button("重置筛选") { store.query.resetFilters() }
            } else if category == .selected {
                Button("浏览全部文件") { store.change(.files) }
            } else if let dir = activeDirectory {
                Button("扫描此文件夹") { store.requestScan(dir.url, keepPrevious: true) }
            } else if snapshot.skipCount > 0 {
                Button("查看跳过记录") { store.change(.skipped) }
            }
        }
    }

    private var emptyNote: String {
        if store.query.hasCustomFilters { return "可换个关键词，或调整大小和时间范围。" }
        if category == .selected { return "勾选要处理的文件，就能在这里一起检查。" }
        if category == .recent { return "本次扫描未列出符合条件的文件。可扩大时间范围或降低大小门槛。" }
        if activeDirectory != nil { return "文件夹可能为空，或受保护的内容已折叠。单独扫描可查看直接子项。" }
        if snapshot.skipCount > 0 { return "部分项目未覆盖，可查看跳过记录。" }
        return "在这次扫描可列出的内容中，没有找到匹配项。"
    }

    private var rows: some View {
        List(selection: $store.focused) {
            ForEach(store.results.prefix(store.limit)) { entry in
                EntryRow(store: store, entry: entry,
                         scale: category == .selected ? store.selectedBytes :
                            (activeDirectory?.allocatedBytes ?? snapshot.report.allocatedBytes),
                         group: snapshot.index.groupNumber[entry.id])
                    .tag(entry.id)
            }
            if store.limit < store.results.count {
                Button("已显示 \(store.limit) 项，继续显示") { store.limit += 200 }
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
            }
        }
        .listStyle(.inset)
        .id(store.query.directory ?? category.rawValue)
    }
}

private struct EntryRow: View {
    let store: Store
    let entry: Entry
    let scale: Int64
    let group: Int?
    private var barColor: Color {
        if store.focused == entry.id { return .primary }
        if store.query.category == .selected {
            if let rank = store.selectionLeaders.firstIndex(where: { $0.id == entry.id }) {
                return ScanSummary.colors[rank]
            }
            return Color.secondary.opacity(0.55)
        }
        if store.chartMatchesList,
           let rank = store.results.prefix(4).firstIndex(where: { $0.id == entry.id }) {
            return ScanSummary.colors[rank]
        }
        return store.chartMatchesList ? Color.secondary.opacity(0.55) : .teal
    }
    private var subtitle: String {
        let date = store.query.sort == .newest || store.query.sort == .oldest
            ? entry.modified.formatted(date: .numeric, time: .shortened) + " · " : ""
        if entry.mayBePartialDownload {
            return "下载可能未完成 · " + date + entry.url.deletingLastPathComponent().path
        }
        if entry.canTrash && store.snapshot?.checked == nil && store.restriction(entry) != nil {
            return "同大小文件待核对 · " + entry.url.deletingLastPathComponent().path
        }
        let prefix = (group.map { "第 \($0) 组 · " } ?? "") + date
        if store.query.category == .folders && !store.query.hasFilters {
            return prefix + entry.displayKind
        }
        return prefix + entry.url.deletingLastPathComponent().path
    }

    var body: some View {
        HStack(spacing: 10) {
            if let reason = store.restriction(entry) {
                Image(systemName: "lock").foregroundStyle(.secondary).frame(width: 18)
                    .accessibilityLabel("仅查看，" + reason).help(reason)
            } else {
                Toggle("勾选 " + entry.name, isOn: Binding(
                    get: { store.selected.contains(entry.id) },
                    set: { if $0 != store.selected.contains(entry.id) { store.toggle(entry) } }
                ))
                .labelsHidden().toggleStyle(.checkbox).frame(width: 18)
            }
            Image(systemName: entry.symbol).font(.title2)
                .foregroundStyle(store.focused == entry.id ? Color.primary : entry.iconColor)
                .frame(width: 25)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 7) {
                Text(sizeText(entry.allocatedBytes)).fontWeight(.medium).monospacedDigit().lineLimit(1)
                CapacityBar(used: entry.allocatedBytes, total: scale,
                            color: barColor, height: 4)
            }
            .frame(width: 86)
            if entry.isDirectory {
                Button("查看子项", systemImage: "chevron.right") { store.enter(entry) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("查看子项")
                    .frame(width: 16)
            } else {
                Color.clear.frame(width: 16, height: 1)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 6)
        .help(entry.path)
        .contextMenu {
            Button("查看用途和删除建议", systemImage: "info.circle") { store.focused = entry.id }
            Button("在访达中显示", systemImage: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            if store.restriction(entry) == nil {
                Divider()
                Button("只复核此项…", systemImage: "checklist") { store.reviewSingle(entry) }
            }
        }
    }
}

private struct SkippedList: View {
    let snapshot: Snapshot
    var body: some View {
        if snapshot.skipped.isEmpty {
            ContentUnavailableView("没有跳过记录", systemImage: "checkmark.circle")
        } else {
            List(snapshot.skipped.indices, id: \.self) { i in
                let skip = snapshot.skipped[i]
                VStack(alignment: .leading, spacing: 5) {
                    Text(skip.reason + (skip.count > 1 ? "（\(skip.count) 项）" : "")).fontWeight(.medium)
                    Text(skip.path).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            }
            .listStyle(.inset)
        }
    }
}
