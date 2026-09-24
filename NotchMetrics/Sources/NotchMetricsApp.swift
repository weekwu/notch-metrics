import AppKit
import SwiftUI

@main
struct NotchMetricsApp: App {
    @NSApplicationDelegateAdaptor(NotchAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            NotchSettings(monitor: appDelegate.monitor, presentation: appDelegate.presentation)
                .frame(width: 370)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 Notch Metrics") { NSApp.orderFrontStandardAboutPanel(nil) }
            }
        }
    }

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}

@MainActor
final class NotchPresentation: ObservableObject {
    enum Theme: String, CaseIterable, Identifiable {
        case classic, orbit, activity, signal

        var id: String { rawValue }
        var name: String {
            switch self {
            case .classic: return "经典"
            case .orbit: return "额度弧线"
            case .activity: return "Codex 动态"
            case .signal: return "Signal 网络走势"
            }
        }
        var detail: String {
            switch self {
            case .classic: return "温度、实时网速与 Codex 额度"
            case .orbit: return "双层额度弧线、温度与网速"
            case .activity: return "Codex 最近步骤、温度与额度"
            case .signal: return "短时上下行曲线、温度与额度"
            }
        }
    }

    @Published private(set) var isExpanded = false
    @Published private(set) var isPinned = false
    @Published private(set) var notchDepth: CGFloat = 34
    @Published private(set) var theme: Theme
    @Published private(set) var enabledThemes: Set<Theme>
    private var closeWorkItem: DispatchWorkItem?
    private weak var controller: NotchWindowController?
    var onThemeChange: ((Theme) -> Void)?

    init() {
        let storedNames = UserDefaults.standard.stringArray(forKey: "notch.enabledThemes")
        let storedThemes = Set((storedNames ?? Theme.allCases.map(\.rawValue)).compactMap(Theme.init(rawValue:)))
        let availableThemes = storedThemes.isEmpty ? Set([Theme.classic]) : storedThemes
        enabledThemes = availableThemes
        let requestedTheme = Theme(rawValue: UserDefaults.standard.string(forKey: "notch.theme") ?? "") ?? .classic
        theme = availableThemes.contains(requestedTheme) ? requestedTheme : (Theme.allCases.first { availableThemes.contains($0) } ?? .classic)
    }

    func attach(_ controller: NotchWindowController) { self.controller = controller }

    func updateNotch(depth: CGFloat) {
        if notchDepth != depth { notchDepth = depth }
    }

    func triggerHoverChanged(_ inside: Bool) { updateHover() }

    func cardHoverChanged(_ inside: Bool) { updateHover() }

    private func updateHover() {
        closeWorkItem?.cancel()
        if controller?.pointerWithinHoverRegion() == true { setExpanded(true) }
        else if !isPinned {
            let item = DispatchWorkItem { [weak self] in self?.setExpanded(false) }
            closeWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: item)
        }
    }

    func togglePinned() {
        isPinned.toggle()
        setExpanded(true)
    }

    func cycleTheme() {
        let rotation = Theme.allCases.filter { enabledThemes.contains($0) }
        guard !rotation.isEmpty else { return }
        let index = rotation.firstIndex(of: theme) ?? -1
        selectTheme(rotation[(index + 1) % rotation.count])
    }

    func selectTheme(_ theme: Theme) {
        guard enabledThemes.contains(theme), self.theme != theme else { return }
        self.theme = theme
        UserDefaults.standard.set(theme.rawValue, forKey: "notch.theme")
        onThemeChange?(theme)
    }

    func setThemeEnabled(_ theme: Theme, enabled: Bool) {
        var next = enabledThemes
        if enabled { next.insert(theme) }
        else {
            guard next.count > 1 else { return }
            next.remove(theme)
        }
        guard next != enabledThemes else { return }
        enabledThemes = next
        UserDefaults.standard.set(Theme.allCases.filter { next.contains($0) }.map(\.rawValue), forKey: "notch.enabledThemes")
        if !enabled, self.theme == theme,
           let fallback = Theme.allCases.first(where: { next.contains($0) }) {
            selectTheme(fallback)
        }
    }

    func close() {
        isPinned = false
        setExpanded(false)
    }

    private func setExpanded(_ value: Bool) {
        guard isExpanded != value else { return }
        if value {
            controller?.setExpanded(true)
            isExpanded = true
        } else {
            isExpanded = false
            controller?.setExpanded(false)
        }
    }
}

