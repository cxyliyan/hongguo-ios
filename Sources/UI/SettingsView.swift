// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

typealias ThemeSettingsView = AppearanceSettingsView

/// Bridges `CacheStorage` to iOS playback, image (`URLCache`) and unsigned-IPA update caches.
enum AppCacheStorage {
    /// Empty SQLite `Cache.db` metadata overhead observed right after `URLCache.shared.removeAllCachedResponses()`.
    private static var emptyImageCacheFloor: Int64 = 0

    private static func currentImageBytes() -> Int64 {
        let raw = Int64(max(0, URLCache.shared.currentDiskUsage))
        if raw < emptyImageCacheFloor { emptyImageCacheFloor = raw }
        return max(0, raw - emptyImageCacheFloor)
    }

    private static func clearImageCache() async {
        URLCache.shared.removeAllCachedResponses()
        try? await Task.sleep(nanoseconds: 120_000_000)
        let residual = Int64(max(0, URLCache.shared.currentDiskUsage))
        // Keep the baseline strictly bounded so real cached responses are never hidden.
        emptyImageCacheFloor = min(residual, 512 * 1024)
    }

    static func measure() async -> CacheSnapshot {
        await CacheStorage.measure(
            measureMedia: { await MediaPreparer.shared.cacheSize() },
            measureImage: { currentImageBytes() },
            updatesDirectory: UpdateService.cacheDirectory
        )
    }

    static func clear(_ category: CacheCategory, allowUpdatesCleanup: Bool) async throws -> CacheSnapshot {
        let snapshot = try await CacheStorage.clear(
            category,
            allowUpdatesCleanup: allowUpdatesCleanup,
            clearMedia: { try await MediaPreparer.shared.clearCache() },
            clearImage: { await clearImageCache() },
            updatesDirectory: UpdateService.cacheDirectory,
            measureMedia: { await MediaPreparer.shared.cacheSize() },
            measureImage: { currentImageBytes() }
        )
        if category == .updates && allowUpdatesCleanup {
            await MainActor.run { UpdateService.shared.discardFile() }
        }
        return snapshot
    }

    static func clearAll(allowUpdatesCleanup: Bool) async throws -> CacheSnapshot {
        let snapshot = try await CacheStorage.clearAll(
            allowUpdatesCleanup: allowUpdatesCleanup,
            clearMedia: { try await MediaPreparer.shared.clearCache() },
            clearImage: { await clearImageCache() },
            updatesDirectory: UpdateService.cacheDirectory,
            measureMedia: { await MediaPreparer.shared.cacheSize() },
            measureImage: { currentImageBytes() }
        )
        if allowUpdatesCleanup {
            await MainActor.run { UpdateService.shared.discardFile() }
        }
        return snapshot
    }
}

/// 软件设置主入口：外观设置 / 播放设置 / 账号设置 / 存储设置。
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AccountService.shared
    @State private var cacheBytes: Int64?

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    AppearanceSettingsView()
                } label: {
                    SettingsHubRow(
                        title: "外观设置",
                        subtitle: "主题样式与外观模式",
                        status: model.theme.name,
                        symbol: "paintpalette.fill",
                        tint: model.appearance.accent
                    )
                }
                .accessibilityIdentifier("settings.appearance")

                NavigationLink {
                    PlaybackSettingsView()
                } label: {
                    SettingsHubRow(
                        title: "播放设置",
                        subtitle: "连播、画中画、画质、倍速、弹幕与手势",
                        status: PlaybackSpeed.label(model.speed),
                        symbol: "play.fill",
                        tint: .blue
                    )
                }
                .accessibilityIdentifier("settings.playback")

                NavigationLink {
                    AccountSettingsView()
                } label: {
                    SettingsHubRow(
                        title: "账号设置",
                        subtitle: "登录状态、观看进度同步与云端管理",
                        status: account.statusPill,
                        symbol: "person.crop.circle.fill",
                        tint: .indigo
                    )
                }
                .accessibilityIdentifier("settings.account")

                NavigationLink {
                    StorageSettingsView()
                } label: {
                    SettingsHubRow(
                        title: "存储设置",
                        subtitle: "查看缓存占用与清理缓存",
                        status: cacheBytes.map(CacheStorage.formatBytes) ?? "计算中…",
                        symbol: "internaldrive.fill",
                        tint: .green
                    )
                }
                .accessibilityIdentifier("settings.storage")
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground(model.appearance)
        .tint(model.appearance.accent)
        .navigationTitle("软件设置")
        .navigationBarTitleDisplayMode(.inline)
        .secondaryPage()
        .task { await refreshCacheSize() }
        .onAppear { Task { await refreshCacheSize() } }
    }

    private func refreshCacheSize() async {
        cacheBytes = await AppCacheStorage.measure().totalBytes
    }
}

