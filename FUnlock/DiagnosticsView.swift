// DiagnosticsView.swift
// 信号与诊断：统一采用原生 Form(.grouped) 分节 —— 统计指标 + 信号图表 + 决策时间线

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import FUnlockUI

extension DecisionCategory {
    /// 过滤器 chip 的本地化 key
    var filterKey: String {
        switch self {
        case .unlock: return "diagnostics_filter_unlock"
        case .lock: return "diagnostics_filter_lock"
        case .system: return "diagnostics_filter_system"
        case .user: return "diagnostics_filter_user"
        }
    }
}

extension Array {
    /// 按固定大小切块（最后一块可短于 size）；空数组返回空
    func chunked(pageSize size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0 ..< Swift.min($0 + size, count)])
        }
    }
}

struct DiagnosticsView: View {
    var manager: FUnManager
    var logger: DecisionLogger
    let onNavigate: (MenuTab) -> Void

    @State private var filter: DecisionCategory?
    @State private var chartMode: ChartMode = .signal
    @State private var showClearConfirmation = false
    @State private var exportAlert: ExportAlert?
    @State private var windowVisible = false

    private static let exportQueue = DispatchQueue(label: "com.funlock.diagnostics.export", qos: .userInitiated)

    private struct ExportAlert: Identifiable {
        let id = UUID()
        let message: String
    }

    private var dataStore = SignalDataStore.shared

    init(manager: FUnManager, logger: DecisionLogger = DecisionLogger.shared,
         onNavigate: @escaping (MenuTab) -> Void) {
        self.manager = manager
        self.logger = logger
        self.onNavigate = onNavigate
    }

    private var filteredEvents: [DecisionEvent] {
        guard let filter else { return logger.events }
        return logger.events.filter { $0.category == filter }
    }

    /// 按日期分组（今天/昨天/更早），组内时间倒序
    private var groupedEvents: [(title: String, events: [DecisionEvent])] {
        let cal = Calendar.current
        let events = filteredEvents.reversed()
        let grouped = Dictionary(grouping: events) { event in
            cal.startOfDay(for: event.timestamp)
        }
        return grouped.keys.sorted(by: >).map { day in
            let title: String
            if cal.isDateInToday(day) {
                title = t("diagnostics_today")
            } else if cal.isDateInYesterday(day) {
                title = t("diagnostics_yesterday")
            } else {
                title = day.formatted(.dateTime.month().day())
            }
            return (title, grouped[day] ?? [])
        }
    }

    var body: some View {
        Form {
            guardSection
            chartsSection
            timelineSection
            footerSection
        }
        .formStyle(.grouped)
        .confirmationDialog(
            t("diagnostics_clear"),
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button(t("diagnostics_clear"), role: .destructive) { logger.clear() }
            Button(t("cancel"), role: .cancel) {}
        } message: {
            Text(t("diagnostics_clear_confirm"))
        }
        .alert(item: $exportAlert) { item in
            Alert(
                title: Text(t("export_diagnostics")),
                message: Text(item.message),
                dismissButton: .default(Text(t("ok")))
            )
        }
        .onAppear {
            windowVisible = true
            if logger.events.isEmpty { logger.loadHistory() }
        }
        .onDisappear { windowVisible = false }
    }

    // MARK: - KPI（4 列等宽指标带）

    private var todayUnlocks: Int { StatsCalculator.todayUnlocks(logger.events) }
    private var todayLocks: Int { StatsCalculator.todayLocks(logger.events) }
    private var thisWeekUnlocks: Int { StatsCalculator.thisWeekUnlocks(logger.events) }

    private var guardSection: some View {
        Section {
            HStack(spacing: 0) {
                statBlock(t("stats_today_unlocks"), value: "\(todayUnlocks)")
                kpiDivider
                statBlock(t("stats_week_unlocks"), value: "\(thisWeekUnlocks)")
                kpiDivider
                statBlock(t("stats_today_locks"), value: "\(todayLocks)")
                kpiDivider
                statBlock(t("stats_estimated_saved"), value: savedTimeText)
            }
            .padding(.vertical, 4)
        } header: {
            Text(t("stats_guard_title"))
        }
    }

