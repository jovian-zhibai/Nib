# Changelog

## 1.0.5

Fixes:
- 深色 / 浅色切换再降一截成本：切换时只重绘当前可见的标签页，其它标签页留到切回来时补齐；换配色不再重排段落的缩进与行距（这部分原来是每次切换里最重的活）；预览改成原地替换样式表，不再整页重载，也不再白闪、不会重置滚动位置
- 长文档下切换主题的开销从「每页几十毫秒 × 页数」降到「一页」，预览的重绘交给后台渲染进程，不再占用主线程
- 修掉切换主题后编辑器里出现「一块新颜色、一块旧颜色」的问题：换色现在会重绘整篇文档（不只是可见那一段），并且会显式请求重绘编辑器区域与后台标签页——之前换主题后编辑器可能仍按旧配色绘制，模型已经变了而像素没变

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
