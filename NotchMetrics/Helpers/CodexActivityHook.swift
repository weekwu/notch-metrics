import Foundation

private func label(for toolName: String) -> String {
    let name = toolName.lowercased()
    if name.contains("request_user_input") || name.contains("requestuserinput") { return "等待你的输入" }
    if name.contains("permission") || name.contains("approval") { return "等待批准" }
    if name.contains("subagent") || name.contains("spawn_agent") || name.contains("launch_agent") { return "启动并行代理" }
    if name.contains("read_thread") || name.contains("list_threads") { return "查看 Codex 任务" }
    if name.contains("web_search") { return "搜索网页" }
    if name.contains("web__run") || name.contains("browser") { return "网页操作" }
    if ["bash", "exec_command", "shell_command"].contains(name) || name.contains("terminal") || name.contains("shell") { return "运行命令" }
    if ["read", "read_file", "readfile", "open_file", "list_dir"].contains(name)
        || ["__read", "__open_file", "__list_dir", "__read_file"].contains(where: { name.contains($0) }) { return "读取文件" }
    if ["write", "edit", "apply_patch", "write_file", "edit_file"].contains(name)
        || ["__write", "__edit", "__apply_patch"].contains(where: { name.contains($0) }) { return "修改文件" }
    if ["search", "grep", "glob", "find"].contains(where: { name.contains($0) }) { return "搜索项目" }
    if name.contains("image") { return "生成图像" }
    if name.hasPrefix("mcp__") { return "调用外部工具" }
    return "执行工具步骤"
}

private func summary(from event: [String: Any], previous: [String: Any]?) -> [String: Any]? {
    guard let hookEvent = event["hook_event_name"] as? String else { return nil }
    let toolName = event["tool_name"] as? String ?? ""
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    let now = formatter.string(from: Date())
    var lastAction = previous?["lastAction"] as? String ?? ""
    var lastActionState = previous?["lastActionState"] as? String ?? ""
    var lastActionAt = previous?["lastActionAt"] as? String ?? ""
    var toolCallCount = previous?["toolCallCount"] as? Int ?? 0
    var recentActions = previous?["recentActions"] as? [String] ?? []
    recentActions = Array(recentActions.suffix(4))
    var waitingFor = previous?["waitingFor"] as? String ?? ""
    if lastAction.isEmpty, let oldTitle = previous?["title"] as? String,
       !["本轮已完成", "任务已中断", "等待批准", "任务继续中"].contains(oldTitle) {
        lastAction = oldTitle
        lastActionState = "completed"
        lastActionAt = previous?["observedAt"] as? String ?? ""
    }
    let state: String

    switch hookEvent {
    case "SessionStart", "UserPromptSubmit":
        toolCallCount = 0
        recentActions = []
        lastAction = ""
        lastActionState = ""
        lastActionAt = ""
        waitingFor = ""
        state = "working"
    case "PreToolUse", "PostToolUse":
        let toolLabel = label(for: toolName)
        waitingFor = ""
        lastAction = toolLabel
        lastActionState = toolLabel == "等待你的输入" ? "waiting" : (hookEvent == "PreToolUse" ? "running" : "completed")
        lastActionAt = now
        if hookEvent == "PreToolUse" {
            toolCallCount += 1
            recentActions.append(toolLabel)
            recentActions = Array(recentActions.suffix(4))
        }
        state = toolLabel == "等待你的输入" ? "awaiting_input" : "working"
    case "SubagentStart":
        waitingFor = ""
        lastAction = "启动并行代理"
        lastActionState = "running"
        lastActionAt = now
        recentActions = Array((recentActions + [lastAction]).suffix(4))
        state = "working"
    case "SubagentStop":
        waitingFor = ""
        lastAction = "并行代理已返回"
        lastActionState = "completed"
        lastActionAt = now
        recentActions = Array((recentActions + [lastAction]).suffix(4))
        state = "working"
    case "PermissionRequest":
        waitingFor = label(for: toolName)
        state = "awaiting_approval"
    case "SessionEnd": waitingFor = ""; state = "session_ended"
    case "Stop": waitingFor = ""; state = "completed"
    case "Interrupt": waitingFor = ""; state = "interrupted"
    default:
        return nil
    }

    let legacyTitle = lastAction.isEmpty ? [
        "awaiting_approval": "等待批准", "awaiting_input": "等待你的输入",
        "completed": "本轮已完成", "interrupted": "任务已中断", "session_ended": "Codex 会话已结束"
    ][state] ?? "任务继续中" : lastAction
    return ["event": hookEvent, "state": state, "title": legacyTitle, "lastAction": lastAction,
            "lastActionState": lastActionState, "lastActionAt": lastActionAt,
            "toolCallCount": toolCallCount, "recentActions": recentActions, "waitingFor": waitingFor,
            "observedAt": now]
}

private func readPrevious(from url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

private func write(_ value: [String: Any], to url: URL) throws {
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

let input = FileHandle.standardInput.readDataToEndOfFile()
if let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let path = ProcessInfo.processInfo.environment["NOTCH_METRICS_ACTIVITY_PATH"]
        ?? home.appendingPathComponent("Library/Application Support/NotchMetrics/codex-activity.json").path
    let url = URL(fileURLWithPath: path)
    if let state = summary(from: object, previous: readPrevious(from: url)) {
        try? write(state, to: url)
    }
}
