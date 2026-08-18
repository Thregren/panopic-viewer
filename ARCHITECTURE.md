# 环幕（Panopic Viewer）— 360° 全景照片查看器技术架构

## 1. 项目简介

环幕（Panopic Viewer）是一款 macOS 原生应用，用于查看 GoPro Max 拍摄的 360° 等距圆柱投影（Equirectangular）JPG 照片序列。支持逐张浏览、地图定位、EXIF 元数据查看、拖放与文件选择器导入。

项目完全基于 Apple 原生框架（SwiftUI / SceneKit / MapKit / ImageIO），零第三方依赖，代码总量约 2 000 行。

## 2. 技术栈总览

| 模块 | 技术方案 | 说明 |
|------|----------|------|
| 应用框架 | SwiftUI（macOS） | 主界面、状态管理、拖放、文件导入 |
| 360° 渲染 | SceneKit（`SCNSphere` + 等距圆柱纹理） | 纹理贴在内翻转球体内壁，相机置于球心 |
| 交互控制 | 自定义 `SCNView` 子类 + `CVDisplayLink` | 鼠标拖拽、WASD 键盘控制、显示刷新率驱动 |
| EXIF 解析 | ImageIO（`CGImageSource`） | 不解码像素即可读取元数据，支持缩略图 |
| 缩略图 | `CGImageSourceCreateThumbnailAtIndex` | 最大边 200px，避免解码完整 5760×2880 图片 |
| 地图 | MapKit（`MKMapView` + `NSViewRepresentable`） | 图钉、路线折线、图层切换、选中联动 |
| 坐标转换 | WGS-84 → GCJ-02 火星坐标算法 | 中国境内 GPS 坐标自动偏移校正 |
| 文件访问 | App Sandbox + Security-Scoped Resource | 通过 `NSOpenPanel`（`fileImporter`）与拖放获取访问权限 |
| 并发 | Swift Concurrency（`TaskGroup` / `Task.detached`） | 有界并行加载、后台解码、主线程更新 UI |

## 3. 目录结构与职责

```
panopic-viewer/
├── panopic_viewerApp.swift        # App 入口：WindowGroup + 默认窗口尺寸
├── ContentView.swift              # 主容器：ZStack 分层布局、导入/拖放、加载状态
├── Models/
│   ├── PanoramaPhoto.swift        # 照片值模型（相机/拍摄/位置/缩略图/懒加载数据）
│   └── PhotoSequence.swift        # @MainActor 状态中心（列表、选中、缓存裁剪）
├── Views/
│   ├── PanoramaViewerView.swift    # 360° 查看器（SceneKit + 相机控制 + 交叉淡化）
│   ├── MapView.swift               # MapKit 封装（图钉、折线、图层切换）
│   ├── PhotoListView.swift         # 侧边栏照片列表
│   └── EXIFPanelView.swift         # EXIF 元数据面板
├── Services/
│   └── PhotoLoaderService.swift    # 照片加载、EXIF/GPS 解析、缩略图、GCJ-02
├── panopic-viewer.xcodeproj/       # Xcode 工程
├── panopic-viewerTests/            # 单元测试（当前为模板占位）
└── pano/                           # 样例全景照片（GoPro Max，5760×2880）
```

> 注：早期版本的 `WelcomeView.swift` 已移除，欢迎/空状态由 `ContentView` 直接承载。

## 4. 数据流

### 4.1 状态中心：PhotoSequence

`PhotoSequence` 是整个应用的唯一状态来源，标记为 `@MainActor`，通过 `@Published` 驱动 UI：

- `photos: [PanoramaPhoto]` — 已加载照片（按拍摄时间排序）
- `selectedIndex: Int?` — 当前选中照片
- `isLoading` / `errorMessage` — 加载状态
- `selectedPhoto` — 便捷取当前照片

所有 UI 状态变更（选中、替换列表、回写缓存）都收敛到该类，视图之间不直接共享可变状态。

### 4.2 照片加载流程

