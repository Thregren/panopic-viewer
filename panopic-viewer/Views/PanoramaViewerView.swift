import SwiftUI
import SceneKit
import AppKit
import QuartzCore

// MARK: - Panorama Viewer View

struct PanoramaViewerView: View {
    @ObservedObject var sequence: PhotoSequence
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var loadedTexture: NSImage? = nil
    private static let textureLoader = TextureLoader()

    var body: some View {
        PanoSceneKitView(
            image: loadedTexture,
            onSelectPrevious: { sequence.selectPrevious() },
            onSelectNext: { sequence.selectNext() }
        )
        .overlay(alignment: .bottom) {
            navigationOverlay
        }
        .background(Color.black)
        .onChange(of: sequence.selectedPhoto?.id) { _, _ in
            loadTexture(for: sequence.selectedIndex)
        }
        .onAppear {
            loadTexture(for: sequence.selectedIndex)
        }
        .onDisappear { loadTask?.cancel() }
    }

    // MARK: - Navigation Overlay

    private var navigationOverlay: some View {
        HStack(spacing: 0) {
            Button {
                sequence.selectPrevious()
            } label: {
                Image(systemName: "chevron.backward.circle.fill")
                    .font(.title2)
            }
            .disabled(sequence.selectedIndex == nil || sequence.selectedIndex == 0)
            .opacity(sequence.selectedIndex == nil || sequence.selectedIndex == 0 ? 0.3 : 1)
            .keyboardShortcut(.leftArrow, modifiers: [])
            .buttonStyle(.plain)
            .foregroundStyle(.white)

            Spacer()

            if let idx = sequence.selectedIndex {
                Text("\(idx + 1) / \(sequence.photos.count)")
                    .font(.callout.monospacedDigit())
                    .fontWeight(.medium)
                    .foregroundStyle(.white)
            }

            Spacer()

            Button {
                sequence.selectNext()
            } label: {
                Image(systemName: "chevron.forward.circle.fill")
                    .font(.title2)
            }
            .disabled(sequence.selectedIndex == nil || sequence.selectedIndex == sequence.photos.count - 1)
            .opacity(sequence.selectedIndex == nil || sequence.selectedIndex == sequence.photos.count - 1 ? 0.3 : 1)
            .keyboardShortcut(.rightArrow, modifiers: [])
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        // 用固定深色背景而非系统材质：材质在全屏黑背景下会被渲染成白色。
        .background(Color.black.opacity(0.45), in: Capsule())
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    // MARK: - Texture Loading

    /// 按需读取选中照片的完整 JPEG（若未缓存），再在后台解码成 CGImage。
    /// 解码成功后把数据回写进 PhotoSequence，供邻近照片复用。
    private func loadTexture(for index: Int?) {
        loadTask?.cancel()

        guard let index, sequence.photos.indices.contains(index) else {
            loadedTexture = nil
            return
        }
        let photo = sequence.photos[index]
        let photoID = photo.id
        let url = photo.url
        let cachedData = photo.imageData

        loadTask = Task {
            do {
                // The actor serializes full-resolution decoding. Cancellation now
                // propagates to the worker instead of leaving detached tasks running.
                let loaded = try await Self.textureLoader.load(url: url, cachedData: cachedData)
                try Task.checkCancellation()

                guard sequence.photos.indices.contains(index),
                      sequence.photos[index].id == photoID else { return }
                loadedTexture = NSImage(
                    cgImage: loaded.image,
                    size: NSSize(width: loaded.image.width, height: loaded.image.height)
                )
                sequence.updateImageData(loaded.data, at: index)
                sequence.trimImageDataCache()
            } catch is CancellationError {
                // Keep the current texture while the replacement is being loaded.
            } catch {
                guard !Task.isCancelled,
                      sequence.photos.indices.contains(index),
                      sequence.photos[index].id == photoID else { return }
                loadedTexture = nil
                sequence.errorMessage = "无法载入 \(photo.fileName)：\(error.localizedDescription)"
            }
        }
    }

}

private struct LoadedTexture: Sendable {
    let data: Data
    let image: CGImage
}

private actor TextureLoader {
    func load(url: URL, cachedData: Data?) throws -> LoadedTexture {
        try Task.checkCancellation()
        let data = try cachedData ?? PhotoLoaderService.loadImageData(for: url)
        try Task.checkCancellation()
        let image = try PhotoLoaderService.decodeImage(from: data)
        try Task.checkCancellation()
        return LoadedTexture(data: data, image: image)
    }
}

// MARK: - Custom SCNView Subclass

private final class PanoSCNView: SCNView {
    var coordinator: PanoSceneKitView.Coordinator?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDragged(with event: NSEvent) {
        coordinator?.handleMouseDrag(event)
    }

    override func scrollWheel(with event: NSEvent) {
        coordinator?.handleScrollWheel(event)
    }

}

// MARK: - SceneKit NSViewRepresentable

private struct PanoSceneKitView: NSViewRepresentable {
    let image: NSImage?
    let onSelectPrevious: () -> Void
    let onSelectNext: () -> Void

    func makeNSView(context: Context) -> PanoSCNView {
        let scnView = PanoSCNView()
        scnView.backgroundColor = .black
        scnView.allowsCameraControl = false

        let scene = SCNScene()
        scnView.scene = scene

        // Two spheres for crossfade transition
        let sphereA = makeSphereNode(name: "sphereA")
        let sphereB = makeSphereNode(name: "sphereB")
        sphereB.opacity = 0
        scene.rootNode.addChildNode(sphereA)
        scene.rootNode.addChildNode(sphereB)

        // Camera at center
        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 75
        cameraNode.position = SCNVector3(0, 0, 0)
        scene.rootNode.addChildNode(cameraNode)
        scnView.pointOfView = cameraNode

        context.coordinator.scnView = scnView
        context.coordinator.transitionManager.sphereA = sphereA
        context.coordinator.transitionManager.sphereB = sphereB
        context.coordinator.transitionManager.activeSphere = sphereA
        context.coordinator.onSelectPrevious = onSelectPrevious
        context.coordinator.onSelectNext = onSelectNext
        scnView.coordinator = context.coordinator
        context.coordinator.attachDisplayLink(to: scnView)

        // Ensure keyboard focus
        DispatchQueue.main.async {
            scnView.window?.makeFirstResponder(scnView)
        }

        return scnView
    }

    private func makeSphereNode(name: String) -> SCNNode {
        let sphere = SCNSphere(radius: 50)
        sphere.segmentCount = 64
        // Pre-configure material so future reuse doesn't miss these properties
        let mat = SCNMaterial()
        mat.isDoubleSided = true
        mat.cullMode = .back
        mat.diffuse.minificationFilter = .linear
        mat.diffuse.magnificationFilter = .linear
        mat.diffuse.wrapS = .repeat
        mat.diffuse.wrapT = .repeat
        sphere.materials = [mat]
        let node = SCNNode(geometry: sphere)
        node.name = name
        node.scale = SCNVector3(-1, 1, 1)
        return node
    }

    func updateNSView(_ scnView: PanoSCNView, context: Context) {
        context.coordinator.onSelectPrevious = onSelectPrevious
        context.coordinator.onSelectNext = onSelectNext

        guard let image else {
            // 序列被清空或索引失效时清掉残留纹理，避免上一张图继续显示。
            context.coordinator.transitionManager.clearTexture()
            context.coordinator.lastImage = nil
            return
        }

        // SwiftUI 任何状态刷新都会调用 updateNSView；同一张纹理时直接跳过，
        // 避免无关刷新触发无意义的淡入淡出。
        if context.coordinator.lastImage === image { return }
        context.coordinator.lastImage = image

        let tm = context.coordinator.transitionManager

        // First load — no transition
        if tm.isFirstLoad {
            tm.applyTexture(image, to: tm.activeSphere)
            tm.isFirstLoad = false
            return
        }

        tm.crossfade(to: image)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    static func dismantleNSView(_ scnView: PanoSCNView, coordinator: Coordinator) {
        coordinator.tearDown()
        scnView.coordinator = nil
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject {
        weak var scnView: PanoSCNView? {
            didSet { cameraController.scnView = scnView }
        }
        var onSelectPrevious: (() -> Void)?
        var onSelectNext: (() -> Void)?
        /// 当前已应用/正在应用的纹理，用于跳过同一纹理的重复更新。
        var lastImage: NSImage?

        let cameraController = CameraController()
        let transitionManager = TransitionManager()

        // Input state
        private var pressedKeys: Set<Character> = []
        private var displayLink: CADisplayLink?
        private var localKeyMonitor: Any?
        private var appResignObserver: NSObjectProtocol?
        private var lastPhotoSwitchTime: CFTimeInterval = 0

        override init() {
            super.init()
            setupKeyMonitors()
            appResignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.resetInput()
            }
        }

        deinit {
            displayLink?.invalidate()
            if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
            if let appResignObserver { NotificationCenter.default.removeObserver(appResignObserver) }
        }

        // MARK: Display Link

        func attachDisplayLink(to view: NSView) {
            displayLink?.invalidate()
            let link = view.displayLink(target: self, selector: #selector(updateFrame(_:)))
            link.isPaused = true
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        func tearDown() {
            resetInput()
            displayLink?.invalidate()
            displayLink = nil
            if let localKeyMonitor {
                NSEvent.removeMonitor(localKeyMonitor)
                self.localKeyMonitor = nil
            }
            if let appResignObserver {
                NotificationCenter.default.removeObserver(appResignObserver)
                self.appResignObserver = nil
            }
        }

        @objc private func updateFrame(_ displayLink: CADisplayLink) {
            guard !pressedKeys.isEmpty else { return }
            let elapsed = min(displayLink.duration, 1.0 / 30.0)

            let yawDelta: Float = (pressedKeys.contains("a") ? 1 : 0) + (pressedKeys.contains("d") ? -1 : 0)
            let pitchDelta: Float = (pressedKeys.contains("w") ? 1 : 0) + (pressedKeys.contains("s") ? -1 : 0)
            if yawDelta != 0 || pitchDelta != 0 {
                cameraController.rotateWithKeyboard(yaw: yawDelta, pitch: pitchDelta, elapsed: elapsed)
            }

            if pressedKeys.contains("z") { cameraController.zoomIn(elapsed: elapsed) }
            if pressedKeys.contains("c") { cameraController.zoomOut(elapsed: elapsed) }

            if displayLink.timestamp - lastPhotoSwitchTime >= 0.25 {
                if pressedKeys.contains("q") { onSelectPrevious?(); lastPhotoSwitchTime = displayLink.timestamp }
                if pressedKeys.contains("e") { onSelectNext?(); lastPhotoSwitchTime = displayLink.timestamp }
            }
        }

        // MARK: Key Monitors

        private func setupKeyMonitors() {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .keyDown]) { [weak self] event in
                guard let self,
                      event.window === self.scnView?.window,
                      !(event.window?.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                    return event
                }
                if event.type == .keyUp {
                    self.handleKeyUp(event)
                } else if !event.isARepeat {
                    self.handleKeyDown(event)
                }
                return event
            }
        }

        func handleKeyDown(_ event: NSEvent) {
            guard let chars = event.charactersIgnoringModifiers?.lowercased(), let key = chars.first else { return }
            switch key {
            case "w", "s", "a", "d", "q", "e", "z", "c":
                if pressedKeys.insert(key).inserted {
                    displayLink?.isPaused = false
                    if key == "q" {
                        onSelectPrevious?()
                        lastPhotoSwitchTime = CACurrentMediaTime()
                    } else if key == "e" {
                        onSelectNext?()
                        lastPhotoSwitchTime = CACurrentMediaTime()
                    }
                }
            case "x":
                cameraController.resetFov()
            default:
                break
            }
        }

        func handleKeyUp(_ event: NSEvent) {
            guard let chars = event.charactersIgnoringModifiers?.lowercased(), let key = chars.first else { return }
            pressedKeys.remove(key)
            if pressedKeys.isEmpty { displayLink?.isPaused = true }
        }

        private func resetInput() {
            pressedKeys.removeAll()
            displayLink?.isPaused = true
        }

        // MARK: Mouse

        func handleMouseDrag(_ event: NSEvent) {
            cameraController.rotate(yaw: Float(-event.deltaX), pitch: Float(-event.deltaY))
        }

        func handleScrollWheel(_ event: NSEvent) {
            cameraController.adjustFov(by: CGFloat(-event.deltaY) * 2)
        }
    }

    // MARK: - Camera Controller

    final class CameraController {
        weak var scnView: PanoSCNView?

        private var yaw: Float = 0
        private var pitch: Float = 0
        private let dragSensitivity: Float = 0.005
        private let keySpeed: Float = 1.2
        private let minFov: CGFloat = 20
        private let maxFov: CGFloat = 120
        private let defaultFov: CGFloat = 75
        private let fovSpeed: CGFloat = 30

        func rotate(yaw yawDelta: Float, pitch pitchDelta: Float) {
            yaw += yawDelta * dragSensitivity
            pitch += pitchDelta * dragSensitivity
            pitch = max(-.pi / 2 + 0.01, min(.pi / 2 - 0.01, pitch))
            applyRotation()
        }

        func rotateWithKeyboard(yaw yawDelta: Float, pitch pitchDelta: Float, elapsed: CFTimeInterval) {
            yaw += yawDelta * keySpeed * Float(elapsed)
            pitch += pitchDelta * keySpeed * Float(elapsed)
            pitch = max(-.pi / 2 + 0.01, min(.pi / 2 - 0.01, pitch))
            applyRotation()
        }

        func zoomIn(elapsed: CFTimeInterval) {
            guard let cam = scnView?.pointOfView?.camera else { return }
            cam.fieldOfView = min(maxFov, cam.fieldOfView + fovSpeed * CGFloat(elapsed))
        }

        func zoomOut(elapsed: CFTimeInterval) {
            guard let cam = scnView?.pointOfView?.camera else { return }
            cam.fieldOfView = max(minFov, cam.fieldOfView - fovSpeed * CGFloat(elapsed))
        }

        func adjustFov(by delta: CGFloat) {
            guard let cam = scnView?.pointOfView?.camera else { return }
            cam.fieldOfView = max(minFov, min(maxFov, cam.fieldOfView + delta))
        }

        func resetFov() {
            scnView?.pointOfView?.camera?.fieldOfView = defaultFov
        }

        private func applyRotation() {
            guard let cameraNode = scnView?.pointOfView else { return }
            cameraNode.eulerAngles = SCNVector3(pitch, yaw, 0)
        }
    }

    // MARK: - Transition Manager

    final class TransitionManager {
        var sphereA: SCNNode?
        var sphereB: SCNNode?
        var activeSphere: SCNNode!
        var isFirstLoad = true

        func applyTexture(_ image: NSImage, to node: SCNNode) {
            guard let sphere = node.geometry as? SCNSphere else { return }
            let texture: Any = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
            sphere.materials.first?.diffuse.contents = texture
        }

        func clearTexture() {
            // 用黑色占位而不是空纹理，避免无纹理球体渲染成白色造成“白屏”。
            let placeholder = NSColor.black
            sphereA?.geometry?.materials.first?.diffuse.contents = placeholder
            sphereB?.geometry?.materials.first?.diffuse.contents = placeholder
            sphereA?.opacity = 1
            sphereB?.opacity = 0
            activeSphere = sphereA
            isFirstLoad = true
        }

        func crossfade(to image: NSImage) {
            guard let inactive = (activeSphere === sphereA) ? sphereB : sphereA else { return }
            applyTexture(image, to: inactive)

            inactive.position = SCNVector3(0, 0, 0)
            inactive.opacity = 0
            activeSphere.opacity = 1

            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.45
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            let oldSphere = activeSphere
            SCNTransaction.completionBlock = { [weak self] in
                guard let self else { return }
                // 快速切换时，前一个动画的完成回调可能在新纹理已贴上后才执行；
                // 若旧球体已重新成为活动球体，绝不能清空它的纹理（否则白屏）。
                if oldSphere !== self.activeSphere {
                    oldSphere?.geometry?.materials.first?.diffuse.contents = nil
                }
            }
            inactive.opacity = 1
            activeSphere.opacity = 0
            SCNTransaction.commit()

            activeSphere = inactive
        }
    }
}