@MainActor
final class NotchMonitor: ObservableObject {
    @Published private(set) var temperature: Double?
    @Published private(set) var download: Double?
    @Published private(set) var upload: Double?
    @Published private(set) var networkHistory: [NetworkSamplePoint] = []
    @Published private(set) var quota = QuotaSnapshot()
    @Published private(set) var codexActivity: CodexActivity?
    @Published private(set) var activityHookInstalled = CodexHookInstaller.isInstalled
    @Published var activityHookMessage: String?
    @Published private(set) var isQuotaLoading = false
    @Published var networkInterval: Int { didSet { save("notch.network.interval", networkInterval); scheduleNetwork() } }
    @Published var temperatureInterval: Int { didSet { save("notch.temperature.interval", temperatureInterval); scheduleTemperature() } }
    @Published var codexInterval: Int { didSet { save("notch.codex.interval", codexInterval); scheduleQuota(after: TimeInterval(codexInterval)) } }
    @Published var codexPath: String { didSet { UserDefaults.standard.set(codexPath, forKey: "notch.codex.path") } }

    private let network = NetworkSampler()
    private let temperatureReader = TemperatureSampler()
    private let quotaReader = QuotaSampler()
    private let activityMonitor = CodexActivityMonitor()
    private var networkTimer: Timer?
    private var temperatureTimer: Timer?
    private var quotaTimer: Timer?
    private var temperatureRunning = false
    private var networkSamplingEnabled = true
    private var networkSampleIndex = 0

    init() {
        networkInterval = UserDefaults.standard.object(forKey: "notch.network.interval") as? Int ?? 1
        temperatureInterval = UserDefaults.standard.object(forKey: "notch.temperature.interval") as? Int ?? 5
        codexInterval = UserDefaults.standard.object(forKey: "notch.codex.interval") as? Int ?? 120
        codexPath = UserDefaults.standard.string(forKey: "notch.codex.path") ?? ""
    }

    func start(networkEnabled: Bool = true) {
        networkSamplingEnabled = networkEnabled
        activityMonitor.start { [weak self] in self?.codexActivity = $0 }
        scheduleNetwork(); scheduleTemperature(); scheduleQuota(after: 0.5)
        readTemperature()
    }

    func setNetworkSamplingEnabled(_ enabled: Bool) {
        guard networkSamplingEnabled != enabled else { return }
        networkSamplingEnabled = enabled
        scheduleNetwork()
    }

    func stop() {
        networkTimer?.invalidate(); temperatureTimer?.invalidate(); quotaTimer?.invalidate()
        quotaReader.stop()
        activityMonitor.stop()
    }

    func refreshQuota() { scheduleQuota(after: 0) }

    func installActivityHook() {
        do {
            try CodexHookInstaller.install()
            activityHookInstalled = CodexHookInstaller.isInstalled
            activityHookMessage = "已加入应用内 hook。请在 Codex 的 /hooks 页面审阅并信任。"
        } catch {
            activityHookMessage = error.localizedDescription
        }
    }

    func removeActivityHook() {
        do {
            try CodexHookInstaller.remove()
            activityHookInstalled = CodexHookInstaller.isInstalled
            activityHookMessage = "已移除 Notch Metrics hook。"
        } catch {
            activityHookMessage = error.localizedDescription
        }
    }

    private func save(_ key: String, _ value: Int) { UserDefaults.standard.set(value, forKey: key) }

