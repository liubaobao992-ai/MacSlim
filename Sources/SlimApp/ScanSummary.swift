import SlimCore
import SwiftUI

/// Avoid double counting by using siblings or the explicit selection, never mixed query hits.
struct ScanSummary: View {
    let store: Store
    let snapshot: Snapshot
    private var report: Report { snapshot.report }
    static let colors: [Color] = [.indigo, .teal, .blue, .purple]

    var body: some View {
        let local = store.chartMatchesList
        let selected = store.query.category == .selected
        let parent = store.query.directory.flatMap { snapshot.index.byPath[$0] }
        let total = selected ? store.selectedBytes : (parent?.allocatedBytes ?? report.allocatedBytes)
        let items = largest(selected: selected, local: local).filter { $0.allocatedBytes > 0 }
        let remainder = max(0, total - items.reduce(0) { $0 + $1.allocatedBytes })

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("空间分布").font(.headline)
                    Spacer()
                    Text(selected ? "全部勾选项" : parent == nil ? "扫描范围" : "当前文件夹")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ZStack {
                    StorageRing(sizes: items.map(\.allocatedBytes) + [remainder],
                                colors: Self.colors.prefix(items.count) + [Color.secondary.opacity(0.36)],
                                thickness: 16)
                    VStack(spacing: 4) {
                        Text(sizeText(total))
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                        Text("本地占用").font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(width: 116)
                }
                .frame(width: 168, height: 168)
                .frame(maxWidth: .infinity)
                if total > 0 {
                    VStack(spacing: 10) {
                        ForEach(items.indices, id: \.self) { i in
                            let entry = items[i]
                            if local {
                                Button {
                                    store.focused = entry.id
                                } label: {
                                    legend(entry.name, entry.allocatedBytes, Self.colors[i])
                                }
                                .buttonStyle(.plain).help("查看详情 · " + entry.path)
                            } else {
                                legend(entry.name, entry.allocatedBytes, Self.colors[i]).help(entry.path)
                            }
                        }
                        if remainder > 0 {
                            legend("其他项目", remainder, Color.secondary.opacity(0.55))
                        }
                    }
                } else {
                    Text("此范围内没有统计到本地占用。").foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    Text("扫描概况").font(.headline)
                    count("已检查", report.visitedCount)
                    count("已列出", report.entries.count)
                    if report.omittedCount > 0 {
                        count("已折叠", report.omittedCount)
                        Text("折叠项目仍计入占用，可单独扫描文件夹查看。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if snapshot.skipCount > 0 {
                        if store.query.category == .skipped {
                            count("已跳过", snapshot.skipCount)
                        } else {
                            Button("跳过 \(snapshot.skipCount.formatted()) 项，查看原因") { store.change(.skipped) }
                                .buttonStyle(.link)
                        }
                    }
                }
                .monospacedDigit()
                if snapshot.checked == nil && store.query.category != .duplicates {
                    Button("核对重复文件…", systemImage: "square.on.square") { store.change(.duplicates) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
    }

    private func largest(selected: Bool, local: Bool) -> [Entry] {
        if selected { return store.selectionLeaders }
        if local { return Array(store.results.prefix(4)) }
        if store.query.directory != nil { return store.filtering ? [] : store.directoryLeaders }
        return snapshot.largest
    }

    private func count(_ label: String, _ n: Int) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(n.formatted() + " 项")
        }
        .accessibilityElement(children: .combine)
    }

    private func legend(_ label: String, _ bytes: Int64, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(label).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(sizeText(bytes)).monospacedDigit().fixedSize()
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
