# Nib

macOS 轻量文本编辑器 — 文件浏览器 / Markdown 预览 / 文档大纲 / 剪贴板管理。

A lightweight native text editor for macOS — file browser, Markdown preview, document outline, and clipboard manager.

`Swift 5.9` · `AppKit + SwiftUI` · `macOS 14+` · `MIT`

> 完全开源（MIT）。没有付费版，没有内购，也不需要 Apple 开发者账号——克隆下来就能编译运行。
>
> Fully open source (MIT). No paid tier, no in-app purchase, and no Apple
> Developer account required: clone it and build it.

---

![首次打开的欢迎页](docs/screenshots/main.png)

> 上图是首次启动的界面：自带的欢迎文档。下面第一张是同一个欢迎页打开分栏预览的样子。

| 分栏预览 ⇧⌘P | 命令面板 ⌘K | 剪贴板工作区 | 深色模式 |
| --- | --- | --- | --- |
| ![预览](docs/screenshots/preview.png) | ![命令面板](docs/screenshots/palette.png) | ![剪贴板](docs/screenshots/clipboard.png) | ![深色](docs/screenshots/dark.png) |

---

## 功能 Features

- **文件浏览器** File browser — 打开文件夹浏览文件树，拖拽文件到编辑区（⌘B）
- **Markdown 实时预览** Live preview — 分栏渲染，随输入实时更新（⇧⌘P）；与原稿滚动同步
- **折叠原稿** Fold source pane — 预览时只留渲染结果（⌥⌘P），再按一次恢复
- **本地图片预览** Local images — 相对路径 / `../` 图片内联为 data URI 渲染，无需授权文档目录写入
- **文档大纲** Document outline — 自动提取标题/函数/`MARK` 标记，点击跳转，支持过滤（⇧⌘O）
- **图片粘贴** Image paste — 截图 ⌘V 自动保存到 `images/` 并以 Markdown 语法插入
- **语法高亮** Syntax highlighting — 20+ 语言（highlight.js），自动检测语言，9 套明暗配色主题
- **剪贴板管理** Clipboard manager — 1000 条历史，网格/列表视图，⌘/⌥ 快捷复制粘贴
- **分栏编辑** Split panes — 水平/垂直切分多文件同时编辑
- **跨标签搜索** Global search — 搜索所有标签页（⇧⌘F）
- **命令面板** Command palette — 标签页、文件夹、文件内容、剪贴板与命令一个入口（⌘K）
- **清单与任务** Lists & checklists — 有序/无序/复选框自动续行、点击切换、删除线
- **自动保存会话** Session persistence — 标签页、内容、光标位置重启后保留
- **行号 / 自动换行 / 括号补全 / 点击链接 / 置顶**
- **12 种语言** — en, es, fr, de, ru, ja, zh-Hans, zh-Hant, ko, pt-BR, it, pl

## 快捷键 Shortcuts

| 快捷键 | 动作 |
|--------|------|
| ⌘T | 新建标签页 |
| ⌘W | 关闭标签页 |
| ⌘O | 打开文件 |
| ⌘S | 保存 / 另存 |
| ⌘B | 文件浏览器（左） |
| ⇧⌘O | 大纲面板（右） |
| ⇧⌘P | Markdown 预览 |
| ⌥⌘P | 折叠 / 展开原稿面板 |
| ⇧⌘F | 跨标签全局搜索 |
| ⌘K | 命令面板 |
| ⇧⌘D / ⇧⌃⌘D | 水平 / 垂直切分 |
| ⌘V | 粘贴（文本；图片自动存为 Markdown） |
| ⌘1–9 | 按位置切换标签页 |

## 目录结构 Project structure

```
Sources/
├── App/            AppDelegate、菜单、工具栏、TabStore、会话持久化
├── Editor/         文本编辑核心、语法高亮、Markdown 预览、会话恢复
├── Outline/        文档大纲：解析器、树构建、右侧大纲面板
├── FileBrowser/    左侧文件浏览器（NSOutlineView）
├── Search/         跨标签全局搜索浮层
├── Clipboard/      剪贴板历史、网格视图
├── Settings/       设置（SwiftUI）
├── Hotkey/         全局快捷键
└── Resources/      图标、CSS 主题、highlight.js / marked.js、Localizable.xcstrings
Executable/main.swift          可执行目标入口
Packages/Bonsplit/             本地包：分栏与标签栏框架
Tests/                         单元测试
scripts/build-release.sh       构建、签名、打包 DMG
scripts/build_app.sh           无 xcodebuild 的本地构建（输出 build/Nib.app）
```