private struct SettingsHubRow: View {
    let title: String
    let subtitle: String
    let status: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(status)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}

/// 外观设置：主题样式预览选择 + 外观模式（跟随系统 / 浅色 / 深色）。
struct AppearanceSettingsView: View {
    @EnvironmentObject private var model: AppModel

    private var appearanceModeBinding: Binding<AppearanceMode> {
        Binding(get: { model.currentMode }, set: { model.appearanceMode = $0 })
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    ForEach(AppTheme.allCases) { theme in
                        Button {
                            model.theme = theme
                        } label: {
                            ThemeOptionTile(theme: theme, selected: model.theme == theme, dark: model.isDark)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(theme.name)主题")
                        .accessibilityAddTraits(model.theme == theme ? .isSelected : [])
                        .accessibilityIdentifier("theme.option.\(theme.rawValue)")
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("主题样式")
            } footer: {
                Text(model.theme.subtitle)
            }

            Section {
                Picker("外观模式", selection: appearanceModeBinding) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.name).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("appearance.mode")
            } header: {
                Text("外观模式")
            } footer: {
                Text("三套主题都有浅色和深色。选择“跟随系统”后，会随系统自动切换。沉浸暗场的刷剧画面始终保持深色。")
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground(model.appearance)
        .tint(model.appearance.accent)
        .navigationTitle("外观设置")
        .navigationBarTitleDisplayMode(.inline)
        .secondaryPage()
    }
}

/// Miniature 9:16 home screen preview drawn in each theme's own palette.
private struct ThemeOptionTile: View {
    let theme: AppTheme
    let selected: Bool
    let dark: Bool
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 8) {
            ThemeMiniatureArtwork(theme: theme, dark: dark)
                .aspectRatio(9 / 16, contentMode: .fit)
                .frame(maxWidth: 112)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(selected ? model.appearance.accent : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1)
                )

