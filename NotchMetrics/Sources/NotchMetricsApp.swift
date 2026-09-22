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
    @Published private(set) var isExpanded = false
    @Published private(set) var isPinned = false
    @Published private(set) var notchDepth: CGFloat = 34
    @Published private(set) var notchWidth: CGFloat = 198
    private var closeWorkItem: DispatchWorkItem?
    private weak var controller: NotchWindowController?
    var onOpenSettings: (() -> Void)?

    func attach(_ controller: NotchWindowController) { self.controller = controller }

    func updateNotch(depth: CGFloat, width: CGFloat) {
        if notchDepth != depth { notchDepth = depth }
        if notchWidth != width { notchWidth = width }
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
                IslandShape(notchWidth: presentation.notchWidth, shoulderDepth: presentation.notchDepth + 9)
                    .fill(.black)
                    .overlay {
                        IslandShape(notchWidth: presentation.notchWidth, shoulderDepth: presentation.notchDepth + 9)
                            .stroke(.white.opacity(0.12), lineWidth: 0.7)
                            .mask(alignment: .bottom) {
                                Rectangle().frame(height: 180)
                            }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .top)))
                ExpandedMetrics(monitor: monitor)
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
        .onTapGesture { presentation.togglePinned() }
        .contextMenu {
            Button("立即刷新 Codex") { monitor.refreshQuota() }
            Button("设置…") { presentation.onOpenSettings?() }
            Divider()
            Button("退出 Notch Metrics") { NSApp.terminate(nil) }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: presentation.isExpanded)
    }
}

private struct IslandShape: Shape {
    let notchWidth: CGFloat
    let shoulderDepth: CGFloat

    func path(in rect: CGRect) -> Path {
        let halfNeck = min(notchWidth / 2, rect.width / 2 - 42)
        let shoulders = min(shoulderDepth, rect.height * 0.38)
        let radius: CGFloat = 25
        var path = Path()
        path.move(to: CGPoint(x: rect.midX - halfNeck, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX + halfNeck, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX - radius, y: rect.minY + shoulders),
            control1: CGPoint(x: rect.midX + halfNeck + 6, y: rect.minY + shoulders * 0.64),
            control2: CGPoint(x: rect.maxX - radius, y: rect.minY + shoulders * 0.18)
        )
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + shoulders + radius),
                          control: CGPoint(x: rect.maxX, y: rect.minY + shoulders))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY),
                          control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius),
                          control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + shoulders + radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY + shoulders),
                          control: CGPoint(x: rect.minX, y: rect.minY + shoulders))
        path.addCurve(
            to: CGPoint(x: rect.midX - halfNeck, y: rect.minY),
            control1: CGPoint(x: rect.minX + radius, y: rect.minY + shoulders * 0.18),
            control2: CGPoint(x: rect.midX - halfNeck - 6, y: rect.minY + shoulders * 0.64)
        )
        path.closeSubpath()
        return path
    }
}

private struct ExpandedMetrics: View {
    @ObservedObject var monitor: NotchMonitor
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(Color(red: 0.39, green: 0.85, blue: 0.76)).frame(width: 5, height: 5)
                Text("NOTCH METRICS").tracking(2.2)
                Spacer()
                Text("LIVE").tracking(1.4).foregroundStyle(.white.opacity(0.32))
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
