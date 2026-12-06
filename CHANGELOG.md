# Changelog

## 1.0.5

Fixes:
- 深色 / 浅色切换不再卡顿。原来每次切换都会把每个打开的标签页整篇重排一遍（含缩进与行距），并重新渲染所有预览；现在只重绘当前这一页、换配色不重排版落、预览原地换样式表，切换成本与打开的文件数无关，长文档下从几秒降到基本即时
- 切换时窗口不再出现「一半新配色、一半旧配色」。窗口外观、编辑器与预览现在在同一次刷新里一起变，设置窗口也跟着主题走（之前它一直是系统外观，选了深色仍是浅的）
- 修复切换标签页后语法高亮颜色消失、正文变成一片灰的问题
- 预览换配色不再整页重载：不白闪、不重置滚动位置、不打断预览内编辑
- 长文档的预览渲染只解析一遍：之前为了取滚动锚点会把整篇再解析一次，长文档下等于多花一倍时间

## 1.0.4

Fixes:
- 设置里切换深色 / 浅色不再卡顿。以前每次切换都会把所有打开的预览整篇重排一遍，长文档下窗口会僵住约 3 秒；现在只换配色、不动正文，同样的文档从约 3 秒降到约 30 毫秒
- 预览渲染本身也快了一截：同一篇文档原来要解析两遍（一遍出 HTML，一遍取滚动锚点），现在只解析一遍，长文档从约 2.8 秒降到约 1.8 秒——打字时的预览刷新也一起变快
- 切换主题时只重绘当前可见的标签页，后台标签页由高亮补齐，不再为看不见的标签付同步成本

## 1.0.3

Fixes:
- Markdown 预览不再执行文档里的脚本。以前一个不受信任的 `.md` 文件可以在预览里运行 JavaScript，借助预览与编辑器之间的通道改写你的原文，还能通过链接打开本机的程序。现在预览关闭了页面脚本，文档自带的 `<script>` 和内联事件处理器都不会执行；能离开应用的只有读者亲自点击的 `http` / `https` / `mailto` 链接，其他协议一律取消。渲染出的页面还带一条内容安全策略：除内联样式、内联图片和 `https` 图片外不允许加载任何外部资源（`http` 图片不加载）
- 发布流程先跑测试再出包：测试失败不会生成 DMG
- 发布说明改为取自 CHANGELOG 里对应版本的段落，不再是自动生成的提交列表
- 关于面板的版权行改为 "Released under the MIT License"，与 MIT 许可一致；README 补充了上游作者致谢
- README 的发布示例改为通用写法（`vX.Y.Z`），功能列表和快捷键表补上 ⌘K 命令面板
- 澄清 1.0.0 里的 iCloud 同步只在 App Store 版本可用（DMG 版没有 iCloud 权限）
- 清理了源码里依赖上游历史的注释（旧版本号、旧提交号），改为说明机制本身

## 1.0.2

No user-facing changes — a maintenance release that keeps the repository honest.

Under the hood:
- Removed `OutlineItem.label`, an unused property that still carried six hard-coded Chinese strings
- Removed an unused `clipboardIcon` image asset and a stray copy of the app icon that no build step read
- Corrected the developer notes: the test count and the two scheme names had drifted from the project

## 1.0.1

Fixes:
- The outline panel's labels, its font menu and its filter placeholder were hard-coded Chinese and stayed Chinese in every locale; they are now translated into all 12 languages, and so are the source/preview toolbar labels that were missing from the catalogue
- The file browser's empty-folder hint was hard-coded English and stayed English in every other locale
- Switching appearance or syntax theme in Settings no longer stalls: the theme is loaded once per window instead of once per tab, and a large document repaints its visible window instead of the entire buffer
- Turning the clipboard manager off now removes the Documents/Clipboard switch from the toolbar, the clipboard history and command from ⌘K, and the global clipboard hotkey, instead of leaving an empty workspace behind
- The CI failure notifier no longer fails the run when the Feishu webhook is not configured, which used to bury the test failure it was reporting
- The About panel shows the copyright line

## 1.0.0

Features:
- Tabs and split panes – horizontal or vertical splits (⇧⌘D / ⇧⌃⌘D), tab bar overflow scrolling, restore the exact pane layout on relaunch
- Markdown live preview (⇧⌘P) with scroll sync, fold the source pane away (⌥⌘P), and edit blocks in place from the preview
- Local images render inline as data URIs, including relative and `../` paths
- Document outline (⇧⌘O) built from headings, functions and `MARK` comments, with filtering and click-to-jump
- File browser sidebar (⌘B) with folder search, plus cross-tab search over open documents (⇧⌘F)
- Command palette (⌘K) for tabs, folders, file contents, clipboard entries and commands
- Syntax highlighting for 20+ languages with automatic detection and nine light/dark themes
- Clipboard manager with 1 000-entry history, grid and list views, ⌘/⌥ copy and paste, and image filtering
- Pasting a screenshot saves it under `images/` and inserts the Markdown for it
- Lists and checklists continue automatically, toggle on click, and cross out when done
- Session persistence for tabs, content and caret positions; iCloud sync for sessions and clipboard history (App Store build only – the direct download has no iCloud entitlement)
- Line numbers, soft wrap, bracket completion, ⌘-click links, always on top, and per-tab statistics
- In-app update check against GitHub Releases – notifies and links, never installs
- 12 localisations: en, es, fr, de, ru, ja, zh-Hans, zh-Hant, ko, pt-BR, it, pl
- Two schemes from one codebase – direct/DMG download and an App Store build