```mermaid
flowchart TD
    A[拖放 / 选择文件夹 / Cmd+O] --> B[ContentView]
    B --> C{文件夹还是文件列表?}
    C -->|文件夹| D[loadPhotos from folderURL]
    C -->|多选文件| E[loadPhotos from urls]
    D --> F[过滤 jpg / jpeg]
    E --> F
    F --> G[TaskGroup 并发上限 4]
    G --> H[loadPhoto: Data + CGImageSource]
    H --> I[EXIF / GPS / 200px 缩略图]
    I --> J[PanoramaPhoto imageData = nil]
    J --> K[按拍摄时间排序后写入 PhotoSequence]
    K --> L[selectedIndex = 0 触发 loadTexture]
    L --> M{imageData 已缓存?}
    M -->|否| N[Task.detached 按需读完整 JPEG]
    M -->|是| O[Task.detached 解码 CGImage]
    N --> O
    O --> P[NSImage 作为 SceneKit 纹理]
    P --> Q[回写 imageData 并裁剪 ±2 缓存]
```

### 4.3 纹理缓存生命周期

打开文件夹时**只保留元数据与缩略图**，完整 JPEG 数据在首次选中时按需读取，并回写进 `PhotoSequence`：

- 解码成功后调用 `updateImageData(_:at:)` 把 `Data` 存回当前照片
- `trimImageDataCache()` 仅保留当前选中照片及 ±2 邻居（最多 5 张）的 `imageData`
- 其余照片的 `imageData` 置为 nil，内存随浏览位置滑动释放

这样 78 张、约 235 MB 的样例目录打开时，内存峰值从“全部常驻”降为“当前 ±2 张”，首屏加载时间也显著缩短。

## 5. 模块详解

### 5.1 App 入口（panopic_viewerApp.swift）

`@main` App 结构，唯一场景是 `WindowGroup`，**启动默认窗口 520×400（紧凑引导页小窗口）**，通过 `environmentObject` 注入共享的 `AppState`（打开面板状态）。菜单栏使用 `CommandGroup` 提供“文件 → 打开文件夹…（Cmd+O）/ 打开照片…（Cmd+Shift+O）”，与界面按钮共用同一状态。

### 5.2 ContentView 主容器

`ContentView` 根据照片状态切换两种界面：

1. **引导页（未导入照片）**：小窗口显示虚线拖放区与“选择文件夹… / 选择照片…”按钮，拖入或载入后自动放大窗口
2. **浏览页（有照片）**：原生三栏 `NavigationSplitView`，系统自动处理侧栏折叠、列宽拖拽与标题栏

```mermaid
flowchart TD
    A["启动：520×400 引导小窗口"] -->|"拖放 / 打开"| B["加载中：小窗口 ProgressView"]
    B -->|"载入成功"| C["浏览器窗口 1280×820：Sidebar / Content / Detail"]
    C -->|"全屏（按钮或 Control+Command+F）"| D["全屏：仅 Content 全景"]
    D -->|"退出全屏"| C
```

职责划分：

