import AppKit
import SwiftUI
@testable import SlimCore

// No actual files or scanner witnesses. These paths exist only in the demo report.
private func sample() -> Report {
    let home = URL(filePath: "/Users/demo", directoryHint: .isDirectory)
    let root = home.appending(path: "Downloads", directoryHint: .isDirectory)
    let items: [(String, Int64, Kind)] = [
        ("海岸航拍原片", 19_200, .protected),
        ("剪辑素材", 11_500, .protected),
        ("潮汐 · 4K 成片.mov", 7_200, .media),
        ("摄影作品集.zip", 4_300, .archive),
        ("视频剪辑工具 5.2.dmg", 2_700, .installer),
        ("字幕识别模型 Q4.gguf", 1_900, .model),
        ("海边采访录音.wav", 810, .media),
        ("灯光设计手册.pdf", 230, .ordinary),
        ("纪录片拍摄计划与勘景记录（含潮汐时刻表、机位示意图和分镜草稿）第二次修订.pdf", 160, .ordinary),
        ("海岸航拍原片/清晨.mov", 10_400, .media),
        ("海岸航拍原片/日落.mov", 8_800, .media),
        ("剪辑素材/航拍精选.mp4", 9_880, .media),
        ("剪辑素材/海边采访录音 副本.wav", 810, .media),
        ("剪辑素材/配乐.wav", 810, .media)
    ]
    let entries = items.enumerated().map { i, item in
        let (name, mb, kind) = item
        var metadata = stat()
        metadata.st_ino = ino_t(i + 1)
        let folder = kind == .protected
        let allowed = !folder && kind != .model
        return Entry(path: root.path + "/" + name, identity: FileID(metadata), isDirectory: folder,
                     logicalBytes: mb * 1_000_000, allocatedBytes: mb * 1_000_000,
                     modified: Date(timeIntervalSinceNow: -Double(kind == .archive ? 120 : i) * 86400), kind: kind,
                     canTrash: allowed, reason: Policy.reason(kind),
                     impact: allowed ? "可能是唯一副本，请先核对来源与备份" : "仅查看和定位，不能在这里移走")
    }
    let skipped = [
        Skip(path: root.path + "/共享素材", reason: "符号链接", count: 1),
        Skip(path: root.path + "/云端照片.heic", reason: "云端占位文件", count: 1)
    ]
    let total = entries.filter { !$0.isDirectory }.reduce(Int64(0)) { $0 + $1.allocatedBytes }
    return Report(root: root, home: home, entries: entries, allocatedBytes: total,
                  visitedCount: entries.count + skipped.count, skipped: skipped, omittedCount: 0, witnesses: [:])
}