    private func scheduleNetwork() {
        networkTimer?.invalidate()
        networkTimer = nil
        guard networkSamplingEnabled else { return }
        _ = network.sample()
        networkTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(networkInterval), repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let value = self.network.sample() else { return }
                self.download = value.download; self.upload = value.upload
                self.networkSampleIndex += 1
                self.networkHistory.append(NetworkSamplePoint(index: self.networkSampleIndex,
                                                              download: value.download,
                                                              upload: value.upload))
                if self.networkHistory.count > 36 {
                    self.networkHistory.removeFirst(self.networkHistory.count - 36)
                }
            }
        }
        networkTimer?.tolerance = min(0.2, Double(networkInterval) * 0.1)
    }

    private func scheduleTemperature() {
        temperatureTimer?.invalidate()
        temperatureTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(temperatureInterval), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readTemperature() }
        }
        temperatureTimer?.tolerance = TimeInterval(temperatureInterval) * 0.1
    }

    private func readTemperature() {
        guard !temperatureRunning else { return }
        temperatureRunning = true
        let reader = temperatureReader
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let value = reader.sample()?.rounded()
            DispatchQueue.main.async {
                self?.temperature = value
                self?.temperatureRunning = false
            }
        }
    }

    private func scheduleQuota(after delay: TimeInterval) {
        quotaTimer?.invalidate()
        quotaTimer = Timer.scheduledTimer(withTimeInterval: max(0.05, delay), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.readQuota() }
        }
        quotaTimer?.tolerance = min(10, max(0.05, delay) * 0.1)
    }

    private func readQuota() {
        guard !isQuotaLoading else { return }
        isQuotaLoading = true
        let options = CodexOptions(customPath: codexPath, useSystemProxy: true)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = self?.quotaReader.sample(options: options) ?? QuotaSnapshot(issue: .cancelled)
            DispatchQueue.main.async {
                guard let self else { return }
                self.quota = result.preservingLastKnown(self.quota)
                self.isQuotaLoading = false
                let delay = result.issue?.isTransient == true ? min(600, max(30, Double(self.codexInterval))) : Double(self.codexInterval)
                self.scheduleQuota(after: delay)
            }
        }
    }
}

struct NotchRootView: View {
    @ObservedObject var monitor: NotchMonitor
    @ObservedObject var presentation: NotchPresentation

    var body: some View {
        ZStack(alignment: .top) {
            if presentation.isExpanded {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 24,
                    bottomTrailingRadius: 24,
                    topTrailingRadius: 0
                )
                    .fill(.black)
                    .transition(.opacity)
                Group {
                    if presentation.theme == .classic {
                        ExpandedMetrics(monitor: monitor, presentation: presentation)
                    } else if presentation.theme == .orbit {
                        OrbitMetrics(monitor: monitor, presentation: presentation)
                    } else if presentation.theme == .activity {
                        ActivityMetrics(monitor: monitor, presentation: presentation)
                    } else {
                        SignalMetrics(monitor: monitor, presentation: presentation)
                    }
                }
                    .padding(.top, presentation.notchDepth)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.86, anchor: .top)),
                        removal: .opacity.combined(with: .scale(scale: 0.94, anchor: .top))
                    ))
            }
        }
        .frame(width: 380, height: presentation.notchDepth + 180, alignment: .top)
        .contentShape(Rectangle())
        .onHover { presentation.cardHoverChanged($0) }
        .contextMenu {
            Button("立即刷新 Codex") { monitor.refreshQuota() }
            SettingsLink { Label("设置…", systemImage: "gear") }
            Divider()
            Button("退出 Notch Metrics") { NSApp.terminate(nil) }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: presentation.isExpanded)
        .animation(.easeInOut(duration: 0.24), value: presentation.theme)
    }
}

struct NetworkSamplePoint: Identifiable, Equatable {
    let index: Int
    let download: Double
    let upload: Double
    var id: Int { index }
}

private struct ExpandedMetrics: View {
    @ObservedObject var monitor: NotchMonitor
    @ObservedObject var presentation: NotchPresentation
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(Color(red: 0.39, green: 0.85, blue: 0.76)).frame(width: 5, height: 5)
                Text("NOTCH METRICS").tracking(2.2)
                Spacer()
                Text("LIVE").tracking(1.4).foregroundStyle(.white.opacity(0.32))
                IslandControls(presentation: presentation)
            }
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.60))

            HStack(alignment: .bottom) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(monitor.temperature.map { String(format: "%.0f", $0) } ?? "—")
                        .font(.system(size: 40, weight: .light, design: .rounded))
                    Text("°C").font(.system(size: 14, weight: .regular, design: .rounded))
                        .foregroundStyle(.white.opacity(0.66))
                }
                .monospacedDigit()
                Spacer()
                VStack(alignment: .trailing, spacing: 7) {
                    expandedRate("arrow.down", monitor.download, .cyan)
                    expandedRate("arrow.up", monitor.upload, .mint)
                }
                .padding(.bottom, 5)
            }
            .padding(.top, 9)

            Rectangle().fill(.white.opacity(0.10)).frame(height: 1).padding(.vertical, 12)

            HStack {
                Text("CODEX").font(.system(size: 9, weight: .semibold, design: .rounded)).tracking(1.8)
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                if monitor.isQuotaLoading {
                    ProgressView().controlSize(.mini)
                } else if let issue = monitor.quota.issue {
                    Text(issue.title).font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
                } else {
                    Text("剩余额度").font(.system(size: 9)).foregroundStyle(.white.opacity(0.38))
                }
            }
            .padding(.bottom, 8)
            quotaRow("5H", monitor.quota.fiveHour, color: .cyan)
            quotaRow("WEEK", monitor.quota.weekly, color: .purple)
                .padding(.top, 7)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(width: 380, height: 180)
        .foregroundStyle(.white)
    }

    private func expandedRate(_ icon: String, _ value: Double?, _ tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            Text(rate(value)).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
        }
    }
    private func quotaRow(_ name: String, _ quota: QuotaWindow?, color: Color) -> some View {
        HStack(spacing: 9) {
            Text(name).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.48)).frame(width: 34, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.11)).overlay(alignment: .leading) {
                    Capsule().fill(color.opacity(0.88))
                        .frame(width: proxy.size.width * min(1, max(0, (quota?.remaining ?? 0) / 100)))
                }
            }.frame(height: 5)
            Text(quotaValue(quota)).font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit().frame(width: 38, alignment: .trailing)
        }
    }
}

