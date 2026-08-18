import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var sequence = PhotoSequence()
    @State private var photoLoadTask: Task<Void, Never>? = nil
    @State private var isFullscreenViewer = false
    @State private var isDropTargeted = false
    @State private var showKeyboardHelp = false
    @State private var activeLoadID = UUID()
    @State private var hostWindowNumber: Int?
    @State private var splitVisibility: NavigationSplitViewVisibility = .all

    private static let browserSize = CGSize(width: 1280, height: 820)
    private static let onboardingSize = CGSize(width: 520, height: 400)

    var body: some View {
        ZStack {
            if sequence.photos.isEmpty {
                if sequence.isLoading {
                    loadingState
                        .frame(minWidth: 520, minHeight: 360)
                } else {
                    onboardingView
                        .frame(minWidth: 520, minHeight: 380)
                }
            } else {
                mainBrowser
                    .frame(minWidth: 900, minHeight: 520)
            }
        }
        .alert("加载结果", isPresented: .init(
            get: { sequence.errorMessage != nil },
            set: { if !$0 { sequence.errorMessage = nil } }
        )) {
            Button("确定") { sequence.errorMessage = nil }
        } message: {
            Text(sequence.errorMessage ?? "")
        }
        .fileImporter(isPresented: $appState.isFolderPickerPresented,
                      allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { loadFolder(url) }
        }
        .fileImporter(isPresented: $appState.isFilePickerPresented,
                      allowedContentTypes: [.jpeg], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty { loadFiles(urls) }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { handleDrop($0) }
        .background(WindowAccessor { hostWindowNumber = $0.windowNumber })
        // Switch the content at the beginning of the native window animation.
        // Waiting for didEnterFullScreen makes the old split view disappear only
        // after the window has finished expanding, which feels like a hard cut.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { notification in
            guard isNotificationForHostWindow(notification) else { return }
            withAnimation(.easeInOut(duration: 0.32)) {
                isFullscreenViewer = true
                splitVisibility = .detailOnly
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { notification in
            guard isNotificationForHostWindow(notification) else { return }
            withAnimation(.easeInOut(duration: 0.32)) {
                isFullscreenViewer = false
                splitVisibility = .all
            }
        }
        // Keep state correct if the system cancels or completes a transition
        // without delivering the expected will* notification.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
            guard isNotificationForHostWindow(notification) else { return }
            if !isFullscreenViewer {
                isFullscreenViewer = true
                splitVisibility = .detailOnly
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            guard isNotificationForHostWindow(notification) else { return }
            if isFullscreenViewer {
                isFullscreenViewer = false
                splitVisibility = .all
            }
        }
        .onChange(of: sequence.photos.isEmpty) { _, isEmpty in
            if !isEmpty {
                resizeWindow(to: Self.browserSize)
            }
        }
        .onAppear {
            // 无论上次窗口多大，启动时都回到紧凑的引导窗口。
            if sequence.photos.isEmpty && !sequence.isLoading {
                resizeWindow(to: Self.onboardingSize)
            }
        }
        .onDisappear { photoLoadTask?.cancel() }
    }

    // MARK: - Onboarding（未导入照片时的小窗口）

    private var onboardingView: some View {
        VStack(spacing: 18) {
            dropZone

            HStack(spacing: 12) {
                Button {
                    appState.openFolder()
                } label: {
                    Label("选择文件夹…", systemImage: "folder")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    appState.openPhotos()
                } label: {
                    Label("选择照片…", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { handleDrop($0) }
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("拖入全景照片或文件夹")
                .font(.headline)
            Text("支持 GoPro Max 等距圆柱投影 JPG 文件")
                .font(.caption)
                .foregroundStyle(.secondary)

            if isDropTargeted {
                Text("松开以载入")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.5, dash: [8, 6])
                )
        }
    }

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("正在载入照片…")
                .font(.headline)
            Text("请稍候")
                .font(.caption)
                .foregroundStyle(.secondary)
            if sequence.totalFileCount > 0 {
                ProgressView(
                    value: Double(sequence.processedFileCount),
                    total: Double(sequence.totalFileCount)
                )
                .frame(width: 240)
                Text("\(sequence.processedFileCount) / \(sequence.totalFileCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Main Browser
    // The viewer stays in the detail tree in both normal and full-screen modes.
    // Only the surrounding columns are collapsed, so SceneKit keeps the same
    // NSView, camera state, and texture while the window expands.

    private var mainBrowser: some View {
        NavigationSplitView(columnVisibility: $splitVisibility) {
            sidebar
        } detail: {
            browserDetail
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(isFullscreenViewer ? .hidden : .visible, for: .windowToolbar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    toggleFullScreen()
                } label: {
                    Label("全屏浏览", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.bordered)
                .help("全屏浏览（Control+Command+F）")

                Menu {
                    Button("打开文件夹…") { appState.openFolder() }
                    Button("打开照片…") { appState.openPhotos() }
                } label: {
                    Label("打开", systemImage: "folder.badge.plus")
                }
                .help("打开文件夹或照片")
            }
        }
    }

    private var browserDetail: some View {
        HStack(spacing: 0) {
            contentColumn

            if !isFullscreenViewer {
                Divider()
                    .transition(.opacity)

                inspectorColumn
                    .frame(width: 360)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(Color.black)
        .animation(.easeInOut(duration: 0.32), value: isFullscreenViewer)
        .overlay(alignment: .topTrailing) {
            if isFullscreenViewer {
                Button {
                    toggleFullScreen()
                } label: {
                    Label("退出全屏", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(14)
                .help("退出全屏（Esc 或 Control+Command+F）")
                .transition(.opacity)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        PhotoListView(sequence: sequence)
            .navigationTitle("照片序列")
            .navigationSubtitle(sequence.photos.isEmpty ? "暂无照片" : "\(sequence.photos.count) 张")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
    }

    // MARK: - Content

    private var contentColumn: some View {
        panoramaBase
        .safeAreaInset(edge: .bottom) {
            statusBar
        }
        .navigationTitle("环幕")
        .background(Color.black)
    }

    private var panoramaBase: some View {
        ZStack {
            PanoramaViewerView(sequence: sequence)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if sequence.isLoading {
                loadingOverlay
            }
        }
    }

    // MARK: - Inspector

    private var inspectorColumn: some View {
        VStack(spacing: 0) {
            MapView(photos: sequence.photos,
                    selectedIndex: sequence.selectedIndex,
                    onSelectPhoto: { sequence.selectedIndex = $0 })
                .frame(height: 300)

            Divider()

            EXIFPanelView(photo: sequence.selectedPhoto)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("地图与信息")
        .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
    }

    // MARK: - Status Bar

    private var statusBar: some View {
        HStack(spacing: 12) {
            Label(sequence.photos.isEmpty ? "未加载照片" : "共 \(sequence.photos.count) 张照片",
                  systemImage: "photo.stack")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))

            Spacer()

            if let idx = sequence.selectedIndex, sequence.photos.indices.contains(idx) {
                Text("\(idx + 1) / \(sequence.photos.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }

            Button {
                showKeyboardHelp.toggle()
            } label: {
                Image(systemName: "keyboard")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
            .popover(isPresented: $showKeyboardHelp, arrowEdge: .bottom) {
                keyboardHelp
            }
            .help("键盘操作")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.35))
    }

    // MARK: - Keyboard Help

    private var keyboardHelp: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("键盘操作", systemImage: "keyboard")
                .font(.headline)

            Divider()

            shortcutRow("W / A / S / D", "旋转视角")
            shortcutRow("Q / E", "上一张 / 下一张")
            shortcutRow("← / →", "切换照片")
            shortcutRow("Z / C", "放大 / 缩小视野")
            shortcutRow("X", "复位视野")
            shortcutRow("滚轮", "缩放视野")

            Divider()

            Text("按住 Q / E 可连续切换")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 280)
    }

    private func shortcutRow(_ keys: String, _ action: String) -> some View {
        HStack(spacing: 10) {
            Text(keys)
                .font(.system(.caption, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                .frame(width: 96, alignment: .leading)

            Text(action)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
    }

    // MARK: - Loading Overlay

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.25)

            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在载入照片…")
                    .font(.headline)
                if sequence.totalFileCount > 0 {
                    Text("已处理 \(sequence.processedFileCount) / \(sequence.totalFileCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Load

    private func loadFolder(_ folderURL: URL) {
        startLoading(.folder(folderURL))
    }

    private func loadFiles(_ urls: [URL]) {
        startLoading(.files(urls))
    }

    private func startLoading(_ source: PhotoLoadSource) {
        photoLoadTask?.cancel()
        let loadID = UUID()
        activeLoadID = loadID
        sequence.beginLoading()

        photoLoadTask = Task {
            do {
                let progress: PhotoLoaderService.ProgressHandler = { processed, total in
                    guard activeLoadID == loadID else { return }
                    sequence.updateLoadingProgress(processed: processed, total: total)
                }
                let result: PhotoLoadResult
                switch source {
                case .folder(let url):
                    result = try await PhotoLoaderService.loadPhotos(from: url, progress: progress)
                case .files(let urls):
                    result = try await PhotoLoaderService.loadPhotos(from: urls, progress: progress)
                }

                guard !Task.isCancelled, activeLoadID == loadID else { return }
                sequence.photos = result.photos
                sequence.selectedIndex = result.photos.isEmpty ? nil : 0
                sequence.finishLoading()
                sequence.errorMessage = loadMessage(for: result)
            } catch is CancellationError {
                guard activeLoadID == loadID else { return }
                sequence.finishLoading()
            } catch {
                guard activeLoadID == loadID else { return }
                sequence.finishLoading()
                sequence.errorMessage = error.localizedDescription
            }
        }
    }

    private func loadMessage(for result: PhotoLoadResult) -> String? {
        if result.photos.isEmpty {
            if let firstFailure = result.failures.first {
                return "未能加载照片。\(firstFailure.url.lastPathComponent)：\(firstFailure.reason)"
            }
            return "未找到可用的 JPG 照片"
        }
        guard !result.failures.isEmpty else { return nil }
        let firstFailure = result.failures[0]
        return "已加载 \(result.photos.count) 张，跳过 \(result.failures.count) 张。\n\(firstFailure.url.lastPathComponent)：\(firstFailure.reason)"
    }

    // MARK: - Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        Task { @MainActor in
            var urls: [URL] = []
            var folderURL: URL?

            for provider in providers {
                if let url = await resolveDroppedURL(from: provider) {
                    if url.hasDirectoryPath {
                        folderURL = url
                    } else if ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
                        urls.append(url)
                    }
                }
            }

            if let f = folderURL {
                loadFolder(f)
            } else if !urls.isEmpty {
                loadFiles(urls)
            }
        }
        return true
    }

    private func resolveDroppedURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolved: URL?
                if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolved = url
                } else {
                    resolved = nil
                }
                continuation.resume(returning: resolved)
            }
        }
    }

    // MARK: - Window

    private func toggleFullScreen() {
        hostWindow?.toggleFullScreen(nil)
    }

    private func resizeWindow(to size: CGSize) {
        guard let window = hostWindow, !window.styleMask.contains(.fullScreen) else { return }
        let origin = CGPoint(x: window.frame.midX - size.width / 2,
                             y: window.frame.midY - size.height / 2)
        window.setFrame(NSRect(origin: origin, size: size), display: true, animate: true)
    }

    private var hostWindow: NSWindow? {
        if let hostWindowNumber,
           let window = NSApp.windows.first(where: { $0.windowNumber == hostWindowNumber }) {
            return window
        }
        return NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && !$0.isMiniaturized }
    }

    private func isNotificationForHostWindow(_ notification: Notification) -> Bool {
        guard let window = notification.object as? NSWindow else { return false }
        return hostWindowNumber == nil || window.windowNumber == hostWindowNumber
    }
}

private enum PhotoLoadSource {
    case folder(URL)
    case files([URL])
}

private struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        resolveWindow(for: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        resolveWindow(for: view)
    }

    private func resolveWindow(for view: NSView) {
        DispatchQueue.main.async {
            if let window = view.window { onResolve(window) }
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(AppState())
}
