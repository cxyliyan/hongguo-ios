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
    @StateObject private var volumeController = SystemVolumeController()
    @State private var episodesVisible = false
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
    /// 清屏: only the picture remains until a tap brings the controls back.
    @State private var cleanScreen = false
    /// 竖屏沉浸: hides top status bar in portrait (pinch-out to enter, pinch-in to exit); stays active across episode swipes.
    @State private var portraitImmersive: Bool
    /// Landscape switches episodes in place, without the portrait paging animation.
    @State private var landscape = false
    @State private var touchLocked = false
    @State private var loadingAllowedFor: PlayerLoadingPhase?
    @State private var longWaitFor: PlayerLoadingPhase?
    /// Where the progress was when a hold-then-drag began; set while that drag moves the progress.
    @State private var seekDragStart: Double?
    /// Set when the episode changed under a hold-then-drag; the rest of that gesture moves nothing.
    @State private var seekDragAbandoned = false
    /// Active landscape brightness/volume HUD state.
    @State private var gestureHudKind: LandscapeGestureKind?
    @State private var gestureHudLevel: Double = 0
    @State private var verticalGestureActive = false
    @State private var verticalGestureStart: Double = 0
    @State private var gestureHudHideTask: Task<Void, Never>?
    /// Holding for 2× hides the same elements, for as long as the hold lasts.
    private var chromeHidden: Bool { touchLocked || cleanScreen || session.holding }
    private var playerPanelOpen: Bool { episodesVisible || speedsVisible || danmakuVisible || commentsVisible || detailVisible || moreVisible }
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
            .sheet(isPresented: $episodesVisible) { episodeSheet }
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
                gestureHudHideTask?.cancel()
                slideCompletionTask?.cancel()
                slideCompletionTask = nil
                volumeController.cleanup()
                session.stop()
                surface.unbind()
                InterfaceOrientationLock.lock(InterfaceOrientationLock.free, rotate: false)
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    surface.setVideoLayerAttached(true)
                    return
                }
                guard phase == .background else { return }
                session.flushPlaybackProgress()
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
            .onChange(of: landscape) { _ in touchLocked = false; cleanScreen = false; clearLandscapeGestureHud() }
            .onChange(of: touchLocked) { _ in cleanScreen = false; session.endHold(); clearLandscapeGestureHud() }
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
                guard landscape, !touchLocked, !cleanScreen, !voiceOver, !switchControl, session.isPlaying, !session.scrubbing, !verticalGestureActive, !playerPanelOpen else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { cleanScreen = true }
            }
            .onChange(of: episodesVisible) { shown in if shown { session.endHold(); clearLandscapeGestureHud() } }
            .onChange(of: speedsVisible) { shown in if shown { session.endHold(); clearLandscapeGestureHud() } }
            .onChange(of: danmakuVisible) { shown in if shown { session.endHold(); clearLandscapeGestureHud() } }
            .onChange(of: moreVisible) { shown in if shown { session.endHold(); clearLandscapeGestureHud() } }
            .onChange(of: detailVisible) { shown in if shown { session.endHold(); clearLandscapeGestureHud() } }
            .onChange(of: surface.pipActive) { active in if active { clearLandscapeGestureHud() } }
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
            .onChange(of: session.error) { error in if error != nil { cleanScreen = false } }
            .onChange(of: session.endMessage) { message in if message != nil { cleanScreen = false } }
            .onChange(of: session.isPlaying) { playing in
                if !playing, !session.buffering, !session.preparing, session.rendered, !dragging, !sliding { cleanScreen = false }
            }
    }

    private func playbackStage(in geometry: GeometryProxy) -> some View {
        ZStack {
            SystemVolumeBridgeView(controller: volumeController)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if commentsVisible {
                Button(action: session.toggle) {
                    Color.clear.overlay {
                        if session.rendered, !session.isPlaying, session.error == nil {
                            RoundedPlayIcon(size: 50)
                        }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.player == nil)
                .accessibilityLabel(session.isPlaying ? "暂停播放" : "继续播放")
                .accessibilityIdentifier("player.commentVideo")
            } else {
                playbackControls(in: geometry)
            }
        }.foregroundStyle(.white)
    }

    private func playbackControls(in geometry: GeometryProxy) -> some View {
        ZStack {
            VStack(spacing: 0) {
                // The insets keep touches near the controls from reaching the picture; with the controls gone the whole screen responds.
                Color.clear.frame(height: cleanScreen ? 0 : (geometry.size.height < 420 ? 58 : 64)).allowsHitTesting(false)
                videoGestures
                Color.clear.frame(height: cleanScreen ? 0 : (landscape ? 112 : 118)).allowsHitTesting(false)
            }.ignoresSafeArea(edges: cleanScreen ? .all : []).allowsHitTesting(!touchLocked).accessibilityHidden(touchLocked).zIndex(1)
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
            } else if let hudKind = gestureHudKind, landscape, !touchLocked, !surface.pipActive {
                PlayerGestureHud(kind: hudKind, level: gestureHudLevel)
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
                if dragging || sliding { EmptyView() }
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
                    Button(action: session.toggle) {
                        RoundedPlayIcon(size: 64)
                            .frame(width: 84, height: 84)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("继续播放").accessibilityIdentifier("player.resume")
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
            if landscape, !surface.pipActive, touchLocked || !chromeHidden {
                PlayerTouchLock(locked: $touchLocked, alwaysShow: voiceOver || switchControl)
                    .zIndex(3)
            }
            chrome { playerActions }
                .padding(.trailing, 12)
                .padding(.bottom, landscape ? 96 : 114)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .allowsHitTesting(!sliding && !touchLocked)
                .accessibilityHidden(touchLocked)
                .zIndex(2.2)
        }
        .animation(.easeOut(duration: 0.18), value: chromeHidden)
    }

    private func updatePlaybackBounds(_ size: CGSize) {
        pageHeight = max(size.height, 1)
        landscape = size.width > size.height
    }

    private var videoGestures: some View {
        VideoGestureView(
            enabled: !touchLocked && !sliding && !playerPanelOpen && (!session.scrubbing || seekDragStart != nil),
            landscape: landscape,
            canSeek: session.player != nil && session.rendered && session.duration > 0 && session.error == nil,
            gestureSettings: model.playerGestures,
            tap: videoTapped,
            doubleTap: videoDoubleTapped,
            holdBegan: { seekDragAbandoned = false; session.beginHold() },
            holdEnded: session.endHold,
            dragChanged: dragChanged,
            dragEnded: dragEnded,
            dragCancelled: dragCancelled,
            seekBegan: { seekDragAbandoned = false; seekDragChanged(0) },
            seekChanged: seekDragChanged,
            seekEnded: seekDragEnded,
            seekCancelled: seekDragCancelled,
            landscapeEpisodeEnded: landscapeEpisodeEnded,
            landscapeVerticalBegan: landscapeVerticalBegan,
            landscapeVerticalChanged: landscapeVerticalChanged,
            landscapeVerticalEnded: landscapeVerticalEnded,
            landscapeVerticalCancelled: landscapeVerticalCancelled,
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
        .accessibilityElement().accessibilityLabel("视频画面").accessibilityHint(videoGestureHint).accessibilityAddTraits(.isButton)
        .accessibilityAction { session.toggle() }
        .accessibilityAction(named: cleanScreen ? "退出清屏" : "清屏播放") { cleanScreen.toggle() }
        .accessibilityAction(named: "下一集") { session.next() }
        .accessibilityAction(named: "上一集") { session.previous() }
    }

    /// A tap toggles controls and a double tap anywhere pauses or resumes.
    private func videoTapped(at fraction: CGFloat) { cleanScreen.toggle() }

    private func videoDoubleTapped(at fraction: CGFloat) { if session.player != nil { session.toggle() } }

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

    private func landscapeEpisodeEnded(_ translation: CGFloat, _ velocity: CGFloat) {
        guard landscape, !touchLocked, !surface.pipActive, !session.scrubbing else { return }
        switch PlayerGestureRules.episodeDirection(translation: translation, velocity: velocity, height: pageHeight) {
        case 1: session.next()
        case -1: session.previous()
        default: break
        }
    }

    private func landscapeVerticalBegan(_ kind: LandscapeGestureKind) {
        guard landscape, !touchLocked, !surface.pipActive, seekDragStart == nil, !session.holding else { return }
        gestureHudHideTask?.cancel()
        gestureHudHideTask = nil
        let start: Double
        switch kind {
        case .brightness:
            start = SystemBrightnessController.currentLevel()
        case .volume:
            volumeController.beginGesture()
            start = volumeController.currentLevel()
        case .horizontalSeek, .switchEpisode:
            return
        }
        verticalGestureStart = start
        verticalGestureActive = true
        gestureHudKind = kind
        gestureHudLevel = start
    }

    private func landscapeVerticalChanged(_ kind: LandscapeGestureKind, _ totalDy: CGFloat) {
        guard verticalGestureActive, landscape, !touchLocked else { return }
        let next = PlayerGestureRules.adjustedVerticalLevel(
            startLevel: verticalGestureStart,
            totalDy: Double(totalDy),
            containerHeight: Double(max(pageHeight, 1)),
            maxSpan: 360
        )
        let applied: Double
        switch kind {
        case .brightness:
            applied = SystemBrightnessController.setLevel(next)
        case .volume:
            applied = volumeController.setLevel(next)
        case .horizontalSeek, .switchEpisode:
            return
        }
        gestureHudKind = kind
        gestureHudLevel = applied
    }

    private func landscapeVerticalEnded() {
        guard verticalGestureActive else { return }
        let wasVolume = gestureHudKind == .volume
        verticalGestureActive = false
        if wasVolume { volumeController.endGesture() }
        scheduleGestureHudHide()
    }

    private func landscapeVerticalCancelled() {
        let wasVolume = gestureHudKind == .volume
        verticalGestureActive = false
        if wasVolume { volumeController.endGesture() }
        scheduleGestureHudHide()
    }

    private func scheduleGestureHudHide() {
        gestureHudHideTask?.cancel()
        gestureHudHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, !verticalGestureActive else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                gestureHudKind = nil
            }
        }
    }

    private func clearLandscapeGestureHud() {
        gestureHudHideTask?.cancel()
        gestureHudHideTask = nil
        if gestureHudKind == .volume { volumeController.endGesture() }
        verticalGestureActive = false
        gestureHudKind = nil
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
        clearLandscapeGestureHud()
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
        return "双击" + action + "，可通过辅助功能操作切换上一集或下一集"
    }

    private var autoHideKey: String { "\(landscape)-\(cleanScreen)-\(session.isPlaying)-\(session.scrubbing)-\(verticalGestureActive)-\(playerPanelOpen)-\(touchLocked)-\(voiceOver || switchControl)" }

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
        guard !sliding, !landscape else { return }
        if !dragging { dragging = true; session.holdForGesture() }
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
        let duration = 0.32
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
        return VStack(spacing: 7) {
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
                    Text(favorited ? "已收藏" : "收藏").font(.caption2.weight(.medium))
                }.frame(minHeight: 48).frame(width: 52).contentShape(Rectangle())
            }
            .disabled(favoriteBusy)
            .accessibilityLabel(favorited ? "取消收藏" : "收藏")
            .accessibilityIdentifier("player.favorite")

            Button(action: openComments) {
                VStack(spacing: 3) {
                    Image(systemName: "bubble.left").font(.system(size: 24, weight: .semibold)).frame(height: 28)
                    Text("评论").font(.caption2.weight(.medium))
                }.frame(minHeight: 48).frame(width: 52).contentShape(Rectangle())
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
                        Text("选集 · 共 \(session.detail.episodes.count) 集")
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
                Button(action: session.previous) { Image(systemName: "backward.end.fill").frame(width: 38, height: 44).contentShape(Rectangle()) }.disabled(session.index == 0).accessibilityLabel("上一集")
                Button(action: session.toggle) { Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").frame(width: 38, height: 44).contentShape(Rectangle()) }.disabled(session.player == nil).accessibilityLabel(session.isPlaying ? "暂停" : "播放")
                Button(action: session.next) { Image(systemName: "forward.end.fill").frame(width: 38, height: 44).contentShape(Rectangle()) }.disabled(session.index + 1 >= session.detail.episodes.count).accessibilityLabel("下一集")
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

    private var episodeSheet: some View {
        NavigationStack {
            ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 49), spacing: 10)], spacing: 12) { ForEach(Array(session.detail.episodes.enumerated()), id: \.element.id) { index, episode in Button { episodesVisible = false; if index != session.index { session.go(to: index) } else if session.error != nil { session.retry() } } label: { Text("\(episode.index)").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 48).background(index == session.index ? Color(hex: 0xC94426) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11)) }.buttonStyle(.plain) } }.padding(20) }.background(Color(hex: 0x171719)).navigationTitle("全部 \(session.detail.episodes.count) 集").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { episodesVisible = false } } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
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
    let canSeek: Bool
    let gestureSettings: PlayerGestureSettings
    /// Where the tap landed across the picture, 0 at the left edge and 1 at the right.
    let tap: (CGFloat) -> Void
    let doubleTap: (CGFloat) -> Void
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
    let landscapeEpisodeEnded: (CGFloat, CGFloat) -> Void
    /// Landscape vertical swipe for brightness or volume.
    let landscapeVerticalBegan: (LandscapeGestureKind) -> Void
    let landscapeVerticalChanged: (LandscapeGestureKind, CGFloat) -> Void
    let landscapeVerticalEnded: () -> Void
    let landscapeVerticalCancelled: () -> Void
    /// true for fingers moving apart, false for fingers moving together. Fires once per gesture.
    let pinched: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.backgroundColor = .clear
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:))); hold.minimumPressDuration = 0.35; hold.allowableMovement = 18; hold.delegate = context.coordinator
        // A single tap waits for the double tap to fail (about a quarter second), so a double tap does not also toggle the controls.
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:))); doubleTap.numberOfTapsRequired = 2; doubleTap.require(toFail: hold)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:))); tap.require(toFail: hold); tap.require(toFail: doubleTap)
        // Portrait vertical pan drives episode paging; landscape pan follows the configured action.
        // Hold and pan are mutually exclusive via delegate checks so 2× acceleration and drag gestures never overlap.
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:))); pan.maximumNumberOfTouches = 1; pan.delegate = context.coordinator
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinchChanged(_:)))
        context.coordinator.holdRecognizer = hold
        context.coordinator.panRecognizer = pan
        let recognizers: [UIGestureRecognizer] = [hold, doubleTap, tap, pan, pinch]
        recognizers.forEach { $0.isEnabled = enabled; view.addGestureRecognizer($0) }
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        uiView.gestureRecognizers?.forEach { if $0.isEnabled != enabled { $0.isEnabled = enabled } }
    }
    /// Only the session is told: this runs while SwiftUI tears the player screen down, and writing the screen's
    /// `@State` from here aborts on iOS 18 as an exclusive-access conflict (issue #6). The session's stop covers the rest.
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) { coordinator.parent.holdEnded() }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: VideoGestureView
        weak var holdRecognizer: UILongPressGestureRecognizer?
        weak var panRecognizer: UIPanGestureRecognizer?
        private var pinchDecided = false
        /// Where the finger was when the hold began, then where the seek began once it moved past the threshold.
        private var holdAnchorX: CGFloat?
        private var holdSeeking = false
        private var activeLandscapeKind: LandscapeGestureKind?
        init(_ parent: VideoGestureView) { self.parent = parent }
        @objc func pinchChanged(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began { pinchDecided = false }
            guard gesture.state == .changed, !pinchDecided, gesture.scale >= 1.18 || gesture.scale <= 0.85 else { return }
            pinchDecided = true
            parent.pinched(gesture.scale > 1)
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) { if let x = fraction(gesture) { parent.tap(x) } }
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) { if let x = fraction(gesture) { parent.doubleTap(x) } }
        private func fraction(_ gesture: UIGestureRecognizer) -> CGFloat? {
            guard let view = gesture.view, view.bounds.width > 0 else { return nil }
            return gesture.location(in: view).x / view.bounds.width
        }
        /// Holding plays at 2×; moving sideways past a small threshold while still holding ends the 2× and moves the progress.
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            let x = gesture.location(in: view).x
            switch gesture.state {
            case .began:
                holdAnchorX = x; holdSeeking = false
                parent.holdBegan()
            case .changed:
                guard let anchor = holdAnchorX else { return }
                if !holdSeeking {
                    guard abs(x - anchor) > Self.seekThreshold else { return }
                    holdSeeking = true; holdAnchorX = x
                    parent.holdEnded()
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                parent.seekChanged((x - (holdAnchorX ?? x)) / view.bounds.width)
            case .ended:
                if holdSeeking { parent.seekEnded((x - (holdAnchorX ?? x)) / view.bounds.width) } else { parent.holdEnded() }
                holdAnchorX = nil; holdSeeking = false
            case .cancelled, .failed:
                if holdSeeking { parent.seekCancelled() }
                parent.holdEnded()
                holdAnchorX = nil; holdSeeking = false
            default: break
            }
        }
        static let seekThreshold: CGFloat = 10
        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            if let kind = activeLandscapeKind {
                switch kind {
                case .horizontalSeek:
                    let width = max(view.bounds.width, 1)
                    switch gesture.state {
                    case .began:
                        gesture.setTranslation(.zero, in: view)
                        UISelectionFeedbackGenerator().selectionChanged()
                        parent.seekBegan()
                    case .changed:
                        parent.seekChanged(gesture.translation(in: view).x / width)
                    case .ended:
                        parent.seekEnded(gesture.translation(in: view).x / width)
                        activeLandscapeKind = nil
                    case .cancelled, .failed:
                        parent.seekCancelled()
                        activeLandscapeKind = nil
                    default: break
                    }
                case .switchEpisode:
                    switch gesture.state {
                    case .ended:
                        activeLandscapeKind = nil
                        parent.landscapeEpisodeEnded(gesture.translation(in: view).y, gesture.velocity(in: view).y)
                    case .cancelled, .failed:
                        activeLandscapeKind = nil
                    default: break
                    }
                case .brightness, .volume:
                    switch gesture.state {
                    case .began:
                        gesture.setTranslation(.zero, in: view)
                        parent.landscapeVerticalBegan(kind)
                    case .changed:
                        parent.landscapeVerticalChanged(kind, gesture.translation(in: view).y)
                    case .ended:
                        parent.landscapeVerticalEnded()
                        activeLandscapeKind = nil
                    case .cancelled, .failed:
                        parent.landscapeVerticalCancelled()
                        activeLandscapeKind = nil
                    default: break
                    }
                }
                return
            }
            switch gesture.state {
            case .began, .changed: parent.dragChanged(gesture.translation(in: view).y)
            case .ended: parent.dragEnded(gesture.translation(in: view).y, gesture.velocity(in: view).y)
            case .cancelled, .failed: parent.dragCancelled()
            default: break
            }
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === holdRecognizer {
                return (panRecognizer?.state ?? .possible) == .possible
            }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            guard (holdRecognizer?.state ?? .possible) == .possible else { return false }
            // A second finger makes this a pinch rather than a page drag or a landscape adjustment.
            guard pan.numberOfTouches <= 1 else { return false }
            if !parent.landscape {
                activeLandscapeKind = nil
                let velocity = pan.velocity(in: view)
                return abs(velocity.y) > abs(velocity.x)
            }
            let translation = pan.translation(in: view)
            let location = pan.location(in: view)
            let startInView = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            let boundsView = view.window ?? view
            let startInBounds = view.convert(startInView, to: boundsView)
            let safe = boundsView.safeAreaInsets
            guard PlayerGestureRules.mayStartLandscapeDrag(
                downX: Double(startInBounds.x),
                downY: Double(startInBounds.y),
                width: Double(boundsView.bounds.width),
                height: Double(boundsView.bounds.height),
                leftEdge: Double(max(safe.left, 20)),
                rightEdge: Double(max(safe.right, 20)),
                topEdge: Double(max(safe.top + 12, 44)),
                bottomEdge: Double(max(safe.bottom + 8, 32))
            ) else {
                activeLandscapeKind = nil
                return false
            }
            let velocity = pan.velocity(in: view)
            let useTranslation = abs(translation.x) > 1 || abs(translation.y) > 1
            let dx = useTranslation ? Double(translation.x) : Double(velocity.x)
            let dy = useTranslation ? Double(translation.y) : Double(velocity.y)
            guard let kind = PlayerGestureRules.resolveLandscapeGestureKind(
                downX: Double(startInBounds.x),
                width: Double(boundsView.bounds.width),
                dx: dx,
                dy: dy,
                settings: parent.gestureSettings
            ) else {
                activeLandscapeKind = nil
                return false
            }
            if kind == .horizontalSeek && !parent.canSeek {
                activeLandscapeKind = nil
                return false
            }
            activeLandscapeKind = kind
            return true
        }
    }
}


private struct PlayerLoadingPhase: Equatable {
    let ticket: UUID
    let waiting: Bool
}

private struct PlayerTouchLock: View {
    @Binding var locked: Bool
    let alwaysShow: Bool
    @State private var reveal = 0
    @State private var showUnlock = true

    var body: some View {
        ZStack(alignment: .leading) {
            if locked {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { reveal += 1; showUnlock = true }
                    .accessibilityHidden(true)
            }
            if !locked || showUnlock || alwaysShow {
                Button {
                    locked.toggle()
                    showUnlock = true
                } label: {
                    Image(systemName: locked ? "lock.open.fill" : "lock.fill")
                        .frame(width: 48, height: 48).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain).padding(.leading, 12)
                .accessibilityLabel(locked ? "解锁播放器" : "锁定播放器")
                .accessibilityIdentifier(locked ? "player.touchUnlock" : "player.touchLock")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .task(id: "\(locked)-\(reveal)-\(alwaysShow)") {
            guard locked, !alwaysShow else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { showUnlock = false }
        }
    }
}