            HStack(spacing: 4) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(selected ? model.appearance.accent : .secondary)
                Text(theme.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(selected ? model.appearance.ink : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

private struct ThemeMiniatureArtwork: View {
    let theme: AppTheme
    let dark: Bool
    private var palette: ThemeColors { theme.colors(dark: dark) }
    private static let tones: [Color] = [
        Color(hex: 0x7B3B2C), Color(hex: 0x8A4F62), Color(hex: 0x5B4636),
        Color(hex: 0x3E4A61), Color(hex: 0x2F5D50), Color(hex: 0x7A5C2E), Color(hex: 0x4B3F6B),
    ]

    var body: some View {
        ZStack {
            palette.background
            switch theme {
            case .immersive:
                Self.tones[0]
                LinearGradient(
                    colors: [.clear, .black.opacity(0.84)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                VStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle().fill(.white.opacity(0.85)).frame(width: 7, height: 7)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, 5)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(.white).frame(width: 36, height: 4)
                    Capsule().fill(.white.opacity(0.6)).frame(width: 24, height: 3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.leading, 6)
                .padding(.bottom, 16)
                Rectangle()
                    .fill(palette.background)
                    .frame(height: 11)
                    .frame(maxHeight: .infinity, alignment: .bottom)

            case .warm:
                VStack(spacing: 4) {
                    Capsule().fill(palette.soft).frame(height: 7)
                    RoundedRectangle(cornerRadius: 4).fill(Self.tones[5]).frame(height: 24)
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 3) {
                            ForEach(0..<3, id: \.self) { col in
                                RoundedRectangle(cornerRadius: 2.5)
                                    .fill(Self.tones[(row * 3 + col) % Self.tones.count])
                                    .aspectRatio(0.72, contentMode: .fit)
                            }
                        }
                    }
                    Spacer(minLength: 2)
                    miniTabBar
                }
                .padding(5)

            case .cards:
                VStack(spacing: 4) {
                    Capsule().fill(palette.surface).frame(height: 7)
                    VStack(alignment: .leading, spacing: 2.5) {
                        Capsule().fill(palette.accent).frame(maxWidth: .infinity).scaleEffect(x: 0.68, anchor: .leading).frame(height: 3)
                        Capsule().fill(palette.muted.opacity(0.35)).frame(maxWidth: .infinity).scaleEffect(x: 0.85, anchor: .leading).frame(height: 3)
                        Capsule().fill(palette.muted.opacity(0.35)).frame(maxWidth: .infinity).scaleEffect(x: 0.58, anchor: .leading).frame(height: 3)
                    }
                    .padding(4)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 4))
                    HStack(spacing: 3) {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 3).fill(Self.tones[5])
                            RoundedRectangle(cornerRadius: 3).fill(Self.tones[2]).frame(height: 24)
                        }
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 3).fill(Self.tones[1]).frame(height: 24)
                            RoundedRectangle(cornerRadius: 3).fill(Self.tones[6])
                        }
                    }
                    miniTabBar
                }
                .padding(5)
            }
        }
    }

    private var miniTabBar: some View {
        HStack {
            ForEach(0..<4, id: \.self) { index in
                Spacer(minLength: 0)
                Capsule()
                    .fill(index == 0 ? palette.accent : palette.muted.opacity(0.35))
                    .frame(width: 6, height: 3)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 9)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 3))
    }
}

/// Used by the first-launch theme welcome sheet in `HongguoApp`.
struct ThemePreview: View {
    let theme: AppTheme
    let selected: Bool
    @EnvironmentObject private var model: AppModel
    private var colors: ThemeColors { theme.colors(dark: model.isDark) }

    var body: some View {
        HStack(spacing: 16) {
            ThemeMiniatureArtwork(theme: theme, dark: model.isDark)
                .frame(width: 52, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(colors.muted.opacity(0.2), lineWidth: 1)
                )
            VStack(alignment: .leading, spacing: 6) {
                Text(theme.name).font(.headline).foregroundStyle(colors.ink)
                Text(theme.subtitle).font(.caption).foregroundStyle(colors.muted)
            }
            Spacer(minLength: 0)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? colors.accent : colors.muted.opacity(0.4))
        }
        .padding(14)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .stroke(selected ? colors.accent : colors.muted.opacity(0.12), lineWidth: selected ? 2 : 1)
        )
    }
}

/// 播放设置：自动连播、预加载、画中画、默认清晰度、默认倍速、默认开启官方弹幕。
struct PlaybackSettingsView: View {
    @AppStorage("videoCacheLimitMB") private var cacheLimitMB = 512
    @EnvironmentObject private var model: AppModel

