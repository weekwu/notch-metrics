# Codex 状态探针

这是一个独立于正式应用的只读验证工具，用来判断单独启动的 Codex App Server 能否观察 ChatGPT/Codex 桌面端正在运行的任务。

它只调用 `thread/list` 和 `thread/loaded/list`，不读取 turn、item、提示词、回复或账户信息。输出仅包含线程数量、来源种类和状态计数。

```sh
python3 codex_status_probe.py
python3 codex_status_probe.py --watch 15 --interval 1
python3 codex_status_probe.py --self-test
python3 codex_status_probe.py --notify-test
python3 codex_status_probe.py --thread-id <Codex-线程ID>
```

可能的状态为 `notLoaded`、`idle`、`active` 和 `systemError`。`activeFlags` 目前可区分 `waitingOnApproval` 与 `waitingOnUserInput`。

这个脚本不属于 Notch Metrics 的运行时，也不会随 `.app` 打包。

该探针已证明独立 App Server 无法读取桌面端正在运行的内存状态。正式应用现已使用 Codex 官方 hooks 驱动的本地事件桥显示最近工具动作类别；其数据边界、验证结果与已知限制见 [验证报告](VALIDATION.md)。

`--self-test` 会创建临时线程，验证正常完成与失败路径，并尝试诱发等待命令审批和等待用户输入。审批测试不会批准或执行目标命令；本机测试中后两项没有实际发起相应工具请求，所以它们仍属于待验证能力，详见报告。

`--notify-test` 通过临时命令行配置验证官方 `agent-turn-complete` 通知，不修改用户的 `~/.codex/config.toml`。接收器只保存完成状态、时间和不可逆的线程 ID 短摘要，明确丢弃提示词、回复正文和工作目录。

`--thread-id` 仅请求指定 ID 的线程摘要状态，不读取 turns 或消息正文。

本机完整结果与产品建议见 [验证报告](VALIDATION.md)。
