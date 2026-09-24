# Codex 任务状态验证报告

验证日期：2026-09-23
本机 CLI：ChatGPT.app 内置 `codex-cli 0.155.0-alpha.9.2`

## 目标

验证 Notch Metrics 能否在独立进程中观察 ChatGPT/Codex 桌面端任务，并区分运行、等待、完成和失败状态。原型只请求线程摘要与状态，不读取 turn 历史、item 正文、提示词、回复、工作目录或账户信息。

## 实测结果

| 项目 | 结果 | 证据 |
|---|---|---|
| 独立 App Server 查询已保存线程 | 成功 | `thread/list` 返回 90 个线程摘要 |
| 观察桌面端当前运行状态 | **失败** | 独立进程的 `thread/loaded/list` 为 0；全部 90 个线程均为 `notLoaded` |
| 轮询能否发现桌面端状态变化 | **失败** | 当前桌面任务运行期间轮询 15 秒，状态变化为 0，也没有桌面 thread 事件 |
| 同一连接内识别运行状态 | 成功 | 临时 turn 出现 `active` 与 `turn/started` |
| 同一连接内识别完成状态 | 成功 | 正常 turn 从 `active` 进入 `idle`，收到 `turn/completed: completed` |
| 同一连接内识别失败状态 | 成功 | 故意使用无效模型后从 `active` 进入 `systemError`，收到 `turn/completed: failed` |
| 等待审批 | 协议支持，未完成动态验证 | Schema 包含 `waitingOnApproval`；两次受控尝试中模型没有发起命令工具请求，因此不能把它算作实测通过 |
| 等待用户输入 | 协议支持，未完成动态验证 | Schema 包含 `waitingOnUserInput`；受控尝试中模型没有发起 `request_user_input`，因此不能把它算作实测通过 |
| `notify` 完成事件 | 成功 | 临时配置收到真实 `agent-turn-complete`；接收文件只含 `event`、`observedAt`、匿名 thread 摘要 |

## 结论

独立启动的 App Server 可以读取共享的持久化线程索引，但它拥有自己的内存运行时。桌面端正在运行的线程在独立进程中会显示为 `notLoaded`，因此单纯轮询 `thread/list` 或 `thread/read` **无法可靠判断桌面任务是否正在运行、等待审批或等待输入**。

App Server 的状态模型本身足够完整。只要任务由同一条 App Server 连接启动或恢复，就能可靠显示运行、完成和失败，并可通过协议中的 `activeFlags` 表达等待状态。问题在于桌面端没有向第三方进程暴露当前连接；本机也没有正在运行的标准 App Server daemon 控制套接字可供 `app-server proxy` 复用。

官方 `notify` 可以可靠补上“任务已完成”，但当前只支持 `agent-turn-complete`，不能单独提供开始、审批等待和用户输入等待。

## 针对“显示 agent 最新一步”的补充结论

用户关注的不是单独读取完整对话，而是在灵动岛显示当前任务最近发生的动作（例如运行命令、读取文件、修改文件、等待审批）。这与“独立 App Server 读取桌面端内存状态”是两个不同问题。

Codex 官方 hooks 提供事件触发接口，包括 `PreToolUse`、`PostToolUse`、`PermissionRequest`、`UserPromptSubmit`、`Stop`、`SessionStart` 和 `Interrupt`；文档也列出 Bash、文件编辑和本地函数工具等覆盖范围。因此可以设计一个**本地事件桥**：Codex 发生工具事件时才执行很短的 hook，将“动作类别、时间、粗略状态”写入本地小型状态文件，灵动岛通过文件变更通知读取。它不需要常驻轮询 App Server，也不需要启动网络连接。

需要注意：hooks 的输入可能含有完整工具参数和结果。桥接程序必须只输出经过筛选的摘要（例如“运行命令”“读取文件”“修改文件”“等待审批”），丢弃原始输入、命令文本、路径、文件内容和提示词；并且需要用户在 Codex 中审阅/信任该 hook 定义。截图里显示的“运行命令 / 读取文件 / 正在重连”等工作步骤属于工具事件摘要，适合此方案。若要逐字显示 agent 的自然语言回复，则不是这个最小方案的目标。

**当前把握程度：**官方接口足以支持这个实现方向。用户信任临时 hook 后，当前桌面 Codex 任务的真实 `PreToolUse` 事件已写入脱敏状态文件；因此最近工具步骤的核心链路已通过实测。等待批准、等待输入、结束和中断事件尚未在真实任务中分别诱发，仍需后续观察。

### 2026-09-23 低负载与触发实测