private struct IslandControls: View {
    @ObservedObject var presentation: NotchPresentation

    var body: some View {
        HStack(spacing: 6) {
            Button {
                presentation.cycleTheme()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "circle.hexagongrid")
                    Text("主题")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .padding(.horizontal, 8)
                .frame(height: 23)
                .background(.white.opacity(0.10), in: Capsule())
            }
            .help("切换下一个已启用主题")

            Button {
                presentation.togglePinned()
            } label: {
                Image(systemName: presentation.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(presentation.isPinned ? .white : .white.opacity(0.55))
                    .frame(width: 23, height: 23)
                    .background(.white.opacity(presentation.isPinned ? 0.17 : 0.07), in: Circle())
            }
            .help(presentation.isPinned ? "取消固定" : "固定灵动岛")
        }
        .buttonStyle(.plain)
    }
}

private struct OrbitMetrics: View {
    @ObservedObject var monitor: NotchMonitor
    @ObservedObject var presentation: NotchPresentation
    private let fiveHourColor = Color(red: 0.40, green: 0.75, blue: 1.0)
    private let weeklyColor = Color(red: 0.57, green: 0.89, blue: 0.77)

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 7) {
                Circle().fill(weeklyColor).frame(width: 5, height: 5)
                Text("CODEX  /  LIVE")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .tracking(1.8)
                    .foregroundStyle(.white.opacity(0.57))
                Spacer()
                IslandControls(presentation: presentation)
            }

            HStack(spacing: 15) {
                ZStack {
                    quotaArc(monitor.quota.fiveHour, diameter: 126, width: 10, color: fiveHourColor)
                    quotaArc(monitor.quota.weekly, diameter: 96, width: 9, color: weeklyColor)
                    VStack(spacing: 0) {
                        Text("CPU")
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .tracking(1.5)
                            .foregroundStyle(.white.opacity(0.42))
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text(monitor.temperature.map { String(format: "%.0f", $0) } ?? "—")
                                .font(.system(size: 27, weight: .light, design: .rounded))
                            Text("°")
                                .font(.system(size: 14, weight: .regular, design: .rounded))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    }
                    .offset(y: -1)
                }
                .frame(width: 130, height: 130)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Text(monitor.quota.issue?.title ?? "剩余额度")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.white.opacity(0.46))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if monitor.isQuotaLoading {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .padding(.bottom, 5)
                    quotaLegend("5H", monitor.quota.fiveHour, color: fiveHourColor)
                    quotaLegend("WEEK", monitor.quota.weekly, color: weeklyColor)
                        .padding(.top, 5)
                    Rectangle()
                        .fill(.white.opacity(0.12))
                        .frame(height: 1)
                        .padding(.vertical, 10)
                    networkRow("arrow.down", monitor.download, color: fiveHourColor)
                    networkRow("arrow.up", monitor.upload, color: weeklyColor)
                        .padding(.top, 5)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 21)
        .padding(.top, 13)
        .padding(.bottom, 9)
        .frame(width: 380, height: 180)
        .foregroundStyle(.white)
    }

    private func quotaArc(_ quota: QuotaWindow?, diameter: CGFloat, width: CGFloat, color: Color) -> some View {
        let start = 0.15
        let sweep = 0.70
        let progress = min(1, max(0, (quota?.remaining ?? 0) / 100))
        return ZStack {
            Circle()
                .trim(from: start, to: start + sweep)
                .stroke(.white.opacity(0.11), style: StrokeStyle(lineWidth: width, lineCap: .round))
            if progress > 0 {
                Circle()
                    .trim(from: start, to: start + sweep * progress)
                    .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .animation(.easeInOut(duration: 0.55), value: progress)
            }
        }
        .rotationEffect(.degrees(90))
        .frame(width: diameter, height: diameter)
        .accessibilityLabel(quota == nil ? "额度暂无数据" : "剩余额度 \(quotaValue(quota))")
    }

    private func quotaLegend(_ name: String, _ quota: QuotaWindow?, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(name)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.68))
            Spacer()
            Text(quotaValue(quota))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
    }

    private func networkRow(_ symbol: String, _ value: Double?, color: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 12)
            Text(rate(value))
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
            Spacer(minLength: 0)
        }
    }
}

