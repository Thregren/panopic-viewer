import SwiftUI
import Combine

@main
struct panopic_viewerApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
        }
        // 启动时先以紧凑小窗口展示引导页，载入照片后由 ContentView 放大到浏览器尺寸。
        .defaultSize(width: 520, height: 400)
        .commands {
            CommandGroup(replacing: .newItem) { }

            CommandGroup(after: .newItem) {
                Button("打开文件夹…") {
                    appState.openFolder()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("打开照片…") {
                    appState.openPhotos()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}

/// 由菜单命令与界面共享的打开面板状态。
@MainActor
final class AppState: ObservableObject {
    @Published var isFolderPickerPresented = false
    @Published var isFilePickerPresented = false

    func openFolder() {
        isFolderPickerPresented = true
    }

    func openPhotos() {
        isFilePickerPresented = true
    }
}
