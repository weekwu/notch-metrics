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
    enum Theme: String {
        case classic, orbit
    }

    @Published private(set) var isExpanded = false
    @Published private(set) var isPinned = false
    @Published private(set) var notchDepth: CGFloat = 34
    @Published private(set) var theme = Theme(rawValue: UserDefaults.standard.string(forKey: "notch.theme") ?? "") ?? .classic
    private var closeWorkItem: DispatchWorkItem?
    private weak var controller: NotchWindowController?
    var onOpenSettings: (() -> Void)?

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
        theme = theme == .classic ? .orbit : .classic
        UserDefaults.standard.set(theme.rawValue, forKey: "notch.theme")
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
    @Published private(set) var quota = QuotaSnapshot()
    @Published private(set) var isQuotaLoading = false
    @Published var networkInterval: Int { didSet { save("notch.network.interval", networkInterval); scheduleNetwork() } }
    @Published var temperatureInterval: Int { didSet { save("notch.temperature.interval", temperatureInterval); scheduleTemperature() } }
    @Published var codexInterval: Int { didSet { save("notch.codex.interval", codexInterval); scheduleQuota(after: TimeInterval(codexInterval)) } }
    @Published var codexPath: String { didSet { UserDefaults.standard.set(codexPath, forKey: "notch.codex.path") } }

    private let network = NetworkSampler()
    private let temperatureReader = TemperatureSampler()
    private let quotaReader = QuotaSampler()
    private var networkTimer: Timer?
    private var temperatureTimer: Timer?
    private var quotaTimer: Timer?
    private var temperatureRunning = false

    init() {
        networkInterval = UserDefaults.standard.object(forKey: "notch.network.interval") as? Int ?? 1
        temperatureInterval = UserDefaults.standard.object(forKey: "notch.temperature.interval") as? Int ?? 5
        codexInterval = UserDefaults.standard.object(forKey: "notch.codex.interval") as? Int ?? 120
        codexPath = UserDefaults.standard.string(forKey: "notch.codex.path") ?? ""
    }

    func start() {
        scheduleNetwork(); scheduleTemperature(); scheduleQuota(after: 0.5)
        readTemperature()
    }

    func stop() {
        networkTimer?.invalidate(); temperatureTimer?.invalidate(); quotaTimer?.invalidate()
        quotaReader.stop()
    }

    func refreshQuota() { scheduleQuota(after: 0) }

    private func save(_ key: String, _ value: Int) { UserDefaults.standard.set(value, forKey: key) }

    private func scheduleNetwork() {
        networkTimer?.invalidate()
        _ = network.sample()
        networkTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(networkInterval), repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let value = self.network.sample() else { return }
                self.download = value.download; self.upload = value.upload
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
                    } else {
                        OrbitMetrics(monitor: monitor, presentation: presentation)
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
            Button("设置…") { presentation.onOpenSettings?() }
            Divider()
            Button("退出 Notch Metrics") { NSApp.terminate(nil) }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: presentation.isExpanded)
        .animation(.easeInOut(duration: 0.24), value: presentation.theme)
    }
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
            .help("切换外观")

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

struct NotchSettings: View {
    @ObservedObject var monitor: NotchMonitor
    @ObservedObject var presentation: NotchPresentation
    var body: some View {
        Form {
            Section("刷新") {
                Picker("网速", selection: $monitor.networkInterval) { ForEach([1, 2, 5, 10], id: \.self) { Text("\($0) 秒").tag($0) } }
                Picker("温度", selection: $monitor.temperatureInterval) { ForEach([1, 2, 5, 10, 30, 60], id: \.self) { Text("\($0) 秒").tag($0) } }
                Picker("Codex", selection: $monitor.codexInterval) { ForEach([30, 60, 120, 300, 600], id: \.self) { Text($0 < 60 ? "30 秒" : "\($0 / 60) 分钟").tag($0) } }
            }
            Section("Codex") {
                TextField("可选的 codex 路径", text: $monitor.codexPath)
                Button("立即刷新") { monitor.refreshQuota() }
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
