import SwiftUI

@main @MainActor
struct SlimApp: App {
    @State private var store = Store()

    var body: some Scene {
        Window("电脑瘦身", id: "main") {
            MainView(store: store)
                .onOpenURL { url in
                    if url.isFileURL { store.requestScan(url) }
                }
        }
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("扫描文件夹…", action: store.chooseFolder).keyboardShortcut("o")
                    .disabled(store.busy || store.showReview || store.showReceipt)
            }
        }
    }
}
