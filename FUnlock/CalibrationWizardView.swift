// CalibrationWizardView.swift
// 空间校准向导：ModalSheetScaffold + 原生 macOS 控件，5 步流程与阈值计算保持不变

import SwiftUI
import FUnlockUI

struct CalibrationWizardView: View {
    var manager: FUnManager
    @Binding var isPresented: Bool

    @State private var step = 0          // 0=欢迎, 1=解锁倒计时, 2=解锁采样, 3=锁定倒计时, 4=锁定采样, 5=结果
    @State private var countdown = 0
    @State private var samplingProgress: Double = 0
    @State private var samples: [Int] = []
    @State private var avgUnlock: Int = 0
    @State private var avgLock: Int = 0
    @State private var samplingTask: Task<Void, Never>?
    @State private var countdownTask: Task<Void, Never>?
    @State private var currentRSSI: Int? = nil
    @State private var errorMessage = ""          // 采样失败提示（如"未检测到信号"）

    var body: some View {
        ModalSheetScaffold(
            title: t("calibration_header"),
            closeAccessibilityLabel: t("sheet_close"),
            onClose: cancelAndClose
        ) {
            Group {
                switch step {
                case 0: welcomeContent
                case 1: unlockCountdownContent
                case 2: unlockSamplingContent
                case 3: lockCountdownContent
                case 4: lockSamplingContent
                case 5: resultContent
                default: EmptyView()
                }
            }
            .padding(FUnlockDesign.Space.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } footer: {
            footerButtons
        }
        .frame(width: 420, height: 420)
        .onDisappear {
            samplingTask?.cancel()
            countdownTask?.cancel()
            if manager.isCalibrating {
                manager.isCalibrating = false
                manager.fun.refreshProximityGrace()
            }
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        switch step {
        case 0:
            Button(t("cancel"), action: cancelAndClose)
                .buttonStyle(.bordered)
            Button(t("calibration_start"), action: startUnlockCalibration)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        case 5:
            Button(t("cancel"), action: cancelAndClose)
                .buttonStyle(.bordered)
            Button(t("calibration_apply_recommended"), action: applyValues)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        default:
            Button(t("cancel"), action: cancelAndClose)
                .buttonStyle(.bordered)
        }
    }

    // MARK: - Step 0: 欢迎

    private var welcomeContent: some View {
        VStack(spacing: FUnlockDesign.Space.sm) {
            Image(systemName: "location.viewfinder")
                .font(.system(size: 38))
                .foregroundStyle(Color.accentColor)
            Text(t("calibration_welcome_title"))
                .font(.title3.weight(.semibold))
            Text(t("calibration_welcome_desc"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !errorMessage.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(UITone.amber.textColor)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 1: 解锁倒计时

    private var unlockCountdownContent: some View {
        VStack(spacing: FUnlockDesign.Space.md) {
            Text(t("calibration_unlock_step_title"))
                .font(.headline)
            Text(t("calibration_unlock_step_desc"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            CalibrationRing(progress: Double(countdown) / 5.0,
                            color: Color.accentColor, size: 96) {
                Text("\(countdown)")
                    .font(.title.monospacedDigit().weight(.semibold))
            }

            Text(t("calibration_countdown_sampling"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 2: 解锁采样

    private var unlockSamplingContent: some View {
        VStack(spacing: FUnlockDesign.Space.md) {
            Text(t("calibration_sampling_unlock"))
                .font(.headline)
            Text(t("calibration_stay_still"))
                .font(.callout)
                .foregroundStyle(.secondary)

            CalibrationRing(progress: samplingProgress,
                            color: UITone.safe.fillColor, size: 96) {
                rssiReadout
            }

            Text(String(format: t("calibration_samples_format"), samples.count))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 3: 锁定倒计时

    private var lockCountdownContent: some View {
        VStack(spacing: FUnlockDesign.Space.md) {
            Text(t("calibration_lock_step_title"))
                .font(.headline)
            Text(t("calibration_lock_step_desc"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            CalibrationRing(progress: Double(countdown) / 15.0,
                            color: UITone.amber.fillColor, size: 104) {
                VStack(spacing: 2) {
                    Text("\(countdown)")
                        .font(.title.monospacedDigit().weight(.semibold))
                    Text(t("calibration_seconds_unit"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if countdown > 0 {
                Text(t("calibration_hurry_to_target"))
                    .font(.caption)
                    .foregroundStyle(UITone.amber.textColor)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 4: 锁定采样

    private var lockSamplingContent: some View {
        VStack(spacing: FUnlockDesign.Space.md) {
            Text(t("calibration_sampling_lock"))
                .font(.headline)
            Text(t("calibration_hold_target"))
                .font(.callout)
                .foregroundStyle(.secondary)

            CalibrationRing(progress: samplingProgress,
                            color: UITone.danger.fillColor, size: 96) {
                rssiReadout
            }

            Text(String(format: t("calibration_samples_format"), samples.count))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var rssiReadout: some View {
        VStack(spacing: 2) {
            Text(currentRSSI.map { "\($0)" } ?? "—")
                .font(.title2.monospacedDigit().weight(.semibold))
            Text("dBm")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Step 5: 结果

    private var resultContent: some View {
        let final = Self.computeFinalThresholds(avgUnlock: avgUnlock, avgLock: avgLock)
        return VStack(spacing: FUnlockDesign.Space.sm) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 30))
                .foregroundStyle(UITone.safe.textColor)
            Text(t("calibration_complete"))
                .font(.headline)

            Form {
                Section {
                    LabeledContent(t("calibration_avg_unlock")) {
                        Text("\(avgUnlock) dBm").monospacedDigit()
                    }
                    LabeledContent(t("calibration_avg_lock")) {
                        Text("\(avgLock) dBm").monospacedDigit()
                    }
                    LabeledContent(t("calibration_suggested_unlock")) {
                        Text("\(final.unlock) dBm").monospacedDigit().fontWeight(.semibold)
                    }
                    LabeledContent(t("calibration_suggested_lock")) {
                        Text("\(final.lock) dBm").monospacedDigit().fontWeight(.semibold)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    // MARK: - 计算

    /// 实际应用的最终阈值（静态纯函数，供测试与 Step 5 预览共用）：
    /// 均先钳制到 rssiRange；迟滞不足 gap 时上移 unlock（再钳上限），并保证 lock < unlock。
    nonisolated static func computeFinalThresholds(avgUnlock: Int, avgLock: Int) -> (unlock: Int, lock: Int) {
        let suggestedUnlock = SignalHysteresisEngine.clampRSSI(avgUnlock - 2)
        let suggestedLock = SignalHysteresisEngine.clampRSSI(avgLock - 2)
        var finalUnlock = max(suggestedUnlock, suggestedLock + lockUnlockDelayGap)
        finalUnlock = min(max(finalUnlock, SignalHysteresisEngine.rssiRange.lowerBound),
                          SignalHysteresisEngine.rssiRange.upperBound)
        let finalLock = min(suggestedLock, finalUnlock - 1)
        return (finalUnlock, finalLock)
    }

    /// 退出校准：复位标记并给用户走回电脑的缓冲（防止采样期积累的离场判定立即锁屏）
    private func endCalibration() {
        samplingTask?.cancel()
        countdownTask?.cancel()
        if manager.isCalibrating {
            manager.isCalibrating = false
            manager.fun.refreshProximityGrace()
        }
    }

    // MARK: - 流程控制

    private func startUnlockCalibration() {
        step = 1
        countdown = 5
        samples = []
        errorMessage = ""
        manager.isCalibrating = true
        countdownTask = Task {
            for i in (1...5).reversed() {
                guard !Task.isCancelled else { return }
                countdown = i
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            startSampling(duration: 10, completion: {
                guard let avg = self.averageSamples() else {
                    self.abortCalibration()
                    return
                }
                self.avgUnlock = avg
                self.startLockCountdown()
            })
        }
    }

    private func startLockCountdown() {
        step = 3
        countdown = 15
        samples = []
        countdownTask = Task {
            for i in (1...15).reversed() {
                guard !Task.isCancelled else { return }
                countdown = i
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            startSampling(duration: 10, completion: {
                guard let avg = self.averageSamples() else {
                    self.abortCalibration()
                    return
                }
                self.avgLock = avg
                NSSound(named: "Glass")?.play()
                self.step = 5
            })
        }
    }

    private func startSampling(duration: Int, completion: @escaping () -> Void) {
        step = (step == 1) ? 2 : 4
        samples = []
        samplingProgress = 0
        samplingTask = Task {
            let totalMs = duration * 10
            var lastSampleAt: Date?
            for i in 0..<totalMs {
                guard !Task.isCancelled else { return }
                // 采样一律使用与实际靠近/离开判定同源的 effectiveRSSI；
                // 仅在真实新样本到达时计入，避免同一信号被 100ms 轮询重复计数。
                let snap = manager.fun.signalSnapshot()
                if (snap.presence || manager.rssi != nil),
                   let sampleAt = snap.lastRealSampleTime,
                   sampleAt != lastSampleAt {
                    lastSampleAt = sampleAt
                    let eff = Int(snap.effectiveRSSI.rounded())
                    samples.append(eff)
                    currentRSSI = eff
                }
                samplingProgress = Double(i) / Double(totalMs)
                try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
            }
            samplingProgress = 1.0
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            completion()
        }
    }

    private func averageSamples() -> Int? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0, +) / samples.count
    }

    // 采样失败（未检测到信号）时中断校准：回到欢迎页并显示提示
    private func abortCalibration() {
        samplingTask?.cancel()
        countdownTask?.cancel()
        endCalibration()
        samples = []
        currentRSSI = nil
        errorMessage = t("calibration_no_signal_retry")
        step = 0
    }

    private func applyValues() {
        let final = Self.computeFinalThresholds(avgUnlock: avgUnlock, avgLock: avgLock)
        manager.setUnlockRSSI(final.unlock)
        manager.setLockRSSI(final.lock)
        endCalibration()
        isPresented = false
    }

    /// Esc / 关闭：结束校准并关闭（避免采样期离场判定立即锁屏）
    private func cancelAndClose() {
        endCalibration()
        isPresented = false
    }
}

// MARK: - 环形进度

private struct CalibrationRing<Content: View>: View {
    let progress: Double
    let color: Color
    let size: CGFloat
    @ViewBuilder var center: () -> Content

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.09), lineWidth: 6)
                .frame(width: size, height: size)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .frame(width: size, height: size)
                .rotationEffect(.degrees(-90))
            center()
        }
    }
}
