// OnboardingView.swift
// 首次使用引导：3 步，可回退，Esc / 关闭即跳过，末步可直达校准向导

import SwiftUI
import FUnlockUI

struct OnboardingView: View {
    @Binding var step: Int
    @Binding var isPresented: Bool
    /// 末步「打开校准向导」回调（由 MainWindowView 在关闭引导后执行）
    var onOpenCalibration: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ModalSheetScaffold(
            title: "FUnlock",
            closeAccessibilityLabel: t("sheet_close"),
            onClose: finishOnboarding
        ) {
            VStack(spacing: FUnlockDesign.Space.md) {
                HStack(spacing: 6) {
                    ForEach(0..<3) { i in
                        Circle()
                            .fill(i <= step ? Color.accentColor : Color.primary.opacity(0.18))
                            .frame(width: 6, height: 6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(step + 1) / 3")
                .padding(.top, FUnlockDesign.Space.sm)

                VStack(spacing: FUnlockDesign.Space.xs) {
                    Image(systemName: stepIcon)
                        .font(.system(size: 38))
                        .foregroundStyle(Color.accentColor)
                    Text(stepTitle)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(stepDescription)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, FUnlockDesign.Space.md)
                .padding(.horizontal, FUnlockDesign.Space.lg)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } footer: {
            if step > 0 {
                Button(t("onboarding_back")) {
                    withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.standard) { step -= 1 }
                }
                .buttonStyle(.borderless)
            }
            if step < 2 {
                Button(t("onboarding_skip"), action: finishOnboarding)
                    .buttonStyle(.borderless)
                Button(t("onboarding_next")) {
                    withAnimation(reduceMotion ? nil : FUnlockDesign.Motion.standard) { step += 1 }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                Button(t("onboarding_open_calibration")) {
                    // 先落「已完成」，避免下次启动重复弹引导
                    finishOnboarding()
                    onOpenCalibration?()
                }
                .buttonStyle(.bordered)
                Button(t("onboarding_start"), action: finishOnboarding)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 380, height: 380)
    }

    private func finishOnboarding() {
        Self.markCompleted()
        isPresented = false
    }

    /// 标记引导完成（测试可注入隔离 suite）
    nonisolated static func markCompleted(in defaults: UserDefaults = ConfigStore.shared.defaults) {
        defaults.set(true, forKey: "hasCompletedOnboarding")
    }

    private var stepIcon: String {
        switch step {
        case 0: return "lock.open"
        case 1: return "antenna.radiowaves.left.and.right"
        default: return "wand.and.stars"
        }
    }

    private var stepTitle: String {
        switch step {
        case 0: return t("onboarding_title_0")
        case 1: return t("onboarding_title_1")
        default: return t("onboarding_title_2")
        }
    }

    private var stepDescription: String {
        switch step {
        case 0: return t("onboarding_desc_0")
        case 1: return t("onboarding_desc_1")
        default: return t("onboarding_desc_2")
        }
    }
}