private struct ActivityMetrics: View {
    @ObservedObject var monitor: NotchMonitor
    @ObservedObject var presentation: NotchPresentation

    private let cyan = Color(red: 0.24, green: 0.82, blue: 0.91)
    private let mint = Color(red: 0.35, green: 0.88, blue: 0.73)
    private let violet = Color(red: 0.73, green: 0.55, blue: 0.98)

    private var activity: CodexActivity? {
        monitor.codexActivity
    }

    private var accent: Color {
        switch activity?.state {
        case .working: return cyan
        case .awaitingApproval, .awaitingInput: return violet
        case .completed: return mint
        case .interrupted, .sessionEnded: return .white.opacity(0.55)
        case nil: return .white.opacity(0.3)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(accent).frame(width: 5, height: 5)
                Text("CODEX ACTIVITY")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .tracking(1.8)
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text(activity?.ageLabel ?? "待命")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.38))
                    .monospacedDigit()
                IslandControls(presentation: presentation)
            }

            HStack(spacing: 13) {
                ZStack {
                    Circle().fill(accent.opacity(0.13))
                    Image(systemName: iconName)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(accent)
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 5) {
                    Text(activity?.displayAction ?? "等待 Codex 活动")
                        .font(.system(size: 17, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(activity == nil ? 0.58 : 0.96))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(statusDescription)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.40))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 15)
            .padding(.bottom, 14)

            Rectangle().fill(.white.opacity(0.10)).frame(height: 1)

            HStack(alignment: .center, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("CPU TEMP")
                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.36))
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(monitor.temperature.map { String(format: "%.0f", $0) } ?? "—")
                            .font(.system(size: 21, weight: .light, design: .rounded))
                        Text("°")
                            .font(.system(size: 11, weight: .regular, design: .rounded))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.88))
                }
                Spacer(minLength: 10)
                compactQuota("5H", monitor.quota.fiveHour, tint: cyan)
                compactQuota("WEEK", monitor.quota.weekly, tint: violet)
                    .padding(.leading, 13)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 22)
        .padding(.top, 13)
        .padding(.bottom, 12)
        .frame(width: 380, height: 180)
        .foregroundStyle(.white)
    }

    private var iconName: String {
        switch activity?.state {
        case .working: return "terminal"
        case .awaitingApproval: return "hand.raised"
        case .awaitingInput: return "text.bubble"
        case .completed: return "checkmark"
        case .interrupted: return "pause"
        case .sessionEnded: return "moon.zzz"
        case nil: return "sparkle"
        }
    }

    private var statusDescription: String {
        guard let activity else { return "启用 Codex hook 后显示最近步骤" }
        if !activity.isRecent { return "上次活动 · 当前状态未知" }
        switch activity.state {
        case .working:
            if activity.lastAction.isEmpty { return "新一轮已开始 · 等待首个工具动作" }
            if activity.lastActionState == "running" {
                let previous = activity.recentActions.dropLast().suffix(2).map(compactAction).joined(separator: " › ")
                let trail = previous.isEmpty ? "" : " · \(previous)"
                return "正在\(compactAction(activity.lastAction)) · 第 \(max(1, activity.toolCallCount)) 次\(trail)"
            }
            let trail = activity.recentActions.suffix(3).map(compactAction).joined(separator: "  ›  ")
            return trail.isEmpty
                ? "已返回 · 共 \(activity.toolCallCount) 次调用"
                : "\(trail) · 共 \(activity.toolCallCount) 次"
        case .awaitingApproval:
            let waitingFor = activity.waitingFor.isEmpty ? "工具" : compactAction(activity.waitingFor)
            return "等待批准：\(waitingFor) · 已调用 \(activity.toolCallCount) 次"
        case .awaitingInput: return "等待你的输入 · 已调用 \(activity.toolCallCount) 次"
        case .completed: return "本轮完成 · 共调用 \(activity.toolCallCount) 次工具"
        case .interrupted: return "本轮中断 · 保留最近步骤"
        case .sessionEnded: return "Codex 会话已结束 · 保留最近步骤"
        }
    }

    private func compactAction(_ action: String) -> String {
        switch action {
        case "读取文件": return "读取"
        case "修改文件": return "修改"
        case "运行命令": return "命令"
        case "搜索项目": return "搜索"
        case "搜索网页": return "网页"
        case "网页操作": return "网页"
        case "启动并行代理": return "启动代理"
        case "并行代理已返回": return "代理返回"
        case "查看 Codex 任务": return "查任务"
        case "调用外部工具": return "外部工具"
        case "生成图像": return "生成图像"
        default: return "工具"
        }
    }

    private func compactQuota(_ label: String, _ quota: QuotaWindow?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 4, height: 4)
                Text(label)
                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.45))
            }
            Text(quotaValue(quota))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.9))
        }
        .frame(minWidth: 48, alignment: .leading)
    }
}

