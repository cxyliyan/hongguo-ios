import SwiftUI
import AVFoundation
import UIKit

struct PlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @ObservedObject private var model: AppModel
    @StateObject private var session: PlayerSession
    @ObservedObject private var sleepTimer: SleepTimerController
    @StateObject private var surface = PlayerSurface()
    @State private var episodesVisible = false
    @State private var seasons: [RelatedWork] = []
    @State private var seriesFailed = false
    @State private var seriesAttempt = 0
    @State private var pendingSeason: (detail: DramaDetail, index: Int)?
    @State private var speedsVisible = false
    @State private var danmakuVisible = false
    @State private var commentsVisible = false
    @State private var moreVisible = false
    @State private var moreSubview: PlayerMoreSubview = .main
    /// 短剧详情 over the player; the episode waits paused underneath and goes on when the sheet closes.
    @State private var detailVisible = false
    @State private var resumeAfterDetail = false
    // Page drag: the current picture follows the finger and the neighbouring episode number slides in.
    @State private var pageHeight: CGFloat = 1
    @State private var playerInsets = EdgeInsets()
    @State private var dragOffset: CGFloat = 0
    @State private var dragging = false
    @State private var sliding = false
    @State private var slideTarget: Int?
    @State private var slideCompletionTask: Task<Void, Never>?
    /// 清屏 hides player controls while the picture remains interactive.
    @State private var cleanScreen = false
    /// 竖屏沉浸: hides top status bar in portrait (pinch-out to enter, pinch-in to exit); stays active across episode swipes.
    @State private var portraitImmersive: Bool
    @State private var landscape = false
    @State private var touchLocked = false
    @State private var loadingAllowedFor: PlayerLoadingPhase?
    @State private var longWaitFor: PlayerLoadingPhase?
    /// Where the progress was when a hold-then-drag began; set while that drag moves the progress.
    @State private var seekDragStart: Double?
    /// Set when the episode changed under a hold-then-drag; the rest of that gesture moves nothing.
    @State private var seekDragAbandoned = false
    @State private var adjustment: PlayerAdjustment?
    /// Holding for 2× hides the same elements, for as long as the hold lasts.
    private var chromeHidden: Bool { touchLocked || cleanScreen || session.holding || adjustment != nil }
    private var playerPanelOpen: Bool { episodesVisible || speedsVisible || danmakuVisible || commentsVisible || detailVisible || moreVisible }
    private var checkPausedHistory: Bool {
        scenePhase == .active && account.authenticated && session.rendered && !session.isPlaying &&
            !session.buffering && !session.preparing && session.error == nil
    }
    private var loadingPhase: PlayerLoadingPhase { PlayerLoadingPhase(ticket: session.playID, waiting: session.preparing || session.buffering || (!session.rendered && session.player != nil)) }
    /// Just under a picture wider than tall, as in the official app.
    private var fullScreenOffered: Bool {
        !landscape && !chromeHidden && session.rendered && session.error == nil && !dragging && !sliding && !surface.pipActive
            && session.videoSize.width > session.videoSize.height
    }

    private let requestID: UUID

    init(request: PlaybackRequest, model: AppModel) {
        requestID = request.id
        self.model = model
        let created = PlayerSession(request: request, app: model)
        _session = StateObject(wrappedValue: created)
        _sleepTimer = ObservedObject(wrappedValue: created.sleepTimer)
        _portraitImmersive = State(initialValue: model.portraitHideStatusBar)
    }

    var body: some View {
        GeometryReader { geometry in
            let drawerHeight = commentsVisible ? EpisodeCommentsPanel.height(in: geometry.size.height) : 0
            let stageHeight = max(1, geometry.size.height - drawerHeight)
            VStack(spacing: 0) {
                playbackStage(in: geometry)
                    .frame(height: stageHeight)
                if commentsVisible {
                    commentsPanel
                        .frame(height: drawerHeight)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(1)
                }
            }
            .background {
                // Keep the same player layer and expand it to the full screen whenever the drawer is closed.
                GeometryReader { full in
                    let videoHeight = commentsVisible ? min(full.size.height, stageHeight + geometry.safeAreaInsets.top) : full.size.height
                    pages(height: videoHeight)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .onAppear { updatePlaybackBounds(full.size) }
                        .onChange(of: full.size, perform: updatePlaybackBounds)
                }.background(.black).ignoresSafeArea().allowsHitTesting(false)
            }
            .onAppear { playerInsets = geometry.safeAreaInsets }
            .onChange(of: geometry.safeAreaInsets) { insets in playerInsets = insets }
        }
        .preferredColorScheme(.dark)
            .statusBarHidden(landscape || portraitImmersive)
            .persistentSystemOverlays(landscape && chromeHidden ? .hidden : .automatic)
            .sheet(isPresented: $episodesVisible, onDismiss: playPendingSeason) { episodeSheet }
            .task(id: seriesAttempt, priority: .utility) { await loadSeasons() }
            .sheet(isPresented: $speedsVisible) { speedSheet }
            .sheet(isPresented: $danmakuVisible) { danmakuSheet }
            .sheet(isPresented: $moreVisible) { moreSheet }
            .sheet(isPresented: $detailVisible, onDismiss: detailClosed) { detailSheet }
            .task {
                surface.bind(session)
                surface.closedInBackground = {
                    if !model.backgroundPlayback { session.suspend() }
                }
                session.onSlide = { target in slide(to: target) }; session.start()
            }
            .onDisappear {
                slideCompletionTask?.cancel()
                slideCompletionTask = nil
                session.stop()
                surface.unbind()
                InterfaceOrientationLock.lock(InterfaceOrientationLock.free, rotate: false)
            }
            .task(id: checkPausedHistory) {
                guard checkPausedHistory else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    account.requestSync([.history], minimumAge: 8)
                }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    surface.setVideoLayerAttached(true)
                    return
                }
                guard phase == .background else { return }
                adjustment = nil
                session.flushPlaybackProgress()
                AccountService.shared.finishUploadsInBackground()
                guard !surface.pipActive, !surface.pipStarting else { return }
                if model.backgroundPlayback {
                    // Keep audio playing in background by detaching the video layer while offscreen.
                    surface.setVideoLayerAttached(false)
                    return
                }
                if !model.automaticPictureInPicture {
                    session.suspend()
                    return
                }
                // Give AVKit time to start automatic PiP before pausing background playback.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(700))
                    if UIApplication.shared.applicationState == .background, !surface.pipActive, !surface.pipStarting, !model.backgroundPlayback { session.suspend() }
                }
            }
            .onChange(of: landscape) { _ in touchLocked = false; cleanScreen = false; adjustment = nil; dragCancelled() }
            .onChange(of: touchLocked) { _ in cleanScreen = false; session.endHold(); adjustment = nil }
            .task(id: loadingPhase) { [phase = loadingPhase] in
                loadingAllowedFor = nil
                longWaitFor = nil
                guard phase.waiting else { return }
                do {
                    try await Task.sleep(for: .milliseconds(800))
                    loadingAllowedFor = phase
                    try await Task.sleep(for: .milliseconds(2200))
                    longWaitFor = phase
                } catch { return }
            }
            // An episode that changes mid-drag (autoplay at the end of a 2× hold, for example) ends that drag. The
            // gesture view's own cancellation can arrive during a view update, where its state change is dropped.
            .onChange(of: session.index) { _ in if seekDragStart != nil { seekDragCancelled(); seekDragAbandoned = true } }
            // In full screen the controls step aside after a few seconds of playback.
            .task(id: autoHideKey) {
                guard landscape, !touchLocked, !cleanScreen, !voiceOver, !switchControl, session.isPlaying, !session.scrubbing, adjustment == nil, !playerPanelOpen else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { cleanScreen = true }
            }
            .onChange(of: episodesVisible) { shown in if shown { session.endHold(); adjustment = nil } }
            .onChange(of: speedsVisible) { shown in if shown { session.endHold(); adjustment = nil } }
            .onChange(of: danmakuVisible) { shown in if shown { session.endHold(); adjustment = nil } }
            .onChange(of: moreVisible) { shown in if shown { session.endHold(); adjustment = nil } }
            .onChange(of: detailVisible) { shown in if shown { session.endHold(); adjustment = nil } }
            .onChange(of: surface.pipActive) { active in if active { adjustment = nil } }
            .onChange(of: session.app.preloadCount) { _ in session.preferencesChanged() }
            .onChange(of: session.app.preloadNext) { _ in session.preferencesChanged() }
            .onChange(of: session.app.autoNext) { _ in session.preferencesChanged() }
            .onChange(of: session.app.backgroundPlayback) { _ in session.preferencesChanged() }
            .onChange(of: account.message) { text in
                if let text, !text.isEmpty {
                    session.showNotice(text)
                    account.clearMessage()
                }
            }
            // Anything the viewer has to act on brings the controls back: an error, the end of the last episode, a pause they did not ask for.
            .onChange(of: session.error) { error in if error != nil { cleanScreen = false; adjustment = nil } }
            .onChange(of: session.endMessage) { message in if message != nil { cleanScreen = false } }
            .onChange(of: session.isPlaying) { playing in
                if !playing, !session.buffering, !session.preparing, session.rendered, !dragging, !sliding { cleanScreen = false }
            }
    }

    private func playbackStage(in geometry: GeometryProxy) -> some View {
        ZStack {
            if commentsVisible {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: landscape ? 2 : 1) { session.toggle() }
                    .accessibilityElement().accessibilityAddTraits(.isButton)
                    .accessibilityLabel(session.isPlaying ? "暂停播放" : "继续播放")
                    .accessibilityAction { session.toggle() }
                    .accessibilityIdentifier("player.commentVideo")
                if session.rendered, !session.isPlaying, session.error == nil {
                    pausedPlayControl(size: 50)
                }
            } else {
                playbackControls(in: geometry)
            }
        }.foregroundStyle(.white)
    }

    private func playbackControls(in geometry: GeometryProxy) -> some View {
        ZStack {
            videoGestures
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .allowsHitTesting(!touchLocked)
                .accessibilityHidden(touchLocked)
                .zIndex(1)
            if let start = seekDragStart, session.duration > 0 {
                SeekDragBadge(target: session.previewPosition, duration: session.duration, delta: session.previewPosition - start)
                    .allowsHitTesting(false).transition(.opacity).zIndex(1.7)
            } else if !landscape, session.scrubbing, session.duration > 0 {
                HStack(spacing: 4) {
                    Text(timeLabel(session.previewPosition)).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                    Text("/ \(timeLabel(session.duration))").font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 138)
                .allowsHitTesting(false).transition(.opacity).zIndex(1.7)
            }
            // 长按加速：控制栏淡出后，顶部中央提示加速进行中；开始拖动时由 SeekDragBadge 接管。
            if session.holding {
                HoldSpeedBadge(speed: session.holdSpeed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 8)
                    .allowsHitTesting(false).transition(.opacity).zIndex(2.5)
            } else if let notice = session.qualityNotice {
                Text(notice).font(.caption.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.68), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 8)
                    .allowsHitTesting(false).transition(.opacity).zIndex(2.5)
                    .accessibilityIdentifier("player.qualityNotice")
            }
            if fullScreenOffered {
                GeometryReader { full in
                    let pictureHeight = min(full.size.height, full.size.width * session.videoSize.height / session.videoSize.width)
                    Button(action: enterFullScreen) {
                        Label("全屏观看", systemImage: "rotate.right").font(.footnote.weight(.medium))
                            .padding(.horizontal, 13).padding(.vertical, 8).background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityIdentifier("player.fullScreen")
                    .position(x: full.size.width / 2, y: (full.size.height + pictureHeight) / 2 + 30)
                }.ignoresSafeArea().zIndex(1.5).transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.52), .clear], startPoint: .top, endPoint: .bottom).frame(height: 128).frame(maxHeight: .infinity, alignment: .top).ignoresSafeArea().opacity(chromeHidden ? 0 : 1).allowsHitTesting(false)
            LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom).frame(height: landscape ? min(geometry.size.height * 0.45, 280) : 220).frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea().opacity(chromeHidden ? 0 : 1).allowsHitTesting(false)
            VStack(spacing: 0) {
                chrome { topBar }
                    .padding(.horizontal, landscape ? 20 : 14)
                    .padding(.top, 6)
                Spacer(minLength: 10)
                if dragging || sliding || adjustment != nil { EmptyView() }
                else if let error = session.error { errorPanel(error) }
                else if loadingPhase.waiting {
                    if loadingAllowedFor == loadingPhase {
                        VStack(spacing: 8) {
                            ProgressView().tint(.white)
                            if longWaitFor == loadingPhase { Text("正在缓冲…").font(.footnote) }
                        }
                        .allowsHitTesting(false)
                    }
                }
                else if chromeHidden { EmptyView() }
                else if !session.isPlaying && session.player != nil {
                    pausedPlayControl(size: 64)
                    if let resume = session.cloudResume {
                        Button {
                            session.load(index: resume.index, startAt: resume.position)
                        } label: {
                            Label("续看云端第 \(session.detail.episodes[resume.index].index) 集 · \(timeLabel(resume.position))",
                                  systemImage: "icloud")
                                .font(.footnote.weight(.medium)).padding(.horizontal, 14).frame(minHeight: 44)
                                .background(.black.opacity(0.65), in: Capsule())
                        }
                        .buttonStyle(.plain).padding(.top, 8)
                        .accessibilityIdentifier("player.cloudResume")
                    }
                }
                Spacer(minLength: 10)
                if let end = session.endMessage { chrome { Text(end).font(.caption).foregroundStyle(.white.opacity(0.82)).padding(.bottom, 10) } }
                chrome {
                    if landscape {
                        landscapeBottomBar(compact: geometry.size.height < 420)
                            .padding(.horizontal, 20)
                    } else {
                        portraitBottomBar
                    }
                }
            }.zIndex(2)
                .allowsHitTesting(!sliding && !touchLocked).accessibilityHidden(touchLocked)
            if landscape {
                if !surface.pipActive && (touchLocked || adjustment != nil || !chromeHidden) {
                    PlayerSideControls(adjustment: $adjustment, locked: $touchLocked,
                                       videoSize: session.videoSize, alwaysShow: voiceOver || switchControl)
                        .allowsHitTesting(!dragging && !sliding)
                        .zIndex(3)
                }
            } else {
                chrome { playerActions }
                    .padding(.trailing, 12)
                    .padding(.bottom, 114)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .allowsHitTesting(!sliding && !touchLocked)
                    .accessibilityHidden(touchLocked)
                    .zIndex(2.2)
            }
        }
        .animation(.easeOut(duration: 0.18), value: chromeHidden)
    }

    @ViewBuilder
    private func pausedPlayControl(size: CGFloat) -> some View {
        if landscape {
            Button(action: session.toggle) {
                RoundedPlayIcon(size: size).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("继续播放")
            .accessibilityIdentifier("player.resume")
        } else {
            RoundedPlayIcon(size: size).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func updatePlaybackBounds(_ size: CGSize) {
        pageHeight = max(size.height, 1)
        landscape = size.width > size.height
    }

    private var videoGestures: some View {
        VideoGestureView(
            enabled: !touchLocked && !sliding && !playerPanelOpen && (!session.scrubbing || seekDragStart != nil),
            landscape: landscape,
            canSeekHorizontally: landscape && model.landscapeHorizontalGesture == .seek
                && session.player != nil && session.rendered && session.duration > 0 && session.error == nil,
            tap: videoTapped,
            doubleTap: { if session.player != nil { session.toggle() } },
            holdBegan: { seekDragAbandoned = false; session.beginHold() },
            holdEnded: session.endHold,
            dragChanged: dragChanged,
            dragEnded: dragEnded,
            dragCancelled: dragCancelled,
            seekBegan: { seekDragAbandoned = false; seekDragChanged(0) },
            seekChanged: seekDragChanged,
            seekEnded: seekDragEnded,
            seekCancelled: seekDragCancelled,
            pinched: { expand in
                guard !landscape else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expand {
                        let entering = !portraitImmersive || !cleanScreen
                        portraitImmersive = true
                        cleanScreen = true
                        if entering { session.showNotice("已进入竖屏沉浸，双指捏合退出") }
                    } else {
                        let wasImmersive = portraitImmersive
                        portraitImmersive = false
                        cleanScreen = false
                        if wasImmersive { session.showNotice("已退出竖屏沉浸") }
                    }
                }
            }
        )
        .accessibilityElement().accessibilityLabel("视频画面")
        .accessibilityValue(session.isPlaying ? "播放中" : (session.rendered ? "已暂停" : "加载中"))
        .accessibilityHint(videoGestureHint).accessibilityAddTraits(.isButton)
        .accessibilityAction { session.toggle() }
        .accessibilityAction(named: cleanScreen ? "退出清屏" : "清屏播放") { cleanScreen.toggle() }
        .accessibilityAction(named: "下一集") { session.next() }
        .accessibilityAction(named: "上一集") { session.previous() }
    }

    private func videoTapped() {
        if landscape {
            if adjustment != nil { adjustment = nil }
            else { cleanScreen.toggle() }
        } else if session.player != nil {
            session.toggle()
        }
    }

    // Hold until 2×, then drag sideways to move the progress: the 2× ends, the time shows in the middle and the jump
    // happens on release. Direct landscape seeks share the same preview and commit on release.
    private func seekDragChanged(_ fraction: CGFloat) {
        guard !seekDragAbandoned else { return }
        if seekDragStart == nil {
            let start = session.position
            guard session.beginDragSeek() else { return }
            seekDragStart = start
        }
        guard let start = seekDragStart else { return }
        session.previewPosition = PlayerSession.dragSeekTarget(start: start, duration: session.duration, fraction: Double(fraction))
    }

    private func seekDragEnded(_ fraction: CGFloat) {
        seekDragAbandoned = false
        guard let start = seekDragStart else { return }
        session.previewPosition = PlayerSession.dragSeekTarget(start: start, duration: session.duration, fraction: Double(fraction))
        seekDragStart = nil
        session.endDragSeek(from: start, commit: true)
    }

    private func seekDragCancelled() {
        if seekDragStart == nil, seekDragAbandoned { seekDragAbandoned = false }
        guard let start = seekDragStart else { return }
        seekDragStart = nil
        session.endDragSeek(from: start, commit: false)
    }

    private func openDetail() {
        resumeAfterDetail = session.isPlaying
        if session.isPlaying { session.pause() }
        detailVisible = true
    }

    private func detailClosed() {
        // Playing an episode from the detail page replaces this player, so nothing resumes behind the new one.
        if resumeAfterDetail, !session.isPlaying, session.app.playback?.id == requestID { session.toggle() }
        resumeAfterDetail = false
    }

    private func openComments() {
        guard !dragging, !sliding, !playerPanelOpen else { return }
        session.endHold()
        adjustment = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            commentsVisible = true
        }
    }

    private func closeComments() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            commentsVisible = false
        }
    }

    private var videoGestureHint: String {
        let action = session.isPlaying ? "暂停" : "继续播放"
        return "双击可" + action + "，也可使用辅助功能操作切集"
    }

    private var autoHideKey: String { "\(landscape)-\(cleanScreen)-\(session.isPlaying)-\(session.scrubbing)-\(adjustment != nil)-\(playerPanelOpen)-\(touchLocked)-\(voiceOver || switchControl)" }

    /// 全屏观看 holds landscape; leaving it holds portrait until the player closes, even with the phone held sideways.
    private func enterFullScreen() { InterfaceOrientationLock.lock(.landscape, rotate: true) }
    private var manuallyFullScreen: Bool { landscape && InterfaceOrientationLock.mask == .landscape }
    private func exitFullScreen() { InterfaceOrientationLock.lock(.portrait, rotate: true) }

    /// Controls fade out with the screen and stop taking touches and VoiceOver focus.
    private func chrome(@ViewBuilder content: () -> some View) -> some View {
        content().opacity(chromeHidden ? 0 : 1).allowsHitTesting(!chromeHidden).accessibilityHidden(chromeHidden)
    }

    // MARK: Episode paging

    /// The episode whose page fills most of the screen, so labels change half-way through a drag like a pager.
    private var visibleEpisode: Episode {
        let episodes = session.detail.episodes
        if dragOffset <= -pageHeight / 2 { return episodes[min(slideTarget ?? session.index + 1, episodes.count - 1)] }
        if dragOffset >= pageHeight / 2 { return episodes[max(slideTarget ?? session.index - 1, 0)] }
        return session.episode
    }

    private func pages(height: CGFloat) -> some View {
        let count = session.detail.episodes.count
        let above = slideTarget.flatMap { $0 < session.index ? $0 : nil } ?? session.index - 1
        let below = slideTarget.flatMap { $0 > session.index ? $0 : nil } ?? session.index + 1
        return ZStack {
            if above >= 0 { neighbourPage(above).offset(y: dragOffset - height) }
            currentPage(height: height).offset(y: dragOffset)
            if below < count { neighbourPage(below).offset(y: dragOffset + height) }
        }.frame(maxWidth: .infinity).frame(height: height).clipped()
    }

    private func currentPage(height: CGFloat) -> some View {
        ZStack {
            Color.black
            PlayerSurfaceView(surface: surface)
            // 弹幕在画面之上、手势层之下：开关和设置都不影响单击、双击与长按手势。
            // 带子从顶部开始（竖屏让出顶栏和底部控制，横屏保留窄顶距），底部信息区不受影响。
            if model.danmaku.enabled, !surface.pipActive, session.duration > 0 {
                let headerPad: CGFloat = landscape ? 5 : max(80, playerInsets.top + 48)
                let footerPad: CGFloat = landscape || commentsVisible ? 0 : max(116, playerInsets.bottom + 98)
                let usableHeight = max(0, height - headerPad - footerPad)
                let band = usableHeight * CGFloat(DanmakuPrefs.coverageFraction(model.danmaku.coverage))
                let slack = CGFloat(18 * DanmakuPrefs.fontScale(model.danmaku.font)) * 0.8
                if band > 0 {
                    DanmakuOverlay(seriesID: session.detail.drama.id, episodeID: session.episode.id,
                        durationSeconds: session.duration, player: session.player,
                        settings: model.danmaku, bandHeight: band)
                        .frame(maxWidth: .infinity)
                        .frame(height: min(band + slack, usableHeight))
                        .padding(.top, headerPad)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            // Fade the picture in once its first frame is on screen; keep the last frame visible during seamless transitions.
            Color.black.opacity((session.rendered || session.seamlessTransition) ? 0 : 1)
                .animation(session.rendered ? Animation.easeOut(duration: 0.24) : nil, value: session.rendered)
            if !session.rendered && !session.seamlessTransition && (dragging || sliding) { EpisodePlaceholder(number: session.episode.index, title: session.detail.drama.title) }
            if surface.pipActive {
                VStack(spacing: 10) { Image(systemName: "pip").font(.system(size: 34)); Text("正在小窗播放").font(.subheadline) }.foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private func neighbourPage(_ index: Int) -> some View {
        ZStack { Color.black; EpisodePlaceholder(number: session.detail.episodes[index].index, title: session.detail.drama.title) }
    }

    private func dragChanged(_ translation: CGFloat) {
        guard !sliding, !touchLocked, !playerPanelOpen, !surface.pipActive else { return }
        if !dragging {
            adjustment = nil
            dragging = true
            session.holdForGesture()
        }
        let atFirst = session.index == 0 && translation > 0
        let atLast = session.index + 1 >= session.detail.episodes.count && translation < 0
        dragOffset = atFirst || atLast ? translation * 0.28 : translation
    }

    private func dragEnded(_ translation: CGFloat, _ velocity: CGFloat) {
        guard dragging else { return }
        dragging = false
        let direction = PlayerGestureRules.episodeDirection(translation: translation, velocity: velocity, height: pageHeight)
        let target = session.index + direction
        if direction != 0, session.detail.episodes.indices.contains(target) { commitSlide(to: target); return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { dragOffset = 0 }
        if scenePhase == .active { session.releaseGesture() }
        if direction == 1 { session.next() } else if direction == -1 { session.previous() }
    }

    private func dragCancelled() {
        guard dragging else { return }
        dragging = false
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { dragOffset = 0 }
        if scenePhase == .active { session.releaseGesture() }
    }

    /// Autoplay, buttons and the episode sheet slide the same way a swipe does. Touches are off until the slide ends.
    private func slide(to target: Int) {
        guard !sliding, !dragging, target != session.index, session.detail.episodes.indices.contains(target) else { return }
        // Keep playback in the same region while comments are open or the video is in full screen or PiP.
        if landscape || surface.pipActive || commentsVisible { session.load(index: target, startAt: 0); return }
        session.holdForGesture()
        commitSlide(to: target)
    }

    private func commitSlide(to target: Int) {
        let destination = target > session.index ? -pageHeight : pageHeight
        let duration = reduceMotion ? 0 : 0.24
        let animation = Animation.easeInOut(duration: duration)
        sliding = true
        slideTarget = target
        if #available(iOS 17, *) {
            withAnimation(animation) { dragOffset = destination } completion: {
                finishSlide(to: target)
            }
        } else {
            withAnimation(animation) { dragOffset = destination }
            // The animation completion overload starts with iOS 17. Keep the same slide duration on iOS 16.
            slideCompletionTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                slideCompletionTask = nil
                finishSlide(to: target)
            }
        }
    }

    private func finishSlide(to target: Int) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            session.load(index: target, startAt: 0)
            dragOffset = 0
            slideTarget = nil
            sliding = false
        }
        if (scenePhase != .active || UIApplication.shared.applicationState == .background) && !model.backgroundPlayback {
            session.suspend()
        }
    }

    @ViewBuilder
    private var topBar: some View {
        if landscape {
            landscapeTopBar
        } else {
            portraitTopBar
        }
    }

    private var portraitTopBar: some View {
        HStack(alignment: .center, spacing: 6) {
            Button { session.stop(); dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("关闭播放器")

            Text("第 \(visibleEpisode.index) 集")
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.6), radius: 4, y: 1)

            if let sleepBadge = sleepTimer.badgeText {
                Button {
                    moreSubview = .timer
                    moreVisible = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "moon.zzz.fill").font(.system(size: 10))
                        Text(sleepBadge).font(.caption2.weight(.semibold).monospacedDigit())
                    }
                    .foregroundStyle(Color(hex: 0xF08058))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .overlay(Capsule().stroke(Color(hex: 0xF08058).opacity(0.42), lineWidth: 1))
                }
                .accessibilityLabel("定时关闭：\(sleepBadge)")
                .accessibilityIdentifier("player.sleepTimerBadge")
            }

            Spacer(minLength: 8)

            if model.backgroundPlayback {
                Button {
                    moreSubview = .main
                    moreVisible = true
                } label: {
                    Image(systemName: "headphones")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xF08058))
                        .frame(width: 32, height: 32)
                        .background(Color(hex: 0xF08058).opacity(0.20), in: Circle())
                        .overlay(Circle().stroke(Color(hex: 0xF08058).opacity(0.42), lineWidth: 1))
                }
                .accessibilityLabel("后台播放已开启")
                .accessibilityIdentifier("player.backgroundBadge")
            }

            Button {
                moreSubview = .main
                moreVisible = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多设置")
            .accessibilityIdentifier("player.more")
        }
        .buttonStyle(.plain)
    }

    private var landscapeTopBar: some View {
        HStack(alignment: .center, spacing: 13) {
            Button { if manuallyFullScreen { exitFullScreen() } else { session.stop(); dismiss() } } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 40, height: 44).background(.black.opacity(0.18), in: Circle()) }.accessibilityLabel(manuallyFullScreen ? "退出全屏" : "关闭播放器")
            Button(action: openDetail) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 3) { Text(session.detail.drama.title).font(.subheadline.weight(.semibold)).lineLimit(1); Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.6)) }
                    Text("第 \(visibleEpisode.index) 集 / 共 \(session.detail.episodes.count) 集").font(.caption).foregroundStyle(.white.opacity(0.7))
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.accessibilityLabel("\(session.detail.drama.title)，第 \(visibleEpisode.index) 集").accessibilityHint("打开短剧详情").accessibilityIdentifier("player.dramaTitle")
            PlayerSystemStatusView()
            Menu {
                Picker("清晰度", selection: Binding(get: { model.playbackQuality }, set: { session.setQuality($0) })) {
                    ForEach(PlaybackQuality.options, id: \.self) { quality in
                        Text(PlaybackQuality.label(quality)).tag(quality)
                    }
                }
            } label: {
                Text(PlaybackQuality.label(model.playbackQuality))
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10).frame(minHeight: 32)
                    .background(.black.opacity(0.24), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("清晰度")
            .accessibilityValue(PlaybackQuality.label(model.playbackQuality))
            .accessibilityIdentifier("player.quality")
            if surface.pipPossible {
                Button { if surface.pipActive { surface.stopPictureInPicture() } else { surface.startPictureInPicture() } } label: { Image(systemName: surface.pipActive ? "pip.exit" : "pip.enter").font(.title3).frame(width: 40, height: 44) }.accessibilityLabel(surface.pipActive ? "退出小窗" : "小窗播放").accessibilityIdentifier("player.pip")
            }
            Button {
                moreSubview = .main
                moreVisible = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多设置")
            .accessibilityIdentifier("player.more")
        }.buttonStyle(.plain)
    }

    private var playerActions: some View {
        let favorited = model.isFavorite(session.detail.drama)
        let favoriteBusy = model.isFavoriteBusy(session.detail.drama)
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 7))
        return layout {
            Button { model.toggleFavorite(session.detail.drama) } label: {
                VStack(spacing: 3) {
                    if favoriteBusy {
                        ProgressView().tint(.white).frame(height: 28)
                    } else {
                        Image(systemName: favorited ? "star.fill" : "star")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(favorited ? .yellow : .white)
                            .frame(height: 28)
                    }
                    if !landscape { Text(favorited ? "已收藏" : "收藏").font(.caption2.weight(.medium)) }
                }.frame(width: landscape ? 44 : 52, height: landscape ? 44 : 48).contentShape(Rectangle())
            }
            .disabled(favoriteBusy)
            .accessibilityLabel(favorited ? "取消收藏" : "收藏")
            .accessibilityIdentifier("player.favorite")

            Button(action: openComments) {
                VStack(spacing: 3) {
                    Image(systemName: "bubble.left").font(.system(size: 24, weight: .semibold)).frame(height: 28)
                    if !landscape { Text("评论").font(.caption2.weight(.medium)) }
                }.frame(width: landscape ? 44 : 52, height: landscape ? 44 : 48).contentShape(Rectangle())
            }
            .accessibilityLabel("本集评论")
            .accessibilityIdentifier("player.episodeComments")
        }
        .shadow(color: .black.opacity(0.65), radius: 4, y: 1)
        .buttonStyle(.plain)
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 16) { Image(systemName: "exclamationmark.circle").font(.largeTitle); Text(message).font(.subheadline).multilineTextAlignment(.center).lineLimit(5); HStack(spacing: 15) { Button("重试", action: session.retry).buttonStyle(.borderedProminent).tint(Color(hex: 0xC94426)); Button("选择其他集") { episodesVisible = true }.buttonStyle(.bordered) } }.padding(25).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
    }

    private var portraitBottomBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Left-aligned drama title opening detail sheet; trailing inset clears the right floating rail.
            Button(action: openDetail) {
                HStack(spacing: 4) {
                    Text(session.detail.drama.title)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 16)
            .padding(.trailing, 72)
            .accessibilityLabel("\(session.detail.drama.title)，第 \(visibleEpisode.index) 集")
            .accessibilityHint("打开短剧详情")
            .accessibilityIdentifier("player.dramaTitle")

            ThinPortraitSeekBar(
                value: session.scrubbing ? session.previewPosition : session.position,
                duration: session.duration,
                enabled: session.duration > 0 && session.error == nil,
                onScrubChanged: { next in
                    if !session.scrubbing { session.setSeeking(true) }
                    session.previewPosition = next
                },
                onScrubEnded: { next in
                    session.previewPosition = next
                    if session.scrubbing { session.setSeeking(false) }
                }
            )
            .padding(.horizontal, 16)

            // Signature Hongguo Plan B bottom strip: Episode picker pill + quick Danmaku toggle + quick Speed picker.
            HStack(spacing: 8) {
                Button { episodesVisible = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(hex: 0xF08058))
                        episodeButtonTitle
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityIdentifier("player.episodes")

                Button {
                    var next = model.danmaku
                    next.enabled.toggle()
                    session.app.setDanmaku(next)
                } label: {
                    HStack(spacing: 4) {
                        DanmakuGlyph(enabled: model.danmaku.enabled, tint: model.danmaku.enabled ? Color(hex: 0xF08058) : .white.opacity(0.55))
                            .frame(width: 18, height: 18)
                        Text("弹")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(model.danmaku.enabled ? Color(hex: 0xF08058) : .white.opacity(0.55))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 38)
                    .background(model.danmaku.enabled ? Color(hex: 0xF08058).opacity(0.20) : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(model.danmaku.enabled ? Color(hex: 0xF08058).opacity(0.38) : .clear, lineWidth: 1))
                }
                .accessibilityLabel(model.danmaku.enabled ? "关闭弹幕" : "开启弹幕")
                .accessibilityIdentifier("player.danmaku")

                Menu {
                    Picker("播放倍速", selection: Binding(get: { model.speed }, set: { session.setSpeed($0) })) {
                        ForEach(PlaybackSpeed.options, id: \.self) { speed in
                            Text(PlaybackSpeed.label(speed)).tag(speed)
                        }
                    }
                } label: {
                    Text(PlaybackSpeed.label(model.speed))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(minWidth: 48, minHeight: 38)
                        .padding(.horizontal, 8)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityLabel("播放倍速")
                .accessibilityValue(PlaybackSpeed.label(model.speed))
                .accessibilityIdentifier("player.speed")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .background(Color(hex: 0x0E0E11).opacity(0.95).ignoresSafeArea(edges: .bottom))
        }
    }

    private func landscapeBottomBar(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 13) {
            HStack(spacing: 10) {
                Text(timeLabel(session.scrubbing ? session.previewPosition : session.position)).font(.caption.monospacedDigit()).frame(minWidth: 36)
                Slider(value: Binding(get: { session.scrubbing ? session.previewPosition : session.position }, set: { session.previewPosition = $0 }), in: 0...max(session.duration, 1), onEditingChanged: session.setSeeking).tint(Color(hex: 0xF08058)).disabled(session.duration <= 0).accessibilityLabel("播放进度")
                Text(timeLabel(session.duration)).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6)).frame(minWidth: 36)
            }
            HStack(spacing: 8) {
                Button(action: session.toggle) { Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").frame(width: 38, height: 44).contentShape(Rectangle()) }.disabled(session.player == nil).accessibilityLabel(session.isPlaying ? "暂停" : "播放")
                playerActions
                Spacer(minLength: 0)
                DanmakuControl(enabled: model.danmaku.enabled,
                    onToggle: { var next = model.danmaku; next.enabled.toggle(); session.app.setDanmaku(next) },
                    onSettings: { danmakuVisible = true })
                Button { speedsVisible = true } label: { Text(PlaybackSpeed.label(model.speed)).font(.subheadline.weight(.semibold)).frame(minWidth: 52, minHeight: 44).contentShape(Rectangle()) }.accessibilityLabel("播放倍速").accessibilityValue(PlaybackSpeed.label(model.speed)).accessibilityIdentifier("player.speed")
                Button { episodesVisible = true } label: { Label("选集", systemImage: "square.grid.2x2").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle()) }.accessibilityIdentifier("player.episodes")
                Button(action: exitFullScreen) { Image(systemName: "arrow.down.right.and.arrow.up.left").frame(width: 40, height: 44).contentShape(Rectangle()) }.accessibilityLabel("退出全屏").accessibilityIdentifier("player.exitFullScreen")
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var episodeButtonTitle: some View {
        let count = session.detail.episodes.count
        if seasons.isEmpty {
            Text("选集 · 共 \(count) 集")
        } else {
            ViewThatFits(in: .horizontal) {
                Text("选集 · 全系列 \(seasons.count) 季 · 本季 \(count) 集").fixedSize()
                Text("选集 · \(seasons.count) 季 · 本季 \(count) 集").fixedSize()
                Text("选集 · \(seasons.count) 季")
            }
        }
    }

    private func loadSeasons() async {
        seriesFailed = false
        let drama = session.detail.drama
        do {
            let works = try await DramaAPI.shared.related(id: drama.id)
            guard !Task.isCancelled else { return }
            seasons = RelatedWorks.seasons(for: drama, among: works)
        } catch {
            if !Task.isCancelled { seriesFailed = true }
        }
    }

    private var episodeSheet: some View {
        PlayerEpisodePicker(current: session.detail, playingIndex: session.index, seasons: seasons,
                            seriesFailed: seriesFailed, retrySeries: { seriesAttempt += 1 }) { detail, index in
            guard episodesVisible, detail.episodes.indices.contains(index) else { return }
            if detail.drama.id != session.detail.drama.id {
                pendingSeason = (detail, index)
            } else if index != session.index {
                session.go(to: index)
            } else if session.error != nil {
                session.retry()
            }
            episodesVisible = false
        }
        .presentationDetents([seasons.isEmpty ? .medium : .fraction(0.64), .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func playPendingSeason() {
        guard let pending = pendingSeason else { return }
        pendingSeason = nil
        guard model.playback?.id == requestID else { return }
        // Let the sheet dismiss before replacing the full-screen player and its preload queue.
        session.stop()
        model.play(pending.detail, index: pending.index, recordsLocalHistory: true)
    }

    private var commentsPanel: some View {
        let episode = session.episode
        return EpisodeCommentsPanel(seriesID: session.detail.drama.id, episodeID: episode.id,
                                    episodeNumber: episode.index, onClose: closeComments)
            .id(episode.id)
            .environmentObject(model)
            .environmentObject(library)
    }

    /// The same page the library and home open, themed like them rather than like the dark player.
    private var detailSheet: some View {
        NavigationStack {
            DetailView(drama: session.detail.drama)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { detailVisible = false } } }
        }.environment(\.colorScheme, session.app.isDark ? .dark : .light).preferredColorScheme(session.app.isDark ? .dark : .light)
        .presentationDragIndicator(.visible)
    }

    private var speedSheet: some View {
        NavigationStack { List { ForEach(PlaybackSpeed.options, id: \.self) { speed in Button { session.setSpeed(speed); speedsVisible = false } label: { HStack { Text(PlaybackSpeed.label(speed)); Spacer(); if model.speed == speed { Image(systemName: "checkmark").foregroundStyle(Color(hex: 0xF08058)) } }.foregroundStyle(.white).frame(minHeight: 28) } } }.navigationTitle("播放倍速").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { speedsVisible = false } } } }.presentationDetents([.height(580), .large]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
    }

    private var moreSheet: some View {
        PlayerMoreSheet(
            model: model,
            session: session,
            sleepTimer: sleepTimer,
            pipPossible: surface.pipPossible,
            pipActive: surface.pipActive,
            portraitImmersive: !landscape && portraitImmersive,
            isPortrait: !landscape,
            subview: $moreSubview,
            onTogglePiP: {
                if surface.pipActive { surface.stopPictureInPicture() }
                else { surface.startPictureInPicture() }
            },
            onCleanScreen: {
                if landscape {
                    cleanScreen = true
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if portraitImmersive {
                            portraitImmersive = false
                            cleanScreen = false
                            session.showNotice("已退出竖屏沉浸")
                        } else {
                            portraitImmersive = true
                            cleanScreen = true
                            session.showNotice("已进入竖屏沉浸，双指捏合退出")
                        }
                    }
                }
            },
            onDismiss: { moreVisible = false }
        )
        .presentationDetents([.height(moreSubview == .timer ? 500 : 410), .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private var danmakuSheet: some View {
        NavigationStack { DanmakuSettingsPanel(model: session.app)
            .navigationTitle("弹幕设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { danmakuVisible = false } } }
        }.presentationDetents([.height(360)]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
    }
}

private struct SeekDragBadge: View {
    let target: Double
    let duration: Double
    let delta: Double
    var body: some View {
        VStack(spacing: 4) {
            Text("\(timeLabel(target)) / \(timeLabel(duration))").font(.title3.weight(.semibold).monospacedDigit())
            Text("\(delta >= 0 ? "快进" : "快退") \(Int(abs(delta))) 秒").font(.caption).foregroundStyle(.white.opacity(0.75))
        }.padding(.horizontal, 20).padding(.vertical, 12).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine).accessibilityIdentifier("player.dragSeek")
    }
}

private struct EpisodePlaceholder: View {
    let number: Int
    let title: String
    var body: some View {
        VStack(spacing: 6) {
            Text("第 \(number) 集").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.78))
            Text(title).font(.system(size: 13)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
        }.padding(.horizontal, 40).accessibilityHidden(true)
    }
}

private struct VideoGestureView: UIViewRepresentable {
    let enabled: Bool
    let landscape: Bool
    let canSeekHorizontally: Bool
    let tap: () -> Void
    let doubleTap: () -> Void
    let holdBegan: () -> Void
    let holdEnded: () -> Void
    let dragChanged: (CGFloat) -> Void
    let dragEnded: (CGFloat, CGFloat) -> Void
    let dragCancelled: () -> Void
    /// A sideways drag as a fraction of the width, negative to the left.
    let seekBegan: () -> Void
    let seekChanged: (CGFloat) -> Void
    let seekEnded: (CGFloat) -> Void
    let seekCancelled: () -> Void
    /// true for fingers moving apart, false for fingers moving together. Fires once per gesture.
    let pinched: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 14
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinchChanged(_:)))
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: hold)
        tap.delegate = coordinator
        doubleTap.require(toFail: hold)

        coordinator.doubleTapRecognizer = doubleTap
        coordinator.tapRecognizer = tap
        [pan, hold, pinch, doubleTap, tap].forEach { view.addGestureRecognizer($0) }
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        for gesture in uiView.gestureRecognizers ?? [] {
            var active = enabled
            if gesture === context.coordinator.doubleTapRecognizer { active = enabled && landscape }
            if gesture is UIPinchGestureRecognizer { active = enabled && !landscape }
            if gesture.isEnabled != active { gesture.isEnabled = active }
        }
    }

    /// Only the session is told: this runs while SwiftUI tears the player screen down, and writing the screen's
    /// `@State` from here aborts on iOS 18 as an exclusive-access conflict (issue #6). The session's stop covers the rest.
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) { coordinator.parent.holdEnded() }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: VideoGestureView
        weak var tapRecognizer: UITapGestureRecognizer?
        weak var doubleTapRecognizer: UITapGestureRecognizer?
        private var pinchDecided = false
        private var holdAnchor = CGPoint.zero
        private var holdAction: PlayerPanAction?
        private var panAction: PlayerPanAction?
        init(_ parent: VideoGestureView) { self.parent = parent }
        @objc func pinchChanged(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began { pinchDecided = false }
            guard gesture.state == .changed, !pinchDecided, gesture.scale >= 1.18 || gesture.scale <= 0.85 else { return }
            pinchDecided = true
            parent.pinched(gesture.scale > 1)
        }
        @objc func tapped() { parent.tap() }
        @objc func doubleTapped() { parent.doubleTap() }

        // Only landscape waits for a possible second tap.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            parent.landscape && gestureRecognizer === tapRecognizer && other === doubleTapRecognizer
        }

        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view else { return }
            let point = gesture.location(in: view)
            let dx = point.x - holdAnchor.x
            let dy = point.y - holdAnchor.y
            let fraction = dx / max(1, view.bounds.width)
            switch gesture.state {
            case .began:
                holdAnchor = point
                holdAction = nil
                parent.holdBegan()
            case .changed:
                if holdAction == nil {
                    guard max(abs(dx), abs(dy)) > 12 else { return }
                    holdAction = PlayerGestureRules.panAction(dx: dx, dy: dy, canSeekHorizontally: true)
                    parent.holdEnded()
                    if holdAction == .seek {
                        UISelectionFeedbackGenerator().selectionChanged()
                        parent.seekBegan()
                    }
                }
                switch holdAction {
                case .switchEpisode: parent.dragChanged(dy)
                case .seek: parent.seekChanged(fraction)
                case nil: break
                }
            case .ended:
                switch holdAction {
                case .switchEpisode: parent.dragEnded(dy, 0)
                case .seek: parent.seekEnded(fraction)
                case nil: parent.holdEnded()
                }
                holdAction = nil
            case .cancelled, .failed:
                switch holdAction {
                case .switchEpisode: parent.dragCancelled()
                case .seek: parent.seekCancelled()
                case nil: break
                }
                parent.holdEnded()
                holdAction = nil
            default: break
            }
        }

        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view, let action = panAction else { return }
            let translation = gesture.translation(in: view)
            switch action {
            case .switchEpisode:
                switch gesture.state {
                case .began, .changed: parent.dragChanged(translation.y)
                case .ended: parent.dragEnded(translation.y, gesture.velocity(in: view).y)
                case .cancelled, .failed: parent.dragCancelled()
                default: break
                }
            case .seek:
                let fraction = translation.x / max(1, view.bounds.width)
                switch gesture.state {
                case .began: parent.seekBegan()
                case .changed: parent.seekChanged(fraction)
                case .ended: parent.seekEnded(fraction)
                case .cancelled, .failed: parent.seekCancelled()
                default: break
                }
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let movement = pan.translation(in: view)
            let direction = movement == .zero ? pan.velocity(in: view) : movement
            panAction = PlayerGestureRules.panAction(dx: direction.x, dy: direction.y, canSeekHorizontally: parent.canSeekHorizontally)
            return panAction != nil
        }
    }
}


private struct PlayerLoadingPhase: Equatable {
    let ticket: UUID
    let waiting: Bool
}
