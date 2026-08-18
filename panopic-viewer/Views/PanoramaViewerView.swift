import SwiftUI
import SceneKit
import AppKit

// MARK: - Panorama Viewer View

struct PanoramaViewerView: View {
    @ObservedObject var sequence: PhotoSequence
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var loadedTexture: NSImage? = nil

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
        .onChange(of: sequence.selectedIndex) { _, newIndex in
            loadTexture(for: newIndex)
        }
        .onAppear {
            loadTexture(for: sequence.selectedIndex)
        }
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
            // 只把 Sendable 的 URL/Data 传入后台任务，避免把整个 PanoramaPhoto 带进 detached 作用域。
            let data: Data? = await Task.detached {
                if let cachedData { return cachedData }
                return PhotoLoaderService.loadImageData(for: url)
            }.value

            // 被取消的任务直接退出，不要清空当前纹理，避免快速切换时白屏。
            guard !Task.isCancelled else { return }

            // 仅当当前任务确实需要显示这张图、且读取失败时才清空。
            guard let data else { loadedTexture = nil; return }

            let cgImage: CGImage? = await Task.detached {
                PhotoLoaderService.decodeImage(from: data)
            }.value

            guard !Task.isCancelled else { return }

            if let cg = cgImage {
                loadedTexture = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                loadedTexture = nil
            }

            // 序列可能已被新加载替换：仅当同一照片仍在该位置时才回写缓存。
            guard sequence.photos.indices.contains(index),
                  sequence.photos[index].id == photoID else { return }
            sequence.updateImageData(data, at: index)
            sequence.trimImageDataCache()
        }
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

    override func keyDown(with event: NSEvent) {
        if !event.isARepeat {
            coordinator?.handleKeyDown(event)
        }
    }

    override func keyUp(with event: NSEvent) {
        coordinator?.handleKeyUp(event)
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
        private var needsDisplayLinkTick = false
        private var displayLink: CVDisplayLink?
        private var localKeyMonitor: Any?
        private var switchCooldown: Int = 0

        override init() {
            super.init()
            setupDisplayLink()
            setupKeyMonitors()
        }

        deinit {
            if let link = displayLink { CVDisplayLinkStop(link) }
            if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
        }

        // MARK: Display Link

        private func setupDisplayLink() {
            var link: CVDisplayLink?
            CVDisplayLinkCreateWithActiveCGDisplays(&link)
            guard let link else { return }

            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            CVDisplayLinkSetOutputCallback(link, { _, _, _, _, _, userInfo -> CVReturn in
                guard let userInfo else { return kCVReturnSuccess }
                let coordinator = Unmanaged<Coordinator>.fromOpaque(userInfo).takeUnretainedValue()
                guard coordinator.needsDisplayLinkTick else { return kCVReturnSuccess }
                DispatchQueue.main.async {
                    coordinator.updateFrame()
                }
                return kCVReturnSuccess
            }, selfPtr)

            CVDisplayLinkStart(link)
            displayLink = link
        }

        private func updateFrame() {
            guard !pressedKeys.isEmpty else { return }

            let yawDelta: Float = (pressedKeys.contains("a") ? 1 : 0) + (pressedKeys.contains("d") ? -1 : 0)
            let pitchDelta: Float = (pressedKeys.contains("w") ? 1 : 0) + (pressedKeys.contains("s") ? -1 : 0)
            if yawDelta != 0 || pitchDelta != 0 {
                cameraController.rotate(yaw: yawDelta, pitch: pitchDelta)
            }

            if pressedKeys.contains("z") { cameraController.zoomIn() }
            if pressedKeys.contains("c") { cameraController.zoomOut() }

            if switchCooldown > 0 {
                switchCooldown -= 1
            } else {
                if pressedKeys.contains("q") { onSelectPrevious?(); switchCooldown = 15 }
                if pressedKeys.contains("e") { onSelectNext?(); switchCooldown = 15 }
            }
        }

        // MARK: Key Monitors

        private func setupKeyMonitors() {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .keyDown]) { [weak self] event in
                if event.type == .keyUp {
                    self?.handleKeyUp(event)
                } else if !event.isARepeat {
                    self?.handleKeyDown(event)
                }
                return event
            }
        }

        func handleKeyDown(_ event: NSEvent) {
            guard let chars = event.charactersIgnoringModifiers, let key = chars.first else { return }
            switch key {
            case "w", "s", "a", "d", "q", "e", "z", "c":
                needsDisplayLinkTick = true; pressedKeys.insert(key)
            case "x":
                cameraController.resetFov()
            default:
                break
            }
        }

        func handleKeyUp(_ event: NSEvent) {
            guard let chars = event.charactersIgnoringModifiers, let key = chars.first else { return }
            pressedKeys.remove(key)
            if pressedKeys.isEmpty { needsDisplayLinkTick = false }
        }

        // MARK: Mouse

        func handleMouseDrag(_ event: NSEvent) {
            cameraController.rotate(yaw: Float(-event.deltaX), pitch: Float(-event.deltaY), bySensitivity: true)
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
        private let keySpeed: Float = 0.02
        private let minFov: CGFloat = 20
        private let maxFov: CGFloat = 120
        private let defaultFov: CGFloat = 75
        private let fovSpeed: CGFloat = 0.5

        func rotate(yaw yawDelta: Float, pitch pitchDelta: Float, bySensitivity: Bool = false) {
            let factor = bySensitivity ? dragSensitivity : keySpeed
            yaw += yawDelta * factor
            pitch += pitchDelta * factor
            pitch = max(-.pi / 2 + 0.01, min(.pi / 2 - 0.01, pitch))
            applyRotation()
        }

        func zoomIn() {
            guard let cam = scnView?.pointOfView?.camera else { return }
            cam.fieldOfView = min(maxFov, cam.fieldOfView + fovSpeed)
        }

        func zoomOut() {
            guard let cam = scnView?.pointOfView?.camera else { return }
            cam.fieldOfView = max(minFov, cam.fieldOfView - fovSpeed)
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