- **Sidebar**：`PhotoListView`，导航标题“照片序列”，副标题实时显示张数
- **Content**：有照片时全窗口显示 `PanoramaViewerView`；底部用 `safeAreaInset` 挂原生状态栏
- **Detail**：上为 `MapView`（固定高 300pt），下为 `EXIFPanelView`，系统 `Divider` 分隔
- **工具栏**：`.primaryAction` 放置“全屏浏览”按钮与单个“打开”菜单（含打开文件夹/打开照片两项），避免多个打开入口在右上角互相干扰；侧栏开关由系统自动提供
- **全屏**：工具栏按钮调用 `NSApp.keyWindow?.toggleFullScreen`；监听 `NSWindow.didEnter/didExitFullScreenNotification`，进入全屏时把根视图**整体切换为仅含全景的 `fullscreenPanorama`**（不依赖空列收起，避免侧栏留白），切换带 0.3s 淡入淡出 + 轻微缩放的过渡动画，右上角提供“退出全屏”按钮，退出后恢复三栏
- **窗口尺寸**：`defaultSize` 520×400 启动引导页；`onAppear` 时强制回到该尺寸（防止系统窗口状态恢复带出上次的大尺寸）；照片载入成功后 `setFrame` 放大到 1280×820 并居中
- **文件导入**：`fileImporter` 支持选择文件夹或多个 JPG；`onDrop` 支持拖入文件或文件夹
- **菜单命令**：`CommandGroup` 提供“文件”菜单入口，通过 `AppState` 的 `@Published` 标记与 `fileImporter` 绑定
- **任务管理**：`photoLoadTask` 持有当前加载 `Task`，新加载会先取消旧任务；任务体通过 `Task.isCancelled` 防止旧结果覆盖新状态
- **拖放解析**：用 `Task { @MainActor in }` + `withCheckedContinuation` 顺序解析 `NSItemProvider`，避免回调并发写共享变量
- **键盘指引**：状态栏右侧“键盘”按钮弹出快捷键 Popover（WASD 旋转、Q/E 与 ←/→ 切换、Z/C 与滚轮缩放、X 复位），平时不占界面空间

### 5.3 数据模型

`PanoramaPhoto` 是不可变值类型（struct），按 `id` 哈希/相等，字段拆成三组：

| 结构体 | 内容 |
|--------|------|
| `CameraInfo` | 品牌、型号、软件、镜头型号 |
| `CaptureInfo` | 拍摄时间、分辨率、焦距、光圈、快门、ISO、完整 EXIF 字典 |
| `LocationInfo` | GCJ-02 坐标、海拔 |

`imageData` 是**懒加载缓存**字段：nil 表示未读入内存；`withImageData(_:)` 用于回写，`withoutImageData()` 用于释放。模型不持有任何业务逻辑，仅提供格式化展示的便捷属性（中文日期、分辨率字符串等）。

### 5.4 PhotoLoaderService（加载与解析）

全部为 `nonisolated` 静态方法，可在后台并发执行：

1. **有界并行**：`loadPhotosParallel` 用 `TaskGroup` + 迭代器实现“最多 4 个任务在飞”的工作池，任务完成后才补充下一个，避免大目录一次性并发读取
2. **单张解析**：`loadPhoto` 先 `Data(contentsOf:)` 读入文件（顺带触发 iCloud 文件下载），再用 `CGImageSourceCreateWithData` 创建只读图像源：
   - `extractEXIF`：读取顶层 EXIF/TIFF/GPS 字典
   - `extractGPS`：解析经纬度及 N/S/E/W 参考方向，直接转换为 GCJ-02
   - `generateThumbnail`：200px 缩略图（优先内嵌缩略图，缺省时才解码全图）
   - 日期解析使用**每次新建的 `DateFormatter`**，避免共享非线程安全实例
3. **懒加载完整数据**：`loadImageData(for:)` 按需读文件（带 Security-Scoped Resource 生命周期）；`decodeImage(from:)` 解码完整 `CGImage` 供纹理使用
4. **排序**：有拍摄时间按时间升序，时间缺失或相同时按文件名升序
5. **GCJ-02 转换**：判断坐标是否在中国境内（经纬度矩形范围），是则执行 WGS-84 → GCJ-02 偏移算法，使图钉与 Apple 地图对齐

### 5.5 PanoramaViewerView（360° 渲染与交互）

#### 场景搭建

- `PanoSCNView` 是 `SCNView` 子类，重写 `mouseDragged` / `scrollWheel` / `keyDown` / `keyUp` 转发给 Coordinator
- 场景包含两个半径 50、64 分段的球体（`sphereA` / `sphereB`），材质 `isDoubleSided`，节点 `scale = (-1, 1, 1)` 把纹理贴到球体内壁
- 相机节点置于原点（球心），`pointOfView = cameraNode`，默认 FOV 75°
- `allowsCameraControl = false`，全部交互由自定义 `CameraController` 接管

#### 纹理更新与去重