- 用合成 `PreToolUse` JSON 调用最小 Python hook 100 次；hook 丢弃命令参数，只原子写入约 48–67 字节的事件类别摘要。两轮测得单次 wall time 中位数约 20–40 ms、P95 约 26–53 ms；100 次合计子进程 CPU 时间约 1.87 秒，即约 18.7 ms CPU/事件。该值包含 Python 进程启动，属于保守原型基准，不是正式 Swift 实现的功耗测量。
- 无 hook 常驻进程，也没有定时轮询；正常空闲期因此没有该桥的周期性 CPU 唤醒。若同时监听工具开始与完成，每个工具动作最多触发两次 hook。macOS 能耗影响应很低，但本次没有用 Instruments/powermetrics 做整机能耗测量。
- 隔离 App Server 的回合在 100 秒内仍为 `active`，只观察到 `turn/started`，没有完成事件、工具项或 hook 输出。因此**桌面端/真实 Codex 任务的事件传递仍未通过实测**；这不是 hook 失败的证据，也不能作为通过证据。
- 用户审阅并信任临时 hook 后，当前桌面任务的 `PreToolUse` 事件成功写入状态文件，内容只有 `event`、`state`、`title`、`observedAt`；随后应用侧的目录变更监听也通过合成文件更新测试。
- 应用包内 Swift hook helper 对六类事件的脱敏状态映射均通过合成输入测试；未把命令、路径和 session ID 写入状态文件，hook 标准输出为空，状态文件权限为 `0600`。
- 临时配置定义在 `~/.codex/hooks.json`，输出摘要写入 `/private/tmp` 和应用支持目录。用户已授权当前集成；设置页可移除 Notch Metrics 的 hook 项。
- 最新一步展示修正：任务状态与 `lastAction` 分开保存。`PreToolUse`/`PostToolUse` 更新动作标签、动作状态与动作时间；`Stop`、`Interrupt`、`PermissionRequest` 等只更新整体状态，保留最后动作。自动化序列测试覆盖 `PreToolUse → PostToolUse → Stop` 及动作后等待批准，确认完成状态不会覆盖最后一步。
- 主题三的信息密度改进：只使用 hook 的 `tool_name` 分类为安全标签，保留最近四个标签，并统计当轮工具调用次数；加入 Codex 会话启动/结束和并行代理开始/返回里程碑。提示词、转录、工具参数与工具输出均不读取。新增的生命周期事件通过合成输入测试。
- 同步排查：检查当前用户 `~/.codex/hooks.json` 后确认六类事件均指向原型 hook。实际 hook 文件与应用支持目录在同一秒收到 `PreToolUse`，摘要为 `working / 运行命令`，权限为 `0600`。
- 发现旧版兼容风险：新版状态曾移除旧 app 进程解析所需的 `title`，旧进程读到文件后会忽略整条记录。现在写入 `title` 作为动作摘要兼容字段，真实状态仍独立保存在 `state` 与 `lastAction`。
- Swift 文件变更监听以原子替换方式验证：收到更新后模型成功读到 `state=completed` 与 `lastAction=运行命令`。视觉呈现未通过共享屏幕检查；当前验证覆盖 hook、状态文件、模型解析和通知链路。
- Codex 面向用户的进度汇报文字不属于 Hook 事件。当前受支持的数据源不能把这类实时文字推给独立应用；读取未公开的桌面端内部消息存储或拦截 UI 流属于脆弱且隐私范围过大的方案，因此不纳入轻量主题实现。界面只显示安全的工具动作类别摘要。

## 推荐路线

1. **已开始实现**：第三主题显示脱敏的最近动作、温度与额度；不显示网速，并在该主题关闭网速采样。等待/完成/中断事件的真实任务验证继续作为后续验证项。
2. **完成/失败补充**：可结合 `Stop` hook 或官方 `agent-turn-complete` 通知；不能把 `notify` 单独当作实时步骤流。
3. **后续完整实时状态**：若官方共享 App Server/daemon 接口可用，让桌面端与 Notch Metrics 连接同一运行时，再使用 `thread/status/changed`、`turn/*` 和 `activeFlags`。
4. **CLI 专属模式**：如果任务由 Notch Metrics 自己的 App Server 发起，则运行、失败和等待状态可直接由同一连接提供；这不是对现有桌面任务的被动监控。
5. **不采用**：解析内部 SQLite、JSONL 或日志来猜状态。这些不是稳定 API，也会增加隐私风险与版本维护成本。

## 原型文件

- `codex_status_probe.py`：查询状态并执行受控临时线程测试。
- `codex_notify_receiver.py`：接收完成通知并主动丢弃正文、路径和原始 ID。
- `codex_activity_hook.py`：临时桌面 hook 验证器，只落盘安全摘要。
- `test_codex_activity_hook.py`：验证状态映射、敏感输入丢弃与文件权限。
- `README.md`：运行方式和数据边界。

官方依据：[Codex App Server](https://developers.openai.com/zh-Hans/docs/app-server)、[Hooks](https://developers.openai.com/zh-Hans/docs/hooks)、[高级配置：Notifications](https://developers.openai.com/zh-Hans/docs/config-file/config-advanced#notifications)。
