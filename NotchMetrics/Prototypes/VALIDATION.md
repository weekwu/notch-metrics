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

## 推荐路线

1. **近期原型**：保持正式 UI 不变；将匿名 `notify` 接收器作为用户主动开启的可选集成，只展示“Codex 刚刚完成”。
2. **完整实时状态**：等待或采用官方共享 App Server/daemon 接口，让桌面端与 Notch Metrics 连接同一运行时；此时可直接使用 `thread/status/changed`、`turn/*` 和 `activeFlags`。
3. **CLI 专属模式**：如果任务由 Notch Metrics 自己的 App Server 发起，则运行、失败、计划进度和等待状态均可完整实现，但这不是对现有桌面任务的被动监控。
4. **不采用**：解析内部 SQLite、JSONL 或日志来猜状态。这些不是稳定 API，也会增加隐私风险与版本维护成本。

## 原型文件

- `codex_status_probe.py`：查询状态并执行受控临时线程测试。
- `codex_notify_receiver.py`：接收完成通知并主动丢弃正文、路径和原始 ID。
- `README.md`：运行方式和数据边界。

官方依据：[Codex App Server](https://developers.openai.com/zh-Hans/docs/app-server)、[高级配置：Notifications](https://developers.openai.com/zh-Hans/docs/config-file/config-advanced#notifications)。