- `loadTexture(for:)` 先取消旧任务；后台任务**只捕获 `URL` / `Data`**（Sendable），依次执行“按需读文件 → 解码 CGImage → 包装 NSImage”
- `updateNSView` 用 `lastImage === image` 做同一纹理去重：SwiftUI 任何状态刷新都会调用 `updateNSView`，若不跳过会对同一张图反复触发 0.45s 交叉淡化
- 首次加载直接贴纹理；后续切换用两个球体 0.45s `easeInEaseOut` 交叉淡化，旧球体在动画完成回调里释放纹理
- 快速切换白屏保护：被取消的加载任务不再清空当前纹理；交叉淡化完成回调只有在旧球体不再是活动球体时才释放纹理，避免旧动画回调清掉新贴上的图；无纹理时用黑色占位而非空材质
- 底部导航条与状态栏使用**固定深色半透明背景**（`Color.black.opacity`）而非系统材质，避免全屏黑背景下被系统渲染成白色控件
- 序列清空/索引失效时 `clearTexture()` 清掉两个球体纹理并复位 `isFirstLoad`
- 缓存回写带照片 ID 校验：加载期间若整个序列被新目录替换，旧任务不会把数据写进错误位置

#### 相机控制（CameraController）

- 内部维护 `yaw` / `pitch`，应用到 `cameraNode.eulerAngles`
- 鼠标拖拽：`deltaX/deltaY` × 0.005 灵敏度；pitch 限制在 ±(π/2 − 0.01)
- 键盘：WASD 每帧 0.02 rad；Z/C 以 0.5°/帧调整 FOV，X 复位为 75°；FOV 钳制 20°~120°

#### 输入与显示刷新

- `CVDisplayLink` 常驻运行，但只有在按下 WASD/Q/E/Z/C 时（`needsDisplayLinkTick`）才向主线程派发 `updateFrame()`，以显示刷新率平滑移动
- `addLocalMonitorForEvents` 在应用内捕获 keyUp/keyDown，焦点不在 SCNView 时键盘仍可控
- Q/E 切换照片带 15 帧冷却（约 0.25s），支持长按连续切换
- 底部悬浮导航条提供左右箭头按钮与 “n / N” 计数，并绑定 `←` / `→` 快捷键

### 5.6 MapView（地图联动）

`MapKitRepresentable` 是 `MKMapView` 的 `NSViewRepresentable` 封装：

- **图钉**：`PhotoAnnotation` 保存照片下标；`MKMarkerAnnotationView` 蓝色图钉 + 相机 glyph，支持气泡
- **折线**：按照片顺序用 `MKPolyline` 连接所有带 GPS 的点，蓝色 3pt 虚线（`[8, 6]`）
- **图层**：标准 / 卫星 / 混合三段式 Picker
- **增量更新**：仅当照片 ID 集合变化时才重建标注与折线（`lastPhotoIDs` 去重），避免每次刷新重建地图
- **选中联动**：仅当 `selectedIndex` 变化时才 `selectAnnotation` + `setCenter`（`lastSelectedIndex` 去重），不会把用户手动平移的地图拉回；程序化选中用 `isProgrammaticSelection` 防止回调死循环
- **点击联动**：用户点击图钉 → `onSelectPhoto(photoIndex)` → 更新 `PhotoSequence.selectedIndex` → 全景与侧栏同步

### 5.7 PhotoListView（侧边栏）

- `List(selection:)` 的选中值是 `Set<UUID>`，通过自定义 `Binding` 与 `selectedIndex` 双向转换
- 行视图：72×36 圆角缩略图（2:1）+ 文件名 + “M月d日 HH:mm” 短日期
- 空列表显示 `ContentUnavailableView`

### 5.8 EXIFPanelView（元数据面板）

使用原生 `Form` + `.formStyle(.grouped)`，按“文件信息 → 拍摄参数 → 相机信息 → 位置信息 → 完整 EXIF”分区：

