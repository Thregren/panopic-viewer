# 环幕（Panopic Viewer）

![环幕图标](design/huanmu-icon-ring.png)

环幕是一款 macOS 原生 360° 全景照片查看器，面向 GoPro Max 等设备生成的等距圆柱投影（Equirectangular）JPG 照片序列。它把全景浏览、照片排序、地图定位和 EXIF 查看集中在一个窗口中，适合快速检查拍摄路线和逐张浏览素材。

## 功能

- 360° 全景浏览
  - 鼠标拖拽旋转视角
  - `W/A/S/D` 旋转，按显示刷新率更新
  - 滚轮调整视野；`Z` 缩小视野，`C` 放大视野，`X` 恢复默认视野
  - `Q/E`、方向键或底部按钮切换照片，长按 `Q/E` 可连续切换
  - 相邻照片使用双球交叉淡化，避免切换时闪白
- 照片序列管理
  - 拖入文件夹或 JPG 文件，也可以使用文件选择器和菜单命令
  - 扫描阶段只读取元数据和缩略图，完整 JPEG 在选中时按需加载
  - 按拍摄时间排序；没有拍摄时间时使用自然文件名排序
  - 仅缓存当前照片及前后各两张，控制大尺寸全景图的内存占用
- 地图与位置
  - MapKit 图钉、拍摄顺序路线和标准 / 卫星 / 混合图层
  - 选择照片时自动高亮并居中地图，点击图钉可跳转照片
  - EXIF 保留原始 WGS-84 坐标；中国大陆地图显示使用 GCJ-02 坐标
- EXIF 信息
  - 文件、相机、拍摄参数和位置信息分区展示
  - 支持展开查看完整 EXIF，内容可以复制
- 全屏浏览
  - 使用工具栏按钮或 `Control + Command + F`
  - 全屏时折叠侧栏和信息检查器，但复用同一个全景视窗，不重置相机角度或当前纹理
- 原生 macOS 体验
  - SwiftUI 界面、App Sandbox 和 Security-Scoped Resource 文件访问
  - 支持 iCloud Drive 中通过文件选择器授权的照片
  - 无第三方运行时依赖

## 快速开始

### 系统要求

- macOS 14.0 或更高版本
- Xcode 26.5 或更高版本（工程使用 Swift 5）

### 使用 Xcode

1. 用 Xcode 打开 `panopic-viewer.xcodeproj`。
2. 选择 `panopic-viewer` scheme 和当前 Mac 运行目标。
3. 运行（`Command + R`）。
4. 在引导窗口中拖入 JPG 文件夹，或点击“选择文件夹…” / “选择照片…”。

### 命令行构建

使用已安装的 Xcode 工具链执行 Debug 构建：

```bash
xcodebuild \
  -project panopic-viewer.xcodeproj \
  -scheme panopic-viewer \
  -configuration Debug \
  -destination 'platform=macOS' \
  build
```

在没有开发签名证书的本机或 CI 环境中，可以关闭签名：

```bash
xcodebuild \
  -project panopic-viewer.xcodeproj \
  -scheme panopic-viewer \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/panopic-viewer-derived \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build
```

构建产物位于 `<derived-data>/Build/Products/<configuration>/环幕.app`。未签名应用首次打开时，需要在“系统设置 → 隐私与安全性”中手动允许。

## 使用说明

启动后窗口会先显示紧凑的导入页。导入成功后窗口自动切换到浏览布局：

- 左侧是按时间排序的照片列表。
- 中间是 360° 全景视窗，底部显示当前序号和键盘帮助入口。
- 右侧是地图和 EXIF 检查器。
- 全屏时侧栏和检查器会折叠，中间视窗保持连续渲染。

只支持 `.jpg` 和 `.jpeg` 文件。照片应为可直接映射到球面的等距圆柱投影；普通平面照片虽然可以读取元数据，但不适合作为 360° 全景浏览素材。

## 快捷键

| 操作 | 功能 |
| --- | --- |
| 鼠标拖拽 | 旋转视角 |
| `W/A/S/D` | 上 / 左 / 下 / 右旋转 |
| `Q/E` | 上一张 / 下一张；长按连续切换 |
| `←/→` | 上一张 / 下一张 |
| `Z` | 缩小视野 |
| `C` | 放大视野 |
| `X` | 恢复默认视野 |
| 滚轮 | 调整视野 |
| `Command + O` | 打开文件夹 |
| `Command + Shift + O` | 打开照片 |
| `Control + Command + F` | 进入或退出全屏 |

## 技术概览

| 模块 | 实现 |
| --- | --- |
| 应用界面 | SwiftUI（macOS） |
| 全景渲染 | SceneKit：内翻转 `SCNSphere` + 等距圆柱纹理 |
| 输入与刷新 | 自定义 `SCNView`、鼠标事件、键盘监听、`NSView.displayLink` |
| 元数据与缩略图 | ImageIO `CGImageSource` |
| 地图 | MapKit `MKMapView` |
| 坐标 | 原始 WGS-84 + 地图展示用 GCJ-02 |
| 并发 | Swift Concurrency，有界 `TaskGroup` + 纹理解码 actor |
| 依赖 | Apple 系统框架，无第三方依赖 |

详细的状态流、缓存策略、坐标转换和渲染生命周期见 [ARCHITECTURE.md](ARCHITECTURE.md)。

## 目录结构

```text
panopic-viewer/
├── panopic_viewerApp.swift        # App 入口、窗口尺寸和菜单命令
├── ContentView.swift              # 导入、浏览布局、全屏列切换
├── Models/
│   ├── PanoramaPhoto.swift        # 照片、相机、拍摄和位置模型
│   └── PhotoSequence.swift        # 主线程状态中心和图片缓存
├── Services/
│   └── PhotoLoaderService.swift   # JPG 扫描、EXIF/GPS、缩略图和坐标转换
├── Views/
│   ├── PanoramaViewerView.swift   # SceneKit 全景查看器
│   ├── MapView.swift              # 地图、图钉和拍摄路线
│   ├── PhotoListView.swift        # 左侧照片列表
│   └── EXIFPanelView.swift        # EXIF 信息面板
├── design/                        # 应用图标源文件和渲染图
├── panopic-viewer.xcodeproj/      # Xcode 工程
├── panopic-viewerTests/           # 业务单元测试
└── panopic-viewerUITests/         # 首屏 UI 测试
```

## 测试

运行单元测试和 UI 测试：

```bash
xcodebuild \
  test \
  -project panopic-viewer.xcodeproj \
  -scheme panopic-viewer \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO
```

测试覆盖坐标转换、照片排序、元数据读取、损坏 JPEG、加载进度、缓存裁剪和引导页首屏状态。

## 相关文档

- [ARCHITECTURE.md](ARCHITECTURE.md)：技术架构、数据流和模块职责