## 构建 Building

要求：macOS 14+、Xcode 16.0+、[XcodeGen](https://github.com/yonaskolb/XcodeGen)

```bash
xcodegen generate        # 从 project.yml 生成 Nib.xcodeproj
xcodebuild -scheme Nib -configuration Release build
# 或 Xcode 打开后 ⌘R 运行，⌘U 跑测试
```

两个 scheme 源自同一代码库：

| Scheme | 配置 | 权限文件 | 用途 |
|---|---|---|---|
| `Nib` | Debug / Release | `nib-direct.entitlements`（非沙盒） | **日常开发用这个**，ad-hoc 签名，无需开发者账号 |
| `NibAppStore` | Debug-AppStore / Release-AppStore | `nib.entitlements`（沙盒 + iCloud） | App Store，需要付费开发者账号才能签名 |

`APPSTORE` 编译条件控制 App Store 不允许的特性。`NibAppStore` 在没有开发者账号的机器上会签名失败，这是预期行为，不是工程坏了。

## 发布 Release

```bash
# 1. 更新版本号：project.yml 里的 MARKETING_VERSION / CURRENT_PROJECT_VERSION

# 2. 提交并打 tag
git add -A && git commit -m "Nib X.Y.Z"
git push origin main
git tag vX.Y.Z
git push origin refs/tags/vX.Y.Z
```

推送 tag 后 GitHub Actions（`.github/workflows/release.yml`）会自动构建、打包 DMG 并附到 Release 上。

本地也可以直接出包，不需要 Apple 开发者账号：

```bash
scripts/build-release.sh     # → dist/Nib-<version>.dmg
```

> 别的 Mac 第一次打开需要右键 → 打开（Gatekeeper 会提示"无法验证开发者"）。这是因为没有经过公证，不是包坏了。

### 自动更新

应用内置一个轻量检查器，不是 Sparkle：

- 菜单「Nib → 检查更新…」可手动查；开启后每天最多后台查一次（设置可关）
- 它向 GitHub Releases API 取最新 tag，版本号按数字比较（`1.10 > 1.9`）
- 发现新版本时**只弹出提示并给出下载链接，不自动下载安装**

不自动安装是刻意的：原地更新必须先验证下载下来的包，而验证需要 Developer ID 证书。没有证书的"自动更新"等于给任何人留一个可执行入口。

因此**自动更新依赖仓库真的发过 Release**。如果一个 Release 都没发过，检查会一直返回"已是最新"——那不是坏了，是没有可查的目标。

## 截图 Screenshots

五张图都在 `docs/screenshots/`，README 顶部引用：

| 文件 | 内容 |
| --- | --- |
| `main.png` | 文档工作台（标签栏、编辑器、状态栏） |
| `preview.png` | 源码 + Markdown 预览分栏 |
| `palette.png` | ⌘K 命令面板（标签页 / 文件夹 / 文件内容 / 剪贴板 / 命令） |
| `clipboard.png` | 剪贴板工作区 |
| `dark.png` | 深色模式 |

图里的文档和剪贴板条目是虚构的演示内容，不含任何真实用户数据。改界面后重新拍一遍即可。

## 本地化 Localization

字符串集中管理于 `Sources/Resources/Localizable.xcstrings`，键格式 `{area}.{context}.{name}`，
如 `menu.file.new_tab`、`alert.save_changes.title`。新增字符串后构建会自动补充键，再为 12 种语言补充翻译。

## 许可证 License

MIT，见 [LICENSE](LICENSE)。

Nib 基于 Nick Ustinov 的 [itsypad](https://github.com/nickustinov/itsypad-macos) 演化而来，保留其 MIT 版权声明。感谢原作者打下的基础。

想自己跑：`xcodegen generate`，然后 `open Nib.xcodeproj` 按 ⌘R；或者跑 `scripts/build-release.sh` 直接得到 DMG。