- 字段统一用 `LabeledContent` 展示，文本支持 `textSelection(.enabled)` 复制
- 快门速度自动格式化为 `1/x s` 或 `x.x s`；坐标格式化为 `%.6f° N/S, %.6f° E/W`
- “完整 EXIF 数据”用 `DisclosureGroup` 折叠展示原始键值，等宽字体 + 分隔线

## 6. 并发与内存模型

### 6.1 Actor 隔离

- 工程设置 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`，默认所有类型/方法都在主线程
- `PhotoSequence` 显式 `@MainActor`，UI 状态变更不会跨线程
- `PhotoLoaderService` 全部方法 `nonisolated`，在后台执行，不阻塞主线程

### 6.2 并行策略

- 初始解析：`TaskGroup` 有界并发 4
- 完整数据读取与解码：`Task.detached`，两次独立后台任务（读盘 → 解码）
- 拖放解析：`withCheckedContinuation` 桥接 `NSItemProvider` 回调
- 后台任务只捕获 Sendable 值（`URL` / `Data`），为 Swift 6 严格并发做准备

### 6.3 内存控制

- 缩略图（200px）常驻，用于侧栏展示
- 完整 `imageData` 懒加载 + ±2 滑动裁剪
- SceneKit 纹理只保留当前一张，交叉淡化结束后立即释放旧球体纹理
- `Task.isCancelled` 检查确保快速切换时旧结果不会覆盖新状态

## 7. 关键设计决策

1. **球体翻转**：`SCNNode.scale = (-1, 1, 1)` 将纹理贴到球体内侧，模拟“人在球心看全景”
2. **有界并发而非全量并发**：78 张样例图若一次性 `TaskGroup` 并发读入，峰值内存会接近整目录大小；限制为 4 个在飞任务后，峰值只与并发数相关
3. **懒加载完整数据**：EXIF/缩略图阶段不解码像素，完整 JPEG 只在选中时读取，兼顾首屏速度与浏览切换速度
4. **双球交叉淡化**：切换照片不闪黑，旧纹理在动画完成后释放
5. **updateNSView 去重**：`lastImage` 与 `lastSelectedIndex` 两个“最后状态”标记，避免 SwiftUI 高频刷新触发无意义的纹理淡化与地图重定位
6. **沙盒 + iCloud 兼容**：先 `Data(contentsOf:)` 触发 iCloud 文件下载，再用 `CGImageSourceCreateWithData` 解析；完整数据读取同样带 Security-Scoped Resource 生命周期
7. **GCJ-02 转换**：中国境内坐标自动偏移，境外原样返回
8. **主线程 UI + 后台解析**：`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` 与 `nonisolated` 服务方法配合，兼顾安全与性能
9. **原生三栏界面**：`NavigationSplitView`（Sidebar / Content / Detail）+ 系统工具栏与“文件”菜单，交互习惯与 macOS 系统应用一致
10. **快速切换不白屏**：任务取消不再清空纹理、旧动画回调不误清新纹理、空纹理用黑色占位，三重保护覆盖切换竞态
11. **引导小窗口 + 沉浸全屏**：未导入照片时用 520×400 小窗口集中引导拖放/选择；全屏浏览时根视图整体切换到纯全景视图，彻底移除侧栏与检查器，避免空白栏

## 8. 功能清单

### 已实现

- **360° 全景查看器**
  - 鼠标拖拽旋转（自然方向）
  - WASD 键盘方向控制（显示刷新率驱动）
  - 滚轮 / Z/C 缩放视野，X 复位
  - Q/E 长按连续切换照片，←/→ 与底部按钮切换
  - 双球 0.45s 交叉淡化过渡
- **照片序列管理**
  - 拖放文件夹/文件；菜单与工具栏“打开文件夹…（Cmd+O）/ 打开照片…（Cmd+Shift+O）”
  - 启动时以引导小窗口提示拖放或选择，载入后自动放大为浏览器窗口
  - 按拍摄时间排序，相同时按文件名排序
  - 侧边栏 2:1 缩略图列表，显示文件名与拍摄时间
  - 全屏浏览（工具栏按钮 / Control+Command+F），全屏时仅显示全景，退出后恢复三栏
  - 加载遮罩显示进度
- **GPS 地图**
  - 带 GPS 照片图钉标注、拍摄顺序虚线路线
  - 标准 / 卫星 / 混合图层
  - 选中照片自动居中高亮，点图钉跳转照片
  - WGS-84 → GCJ-02 自动转换（中国境内）
- **EXIF 元数据**
  - 文件、相机、拍摄参数、位置信息
  - 完整 EXIF 折叠查看，支持文本复制
- **其他**
  - 全中文界面、沙盒化、支持 iCloud Drive 文件
  - 状态栏“键盘”按钮弹出快捷键指引，WASD / Q/E / Z/C / X / 滚轮一目了然

### 已知技术债 / 后续方向

- `CVDisplayLink` 系列 API 已在 macOS 15+ 废弃，工程部署目标为 macOS 26.5，建议迁移到 `NSView.displayLink(target:selector:)`
- `loadPhoto` 仍会整读文件字节（换取 iCloud 兼容性）；若不再需要 iCloud，可改用 `CGImageSourceCreateWithURL` 进一步减少初始 I/O
- 单元测试目前为 Xcode 模板占位；GCJ-02 转换、排序、EXIF 解析等纯函数适合优先补测试
- `PhotoSequence.clear()` 已实现但暂无 UI 入口（可加“重新打开/清空”）

## 9. 构建与运行

- Xcode 27+（工程使用 Xcode 27 beta 验证编译通过）
- 部署目标：`MACOSX_DEPLOYMENT_TARGET = 26.5`（`project.pbxproj`）
- Swift 5 语言模式，`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
- `ENABLE_HARDENED_RUNTIME = YES`，App Sandbox 启用
- Bundle ID：`im.wtq.panopic-viewer`
- 版本：1.0（Build 1），`PRODUCT_NAME = 环幕`