@main @MainActor
struct Render {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(ProcessInfo.processInfo.environment["SLIM_FOCUS_DEMO"] == "1" ? .regular : .accessory)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                fputs("截图失败，\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        guard CommandLine.arguments.count >= 3, CGPreflightScreenCaptureAccess() else {
            throw Failure("请在已有屏幕录制权限的终端运行 bash scripts/screenshots.sh")
        }
        let requested = Set(CommandLine.arguments.dropFirst(3))
        var remaining = requested
        let report = sample()
        let store = Store(home: report.home)
        let capacity = Capacity(total: 1_000_000_000_000, free: 328_400_000_000)
        store.capacity = capacity
        let window = NSWindow(contentViewController: NSHostingController(rootView: MainView(store: store)))
        window.title = "电脑瘦身 · 演示数据"
        let left = NSScreen.screens.map(\.frame.minX).min() ?? 0
        window.setFrameOrigin(NSPoint(x: left - 4000, y: 64))
        window.animationBehavior = .none
        window.isRestorable = false
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        let frontmost = NSWorkspace.shared.frontmostApplication
        // For documentation, let macOS draw the normal focused button and sidebar colors.
        // Never route typing to a demo action while it has keyboard focus.
        let blockKeys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { _ in nil }
        if ProcessInfo.processInfo.environment["SLIM_FOCUS_DEMO"] == "1" {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        defer {
            window.orderOut(nil)
            if NSApp.isActive { frontmost?.activate() }
            if let blockKeys { NSEvent.removeMonitor(blockKeys) }
        }

        func render(_ label: String, dark: Bool = false, narrow: Bool = false) async throws {
            await store.waitForFilter()
            guard requested.isEmpty || remaining.remove(label) != nil else { return }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(narrow ? NSSize(width: 930, height: 600) : NSSize(width: 1100, height: 720))
            store.capacity = capacity
            try await Task.sleep(for: .milliseconds(550))
            guard store.capacity?.free == capacity.free, store.capacity?.total == capacity.total,
                  store.home == report.home, store.root == report.home || store.root == report.root,
                  !store.busy, !store.filtering, !store.showReview || window.attachedSheet != nil else {
                throw Failure("演示窗口状态异常，已中止 \(label)")
            }
            try capture(window, label: label)
        }

        try await render("welcome")
        store.message = "已取消扫描，未更改任何文件。"
        try await render("welcome-narrow", dark: true, narrow: true)
        await store.load(report: report)
        try await render("overview")
        try await render("overview-narrow", dark: true, narrow: true)
        guard let folder = store.results.first(where: \.isDirectory) else { throw Failure("缺少文件夹样本") }
        store.enter(folder)
        try await render("folder", narrow: true)
        store.query.sort = .oldest
        store.query.search = "日落"
        try await render("sorted", dark: true, narrow: true)
        guard store.results.count == 1 else { throw Failure("文件夹筛选异常") }
        store.back()
        await store.waitForFilter()
        guard let archive = store.results.first(where: { $0.kind == .archive }),
              let installer = store.results.first(where: { $0.kind == .installer }) else {
            throw Failure("缺少可供复核的样本")
        }
        store.toggle(archive)
        store.toggle(installer)
        store.focused = installer.id
        try await render("detail-dark", dark: true)
        store.reviewSelection()
        guard store.reviewEntries.count == 2 else { throw Failure("复核数量错误") }
        try await render("review")
        store.cancelReview()
        try await Task.sleep(for: .milliseconds(450))
        store.change(.selected)
        try await render("selected", narrow: true)
        guard store.results.count == 2 else { throw Failure("复核取消后勾选项不符") }
        store.query.filterAge = true
        try await render("selected-filtered", narrow: true)
        guard store.results == [archive], store.selected.count == 2 else {
            throw Failure("按时间筛选改变了勾选范围")
        }
        store.reviewSelection()
        guard store.reviewEntries.count == 2 else { throw Failure("遗漏了筛选隐藏的项目") }
        for item in store.reviewEntries { store.toggle(item) }
        try await render("review-empty", dark: true, narrow: true)
        guard store.reviewEntries.isEmpty else { throw Failure("未清空复核清单") }
        store.cancelReview()
        try await Task.sleep(for: .milliseconds(450))
        store.clearSelection()
        store.change(.folders)
        store.query.search = "勘景记录"
        await store.waitForFilter()
        guard store.results.count == 1 else { throw Failure("搜索结果不符") }
        store.focused = store.results.first?.id
        try await render("long-name", narrow: true)
        store.query.search = "未命中的关键词"
        try await render("empty", dark: true, narrow: true)
        guard store.results.isEmpty else { throw Failure("空结果状态错误") }
        store.change(.skipped)
        try await render("skipped", narrow: true)
        let copies = report.entries.filter { $0.name.hasPrefix("海边采访录音") }
        guard copies.count == 2 else { throw Failure("缺少重复文件样本") }
        let check = DuplicateCheck(groups: [copies.map(\.id)], skipped: [],
                                   sessionID: report.sessionID, incompleteSizes: [])
        await store.load(report: report, checked: check)
        store.change(.duplicates)
        await store.waitForFilter()
        store.toggle(copies[1])
        store.focused = copies[0].id
        guard store.restriction(copies[0]) != nil else { throw Failure("未锁定保留副本") }
        try await render("duplicates", dark: true, narrow: true)
        if requested.isEmpty || requested.contains("confirm") {
            store.pendingNavigation = .scan(report.root, keepPrevious: false)
            try await render("confirm", narrow: true)
            guard window.attachedSheet != nil else { throw Failure("未显示清空提示") }
        }
        if !remaining.isEmpty { throw Failure("未知的截图名称 \(remaining.sorted().joined(separator: ", "))") }
    }

    // Capture only this process's window. Convert the display profile to standard sRGB
    // so the PNG contains neither the display's model nor the capture metadata.
    static func capture(_ window: NSWindow, label: String) throws {
        guard window.windowNumber > 0, window.isVisible else { throw Failure("窗口不可见") }
        let frame = URL(filePath: CommandLine.arguments[1])
        let output = URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory)
        let command = Process()
        command.executableURL = URL(filePath: "/usr/sbin/screencapture")
        command.arguments = ["-x", "-o", "-l\(window.windowNumber)", frame.path]
        try command.run()
        command.waitUntilExit()
        guard command.terminationStatus == 0, let image = NSImage(contentsOf: frame),
              let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: bitmap.width, height: bitmap.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure("无法捕获演示窗口")
        }
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        guard let frameImage = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: frameImage).representation(using: .png, properties: [:])
        else { throw Failure("无法生成演示图片") }
        try png.write(to: output.appending(path: label + ".png"), options: .atomic)
        print("\(label).png  \(bitmap.width) × \(bitmap.height)")
    }
}

private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