private struct SignalMetrics: View {
    @ObservedObject var monitor: NotchMonitor
    @ObservedObject var presentation: NotchPresentation

    private let cyan = Color(red: 0.27, green: 0.81, blue: 0.94)
    private let mint = Color(red: 0.36, green: 0.88, blue: 0.72)
    private let violet = Color(red: 0.72, green: 0.55, blue: 0.98)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(mint).frame(width: 5, height: 5)
                Text("SIGNAL")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .tracking(1.9)
                    .foregroundStyle(.white.opacity(0.56))
                Spacer()
                Text("LIVE")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.32))
                IslandControls(presentation: presentation)
            }

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("SYSTEM")
                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.37))
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(monitor.temperature.map { String(format: "%.0f", $0) } ?? "—")
                            .font(.system(size: 33, weight: .light, design: .rounded))
                        Text("°C")
                            .font(.system(size: 12, weight: .regular, design: .rounded))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    rateLine("arrow.down", rate(monitor.download), tint: cyan)
                    rateLine("arrow.up", rate(monitor.upload), tint: mint)
                }
            }
            .padding(.top, 7)
            .padding(.bottom, 8)

            Rectangle().fill(.white.opacity(0.10)).frame(height: 1)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        legend("arrow.down", "DOWN", cyan)
                        legend("arrow.up", "UP", mint)
                    }
                    NetworkSignalChart(samples: monitor.networkHistory, downloadColor: cyan, uploadColor: mint)
                        .frame(height: 42)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("最近 36 个采样点的上下行网速曲线")
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 9) {
                    signalQuota("5H", monitor.quota.fiveHour, tint: cyan)
                    signalQuota("WEEK", monitor.quota.weekly, tint: violet)
                }
                .frame(width: 112)
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 22)
        .padding(.top, 13)
        .padding(.bottom, 10)
        .frame(width: 380, height: 180)
        .foregroundStyle(.white)
    }

    private func rateLine(_ symbol: String, _ value: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.88))
        }
    }

    private func legend(_ symbol: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 7, weight: .bold)).foregroundStyle(tint)
            Text(title).font(.system(size: 7, weight: .semibold, design: .rounded))
                .tracking(0.8).foregroundStyle(.white.opacity(0.42))
        }
    }

    private func signalQuota(_ label: String, _ quota: QuotaWindow?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.system(size: 8, weight: .semibold, design: .rounded))
                    .tracking(0.8).foregroundStyle(.white.opacity(0.48))
                Spacer()
                Text(quotaValue(quota)).font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(.white.opacity(0.88))
            }
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.10)).overlay(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.9))
                        .frame(width: proxy.size.width * min(1, max(0, (quota?.remaining ?? 0) / 100)))
                }
            }
            .frame(height: 3)
        }
    }
}

