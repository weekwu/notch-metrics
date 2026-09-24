# 开发与排障记录

## Codex 任务动态的数据边界

- Hooks 能报告工具调用前后、权限请求、用户提交、轮次停止和中断等事件，但不能提供 Codex 正在生成的实时进度文字。
- Notch Metrics 当前显示工具动作类别、最近动作轨迹、工具调用数、会话/并行代理状态和事件时间。读取 Codex 界面内部消息存储或拦截 UI 流可能取得更多文字，但接口不稳定、可能暴露提示词/回复等私密内容，也增加维护与资源成本；本项目不采用这条路线。
- 状态与 `lastAction` 必须独立保存。`Stop`、`PermissionRequest`、`Interrupt` 等事件不能覆盖最后工具动作。
- 状态文件保留安全的 `title` 兼容字段，供尚未退出的旧版进程读取；新版本以 `lastAction` 和 `state` 为准。移除兼容字段前需确认无旧进程会读取状态文件。
- 任务动态主题保留最近四个 allowlist 动作标签，并统计当轮 `PreToolUse` 次数；新的 `UserPromptSubmit`/`SessionStart` 重置轨迹。`SubagentStart`/`SubagentStop` 和 `SessionEnd` 只转成固定标签/状态，不保存 agent 文本、工具参数、会话 ID 或 transcript。`PermissionRequest` 只保存请求工具的类别，不保存审批说明。
- 动作分类只看 hook 的 `tool_name`，不取 `tool_input` / `tool_response`。未知 MCP 工具统一显示“调用外部工具”；这样能显示步骤顺序与类别，不会假装拥有工具内容摘要。
- 官方 `Stop` 与 `SubagentStop` 事件可以带最终 assistant message，但那是结束时的文字，不是工作中的进度流。本主题只使用这两个事件标记完成/代理返回，不读取或保存这些正文。

## 构建、启动与设置窗口

- `build.sh` 成功和 `codesign --verify` 通过只验证产物与签名；交付前还需通过 Launch Services 实际启动 smoke test。不要把构建通过误报成应用已运行。
- 2026-09-23 锁屏期间 Launch Services 返回 `kLSNoExecutableErr`，尽管 `Contents/MacOS/NotchMetrics` 存在且签名有效；直接运行二进制也在 `NSApplication` 注册阶段 abort。桌面自动化确认 Mac 锁定且不能自动解锁。用户解锁后，同一 `.app` 经 `cua.getApp` 成功启动，证明此前错误由锁屏会话导致，并非 bundle 缺少可执行文件。以后出现相同症状先确认登录会话是否解锁，再改包。
- 右键菜单改用 SwiftUI `SettingsLink` 直连已声明的 `Settings` scene。曾用自建回调和 `showSettingsWindow:` selector；原生应用菜单的 Settings 项可打开页面，自建回调项没有弹窗。最终版本已启动，设置页 AX 树验证四个主题、刷新选项和 Codex 设置均存在；曾切换并确认 Signal 成为当前主题。用户已确认设置功能正常。

## 视觉验证约束

- 刘海区域必须是完整黑色矩形，实际刘海直接融入矩形；不能通过透明挖洞或把内容整体下移来模拟。
- 用户要求由用户本人审核主题审美，因此自动化只验证数据、布局代码能构建和事件链路；未经用户要求不截图评价主题外观。