### 9.1 Debug 构建

```bash
/Applications/Xcode-beta.app/Contents/Developer/usr/bin/xcodebuild \
  -project panopic-viewer.xcodeproj \
  -scheme panopic-viewer \
  -configuration Debug \
  -derivedDataPath /tmp/panopic-dd \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build
```

> 命令行构建需在沙盒外执行，否则 SwiftUI 宏插件服务会被系统拦截。

### 9.2 Release 构建与分发

```bash
/Applications/Xcode-beta.app/Contents/Developer/usr/bin/xcodebuild \
  -project panopic-viewer.xcodeproj \
  -scheme panopic-viewer \
  -configuration Release \
  -derivedDataPath /tmp/panopic-release \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build
```

产物为 `/tmp/panopic-release/Build/Products/Release/环幕.app`（arm64，约 2.3 MB）。分发包用 `hdiutil` 制作：

```bash
mkdir -p /tmp/dmg-staging
cp -R "/tmp/panopic-release/Build/Products/Release/环幕.app" /tmp/dmg-staging/
ln -s /Applications /tmp/dmg-staging/Applications
hdiutil create -volname "环幕" -srcfolder /tmp/dmg-staging \
  -ov -format UDZO "dist/环幕-1.0.dmg"
```

当前为未签名构建，首次打开需要在「系统设置 → 隐私与安全性」中允许，或后续配置 Developer ID 签名与公证。

## 10. 贡献者

本项目由 AI 协作开发完成：

- **Codex（OpenAI）** — 架构设计、Swift/SwiftUI 工程实现、360° 渲染与并发优化、图标设计与文档编写
- **DeepSeek** — 架构评审、交互与视觉设计建议、工程协作

### 10.1 开发与协作说明

- 代码与文档由 Codex 与 DeepSeek 共同讨论、迭代产出
- 图标经过多轮设计评审（全景相机 → GoPro Max 造型 → 最终圆环版本），由 AI 生成分层 SVG
- 所有变更均在本地 Xcode 工程上验证编译通过后落地