private struct NetworkSignalChart: View {
    let samples: [NetworkSamplePoint]
    let downloadColor: Color
    let uploadColor: Color

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                ForEach(1..<4, id: \.self) { row in
                    Path { path in
                        let y = size.height * CGFloat(row) / 4
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    .stroke(.white.opacity(0.055), lineWidth: 1)
                }
                if samples.count > 1 {
                    let peak = max(samples.map { max($0.download, $0.upload) }.max() ?? 1, 1)
                    curve(for: \.download, peak: peak, in: size)
                        .stroke(downloadColor.opacity(0.95), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    curve(for: \.upload, peak: peak, in: size)
                        .stroke(uploadColor.opacity(0.88), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                } else {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: size.height * 0.72))
                        path.addLine(to: CGPoint(x: size.width, y: size.height * 0.72))
                    }
                    .stroke(.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
                }
            }
        }
    }

    private func curve(for keyPath: KeyPath<NetworkSamplePoint, Double>, peak: Double, in size: CGSize) -> Path {
        let values = samples.map { $0[keyPath: keyPath] }
        let points = values.enumerated().map { index, value in
            CGPoint(x: size.width * CGFloat(index) / CGFloat(max(values.count - 1, 1)),
                    y: size.height * (0.94 - 0.84 * min(1, value / peak)))
        }
        return Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
        }
    }
}

struct NotchSettings: View {
    @ObservedObject var monitor: NotchMonitor
    @ObservedObject var presentation: NotchPresentation
    var body: some View {
        Form {
            Section("主题") {
                Picker("当前主题", selection: Binding(
                    get: { presentation.theme },
                    set: { presentation.selectTheme($0) }
                )) {
                    ForEach(NotchPresentation.Theme.allCases.filter { presentation.enabledThemes.contains($0) }) { theme in
                        Text(theme.name).tag(theme)
                    }
                }
                ForEach(NotchPresentation.Theme.allCases) { theme in
                    Toggle(isOn: Binding(
                        get: { presentation.enabledThemes.contains(theme) },
                        set: { presentation.setThemeEnabled(theme, enabled: $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.name)
                            Text(theme.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(presentation.enabledThemes.count == 1 && presentation.enabledThemes.contains(theme))
                }
                Text("顶部按钮只会轮换已启用的主题；关闭主题会保留在应用中。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("刷新") {
                Picker("网速", selection: $monitor.networkInterval) { ForEach([1, 2, 5, 10], id: \.self) { Text("\($0) 秒").tag($0) } }
                Picker("温度", selection: $monitor.temperatureInterval) { ForEach([1, 2, 5, 10, 30, 60], id: \.self) { Text("\($0) 秒").tag($0) } }
                Picker("Codex", selection: $monitor.codexInterval) { ForEach([30, 60, 120, 300, 600], id: \.self) { Text($0 < 60 ? "30 秒" : "\($0 / 60) 分钟").tag($0) } }
            }
            Section("Codex") {
                TextField("可选的 codex 路径", text: $monitor.codexPath)
                Button("立即刷新") { monitor.refreshQuota() }
            }
            Section("Codex 任务动态") {
                Text("显示步骤轨迹、工具调用次数与并行代理事件；不记录命令、路径、提示词或回复正文。旧版 hook 请点“更新到应用内 hook”。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if monitor.activityHookInstalled {
                    Button("更新到应用内 hook") { monitor.installActivityHook() }
                    Button("移除活动监控 hook", role: .destructive) { monitor.removeActivityHook() }
                } else {
                    Button("启用活动监控 hook") { monitor.installActivityHook() }
                }
                if let message = monitor.activityHookMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                } else if monitor.activityHookInstalled {
                    Text("hook 已配置；请在 Codex 的 /hooks 页面确认信任。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Button("收起灵动岛") { presentation.close() }
                Button("退出 Notch Metrics", role: .destructive) { NSApp.terminate(nil) }
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

private func rate(_ value: Double?) -> String {
    guard let value else { return "—" }
    if value >= 1_000_000 { return String(format: "%.1f MB/s", value / 1_000_000) }
    if value >= 1_000 { return String(format: "%.0f KB/s", value / 1_000) }
    return String(format: "%.0f B/s", value)
}

private func quotaValue(_ value: QuotaWindow?) -> String { value.map { String(format: "%.0f%%", $0.remaining) } ?? "—" }
