import SlimCore
import SwiftUI
import UniformTypeIdentifiers

extension Entry {
    var symbol: String {
        if isDirectory { return kind == .trash ? "trash.fill" : "folder.fill" }
        switch kind {
        case .installer: return "shippingbox.fill"
        case .archive: return "doc.zipper"
        case .media:
            switch url.pathExtension.lowercased() {
            case "mp4", "mov", "mkv", "avi", "webm", "m4v": return "film.fill"
            case "wav", "mp3", "aac", "flac", "m4a", "aiff": return "waveform"
            default: return "photo.fill"
            }
        case .model: return "cube.fill"
        case .project: return "doc.text"
        default: return "doc.fill"
        }
    }

    var iconColor: Color {
        if isDirectory { return .blue }
        switch kind {
        case .media: return .teal
        case .installer, .archive: return .brown
        case .model: return .purple
        case .protected, .trash: return .secondary
        default: return .indigo
        }
    }

    var displayKind: String {
        if isDirectory && kind == .protected { return "文件夹" }
        if kind == .installer {
            switch url.pathExtension.lowercased() {
            case "dmg", "iso": return "磁盘映像"
            case "ipsw": return "设备固件"
            default: break
            }
        }
        return kind.rawValue
    }

    // Look up just the extension. Do not open, resolve or inspect an unknown file.
    var registeredType: String? {
        guard !isDirectory, !url.pathExtension.isEmpty,
              let type = UTType(filenameExtension: url.pathExtension), type.isDeclared else { return nil }
        return type.localizedDescription
    }

    var explanation: String {
        if mayBePartialDownload {
            return "文件或所在文件夹的后缀提示下载可能尚未完成。"
        }
        if kind == .protected && isDirectory {
            return "这是整个文件夹的合计。可进入查看子项，避免整夹移走。"
        }
        return reason
    }
}

private struct Fact: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct DetailView: View {
    let store: Store
    let entry: Entry
    @State private var showingQuestion = false
    private var restriction: String? { store.restriction(entry) }
    private var group: Int? { store.snapshot?.index.groupNumber[entry.id] }

    var body: some View {
        let guidance = entry.guidance
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("项目详情").font(.headline)
                    Spacer()
                    Button("返回空间分布", systemImage: "xmark.circle.fill") { store.focused = nil }
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                        .help("返回空间分布")
                }
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: entry.symbol).foregroundStyle(entry.iconColor).font(.title).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("本地占用 " + sizeText(entry.allocatedBytes)).font(.callout)
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Divider()
                Fact("可能的用途", guidance.purpose)
                if guidance.verdict == .unknown, let type = entry.registeredType {
                    Fact("系统登记的扩展名类型", type)
                }
                recommendation(guidance)
                actions
                Divider()
                Fact("完整路径", entry.path)
                if !entry.isDirectory {
                    LabeledContent("文件大小", value: sizeText(entry.logicalBytes)).monospacedDigit()
                }
                Fact("最后修改", entry.modified.formatted(date: .numeric, time: .standard))
                Fact("归类依据", entry.explanation)
                if entry.canTrash { Fact("处理影响", store.impact(entry)) }
                Text("建议依据名称和位置推测。修改日期不能说明最近是否用过。")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
    }

    private func recommendation(_ guidance: FileGuidance) -> some View {
        let blocked = entry.canTrash && restriction != nil
        return VStack(alignment: .leading, spacing: 6) {
            Label(blocked ? "暂不能删除" : guidance.verdict.rawValue,
                  systemImage: restriction == nil ? "checklist" : "lock")
                .font(.headline)
            if let reason = restriction, blocked {
                Text(reason)
                if store.snapshot?.checked == nil {
                    Button("核对重复文件…") { store.change(.duplicates) }
                } else if group == nil {
                    Button("查看跳过记录") { store.change(.skipped) }
                } else {
                    Text("如要改留另一份，请先取消同组中另一项的勾选。")
                }
            } else {
                Text(guidance.advice)
            }
            if let group, !blocked {
                Text("第 \(group) 组内容相同。至少留一份，并核对应用是否依赖这个位置。")
            }
        }
        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background((restriction == nil ? Color.teal : Color.indigo).opacity(0.09),
                    in: RoundedRectangle(cornerRadius: 10))
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if entry.canPreview {
                    Button("快速查看", systemImage: "eye") { store.quickLook(entry) }
                }
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                }
            }.fixedSize()
            if restriction == nil {
                HStack(spacing: 12) {
                    Button("只复核此项…", systemImage: "checklist") { store.reviewSingle(entry) }
                        .help("只复核这一项，确认后移到废纸篓")
                    Toggle("加入勾选", isOn: Binding(
                        get: { store.selected.contains(entry.id) },
                        set: { if $0 != store.selected.contains(entry.id) { store.toggle(entry) } }
                    )).toggleStyle(.checkbox)
                }.fixedSize()
            }
            if entry.isDirectory {
                HStack {
                    Button("查看子项", systemImage: "folder") { store.enter(entry) }
                    Button("扫描此文件夹") { store.requestScan(entry.url, keepPrevious: true) }
                        .help("查看已折叠的内容，会清空勾选。可返回上次扫描。")
                }.fixedSize()
            }
            Button("复制提问信息…", systemImage: "doc.on.doc") { showingQuestion = true }
                .buttonStyle(.link)
                .help("预览并编辑一段可用于求助的文件说明")
                .popover(isPresented: $showingQuestion) {
                    QuestionView(text: entry.question(home: store.snapshot?.report.home ?? store.home,
                                                      restriction: restriction))
                }
        }
    }
}
