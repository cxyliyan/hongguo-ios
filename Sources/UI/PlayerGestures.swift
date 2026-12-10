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

enum PlayerAdjustment {
    case brightness, volume

    var title: String { self == .brightness ? "亮度" : "音量" }
    var symbol: String { self == .brightness ? "sun.max" : "speaker.wave.2" }
    var identifier: String { self == .brightness ? "player.brightness" : "player.volume" }
}

struct PlayerSideControls: View {
    @Binding var adjustment: PlayerAdjustment?
    @Binding var locked: Bool
    let videoSize: CGSize
    let alwaysShow: Bool
    @State private var reveal = 0
    @State private var showUnlock = true

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let adjustment {
                    PlayerLevelSlider(kind: adjustment, alwaysShow: alwaysShow) { self.adjustment = nil }
                        .frame(width: 48, height: min(200, geometry.size.height * 0.64))
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: adjustment == .brightness ? .leading : .trailing)
                } else {
                    if !locked {
                        adjustmentButton(.brightness)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        adjustmentButton(.volume)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    if !locked || showUnlock || alwaysShow {
                        Button {
                            locked.toggle()
                            showUnlock = true
                        } label: {
                            PlayerSideIcon(symbol: locked ? "lock" : "lock.open")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(locked ? "解锁播放器" : "锁定播放器")
                        .accessibilityValue(locked ? "已锁定" : "未锁定")
                        .accessibilityIdentifier(locked ? "player.touchUnlock" : "player.touchLock")
                        .offset(y: -48)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, horizontalInset(in: geometry))
            .background {
                if locked {
                    Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                        .onTapGesture {
                            reveal += 1
                            showUnlock = true
                        }
                        .accessibilityHidden(true)
                }
            }
        }
        .task(id: "\(locked)-\(reveal)-\(alwaysShow)") {
            guard locked, !alwaysShow else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            showUnlock = false
        }
    }

    // Follow the edges of a letterboxed widescreen picture, staying within the safe area.
    private func horizontalInset(in geometry: GeometryProxy) -> CGFloat {
        guard videoSize.width > videoSize.height, videoSize.height > 0 else { return 12 }
        let screenHeight = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
        let pictureWidth = screenHeight * videoSize.width / videoSize.height
        return 12 + max(0, (geometry.size.width - pictureWidth) / 2)
    }

    private func adjustmentButton(_ kind: PlayerAdjustment) -> some View {
        Button { adjustment = kind } label: { PlayerSideIcon(symbol: kind.symbol) }
            .buttonStyle(.plain)
            .accessibilityLabel("调节" + kind.title)
            .accessibilityIdentifier(kind.identifier)
    }
}

private struct PlayerSideIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// Mount the system volume control while the custom slider is open so adjustments affect the active route.
@MainActor
private final class PlayerVolumeOutput: ObservableObject {
    let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 28))

    func setLevel(_ level: Double, finished: Bool) -> Double {
        guard let slider = view.subviews.compactMap({ $0 as? UISlider }).first, slider.isEnabled else {
            return Double(AVAudioSession.sharedInstance().outputVolume)
        }
        slider.setValue(Float(level), animated: false)
        slider.sendActions(for: .valueChanged)
        if finished { slider.sendActions(for: .touchUpInside) }
        return Double(slider.value)
    }
}

private struct PlayerVolumeBridge: UIViewRepresentable {
    let output: PlayerVolumeOutput
    func makeUIView(context: Context) -> MPVolumeView { output.view }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

private struct PlayerLevelSlider: View {
    let kind: PlayerAdjustment
    let alwaysShow: Bool
    let dismiss: () -> Void
    @StateObject private var volume = PlayerVolumeOutput()
    @State private var level = 0.0
    @GestureState private var dragging = false

    var body: some View {
        track
        .background {
            if kind == .volume {
                PlayerVolumeBridge(output: volume)
                    .frame(width: 120, height: 28).opacity(0.01)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.title)
        .accessibilityValue("\(Int((level * 100).rounded()))%")
        .accessibilityIdentifier(kind.identifier + ".slider")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setLevel(level + 0.05)
            case .decrement: setLevel(level - 0.05)
            @unknown default: break
            }
        }
        .accessibilityAction(.escape) { dismiss() }
        .onAppear {
            level = kind == .brightness ? SystemBrightnessController.currentLevel() : Double(AVAudioSession.sharedInstance().outputVolume)
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume).receive(on: RunLoop.main)) { value in
            if kind == .volume && !dragging { level = Double(value) }
        }
        .task(id: dragging || alwaysShow) {
            guard !dragging, !alwaysShow else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            dismiss()
        }
    }

    private var track: some View {
        GeometryReader { geometry in
            let height = max(1, geometry.size.height)
            PlayerLevelIndicator(kind: kind, level: level)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { setLevel(1 - Double($0.location.y / height), finished: false) }
                    .onEnded { setLevel(1 - Double($0.location.y / height)) })
        }
    }

    private func setLevel(_ value: Double, finished: Bool = true) {
        let next = min(1, max(0, value))
        level = kind == .brightness ? SystemBrightnessController.setLevel(next) : volume.setLevel(next, finished: finished)
    }
}

private struct PlayerLevelIndicator: View {
    let kind: PlayerAdjustment
    let level: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.4)
                Color.white.opacity(0.7).frame(height: geometry.size.height * CGFloat(level))
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                Image(systemName: kind.symbol)
                    .font(.system(size: 23, weight: .regular))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
            }
        }
    }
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
