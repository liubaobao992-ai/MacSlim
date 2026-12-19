import SlimCore
import SwiftUI

extension Entry {
    /// Only include a nearby folder inside the user's home, never an absolute path or file contents.
    func question(home: URL, restriction: String?) -> String {
        let parent = url.deletingLastPathComponent()
        let folder = parent.path.hasPrefix(home.path + "/") ? parent.lastPathComponent + "/" : ""
        let location = (folder + name).debugDescription
        let type = isDirectory ? "文件夹" : "文件"
        let note = canTrash ? restriction ?? guidance.advice : guidance.purpose
        return """
        我在 Mac 上整理空间，想确认这个\(type)的用途。
        \(type)名和位置线索 \(location)
        本地占用 \(sizeText(allocatedBytes))
        本机提示 \(note)
        它通常由什么应用使用？怎样确认是否还需要，移走有什么风险？信息不足时请告诉我还需要核实什么。
        """
    }
}

struct QuestionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var failed = false

    init(text: String) {
        _text = State(initialValue: text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("复制提问信息").font(.headline)
            Text("可以编辑下方文字，删去私人信息。仅复制到剪贴板，应用不会发送文件或文字。")
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .accessibilityLabel("提问内容")
                .frame(height: 174).padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            if failed { Text("复制失败，请在上方选中文字后按 ⌘C。") }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("复制") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    if board.setString(text, forType: .string) { dismiss() }
                    else { failed = true }
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(width: 330).padding(18)
    }
}