    private var danmakuEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.danmaku.enabled },
            set: { enabled in
                var next = model.danmaku
                next.enabled = enabled
                model.setDanmaku(next)
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("自动连播下一集", isOn: $model.autoNext)
                    .accessibilityIdentifier("settings.autoNext")
                Toggle("离开应用时自动进入画中画", isOn: $model.automaticPictureInPicture)
                    .accessibilityIdentifier("settings.autoPiP")
                Toggle("后台播放（息屏听剧）", isOn: $model.backgroundPlayback)
                    .accessibilityIdentifier("settings.backgroundPlayback")
                Toggle("竖屏默认隐藏状态栏", isOn: $model.portraitHideStatusBar)
                    .accessibilityIdentifier("settings.portraitHideStatusBar")
            } header: {
                Text("播放行为")
            } footer: {
                Text("开启后台播放后，切出应用或锁屏时可继续播放音频并支持锁屏控制。开启竖屏默认隐藏状态栏后，竖屏播放自动隐藏顶部时间与电量栏；也可随时双指放大进入竖屏沉浸、双指捏合退出。")
            }

            Section {
                Toggle("智能预加载", isOn: $model.preloadNext)
                    .accessibilityIdentifier("settings.preloadNext")
                if model.preloadNext {
                    Picker("预加载集数", selection: $model.preloadCount) {
                        ForEach([1, 2, 3, 5], id: \.self) { count in
                            Text("\(count) 集").tag(count)
                        }
                    }
                    .accessibilityIdentifier("settings.preloadCount")
                }
                Picker("视频缓存上限", selection: $cacheLimitMB) {
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                }
                .onChange(of: cacheLimitMB) { megabytes in
                    Task { await ProgressiveCache.shared.setLimit(megabytes * 1024 * 1024) }
                }
            } header: {
                Text("视频缓存")
            } footer: {
                if model.preloadNext {
                    Text("Wi-Fi 和蜂窝网络使用相同的预加载集数，会消耗移动数据。")
                }
            }

            Section {
                Picker("默认播放清晰度", selection: $model.playbackQuality) {
                    ForEach(PlaybackQuality.options, id: \.self) { quality in
                        Text(PlaybackQuality.label(quality)).tag(quality)
                    }
                }
                .accessibilityIdentifier("settings.quality")

                Picker("默认播放倍速", selection: $model.speed) {
                    ForEach(PlaybackSpeed.options, id: \.self) { speed in
                        Text(PlaybackSpeed.label(speed)).tag(speed)
                    }
                }
                .accessibilityIdentifier("settings.speed")
            } header: {
                Text("画质与倍速")
            } footer: {
                Text("默认清晰度为自动，本集无所选档位时自动匹配最接近画质。长按播放画面可临时 2× 加速，当前倍速高于 2× 时保持当前倍速。")
            }

            Section {
                Toggle("默认开启官方弹幕", isOn: danmakuEnabledBinding)
                    .accessibilityIdentifier("settings.danmaku")
            } header: {
                Text("弹幕")
            } footer: {
                Text("播放页仍可随时微调显示区域、字号、透明度、速度与密度。")
            }

            Section {
                Picker("左侧上下滑动", selection: $model.playerGestures.leftVertical) {
                    ForEach(LandscapeVerticalGesture.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .accessibilityIdentifier("settings.gesture.left")

                Picker("右侧上下滑动", selection: $model.playerGestures.rightVertical) {
                    ForEach(LandscapeVerticalGesture.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .accessibilityIdentifier("settings.gesture.right")

                Picker("横向左右滑动", selection: $model.playerGestures.horizontal) {
                    ForEach(LandscapeHorizontalGesture.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .accessibilityIdentifier("settings.gesture.horizontal")
            } header: {
                Text("横屏手势设置")
            } footer: {
                Text("左右两侧可分别设置。选择「切换剧集」后，在该侧上滑播放下一集，下滑播放上一集。竖屏始终支持上下滑切集。长按可临时加速，长按后左右拖动可调节进度。")
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground(model.appearance)
        .tint(model.appearance.accent)
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
        .secondaryPage()
    }
}

/// 账号设置：账号状态概览、同步此后观看进度开关、进度上报状态与手动刷新、登录/导入与退出管理。
struct AccountSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @State private var showImport = false
    @State private var showLogout = false
    @State private var openHistory = false
    @State private var accountSectionTarget: AccountSectionRoute?

    private struct AccountSectionRoute: Hashable, Identifiable {
        let section: Int
        var id: Int { section }
    }

    private var visibleHistoryCount: Int {
        library.visibleHistory(owner: account.historyOwner, cloud: account.history).count
    }

    private var statusDotColor: Color? {
        if account.authenticated { return .green }
        if account.hasCredentials { return .orange }
        return nil
    }

    private var displayTitle: String {
        if account.authenticated {
            return account.nickname.isEmpty ? "红果用户" : account.nickname
        }
        if account.hasCredentials {
            return account.nickname.isEmpty ? "已保存账号" : account.nickname
        }
        return "未登录红果账号"
    }

    private var displaySubtitle: String {
        if account.authenticated {
            return account.profileID.isEmpty ? "账号已连接" : "红果号 \(account.profileID) · 账号已连接"
        }
        if account.hasCredentials {
            return account.state
        }
        return "登录后同步收藏与观看历史"
    }

    private var syncToggleFooter: String {
        if account.authenticated {
            return account.progressUploadsEnabled
                ? "已开启：此后实际播放的剧集与进度将自动同步至红果账号。"
                : "默认关闭：开启后仅同步此后实际播放的进度，不上传本机旧记录。"
        }
        if account.hasCredentials {
            return "重新验证并连接云账号后，可管理观看进度同步。"
        }
        return "登录红果账号后可开启，开启后不会上传本机旧记录。"
    }

    private var uploadStatusSubtitle: String {
        if !account.authenticated {
            return "未连接云账号，播放进度仅保存在当前设备"
        }
        if account.pendingProgressCount > 0 {
            return "还有 \(account.pendingProgressCount) 条观看进度待确认上报"
        }
        if let lastSyncAt = account.lastSyncAt {
            return "最近云端同步：\(Self.formatSyncTime(lastSyncAt))"
        }
        if account.progressUploadsEnabled {
            return "等待新的播放记录触发自动上报"
        }
        return "已暂停上报，本机观看记录不受影响"
    }

    var body: some View {
        Form {
            if let message = account.message {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message)
                            .font(.subheadline)
                        Button("知道了") {
                            account.clearMessage()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("账号状态") {
                NavigationLink {
                    AccountView()
                } label: {
                    HStack(spacing: 12) {
                        AccountAvatar(url: account.avatarURL, size: 46) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 42))
                                .foregroundStyle(account.authenticated ? model.appearance.accent : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(displayTitle)
                                .font(.headline)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                if let dotColor = statusDotColor {
                                    Circle()
                                        .fill(dotColor)
                                        .frame(width: 7, height: 7)
                                }
                                Text(displaySubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)

                        Text(account.authenticated ? "我的账号" : (account.hasCredentials ? "管理" : "去登录"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(account.authenticated ? .secondary : model.appearance.accent)
                    }
                    .padding(.vertical, 4)
                }

                if account.authenticated {
                    HStack(spacing: 0) {
                        quickStatButton(value: visibleHistoryCount, label: "观看历史") {
                            openHistory = true
                        }
                        quickStatButton(value: model.visibleFavorites.count, label: "收藏", emphasized: true) {
                            accountSectionTarget = AccountSectionRoute(section: 0)
                        }
                        quickStatButton(value: account.likes.count, label: "点赞") {
                            accountSectionTarget = AccountSectionRoute(section: 3)
                        }
                        quickStatButton(value: account.reservations.count, label: "预约") {
                            accountSectionTarget = AccountSectionRoute(section: 2)
                        }
                    }
                    .padding(.vertical, 4)
                } else if account.hasCredentials {
                    Button {
                        Task { await account.verify() }
                    } label: {
                        HStack {
                            Label(account.busy ? "正在验证账号…" : "重新验证已保存账号", systemImage: "checkmark.shield")
                            Spacer()
                            if account.busy { ProgressView() }
                        }
                    }
                    .disabled(account.busy)
                }
            }

            Section {
                Toggle("同步此后观看进度", isOn: $account.progressUploadsEnabled)
                    .disabled(!account.authenticated || account.busy)
                    .accessibilityIdentifier("settings.account.sync")

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("进度上报状态")
                            .font(.body)
                        Text(uploadStatusSubtitle)
                            .font(.caption)
                            .foregroundStyle(account.authenticated && account.pendingProgressCount > 0 ? Color.orange : .secondary)
                    }
                    Spacer(minLength: 8)
                    if account.authenticated && account.progressUploadsEnabled && account.pendingProgressCount > 0 && !account.busy {
                        Button("立即上报") {
                            account.flushPendingUploads()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("settings.account.flush")
                    } else {
                        Text(account.authenticated ? (account.progressUploadsEnabled ? "自动上报" : "已关闭") : "仅本机")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(account.authenticated && account.progressUploadsEnabled ? Color.green : .secondary)
                    }
                }
                .padding(.vertical, 2)

                let canRefresh = (account.authenticated || account.hasCredentials) && !account.busy
                Button {
                    Task {
                        if account.authenticated {
                            await account.refresh()
                        } else {
                            await account.verify()
                        }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text((!account.authenticated && account.hasCredentials) ? "重新验证并刷新账号" : "刷新账号数据")
                            Text(account.busy ? "正在与红果云端同步数据…" : (account.authenticated ? "更新观看历史、收藏、点赞和预约" : (account.hasCredentials ? "恢复网络后可重新验证并刷新数据" : "登录红果账号后可手动刷新")))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if account.busy {
                            ProgressView()
                        } else {
                            Text("刷新")
                                .font(.subheadline)
                                .foregroundStyle(canRefresh ? model.appearance.accent : .secondary)
                        }
                    }
                }
                .disabled(!canRefresh)
                .accessibilityIdentifier("settings.account.refresh")
            } header: {
                Text("同步与数据")
            } footer: {
                Text(syncToggleFooter)
            }

            Section {
                NavigationLink {
                    AccountView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.authenticated ? "我的账号" : "登录与连接方式")
                        Text(account.authenticated ? "查看账号的收藏、点赞和预约" : "支持手机验证码、官网与扫码登录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    showImport = true
                } label: {
                    Label("导入本人的登录态", systemImage: "key.horizontal")
                }
                .disabled(account.busy)

                if account.authenticated || account.hasCredentials {
                    Button(role: .destructive) {
                        showLogout = true
                    } label: {
                        Label("退出红果账号", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .disabled(account.busy)
                    .accessibilityIdentifier("settings.account.logout")
                }
            } header: {
                Text("账号管理")
            } footer: {
                Text("观看历史与收藏会在登录后自动合并展示。开启同步后，只上传此后的观看进度。账号凭据经加密保存在本机，退出不会删除未登录时的记录。")
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground(model.appearance)
        .tint(model.appearance.accent)
        .navigationTitle("账号设置")
        .navigationBarTitleDisplayMode(.inline)
        .secondaryPage()
        .navigationDestination(isPresented: $openHistory) {
            PlayHistoryView()
        }
        .navigationDestination(forItem: $accountSectionTarget) { route in
            AccountView(initialSection: route.section)
        }
        .sheet(isPresented: $showImport) {
            CookieImportSheet { cookie, source, device, install in
                showImport = false
                Task { await account.importCookie(cookie, source: source, deviceID: device, installID: install) }
            }
        }
        .alert("退出红果账号？", isPresented: $showLogout) {
            Button("退出", role: .destructive) { account.logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后将清理本机加密账号缓存并停止同步，未登录时的本地记录会继续保留。")
        }
    }

    private func quickStatButton(value: Int, label: String, emphasized: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text("\(value)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(emphasized ? model.appearance.accent : model.appearance.ink)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }

    private static let syncDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static func formatSyncTime(_ date: Date) -> String {
        syncDateFormatter.string(from: date)
    }
}

/// 存储设置：实时展示视频播放缓存 / 封面图片缓存 / 更新安装包占用，支持单项清理与一键清理全部缓存。
struct StorageSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var updates = UpdateService.shared
    @State private var snapshot = CacheSnapshot()
    @State private var loading = true
    @State private var clearing = false
    @State private var feedback: String?
    @State private var errorMessage: String?

    private var isDownloadingUpdate: Bool {
        updates.phase == .downloading
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前缓存占用")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(loading ? "计算中…" : CacheStorage.formatBytes(snapshot.totalBytes))
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .accessibilityIdentifier("storage.total")
                        }
                        Spacer()
                        Text(snapshot.totalBytes > 0 ? "均可安全清理" : "空间整洁")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                    }

                    StorageBreakdownBar(snapshot: snapshot, mediaTint: model.appearance.accent)

                    HStack(spacing: 14) {
                        CacheLegendDot(label: "视频", size: CacheStorage.formatBytes(snapshot.mediaBytes), color: model.appearance.accent)
                        CacheLegendDot(label: "图片", size: CacheStorage.formatBytes(snapshot.imageBytes), color: .blue)
                        CacheLegendDot(label: "安装包", size: CacheStorage.formatBytes(snapshot.updatesBytes), color: .green)
                    }

                    let canClearAll = !loading && !clearing && snapshot.totalBytes > 0
                    Button {
                        clearAll()
                    } label: {
                        HStack(spacing: 6) {
                            if clearing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "trash")
                            }
                            Text(clearAllLabel(canClearAll: canClearAll))
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.appearance.accent)
                    .disabled(!canClearAll)
                    .accessibilityIdentifier("storage.clearAll")

                    if let feedback {
                        Label(feedback, systemImage: "checkmark.shield.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("storage.feedback")
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("缓存概览")
            }

            Section {
                CacheCategoryRow(
                    title: "视频播放缓存",
                    subtitle: "剧集分段缓冲与预加载文件",
                    bytes: snapshot.mediaBytes,
                    dotColor: model.appearance.accent,
                    enabled: !loading && !clearing && snapshot.mediaBytes > 0,
                    identifier: "storage.clearMedia"
                ) {
                    clearSingle(.media, label: "视频播放缓存")
                }

                CacheCategoryRow(
                    title: "封面图片缓存",
                    subtitle: "首页、榜单与收藏剧集封面",
                    bytes: snapshot.imageBytes,
                    dotColor: .blue,
                    enabled: !loading && !clearing && snapshot.imageBytes > 0,
                    identifier: "storage.clearImage"
                ) {
                    clearSingle(.image, label: "封面图片缓存")
                }

                CacheCategoryRow(
                    title: "更新安装包",
                    subtitle: isDownloadingUpdate ? "正在下载更新包，暂不可清理" : "已下载待导出或残留的 IPA",
                    bytes: snapshot.updatesBytes,
                    dotColor: .green,
                    enabled: !loading && !clearing && !isDownloadingUpdate && snapshot.updatesBytes > 0,
                    identifier: "storage.clearUpdates"
                ) {
                    clearSingle(.updates, label: "更新安装包")
                }
            } header: {
                Text("分类清理")
            } footer: {
                Text("清理缓存仅删除临时播放、图片与安装包文件，不会移除登录状态、收藏与观看记录。")
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground(model.appearance)
        .tint(model.appearance.accent)
        .navigationTitle("存储设置")
        .navigationBarTitleDisplayMode(.inline)
        .secondaryPage()
        .task { await measure() }
    }

    private func clearAllLabel(canClearAll: Bool) -> String {
        if clearing { return "正在清理缓存…" }
        if canClearAll { return "一键清理全部缓存（\(CacheStorage.formatBytes(snapshot.totalBytes))）" }
        return "缓存已清空"
    }

    private func measure() async {
        snapshot = await AppCacheStorage.measure()
        loading = false
    }

    private func clearSingle(_ category: CacheCategory, label: String) {
        guard !clearing else { return }
        if category == .updates && isDownloadingUpdate {
            feedback = "更新包正在下载中，暂不可清理"
            return
        }
        let before = snapshot.bytes(for: category)
        guard before > 0 else { return }
        clearing = true
        errorMessage = nil
        Task {
            do {
                let updated = try await AppCacheStorage.clear(category, allowUpdatesCleanup: !isDownloadingUpdate)
                let freed = max(0, before - updated.bytes(for: category))
                snapshot = updated
                feedback = "已清理\(label)（释放 \(CacheStorage.formatBytes(freed > 0 ? freed : before))）"
            } catch {
                errorMessage = friendlyError(error)
                snapshot = await AppCacheStorage.measure()
            }
            clearing = false
        }
    }

    private func clearAll() {
        guard !clearing, snapshot.totalBytes > 0 else { return }
        let before = snapshot.totalBytes
        let allowUpdates = !isDownloadingUpdate
        clearing = true
        errorMessage = nil
        Task {
            do {
                let updated = try await AppCacheStorage.clearAll(allowUpdatesCleanup: allowUpdates)
                let freed = max(0, before - updated.totalBytes)
                snapshot = updated
                feedback = allowUpdates
                    ? "已清理全部缓存（释放 \(CacheStorage.formatBytes(freed))）"
                    : "已清理视频与图片缓存，正在下载的更新包已跳过"
            } catch {
                errorMessage = friendlyError(error)
                snapshot = await AppCacheStorage.measure()
            }
            clearing = false
        }
    }
}

private struct StorageBreakdownBar: View {
    let snapshot: CacheSnapshot
    let mediaTint: Color

    var body: some View {
        GeometryReader { geometry in
            let segments = activeSegments
            let width = max(0, geometry.size.width)
            let gap: CGFloat = segments.count > 1 ? 2 : 0
            let available = max(0, width - gap * CGFloat(max(0, segments.count - 1)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.16))
                if !segments.isEmpty {
                    let weights = normalizedWeights(for: segments)
                    HStack(spacing: gap) {
                        ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                            Rectangle()
                                .fill(segment.color)
                                .frame(width: available * weights[index])
                        }
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    private var activeSegments: [(bytes: Int64, color: Color)] {
        var result: [(Int64, Color)] = []
        if snapshot.mediaBytes > 0 { result.append((snapshot.mediaBytes, mediaTint)) }
        if snapshot.imageBytes > 0 { result.append((snapshot.imageBytes, .blue)) }
        if snapshot.updatesBytes > 0 { result.append((snapshot.updatesBytes, .green)) }
        return result
    }

    private func normalizedWeights(for segments: [(bytes: Int64, color: Color)]) -> [CGFloat] {
        let total = Double(max(1, snapshot.totalBytes))
        let raw = segments.map { max(0.03, Double($0.bytes) / total) }
        let sum = raw.reduce(0, +)
        return raw.map { CGFloat($0 / max(0.001, sum)) }
    }
}

private struct CacheLegendDot: View {
    let label: String
    let size: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text("\(label) \(size)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

private struct CacheCategoryRow: View {
    let title: String
    let subtitle: String
    let bytes: Int64
    let dotColor: Color
    let enabled: Bool
    let identifier: String
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(CacheStorage.formatBytes(bytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(bytes > 0 ? "清理" : "已清", action: onClear)
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!enabled)
                .accessibilityIdentifier(identifier)
        }
        .padding(.vertical, 2)
    }
}
