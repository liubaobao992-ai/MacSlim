import SlimCore
import SwiftUI

struct ReviewView: View {
    let store: Store
    var body: some View {
        let entries = store.reviewEntries
        Group {
            if store.moving {
                WorkProgress(store: store)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Label(store.reviewingSingle ? "只复核这一项" : "复核勾选项", systemImage: "checklist")
                        .font(.title2.bold())
                    Text("\(entries.count) 项，占用 \(sizeText(entries.reduce(0) { $0 + $1.allocatedBytes }))").font(.headline)
                    if store.otherSelections > 0 {
                        Text("另有 \(store.otherSelections) 项已勾选，本次不会移动。处理结束后会清空勾选。")
                            .fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("请核对路径和备份。移走后，应用可能找不到原文件。移到废纸篓不会立即释放空间，清倒前可尝试放回原处。")
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    if entries.isEmpty {
                        ContentUnavailableView("没有勾选的项目", systemImage: "checklist")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(entries) { entry in
                                    let guidance = entry.guidance
                                    HStack(alignment: .top, spacing: 12) {
                                        Image(systemName: entry.symbol).foregroundStyle(entry.iconColor)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(entry.name).font(.headline).textSelection(.enabled)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text(entry.path).textSelection(.enabled)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text(entry.displayKind + " · " + sizeText(entry.allocatedBytes))
                                                .foregroundStyle(.secondary)
                                            Text(guidance.purpose).fixedSize(horizontal: false, vertical: true)
                                            Text(guidance.advice).fixedSize(horizontal: false, vertical: true)
                                            if let group = store.snapshot?.index.groupNumber[entry.id] {
                                                Text("重复文件第 \(group) 组，标签和权限可能不同。移走前会再次核对保留的副本。")
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                        Spacer()
                                        if !store.reviewingSingle {
                                            Button("撤销勾选") { store.toggle(entry) }.fixedSize()
                                                .accessibilityLabel("撤销勾选 " + entry.name)
                                        }
                                    }
                                    Divider()
                                }
                            }
                            .padding(.trailing, 8)
                        }
                    }
                    HStack {
                        Button("返回检查", action: store.cancelReview).keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("将 \(entries.count) 项移到废纸篓", role: .destructive, action: store.move)
                            .buttonStyle(.borderedProminent).tint(.red)
                            .disabled(entries.isEmpty)
                    }
                    .controlSize(.large)
                }
                .padding(24)
            }
        }
        .frame(width: 650, height: 490)
    }
}

struct ReceiptView: View {
    let store: Store
    private var moved: Int { store.outcomes.filter(\.moved).count }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("处理结果").font(.title2.bold())
            Text("已移到废纸篓 \(moved) 项，跳过 \(store.outcomes.count - moved) 项").font(.headline)
            Text("需要找回时，请在清倒前打开废纸篓，右键点按项目并选择“放回原处”，或拖回下方原位置。移入废纸篓不会立即释放空间。")
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(store.outcomes) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Label(item.moved ? "已移到废纸篓" : "已跳过",
                                  systemImage: item.moved ? "checkmark.circle" : "info.circle")
                                .fontWeight(.medium)
                            Text("原位置  " + item.id).textSelection(.enabled)
                            if let reason = item.reason { Text(reason).textSelection(.enabled) }
                            if let url = item.trashURL {
                                Text("现位置  " + url.path).foregroundStyle(.secondary).textSelection(.enabled)
                                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Divider()
                    }
                }
                .padding(.trailing, 8)
            }
            HStack {
                Spacer()
                Button("完成") { store.showReceipt = false }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 650, height: 490)
    }
}
