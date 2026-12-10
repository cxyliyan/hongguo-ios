// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Reads and writes screen brightness on the active window scene without using deprecated `UIScreen.main`.
@MainActor
enum SystemBrightnessController {
    private static var activeScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.screen ?? scenes.first?.screen
    }

    static func currentLevel() -> Double {
        Double(min(max(activeScreen?.brightness ?? 0.5, 0), 1))
    }

    @discardableResult
    static func setLevel(_ level: Double) -> Double {
        let clamped = min(max(level, 0), 1)
        activeScreen?.brightness = CGFloat(clamped)
        return clamped
    }
}

/// The visible system slider follows hardware volume keys and the active audio route.
struct PlayerVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.showsVolumeSlider = true
        view.showsRouteButton = false
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

/// Live system clock and battery badge for the landscape full-screen player top bar (where the status bar is hidden).
struct PlayerSystemStatusView: View {
    @State private var clockText = PlayerGestureRules.formatClock(Date())
    @State private var batteryPercent: Int?
    @State private var charging = false
    @State private var previousBatteryMonitoring = false

    private var statusLabel: String {
        var text = "当前时间 \(clockText)"
        if let batteryPercent {
            text += "，电量 \(batteryPercent)%"
            if charging { text += "，充电中" }
        }
        return text
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(clockText)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize()
                .accessibilityIdentifier("player.clock")
            if let batteryPercent {
                HStack(spacing: 3) {
                    PlayerBatteryGlyph(percent: batteryPercent, charging: charging)
                    Text("\(batteryPercent)%")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize()
                }
                .accessibilityIdentifier("player.battery")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(.white.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(statusLabel)
        .accessibilityIdentifier("player.systemStatus")
        .onAppear {
            previousBatteryMonitoring = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshClock()
            refreshBattery()
        }
        .onDisappear {
            UIDevice.current.isBatteryMonitoringEnabled = previousBatteryMonitoring
        }
        .task {
            while !Task.isCancelled {
                refreshClock()
                let seconds = Calendar.current.component(.second, from: Date())
                let waitSeconds = max(1, 60 - seconds)
                try? await Task.sleep(for: .seconds(waitSeconds))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            refreshClock()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            refreshBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            refreshBattery()
        }
    }

    private func refreshClock() {
        clockText = PlayerGestureRules.formatClock(Date())
    }

    private func refreshBattery() {
        let device = UIDevice.current
        batteryPercent = PlayerGestureRules.batteryPercent(from: device.batteryLevel)
        charging = device.batteryState == .charging || device.batteryState == .full
    }
}

private struct PlayerBatteryGlyph: View {
    let percent: Int
    let charging: Bool

    private var fillColor: Color {
        if charging { return Color(hex: 0x4ADE80) }
        if percent <= 20 { return Color(hex: 0xFF6B57) }
        return .white.opacity(0.92)
    }

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .stroke(.white.opacity(0.78), lineWidth: 1.1)
                    .frame(width: 18, height: 10.5)
                let fraction = CGFloat(min(max(percent, 0), 100)) / 100
                if fraction > 0 {
                    RoundedRectangle(cornerRadius: 1.2, style: .continuous)
                        .fill(fillColor)
                        .frame(width: max(1.5, 14 * fraction), height: 6.5)
                        .padding(.leading, 2)
                }
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(.black.opacity(0.85))
                        .frame(width: 18, height: 10.5)
                }
            }
            Capsule()
                .fill(.white.opacity(0.78))
                .frame(width: 1.5, height: 4.5)
        }
    }
}
