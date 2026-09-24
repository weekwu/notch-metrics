import Combine
import Darwin
import Dispatch
import Foundation

struct CodexActivity: Equatable {
    enum State: String {
        case working
        case awaitingApproval = "awaiting_approval"
        case awaitingInput = "awaiting_input"
        case completed
        case interrupted
        case sessionEnded = "session_ended"
    }

    let state: State
    let lastAction: String
    let lastActionState: String
    let lastActionAt: Date?
    let toolCallCount: Int
    let recentActions: [String]
    let waitingFor: String
    let observedAt: Date

    var displayAction: String {
        if !lastAction.isEmpty { return lastAction }
        return state == .working ? "Codex 正在处理" : "等待 Codex 活动"
    }
    var isRecent: Bool { Date().timeIntervalSince(observedAt) < 15 * 60 }

    var ageLabel: String {
        let seconds = max(0, Int(Date().timeIntervalSince(observedAt)))
        if seconds < 60 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        return "\(minutes / 60) 小时前"
    }

    static func load(from url: URL) -> CodexActivity? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawState = object["state"] as? String,
              let state = State(rawValue: rawState),
              let rawDate = object["observedAt"] as? String,
              let date = ISO8601DateFormatter().date(from: rawDate) else { return nil }
        let title = object["title"] as? String
        let legacyStatusTitles = ["本轮已完成", "任务已中断", "等待批准", "任务继续中"]
        let action = object["lastAction"] as? String
            ?? (title.flatMap { legacyStatusTitles.contains($0) ? nil : $0 } ?? "")
        let actionState = object["lastActionState"] as? String ?? (action.isEmpty ? "" : "completed")
        let actionDateString = object["lastActionAt"] as? String ?? (action.isEmpty ? "" : rawDate)
        let actionDate = ISO8601DateFormatter().date(from: actionDateString)
        let toolCallCount = max(0, object["toolCallCount"] as? Int ?? 0)
        let recentActions = Array((object["recentActions"] as? [String] ?? []).suffix(4))
        let waitingFor = object["waitingFor"] as? String ?? ""
        return CodexActivity(state: state, lastAction: action, lastActionState: actionState,
                             lastActionAt: actionDate, toolCallCount: toolCallCount,
                             recentActions: recentActions, waitingFor: waitingFor, observedAt: date)
    }
}

@MainActor
final class CodexActivityMonitor: ObservableObject {
    @Published private(set) var activity: CodexActivity?

    static let defaultStateURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/NotchMetrics/codex-activity.json")

    private let stateURL: URL

    private var watcher: DispatchSourceFileSystemObject?
    private var watchedDirectory: URL?
    private var fileDescriptor: Int32 = -1
    private var onUpdate: ((CodexActivity?) -> Void)?

    init(stateURL: URL? = nil) {
        self.stateURL = stateURL ?? Self.defaultStateURL
    }

    func start(onUpdate: @escaping (CodexActivity?) -> Void) {
        self.onUpdate = onUpdate
        let directory = stateURL.deletingLastPathComponent()
        guard watchedDirectory != directory else { reload(); return }
        stop()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                  attributes: [.posixPermissions: 0o700])
        fileDescriptor = open(directory.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }
        watchedDirectory = directory

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.reload() }
        }
        source.setCancelHandler { [descriptor = fileDescriptor] in close(descriptor) }
        watcher = source
        source.resume()
        reload()
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        watchedDirectory = nil
        fileDescriptor = -1
    }

    private func reload() {
        let next = CodexActivity.load(from: stateURL)
        guard next != activity else { return }
        activity = next
        onUpdate?(next)
    }
}

enum CodexHookInstaller {
    private static let eventNames = [
        "SessionStart", "SessionEnd", "SubagentStart", "SubagentStop",
        "PreToolUse", "PostToolUse", "PermissionRequest",
        "UserPromptSubmit", "Stop", "Interrupt"
    ]

    private static var configurationURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/hooks.json")
    }

    private static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CodexActivityHook")
    }

    private static func isNotchMetricsCommand(_ command: String?) -> Bool {
        guard let command else { return false }
        return command == helperURL.path
            || command.hasSuffix("/Contents/Helpers/CodexActivityHook")
            || command.contains("/Prototypes/codex_activity_hook.py")
    }

    static var isInstalled: Bool {
        guard let root = readConfiguration(),
              let hooks = root["hooks"] as? [String: Any] else { return false }
        return eventNames.contains { event in
            guard let groups = hooks[event] as? [[String: Any]] else { return false }
            return groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains {
                    isNotchMetricsCommand($0["command"] as? String)
                }
            }
        }
    }

    static func install() throws {
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw NSError(domain: "NotchMetrics.CodexHooks", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "找不到应用内的 Codex hook 程序，请重新构建应用。"])
        }
        var root = try loadOrCreateConfiguration()
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for event in eventNames {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups = groups.compactMap { group in
                var next = group
                let handlers = (group["hooks"] as? [[String: Any]] ?? []).filter {
                    !isNotchMetricsCommand($0["command"] as? String)
                }
                guard !handlers.isEmpty else { return nil }
                next["hooks"] = handlers
                return next
            }
            let alreadyPresent = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains {
                    $0["command"] as? String == helperURL.path
                }
            }
            guard !alreadyPresent else { continue }
            groups.append([
                "matcher": "*",
                "hooks": [["type": "command", "command": helperURL.path, "timeout": 3]]
            ])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        if root["description"] == nil {
            root["description"] = "Optional Notch Metrics Codex activity bridge."
        }
        try save(root)
    }

    static func remove() throws {
        guard var root = readConfiguration(), var hooks = root["hooks"] as? [String: Any] else { return }
        for event in eventNames {
            guard let groups = hooks[event] as? [[String: Any]] else { continue }
            let filtered = groups.compactMap { group -> [String: Any]? in
                var next = group
                let handlers = (group["hooks"] as? [[String: Any]] ?? []).filter {
                    !isNotchMetricsCommand($0["command"] as? String)
                }
                guard !handlers.isEmpty else { return nil }
                next["hooks"] = handlers
                return next
            }
            if filtered.isEmpty { hooks.removeValue(forKey: event) }
            else { hooks[event] = filtered }
        }
        if hooks.isEmpty { root.removeValue(forKey: "hooks") }
        try save(root)
    }

    private static func readConfiguration() -> [String: Any]? {
        guard let data = try? Data(contentsOf: configurationURL) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func loadOrCreateConfiguration() throws -> [String: Any] {
        if FileManager.default.fileExists(atPath: configurationURL.path) {
            guard let root = readConfiguration() else {
                throw NSError(domain: "NotchMetrics.CodexHooks", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "现有 hooks.json 无法解析，已保留原文件。"])
            }
            return root
        }
        return [:]
    }

    private static func save(_ root: [String: Any]) throws {
        let directory = configurationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: configurationURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configurationURL.path)
    }
}