    private var kpiDivider: some View {
        Divider()
            .frame(height: 30)
            .padding(.horizontal, FUnlockDesign.Space.sm)
            .accessibilityHidden(true)
    }

    private func statBlock(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.title3.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 固定口径估算（每次 5 秒），时长文案交给系统 Duration 本地化
    private var savedTimeText: String {
        let seconds = StatsCalculator.estimatedSavedSeconds(unlocks: thisWeekUnlocks)
        return Duration.seconds(seconds)
            .formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
    }

    // MARK: - 图表

    private var chartsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: FUnlockDesign.Space.sm) {
                HStack(spacing: FUnlockDesign.Space.xs) {
                    Text(t("stats_signal_diagnostics"))
                        .font(.headline)
                    Spacer(minLength: FUnlockDesign.Space.xs)
                    Picker("", selection: $chartMode) {
                        ForEach(ChartMode.allCases, id: \.self) { mode in
                            Text(t(mode.rawValue)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }

                TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                    let currentSamples = dataStore.snapshot()
                    if currentSamples.isEmpty {
                        ContentUnavailableView(
                            t("stats_no_data"),
                            systemImage: "waveform.path.ecg"
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, FUnlockDesign.Space.xs)
                    } else {
                        chartBody(samples: currentSamples)
                        HStack {
                            Spacer(minLength: 0)
                            chartLegend
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var chartTimelineContent: some View {
        let currentSamples = dataStore.snapshot()
        if currentSamples.isEmpty {
            ContentUnavailableView(
                t("stats_no_data"),
                systemImage: "waveform.path.ecg"
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, FUnlockDesign.Space.xs)
        } else {
            chartBody(samples: currentSamples)
            HStack {
                Spacer(minLength: 0)
                chartLegend
            }
        }
    }
    @ViewBuilder
    private func chartBody(samples: [SignalSample]) -> some View {
        switch chartMode {
        case .signal:
            SignalChartView(samples: samples,
                            unlockThreshold: dataStore.unlockThreshold,
                            lockThreshold: dataStore.lockThreshold)
        case .slope:
            SlopeChartView(samples: samples)
        }
    }

    private var chartLegend: some View {
        HStack(spacing: FUnlockDesign.Space.md) {
            if chartMode == .signal {
                legendDot(color: .gray.opacity(0.6), label: t("chart_raw_rssi"))
                legendDot(color: Color.accentColor, label: t("chart_kalman"))
                legendDot(color: .purple.opacity(0.75), label: t("chart_effective"))
                legendDot(color: .red, label: t("stats_anomaly"))
            } else {
                legendDot(color: .orange, label: t("chart_slope"))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
        }
    }

    // MARK: - 时间线

    private var timelineSection: some View {
        Section {
            HStack(spacing: FUnlockDesign.Space.sm) {
                Text(t("diagnostics_subtitle"))
                    .font(.headline)
                Spacer(minLength: FUnlockDesign.Space.xs)
                Picker("", selection: $filter) {
                    Text(t("diagnostics_all")).tag(DecisionCategory?.none)
                    ForEach(DecisionCategory.allCases, id: \.self) { cat in
                        Text(t(cat.filterKey)).tag(DecisionCategory?.some(cat))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(t("diagnostics_subtitle"))
            }

            if filteredEvents.isEmpty {
                EmptyStatePanel(
                    icon: "waveform.path.ecg",
                    title: t("diagnostics_empty"),
                    message: t("diagnostics_empty_hint")
                )
            } else {
                LazyVStack(alignment: .leading, spacing: FUnlockDesign.Space.sm) {
                    ForEach(groupedEvents, id: \.title) { group in
                        Text(group.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        // 分块渲染：同一天可能有数百条事件，整组作为单个渲染单元会让滚动每帧重建
                        ForEach(makeChunks(from: group.events)) { chunk in
                            timelineChunk(events: chunk.events)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// 单块最大行数：控制滚动时单次重建的渲染单元规模
    nonisolated static let timelinePageSize = 40

    private struct EventChunk: Identifiable {
        let id: UUID
        let events: [DecisionEvent]
    }

    private func makeChunks(from events: [DecisionEvent]) -> [EventChunk] {
        events.chunked(pageSize: Self.timelinePageSize).compactMap { chunk in
            chunk.first.map { EventChunk(id: $0.id, events: chunk) }
        }
    }

    private func timelineChunk(events: [DecisionEvent]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                itemRow(for: event)
                if index < events.count - 1 {
                    Divider()
                }
            }
        }
        .id(events.first?.id)
    }

    private func itemRow(for event: DecisionEvent) -> some View {
        let iconInfo = event.icon
        return HStack(alignment: .top, spacing: FUnlockDesign.Space.xs) {
            Image(systemName: iconInfo.0)
                .font(.callout)
                .foregroundStyle(iconInfo.1)
                .frame(width: 18, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(t(event.reason?.titleKey ?? event.outcome.rawValue))
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(Self.timeString(event.timestamp))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !event.detail.isEmpty {
                    Text(event.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let screenKey = DecisionEvent.screenLabel(event.screen) {
                    Text(t(screenKey))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                HStack(spacing: FUnlockDesign.Space.xs) {
                    if let rssi = event.rssi, event.detail.isEmpty {
                        Text("\(rssi) dBm")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let device = event.device {
                        Text(device)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let action = event.reason?.action {
                        Button(t(action.labelKey)) { perform(action) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - 操作

    private func perform(_ hint: ActionHint) {
        switch hint {
        case .lowerUnlockThreshold:
            let current = manager.unlockRSSI
            let next = SignalHysteresisEngine.stepUnlockThreshold(current: current, delta: -5)
            manager.setUnlockRSSI(next)
        case .openAccessibilitySettings:
            SystemInteractionService.shared.openAccessibilitySettings()
        case .reEnterPassword:
            SecurityService.shared.askPassword()
        case .goToTab(let tabKey):
            // 旧 key（basic/unlock/lock/network/config）经兼容路由映射到新分区
            if let tab = MenuTab.resolve(tabKey) { onNavigate(tab) }
        case .resetStateMachine:
            manager.stateMachine.resetToActive()
        }
    }

    private var footerSection: some View {
        Section {
            HStack {
                Button(t("export_diagnostics")) { exportDiagnostics() }
                    .buttonStyle(.bordered)
                Spacer()
                Button(t("diagnostics_clear"), role: .destructive) { showClearConfirmation = true }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func exportDiagnostics() {
        let fm = FileManager.default
        // 路径单源：各 logger 暴露的文件 URL（测试目录重定向时自动跟随）
        let candidates: [URL] = [
            DebugLog.logFileURL,
            timingLogFileURL,
            DecisionLogger.shared.logFile,
            TelemetryLogger.shared.testLogFile,
            ScriptRunner.shared.eventsLogURL,
        ].compactMap { $0 }.filter { fm.fileExists(atPath: $0.path) }
        guard !candidates.isEmpty else {
            exportAlert = ExportAlert(message: t("diagnostics_empty"))
            return
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        let defaultName = "FUnlock-diagnostics-\(df.string(from: Date())).zip"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let dest = panel.url else { return }
            let tmpDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            // 文件拷贝 + 同步 zip 打包放到专用后台队列（不占用协作线程池，避免 waitUntilExit 卡住并发任务）
            Self.exportQueue.async {
                do {
                    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                    for src in candidates {
                        let dst = tmpDir.appendingPathComponent(src.lastPathComponent)
                        try? FileManager.default.copyItem(at: src, to: dst)
                    }
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try? FileManager.default.removeItem(at: dest)
                    }
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                    let fileNames = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
                    task.arguments = ["-j", dest.path] + fileNames
                    task.currentDirectoryURL = tmpDir
                    try task.run()
                    task.waitUntilExit()
                    guard task.terminationStatus == 0 else {
                        throw NSError(domain: "zip", code: Int(task.terminationStatus))
                    }
                    try? FileManager.default.removeItem(at: tmpDir)
                    DispatchQueue.main.async {
                        self.exportAlert = ExportAlert(message: dest.path)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: tmpDir)
                    DispatchQueue.main.async {
                        self.exportAlert = ExportAlert(message: error.localizedDescription)
                    }
                }
            }
        }
    }
    // MARK: - 渲染辅助

    nonisolated static func timeString(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }
}
