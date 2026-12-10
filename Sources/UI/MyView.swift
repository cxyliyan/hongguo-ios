// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct MyView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @ObservedObject private var updates = UpdateService.shared

    private var visibleHistory: [LibraryEntry] {
        library.visibleHistory(owner: account.historyOwner, cloud: account.history)
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640 || (geometry.size.width >= 600 && geometry.size.width > geometry.size.height)
            let bentoWidth = wide
                ? max(280, (geometry.size.width - 40 - 20) / 2)
                : max(280, geometry.size.width - 40)
            ScrollView {
                VStack(spacing: wide ? 16 : 18) {
                    TabHeader(title: "我的") {
                        NavigationLink { SettingsView() } label: { HeaderIcon(symbol: "gearshape") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("软件设置")
                            .accessibilityIdentifier("my.settings")
                    }
                    if wide {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(spacing: 16) {
                                accountCard
                                bentoSection(width: bentoWidth)
                            }
                            .frame(maxWidth: .infinity)
                            menuCard
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        accountCard
                        bentoSection(width: bentoWidth)
                        menuCard
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
        }
        .navigationTitle("我的")
        .appBackground(model.appearance)
        .tabRoot(model.appearance)
    }

    private var accountCard: some View {
        let signedIn = account.authenticated
        let displayName = signedIn
            ? (account.nickname.isEmpty ? "红果用户" : account.nickname)
            : (account.hasCredentials && !account.nickname.isEmpty ? account.nickname : "登录红果账号")
        let subtitle: String = {
            if signedIn {
                return account.progressUploadsEnabled ? "账号已连接 · 进度同步已开" : "账号已连接 · 进度上传已关闭"
            }
            if account.hasCredentials { return account.state }
            return "登录后同步收藏、历史与预约"
        }()

        return VStack(spacing: 0) {
            NavigationLink { AccountView() } label: {
                HStack(spacing: 14) {
                    AccountAvatar(url: account.avatarURL, size: 54) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(signedIn ? model.appearance.accent : model.appearance.muted)
                            .frame(width: 54, height: 54)
                            .background(model.appearance.soft, in: Circle())
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(displayName)
                            .font(.headline)
                            .foregroundStyle(model.appearance.ink)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if signedIn {
                                Circle().fill(Color.green).frame(width: 7, height: 7)
                            } else if account.hasCredentials {
                                Circle().fill(Color.orange).frame(width: 7, height: 7)
                            }
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(model.appearance.muted)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    Text(signedIn ? "我的账号" : (account.hasCredentials ? "管理" : "去登录"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(signedIn ? model.appearance.ink : model.appearance.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(signedIn ? model.appearance.background : model.appearance.soft, in: Capsule())
                }
                .padding(16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if signedIn {
                Divider().padding(.horizontal, 16)
                NavigationLink { AccountView(initialSection: 2) } label: {
                    HStack(spacing: 8) {
                        Label("我的预约", systemImage: "bell")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(model.appearance.ink)
                        Spacer()
                        if !account.reservations.isEmpty {
                            Text("\(account.reservations.count) 部")
                                .font(.caption)
                                .foregroundStyle(model.appearance.muted)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(model.appearance.muted)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func bentoSection(width: CGFloat) -> some View {
        let posterWidth = min((width - 12) * 0.54, 168)
        let cardHeight = max(210, posterWidth / 0.7)
        let history = visibleHistory

        return HStack(spacing: 12) {
            continueWatchingCard(latest: history.first)
                .frame(width: posterWidth, height: cardHeight)

            VStack(spacing: 12) {
                statTile(
                    title: "我的收藏",
                    count: model.visibleFavorites.count,
                    symbol: "star.fill",
                    tint: model.appearance.accent,
                    destination: FavoritesView()
                )
                statTile(
                    title: "观看历史",
                    count: history.count,
                    symbol: "clock.arrow.circlepath",
                    tint: .blue,
                    destination: PlayHistoryView()
                )
            }
            .frame(maxWidth: .infinity)
            .frame(height: cardHeight)
        }
    }

    @ViewBuilder
    private func continueWatchingCard(latest: LibraryEntry?) -> some View {
        if let latest {
            NavigationLink {
                DetailView(drama: latest.drama, resume: latest)
            } label: {
                ContinueWatchingSurface(entry: latest)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("my.continueWatching")
        } else {
            Button {
                model.tabSelection.index = 0
            } label: {
                ContinueWatchingSurface(entry: nil)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("my.continueWatching")
        }
    }

    private func statTile<Destination: View>(
        title: String,
        count: Int,
        symbol: String,
        tint: Color,
        destination: Destination
    ) -> some View {
        NavigationLink {
            destination
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image(systemName: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(model.appearance.muted)
                }
                Spacer(minLength: 8)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.appearance.ink)
                    .lineLimit(1)
                Text("\(count) 部")
                    .font(.caption)
                    .foregroundStyle(model.appearance.muted)
                    .monospacedDigit()
                    .padding(.top, 3)
            }
            .padding(15)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var menuCard: some View {
        VStack(spacing: 0) {
            NavigationLink {
                SettingsView()
            } label: {
                menuRow(
                    title: "软件设置",
                    subtitle: "外观 · 播放 · 账号 · 存储",
                    symbol: "gearshape.fill",
                    iconTint: model.appearance.accent,
                    showDot: false
                ) {
                    Text(model.theme.name)
                        .font(.caption)
                        .foregroundStyle(model.appearance.muted)
                }
            }
            .accessibilityIdentifier("my.settingsRow")

            Divider().padding(.leading, 62)

            NavigationLink {
                AboutView()
            } label: {
                menuRow(
                    title: "关于软件",
                    subtitle: aboutSubtitle,
                    symbol: "info.circle.fill",
                    iconTint: .blue,
                    showDot: updates.hasPendingUpdate
                ) {
                    aboutTrailingBadge
                }
            }
            .accessibilityIdentifier("my.about")
        }
        .background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
        .buttonStyle(.plain)
    }

    private var aboutSubtitle: String {
        if updates.phase == .downloading {
            let pct = Int((min(max(updates.progress, 0), 1) * 100).rounded())
            return "正在下载更新包 \(pct)%"
        }
        if updates.phase == .ready, let manifest = updates.manifest {
            return "v\(manifest.version) 已校验就绪 · 点此导出"
        }
        if updates.hasPendingUpdate, let manifest = updates.manifest {
            return "发现新版本 v\(manifest.version) · 版本与许可"
        }
        return "红果独立版 v\(appShortVersion) · 检查更新"
    }

    @ViewBuilder
    private var aboutTrailingBadge: some View {
        if updates.phase == .downloading {
            let pct = Int((min(max(updates.progress, 0), 1) * 100).rounded())
            Text("下载 \(pct)%")
                .font(.caption2.weight(.bold))
                .foregroundStyle(model.appearance.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(model.appearance.soft, in: Capsule())
        } else if updates.phase == .ready {
            Text("待导出")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.green)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.green.opacity(0.14), in: Capsule())
        } else if updates.hasPendingUpdate, let manifest = updates.manifest {
            Text("新版 \(manifest.version)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(model.appearance.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(model.appearance.soft, in: Capsule())
        } else {
            Text("v\(appShortVersion)")
                .font(.caption)
                .foregroundStyle(model.appearance.muted)
        }
    }

    private func menuRow<Trailing: View>(
        title: String,
        subtitle: String,
        symbol: String,
        iconTint: Color,
        showDot: Bool,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(iconTint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if showDot {
                    Circle()
                        .fill(model.appearance.accent)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(model.appearance.surface, lineWidth: 1.5))
                        .offset(x: 2, y: -2)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.appearance.ink)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(model.appearance.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)
            trailing()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.appearance.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .contentShape(Rectangle())
    }
}

private struct ContinueWatchingSurface: View {
    let entry: LibraryEntry?
    @EnvironmentObject private var model: AppModel

    private var progressFraction: Double? {
        guard let entry else { return nil }
        if entry.seriesCompleted { return 1 }
        if entry.episodeIndex > 0 && entry.drama.episodeCount > 0 {
            return min(1, max(0.04, Double(entry.episodeIndex) / Double(entry.drama.episodeCount)))
        }
        return nil
    }

    private var progressCaption: String {
        guard let entry else { return "去首页找部好剧" }
        if entry.seriesCompleted { return "全剧已看完" }
        if entry.episodeIndex > 0 && entry.drama.episodeCount > 0 {
            let percent = min(100, max(1, Int((Double(entry.episodeIndex) * 100.0 / Double(entry.drama.episodeCount)).rounded(.down))))
            return "第 \(entry.episodeIndex) 集 · 已看 \(percent)%"
        }
        return entry.progressLabel ?? "查看剧集"
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let entry {
                GeometryReader { proxy in
                    AsyncImage(url: URL(string: entry.drama.coverURL)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            LinearGradient(
                                colors: [Color(hex: 0xDDC3AF), Color(hex: 0x8E7062)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                }
            } else {
                model.appearance.soft
                    .overlay(alignment: .center) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(model.appearance.accent)
                            .padding(.bottom, 48)
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("继续观看")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(hex: 0xFFCEB6))
                Text(entry?.drama.title ?? "还没有观看记录")
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(progressCaption)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                if let fraction = progressFraction {
                    GeometryReader { bar in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.32))
                            Capsule().fill(Color(hex: 0xFF896D))
                                .frame(width: max(4, bar.size.width * fraction))
                        }
                    }
                    .frame(height: 3.5)
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 34)
            .padding(.bottom, 11)
            .background(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.68), location: 0.28),
                        .init(color: .black.opacity(0.92), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// 关于软件：品牌版本卡 + 检查更新与全能签源 / 启动查新 / 更新线路 + 开源许可。
struct AboutView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var updates = UpdateService.shared

    private var updateSubtitle: String {
        switch updates.phase {
        case .checking:
            return "正在检查新版本…"
        case .downloading:
            let pct = Int((min(max(updates.progress, 0), 1) * 100).rounded())
            return "正在下载并校验更新包 \(pct)%"
        case .ready:
            if let manifest = updates.manifest {
                return "v\(manifest.version) 已校验就绪，点此导出到全能签"
            }
            return "安装包已校验就绪，点此导出"
        case .available:
            if let manifest = updates.manifest {
                return "发现新版 v\(manifest.version)，点此查看与下载"
            }
            return "发现新版本"
        case .current:
            return "当前已是最新版本"
        case .unsupported, .failed:
            return updates.message
        case .idle:
            return "检查新版本与全能签软件源"
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image("BrandLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 60, height: 60)
                        .background(Color(hex: 0xFFF9F6), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("红果独立版")
                            .font(.title3.bold())
                        Text("iOS \(appVersionText)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }

            Section {
                NavigationLink {
                    UpdateView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.app.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(model.appearance.accent.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("检查更新与全能签源")
                                .font(.body.weight(.medium))
                            Text(updateSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        if updates.phase == .checking {
                            ProgressView().controlSize(.small)
                        } else if updates.phase == .downloading {
                            let pct = Int((min(max(updates.progress, 0), 1) * 100).rounded())
                            Text("\(pct)%")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(model.appearance.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(model.appearance.soft, in: Capsule())
                        } else if updates.phase == .ready {
                            Text("导出")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.green, in: Capsule())
                        } else if updates.hasPendingUpdate {
                            Text("NEW")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(model.appearance.accent, in: Capsule())
                        }
                    }
                    .padding(.vertical, 2)
                }
                .accessibilityIdentifier("about.updates")

                Toggle("启动时检查更新", isOn: $updates.checksOnLaunch)
                    .accessibilityIdentifier("about.launchCheck")

                Picker("更新线路", selection: $updates.route) {
                    ForEach(UpdateRoute.allCases) { route in
                        Text(route.title).tag(route)
                    }
                }
                .disabled(updates.busy)
                .accessibilityIdentifier("about.route")
            } header: {
                Text("版本更新")
            } footer: {
                Text("开启后每次启动静默检查新版本；自动线路依次尝试官方 GitHub、gh-proxy 和 ghfast。")
            }

            Section {
                Link(destination: URL(string: "https://github.com/OOIUa/hongguo-ios")!) {
                    HStack {
                        Text("开源项目与发布页")
                            .foregroundStyle(model.appearance.ink)
                        Spacer()
                        Text("OOIUa/hongguo-ios")
                            .font(.caption)
                            .foregroundStyle(model.appearance.muted)
                    }
                }
                Link(destination: URL(string: "https://github.com/OOIUa/hongguo-android")!) {
                    HStack {
                        Text("Android 原项目")
                            .foregroundStyle(model.appearance.ink)
                        Spacer()
                        Text("OOIUa/hongguo-android")
                            .font(.caption)
                            .foregroundStyle(model.appearance.muted)
                    }
                }
                LabeledContent("开源许可", value: "GPL-3.0-only")
            } header: {
                Text("开源与许可")
            } footer: {
                Text("本项目基于红果独立版 Android 移植，分发版本须保留开源许可与对应源码。仅支持前台观看，缓存可能被清理，不提供永久离线下载，未登录时的本地记录在卸载后移除。")
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground(model.appearance)
        .tint(model.appearance.accent)
        .navigationTitle("关于软件")
        .navigationBarTitleDisplayMode(.inline)
        .secondaryPage()
    }
}

private var appShortVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
}

private var appVersionText: String {
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    return "\(appShortVersion) (\(build))"
}
