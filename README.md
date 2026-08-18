# 环幕（Panopic Viewer）

![环幕图标](design/huanmu-icon-ring.png)

**环幕** 是一款 macOS 原生 360° 全景照片查看器，专门用于浏览 GoPro Max 拍摄的等距圆柱投影（Equirectangular）JPG 照片序列。支持逐张浏览、地图定位、EXIF 元数据查看、拖放导入与全屏沉浸式观看。

> 全程由 AI 协作开发：**Codex（OpenAI）** 与 **DeepSeek** 共同参与架构设计、界面打磨与工程实现。

## 功能特性

- **360° 全景查看**
  - 鼠标拖拽旋转视野
  - WASD 键盘方向控制（显示刷新率驱动，顺滑无跳帧）
  - 滚轮 / Z / C 缩放视野，X 一键复位
  - Q / E 长按连续切换照片，← / → 与底部按钮切换
  - 双球 0.45s 交叉淡化过渡，快速切换不白屏
- **照片序列管理**
  - 拖放文件夹 / 文件，菜单与工具栏「打开文件夹…（Cmd+O）/ 打开照片…（Cmd+Shift+O）」
  - 启动时小窗口引导拖放或选择，载入后自动放大为浏览器窗口
  - 按拍摄时间排序，侧边栏 2:1 缩略图列表
  - 懒加载 + 滑动缓存（当前照片 ±2 张），78 张样例图仅 235 MB 内存峰值极低
- **GPS 地图**
  - 图钉标注、拍摄顺序虚线路线、标准 / 卫星 / 混合图层
  - 选中照片自动居中高亮，点图钉跳转照片
  - 中国境内自动执行 WGS-84 → GCJ-02 坐标转换
- **EXIF 元数据**
  - 文件信息、相机参数、拍摄参数、位置信息分区展示
  - 完整 EXIF 折叠查看，文本可复制
- **全屏沉浸**
  - 工具栏按钮或 Control+Command+F 进入全屏
  - 全屏时仅显示全景，彻底移除侧栏与检查器，退出后恢复三栏
- **原生体验**
  - 全中文界面、App Sandbox、支持 iCloud Drive 文件
  - 状态栏「键盘」按钮弹出快捷键指引，不占界面空间

## 技术架构

详见 [ARCHITECTURE.md](ARCHITECTURE.md)。

核心要点：

| 模块 | 技术方案 |
|------|----------|
| 应用框架 | SwiftUI（macOS） |
| 360° 渲染 | SceneKit（`SCNSphere` 内翻转 + 等距圆柱纹理） |
| 交互控制 | 自定义 `SCNView` + `CVDisplayLink` |
| EXIF / 缩略图 | ImageIO（`CGImageSource`） |
| 地图 | MapKit（`MKMapView`） |
| 坐标转换 | WGS-84 → GCJ-02（中国境内自动偏移） |
| 并发 | Swift Concurrency（`TaskGroup` / `Task.detached`） |
| 依赖 | 零第三方依赖，约 1 800 行 Swift |

## 系统要求与构建

- macOS 26.5+
- Xcode 27+（工程使用 Xcode 27 beta 验证通过）

```bash
# Release 构建
/Applications/Xcode-beta.app/Contents/Developer/usr/bin/xcodebuild \
  -project panopic-viewer.xcodeproj \
  -scheme panopic-viewer \
  -configuration Release \
  -derivedDataPath /tmp/panopic-release \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build
```

产物位于 `/tmp/panopic-release/Build/Products/Release/环幕.app`，可直接运行；分发包可通过 `dist/环幕-1.0.dmg` 获取（未签名，首次打开需在「系统设置 → 隐私与安全性」中允许）。

## 目录结构

```
panopic-viewer/
├── panopic_viewerApp.swift        # App 入口：WindowGroup + 菜单命令
├── ContentView.swift              # 主容器：引导页 / 三栏浏览器 / 全屏切换
├── Models/
│   ├── PanoramaPhoto.swift        # 照片值模型（相机 / 拍摄 / 位置 / 懒加载数据）
│   └── PhotoSequence.swift        # @MainActor 状态中心
├── Views/
│   ├── PanoramaViewerView.swift   # 360° 查看器（SceneKit + 相机控制 + 交叉淡化）
│   ├── MapView.swift              # MapKit 封装（图钉 / 折线 / 图层）
│   ├── PhotoListView.swift        # 侧边栏照片列表
│   └── EXIFPanelView.swift        # EXIF 元数据面板
├── Services/
│   └── PhotoLoaderService.swift   # 加载、EXIF/GPS 解析、缩略图、GCJ-02
├── design/                        # 图标分层 SVG 与渲染产物
├── panopic-viewer.xcodeproj/      # Xcode 工程
└── panopic-viewerTests/           # 单元测试
```

> 样例照片（`pano/`，约 235 MB）仅用于本地开发测试，未包含在仓库中。

## 贡献者

- **Codex（OpenAI）** — 架构设计、Swift/SwiftUI 实现、性能优化、图标与文档
- **DeepSeek** — 架构评审、设计建议、工程协作

## 快捷键

| 按键 | 功能 |
|------|------|
| 鼠标拖拽 | 旋转视野 |
| W / A / S / D | 上 / 左 / 下 / 右旋转 |
| Q / E | 上一张 / 下一张（长按连续切换） |
| ← / → | 上一张 / 下一张 |
| Z / C | 缩小 / 放大视野 |
| X | 复位视野 |
| 滚轮 | 缩放视野 |
| Cmd+O | 打开文件夹 |
| Cmd+Shift+O | 打开照片 |
| Control+Cmd+F | 全屏 / 退出全屏 |
