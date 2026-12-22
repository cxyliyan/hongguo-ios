import Foundation
import AVFoundation
import Combine
#if os(iOS)
import MediaPlayer
#endif

@MainActor
final class PlayerSession: ObservableObject {
    let detail: DramaDetail
    let app: AppModel
    let recordsLocalHistory: Bool
    let sleepTimer = SleepTimerController()
    @Published private(set) var index: Int
    @Published private(set) var playID = UUID()
    @Published private(set) var player: AVPlayer?
    @Published private(set) var preparing = false
    @Published private(set) var error: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var buffering = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var rendered = false
    /// True during seamless auto-next or quality switch while keeping the previous frame visible.
    @Published private(set) var seamlessTransition = false
    @Published private(set) var holding = false
    @Published private(set) var endMessage: String?
    /// Transient notice shown once when a manually selected quality fell back to the closest available track.
    @Published private(set) var qualityNotice: String?
    /// The picture's display size; zero until the first video format is known.
    @Published private(set) var videoSize: CGSize = .zero
    private var finished = false
    @Published var scrubbing = false
    @Published var previewPosition: Double = 0
    private var queuePlayer: AVQueuePlayer?
    private var activeItem: AVPlayerItem?
    private var surfaceDisplayed = false
    private var desiredAutoPlay = true
    private var requestTask: Task<Void, Never>?
    private var qualityNoticeTask: Task<Void, Never>?
    private let preloads = EpisodePreloadManager()
    private var queuedItem: AVPlayerItem?
    private var activeMedia: EpisodePreloadManager.Entry?
    private var currentStream: ProgressivePlayback? { activeMedia?.stream }
    private var pictureInPicture = false
    private var queueRecovery: Task<Void, Never>?
    private var periodic: Any?
    private var playerObservations: [NSKeyValueObservation] = []
    private var itemObservations: [NSKeyValueObservation] = []
    private var itemNotifications: [NSObjectProtocol] = []
    private var interruptionObserver: NSObjectProtocol?
    #if os(iOS)
    private var remoteCommandTokens: [(MPRemoteCommand, Any)] = []
    #endif
    private var stopped = false
    private var lastSave = Date.distantPast
    private var lastReported: (episode: String, milliseconds: Int64)?
    private var seekingToResumePoint = false
    private var resumeAfterGesture = false
    /// Set by the player screen: manual episode changes slide like a page instead of cutting. Cleared on stop to break the cycle.
    var onSlide: (@MainActor (Int) -> Void)?
    private let initialPosition: Double
    private let accountToken: UUID
    private var historyOwner: String?
    private let restoringOwner: String?
    private var unverifiedPosition: (episode: String, seconds: Double)?
    private var historyStore: LibraryStore? {
        guard historyOwner == AccountService.shared.historyOwner,
              historyOwner == nil || accountToken == AccountService.shared.playbackToken,
              recordsLocalHistory || historyOwner != nil else { return nil }
        return app.library.historyStore(for: historyOwner)
    }
    var episode: Episode { detail.episodes[index] }
    var holdSpeed: Float { PlaybackSpeed.holdRate(for: app.speed) }

    init(request: PlaybackRequest, app: AppModel) {
        detail = request.detail; index = request.index; initialPosition = request.position
        recordsLocalHistory = request.recordsLocalHistory; self.app = app
        let account = AccountService.shared
        accountToken = account.playbackToken
        historyOwner = account.historyOwner
        restoringOwner = account.historyOwner == nil && !account.profileID.isEmpty ? account.profileID : nil
        sleepTimer.isActivelyPlaying = { [weak self] in
            guard let self else { return false }
            return self.isPlaying || (self.player?.rate ?? 0) > 0
        }
        sleepTimer.onPauseRequested = { [weak self] in
            self?.pauseForSleepTimer("定时关闭已到时，已自动暂停")
        }
        sleepTimer.onAutoAdvancePolicyChanged = { [weak self] in
            self?.preferencesChanged()
        }
        sleepTimer.onNotice = { [weak self] text in
            self?.showNotice(text)
        }
    }

    func start() {
        stopped = false
        setupRemoteCommands()
        load(index: index, startAt: initialPosition)
    }

    func surfaceDisplayChanged(_ ready: Bool) {
        surfaceDisplayed = ready
        if ready, activeItem != nil {
            firstFrame(ticket: playID)
        }
    }

    func load(index target: Int, startAt: Double? = nil, autoPlay: Bool = true, seamless: Bool = false, checkQualityFallback: String? = nil) {
        guard detail.episodes.indices.contains(target), !stopped else { return }
        saveProgress(flush: true)
        requestTask?.cancel()
        let nextEpisode = detail.episodes[target]
        let seriesID = detail.drama.id
        let requestedQuality = app.playbackQuality

        // A manual swipe can consume the exact item already buffered by AVQueuePlayer.
        // Preserve the old episode's partial history instead of marking it completed.
        if target == index + 1, startAt == 0, autoPlay, !seamless,
           let qp = queuePlayer, let queued = queuedItem, queued.status != .failed,
           preloads.ready(at: target, quality: requestedQuality) != nil {
            if qp.currentItem === activeItem { qp.advanceToNextItem() }
            if qp.currentItem === queued {
                adoptQueuedNext(manual: true)
                return
            }
        }
        removeQueuedItem()
        let sameEpisode = target == index
        let reused = preloads.ready(at: target, quality: requestedQuality) != nil && !sameEpisode
        preloads.move(to: target, ahead: preloadDepth, quality: requestedQuality, reload: sameEpisode)
        let media = preloads.entry(at: target, quality: requestedQuality)
        let keepVisibleFrame = (seamless || !sameEpisode) && queuePlayer != nil && (surfaceDisplayed || pictureInPicture)
        detachActiveItemObservers()
        if keepVisibleFrame {
            queuePlayer?.pause()
            isPlaying = false
        } else {
            releaseActiveMedia(clearPlayerItem: true)
        }

        seamlessTransition = keepVisibleFrame
        desiredAutoPlay = autoPlay
        index = target; playID = UUID(); resumeAfterGesture = false
        let ticket = playID
        let saved = startAt ?? historyStore?.progress(for: seriesID).flatMap { !$0.completed && $0.episodeID == nextEpisode.id ? $0.position : nil } ?? 0
        position = saved; previewPosition = saved
        if !(keepVisibleFrame && sameEpisode) { duration = 0 }
        preparing = true; error = nil
        rendered = false; endMessage = nil; holding = false; scrubbing = false; finished = false
        if !keepVisibleFrame { videoSize = .zero }

        requestTask = Task { [weak self] in
            do {
                try await media.open(episode: nextEpisode, seriesID: seriesID)
                guard let self, self.playID == ticket, !self.stopped, !Task.isCancelled,
                      let item = media.item() else { return }
                if let requested = checkQualityFallback,
                   let notice = PlaybackQuality.fallbackNotice(requested: requested, actualDefinition: media.definition) {
                    self.showQualityNotice(notice)
                }
                self.install(item: item, startAt: saved, autoPlay: self.desiredAutoPlay, ticket: ticket, media: media)
                if reused, saved == 0 { self.watchQueuedStart(ticket: ticket) }
            } catch {
                guard let self, self.playID == ticket, !self.stopped, !Task.isCancelled else { return }
                self.seamlessTransition = false; self.buffering = false
                self.preparing = false
                self.error = error is URLError || (error as? MediaError) == .transport
                    ? "网络连接中断，请检查网络后重试。" : "暂时无法播放，请重试或选择其他集。"
            }
        }
    }

    private func ensureQueuePlayer() -> AVQueuePlayer {
        if let queuePlayer { return queuePlayer }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let next = AVQueuePlayer()
        next.actionAtItemEnd = .pause
        queuePlayer = next
        player = next
        playerObservations = [
            next.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshPlaybackState() }
            },
            next.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, let qp = self.queuePlayer, let queued = self.queuedItem,
                          qp.currentItem === queued, self.activeItem !== queued else { return }
                    self.adoptQueuedNext()
                }
            },
        ]
        periodic = next.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, let item = self.activeItem, item === self.queuePlayer?.currentItem, !self.preparing else { return }
                let now = item.currentTime().seconds
                if now.isFinite { self.position = max(0, now) }
                let total = self.queuePlayer?.currentItem?.duration.seconds ?? 0
                if total.isFinite && total > 0 { self.duration = total }
                self.refreshPlaybackState()
                if Date().timeIntervalSince(self.lastSave) > 5 { self.saveProgress() }
                self.prefetchIfReady()
            }
        }
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.pause() }
        }
        return next
    }

    // Read current state on the main actor. A KVO event from the previous item may
    // arrive after .playing and otherwise leave the new episode showing a spinner.
    private func refreshPlaybackState() {
        guard let qp = queuePlayer, let item = activeItem, qp.currentItem === item,
              !preparing, error == nil, !finished else { return }
        let playing = qp.timeControlStatus == .playing
        let waiting = qp.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if playing != isPlaying { isPlaying = playing }
        if waiting != buffering { buffering = waiting }
        if !playing { endHold() }
        if (surfaceDisplayed || pictureInPicture || app.backgroundPlayback), item.status == .readyToPlay, playing || !desiredAutoPlay {
            firstFrame(ticket: playID)
        }
        updateNowPlayingInfo()
    }

    private func install(item: AVPlayerItem, startAt: Double, autoPlay: Bool, ticket: UUID,
                         media: EpisodePreloadManager.Entry) {
        item.audioTimePitchAlgorithm = .spectral
        let qp = ensureQueuePlayer()
        releaseActiveMedia(clearPlayerItem: false)
        activeMedia = media
        activeItem = item
        // A seek can finish before the destination frame is buffered. Don't record zero
        // or force immediate playback of an empty buffer when resuming another device.
        seekingToResumePoint = startAt > 0.01
        qp.automaticallyWaitsToMinimizeStalling = seekingToResumePoint || currentStream == nil
        qp.actionAtItemEnd = .pause
        preparing = false; buffering = autoPlay
        attachObservers(to: item, ticket: ticket)
        // Clear any leftover items in the queue before replacing current item.
        for existing in qp.items() where existing !== qp.currentItem { qp.remove(existing) }
        qp.replaceCurrentItem(with: item)
        if seekingToResumePoint {
            let target = CMTime(seconds: startAt, preferredTimescale: 600)
            qp.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] succeeded in
                Task { @MainActor in
                    guard let self, self.playID == ticket, !self.stopped else { return }
                    self.seekingToResumePoint = false
                    guard succeeded else {
                        self.buffering = false
                        self.error = "暂时无法恢复观看进度，请重试。"
                        return
                    }
                    if self.desiredAutoPlay { self.queuePlayer?.rate = self.app.speed }
                    else { self.queuePlayer?.pause(); self.buffering = false; if self.surfaceDisplayed, self.activeItem?.status == .readyToPlay { self.firstFrame(ticket: ticket) } }
                }
            }
        } else if autoPlay {
            qp.playImmediately(atRate: app.speed)
        } else {
            qp.pause()
            buffering = false
        }
    }

    private func attachObservers(to item: AVPlayerItem, ticket: UUID) {
        detachActiveItemObservers()
        itemObservations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                let status = item.status
                let length = item.duration.seconds
                Task { @MainActor in
                    guard let self, self.playID == ticket else { return }
                    if status == .failed {
                        self.seamlessTransition = false
                        self.error = "视频播放失败，请重试或选择其他集。"
                        self.buffering = false; self.isPlaying = false
                        return
                    }
                    if length.isFinite && length > 0 { self.duration = length }
                    if status == .readyToPlay, self.surfaceDisplayed, (self.isPlaying || !self.desiredAutoPlay) {
                        self.firstFrame(ticket: ticket)
                    }
                }
            },
            item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
                let size = item.presentationSize
                Task { @MainActor in
                    guard let self, self.playID == ticket, size.width > 0, size.height > 0 else { return }
                    self.videoSize = size
                }
            },
        ]
        itemNotifications = [
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.playID == ticket else { return }
                    self.ended()
                }
            },
            NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.playID == ticket else { return }
                    self.seamlessTransition = false
                    self.error = "视频播放中断，请重试或选择其他集。"
                    self.pause()
                }
            },
        ]
    }

    func firstFrame(ticket: UUID) {
        guard ticket == playID, !rendered, !preparing, !seekingToResumePoint, error == nil, let player, !stopped,
              let item = activeItem, player.currentItem === item, item.status == .readyToPlay else { return }
        rendered = true; seamlessTransition = false; buffering = false
        queuePlayer?.automaticallyWaitsToMinimizeStalling = currentStream == nil
        if lastReported?.episode != episode.id { lastSave = .distantPast }
        recordHistoryStart(using: player)
        prefetchIfReady()
    }

    private func recordHistoryStart(using player: AVPlayer) {
        let value = player.currentTime().seconds
        let current = value.isFinite ? max(0, value) : position
        bindRestoredAccount(at: current)
        if let historyStore {
            historyStore.record(drama: detail.drama, episode: episode, position: current)
            historyStore.flush()
        }
    }

    /// Cold launch can render the first frame before verification finishes. Only attach
    /// subsequent movement to that same saved account. A paused guest sample stays local.
    @discardableResult
    private func bindRestoredAccount(at current: Double) -> Bool {
        let account = AccountService.shared
        guard historyOwner == nil, let restoringOwner, accountToken == account.playbackToken else { return false }
        guard account.historyOwner == restoringOwner else {
            unverifiedPosition = (episode.id, current)
            return false
        }
        guard unverifiedPosition?.episode != episode.id || unverifiedPosition?.seconds != current else { return false }
        historyOwner = restoringOwner
        return true
    }

    /// A second device may have continued this show while this player was paused.
    /// Leave the current picture alone unless the viewer chooses the cloud position.
    var cloudResume: (index: Int, position: Double)? {
        guard !desiredAutoPlay, !isPlaying, !stopped, rendered, !scrubbing, historyOwner != nil,
              let local = historyStore?.progress(for: detail.drama.id),
              let remote = AccountService.shared.history.first(where: { $0.id == detail.drama.id }),
              remote.updatedAt > local.updatedAt, !remote.seriesCompleted,
              let target = remote.resumeIndex(in: detail.episodes) else { return nil }
        let seconds = remote.completed ? 0 : remote.position
        guard target != index || abs(seconds - local.position) >= 2 else { return nil }
        return (target, seconds)
    }

    func toggle() {
        if finished { load(index: index, startAt: 0, autoPlay: true, seamless: true) }
        else if isPlaying || (player?.rate ?? 0) > 0 { pause() }
        else { endHold(); endMessage = nil; desiredAutoPlay = true; currentStream?.resume(); player?.playImmediately(atRate: app.speed) }
    }
    func flushPlaybackProgress() { saveProgress(flush: true) }
    func pause() { endHold(); desiredAutoPlay = false; player?.pause(); currentStream?.pause(); isPlaying = false; saveProgress(flush: true); updateNowPlayingInfo() }

    private func pauseForSleepTimer(_ message: String) {
        pause()
        endMessage = message
        showNotice(message)
    }
    /// A drag across the full width moves through the whole episode, or through this much of a longer one.
    nonisolated static let dragSeekSpan: Double = 180
    /// Where a sideways drag of `fraction` of the width (negative to the left) lands from `start`, held a second short of the end.
    nonisolated static func dragSeekTarget(start: Double, duration: Double, fraction: Double) -> Double {
        guard duration > 0 else { return start }
        return min(max(0, start + min(duration, dragSeekSpan) * fraction), max(0, duration - 1))
    }
    /// A sideways drag across the picture previews like the slider; releasing seeks only when the position really moved.
    func beginDragSeek() -> Bool {
        // A seek starts from a hold, so a hold speed in progress is ended (by setSeeking) rather than refused.
        guard player != nil, rendered, !scrubbing, duration > 0, error == nil else { return false }
        setSeeking(true); return true
    }
    func endDragSeek(from start: Double, commit: Bool) {
        guard scrubbing else { return }
        if commit, abs(previewPosition - start) > 0.2 { setSeeking(false) } else { scrubbing = false }
    }
    func setSpeed(_ speed: Float) {
        let normalized = PlaybackSpeed.normalize(speed)
        app.speed = normalized; holding = false
        if isPlaying { player?.rate = normalized }
        updateNowPlayingInfo()
    }
    func setQuality(_ quality: String) {
        let normalized = PlaybackQuality.normalize(quality)
        guard app.playbackQuality != normalized else { return }
        if let queuedItem, queuePlayer?.currentItem === queuedItem { adoptQueuedNext() }
        let currentPos: Double
        if finished {
            currentPos = 0
        } else if !preparing, let seconds = activeItem?.currentTime().seconds, seconds.isFinite {
            currentPos = max(0, seconds)
        } else {
            currentPos = position
        }
        let shouldAutoPlay = finished || isPlaying || (player?.rate ?? 0) > 0 || preparing
        app.playbackQuality = normalized
        load(index: index, startAt: currentPos, autoPlay: shouldAutoPlay, seamless: true, checkQualityFallback: normalized)
    }
    func beginHold() { guard isPlaying, rendered, !scrubbing, !holding else { return }; holding = true; player?.rate = holdSpeed; Haptics.holdSpeedBegan() }
    func endHold() { guard holding else { return }; holding = false; if (player?.rate ?? 0) > 0 { player?.rate = app.speed } }
    func setSeeking(_ editing: Bool) {
        endHold()
        if editing { queueRecovery?.cancel(); previewPosition = position; scrubbing = true }
        else {
            scrubbing = false; finished = false; endMessage = nil
            let ticket = playID
            position = max(0, previewPosition)
            player?.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] succeeded in
                Task { @MainActor in
                    guard succeeded, let self, self.playID == ticket, !self.stopped else { return }
                    self.saveProgress(flush: true)
                }
            }
        }
    }
    func next() { guard index + 1 < detail.episodes.count else { endMessage = "已到最后一集"; return }; go(to: index + 1) }
    func previous() { guard index > 0 else { endMessage = "已经是第一集"; return }; go(to: index - 1) }
    /// Manual buttons, swipe and the episode sheet switch through here, sliding like a user swipe when a screen is attached.
    func go(to target: Int) {
        guard detail.episodes.indices.contains(target), target != index, !stopped else { return }
        if let onSlide { onSlide(target) } else { load(index: target, startAt: 0) }
    }
    /// A page drag or slide pauses the picture without changing the user's pause intent; coming back to the same episode resumes it.
    func holdForGesture() {
        endHold()
        if !resumeAfterGesture { resumeAfterGesture = isPlaying || (player?.rate ?? 0) > 0 }
        player?.pause()
    }
    func releaseGesture() {
        let resume = resumeAfterGesture; resumeAfterGesture = false
        guard resume, !stopped, !finished, error == nil, let player else { return }
        endMessage = nil; player.playImmediately(atRate: app.speed)
    }
    func retry() { load(index: index, startAt: finished ? 0 : position, autoPlay: true, seamless: false) }
    func suspend() {
        // AVQueuePlayer may advance before the observation arrives on the main actor.
        // Take ownership before discarding any pending preload.
        desiredAutoPlay = false
        player?.pause()
        if let queuedItem, queuePlayer?.currentItem === queuedItem { adoptQueuedNext() }
        queueRecovery?.cancel()
        resumeAfterGesture = false; pause(); removeQueuedItem()
        preloads.suspend(current: preparing ? nil : index)
        if preparing { requestTask?.cancel(); playID = UUID(); preparing = false; seamlessTransition = false; error = "播放准备已暂停，回到前台后可重试。" }
    }
    func setPictureInPicture(_ active: Bool) {
        pictureInPicture = active
        preferencesChanged()
    }

    func preferencesChanged() {
        if let queuedItem, queuePlayer?.currentItem === queuedItem { adoptQueuedNext() }
        if !app.autoNext || preloadDepth == 0 { removeQueuedItem() }
        preloads.move(to: index, ahead: preloadDepth, quality: app.playbackQuality)
        syncQueuedNextItem()
        prefetchIfReady()
    }

    func showNotice(_ text: String) {
        showQualityNotice(text)
    }

    private func showQualityNotice(_ text: String) {
        qualityNoticeTask?.cancel()
        qualityNotice = text
        qualityNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self?.qualityNotice = nil
        }
    }

    private func recordEpisodeCompletion() {
        if rendered {
            if bindRestoredAccount(at: duration) {
                historyStore?.record(drama: detail.drama, episode: episode, position: duration)
            }
            let account = AccountService.shared
            if let historyOwner, historyOwner == account.historyOwner, accountToken == account.playbackToken,
               account.progressUploadsEnabled {
                account.observePlayback(drama: detail.drama, episode: episode, position: duration, duration: duration, token: accountToken, force: true)
            }
            if let historyStore {
                historyStore.updatePosition(dramaID: detail.drama.id, episodeID: episode.id, position: 0, completed: true)
                historyStore.flush()
            }
        }
    }

    private func adoptQueuedNext(manual: Bool = false) {
        guard !stopped, let qp = queuePlayer, let nextItem = queuedItem, qp.currentItem === nextItem,
              index + 1 < detail.episodes.count,
              let media = preloads.ready(at: index + 1, quality: app.playbackQuality) else { return }
        if !manual { recordEpisodeCompletion() }
        endHold()
        resumeAfterGesture = false
        queuedItem = nil
        qp.actionAtItemEnd = .pause
        releaseActiveMedia(clearPlayerItem: false)
        preloads.move(to: index + 1, ahead: preloadDepth, quality: app.playbackQuality)
        activeMedia = media
        let ticket = UUID()
        activeItem = nextItem
        seamlessTransition = true
        index += 1
        playID = ticket
        position = 0
        let length = nextItem.duration.seconds
        duration = (length.isFinite && length > 0) ? length : 0
        previewPosition = 0
        preparing = false; buffering = false; error = nil
        rendered = false; endMessage = nil; holding = false; scrubbing = false; finished = false
        desiredAutoPlay = manual || (desiredAutoPlay && app.autoNext && !sleepTimer.blocksAutoAdvance)
        let size = nextItem.presentationSize
        if size.width > 0, size.height > 0 { videoSize = size }
        qp.automaticallyWaitsToMinimizeStalling = currentStream == nil
        attachObservers(to: nextItem, ticket: ticket)
        // A nonzero rate can still be waiting indefinitely at the episode boundary.
        if desiredAutoPlay { qp.playImmediately(atRate: app.speed) }
        else { qp.pause() }
        refreshPlaybackState()
        watchQueuedStart(ticket: ticket)
    }

    // Retry a stalled handoff once from the same media source, without another
    // network request. Never override a user pause, gesture, seek or item change.
    private func watchQueuedStart(ticket: UUID, retried: Bool = false) {
        queueRecovery = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.playID == ticket, self.desiredAutoPlay,
                  !self.scrubbing, !self.resumeAfterGesture, !self.finished, self.error == nil,
                  let qp = self.queuePlayer, let media = self.activeMedia,
                  qp.currentItem === self.activeItem, !(qp.currentTime().seconds >= 0.05),
                  !(self.pictureInPicture && qp.timeControlStatus == .paused) else { return }
            if retried {
                self.pause()
                self.buffering = false
                self.seamlessTransition = false
                self.error = "下一集未能开始播放，请重试。"
                return
            }
            guard let item = media.item() else { return }
            self.removeQueuedItem()
            self.playID = UUID()
            self.rendered = false
            self.install(item: item, startAt: 0, autoPlay: true, ticket: self.playID, media: media)
            self.watchQueuedStart(ticket: self.playID, retried: true)
        }
    }

    private func ended() {
        if let qp = queuePlayer, let queued = queuedItem {
            if qp.currentItem === queued { adoptQueuedNext(); return }
            // The end notification and currentItem KVO have no guaranteed order.
            // Give .advance a chance before falling back to an ordinary load.
            let ticket = playID
            queueRecovery?.cancel()
            queueRecovery = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.playID == ticket, !self.stopped else { return }
                if qp.currentItem === queued { self.adoptQueuedNext() }
                else { self.finishEpisode() }
            }
            return
        }
        finishEpisode()
    }

    private func finishEpisode() {
        guard !finished else { return }
        recordEpisodeCompletion()
        endHold(); isPlaying = false; position = 0; finished = true
        if sleepTimer.consumeEpisodeEnded() {
            desiredAutoPlay = false
            endMessage = "本集已播完，定时关闭已暂停"
            showNotice("本集已播完，定时关闭已暂停")
            updateNowPlayingInfo()
            return
        }
        if index + 1 < detail.episodes.count {
            if app.autoNext {
                // Seamless auto-next: reuse the player and hold the last frame instead of sliding to a placeholder.
                load(index: index + 1, startAt: 0, autoPlay: desiredAutoPlay, seamless: true)
            } else {
                endMessage = "本集已播完，上滑观看下一集"
            }
        } else {
            endMessage = "已播完最后一集"
            Task { await advanceSeason() }
        }
        updateNowPlayingInfo()
    }

    /// After the last episode, continues with the next season when it is on line and autoplay is on.
    private func advanceSeason() async {
        guard let works = try? await DramaAPI.shared.related(id: detail.drama.id), let next = RelatedWorks.nextSeason(works), !stopped, finished else { return }
        if next.upcoming {
            let release = (try? await DramaAPI.shared.upcomingRelease(id: next.id, title: next.drama.title)) ?? ""
            guard !stopped, finished else { return }
            endMessage = "已播完最后一集，\(next.season)\(release.isEmpty ? "待上线" : release)，可在详情页预约"
        }
        else if app.autoNext { app.play(next.drama) }
        else { endMessage = "已播完最后一集，\(next.season)可在详情页观看" }
    }

    private var preloadDepth: Int {
        guard !sleepTimer.blocksAutoAdvance else { return 0 }
        if app.preloadNext { return app.preloadCount }
        // Even with bulk preloading off, background audio and PiP need one queued item.
        return (pictureInPicture || app.backgroundPlayback) && app.autoNext ? 1 : 0
    }

    private var canPrefetch: Bool {
        guard !stopped, rendered, isPlaying, !buffering, !scrubbing, desiredAutoPlay,
              !finished, !resumeAfterGesture, error == nil, let item = activeItem,
              item === queuePlayer?.currentItem else { return false }
        let remaining = duration > 0 ? duration - position : .infinity
        let rate = Double(holding ? holdSpeed : app.speed)
        if !app.preloadNext { return remaining <= 15 * rate }
        if activeMedia?.complete == true || item.isPlaybackLikelyToKeepUp || remaining <= 2 * rate { return true }
        let now = item.currentTime().seconds
        return item.loadedTimeRanges.contains {
            let range = $0.timeRangeValue
            return range.start.seconds <= now && range.end.seconds - now >= min(2 * rate, remaining)
        }
    }

    private func prefetchIfReady() {
        guard preloadDepth > 0, index + 1 < detail.episodes.count, !stopped else { return }
        syncQueuedNextItem()
        let ticket = playID
        preloads.start(detail: detail, index: index, ahead: preloadDepth, quality: app.playbackQuality,
                       fill: app.preloadNext, permitted: { [weak self] in
            guard let self else { return false }
            return self.playID == ticket && self.canPrefetch
        }, onNextReady: { [weak self] in
            guard let self, self.playID == ticket else { return }
            self.syncQueuedNextItem()
        })
    }

    private func syncQueuedNextItem() {
        guard let qp = queuePlayer, app.autoNext, desiredAutoPlay, preloadDepth > 0, !stopped, !preparing,
              queuedItem == nil, index + 1 < detail.episodes.count,
              let current = activeItem, qp.currentItem === current,
              let nextItem = preloads.ready(at: index + 1, quality: app.playbackQuality)?.item() else { return }
        nextItem.audioTimePitchAlgorithm = .spectral
        guard qp.canInsert(nextItem, after: current) else { return }
        queuedItem = nextItem
        qp.insert(nextItem, after: current)
        qp.actionAtItemEnd = .advance
    }

    private func removeQueuedItem() {
        queuePlayer?.actionAtItemEnd = .pause
        if let queued = queuedItem { queuePlayer?.remove(queued) }
        queuedItem = nil
    }

    private func saveProgress(flush: Bool = false) {
        guard rendered, !finished else { return }
        let value = activeItem?.currentTime().seconds ?? position
        let current = value.isFinite ? max(0, value) : position
        let restored = bindRestoredAccount(at: current)
        if let historyStore {
            if restored { historyStore.record(drama: detail.drama, episode: episode, position: current) }
            else { historyStore.updatePosition(dramaID: detail.drama.id, episodeID: episode.id, position: current) }
            if flush { historyStore.flush() }
        }
        lastSave = Date()
        let account = AccountService.shared
        guard let historyOwner, historyOwner == account.historyOwner, accountToken == account.playbackToken,
              account.progressUploadsEnabled, current.isFinite, current >= 0, current < 1e10, duration.isFinite, duration > 0 else { return }
        let milliseconds = Int64(current * 1000)
        // Dismissing an old, paused player must not give stale progress a newer timestamp.
        if lastReported?.episode == episode.id && lastReported?.milliseconds == milliseconds {
            if flush { account.flushPendingUploads() }
            return
        }
        lastReported = (episode.id, milliseconds)
        account.observePlayback(drama: detail.drama, episode: episode, position: current, duration: duration, token: accountToken, force: flush)
    }

    private func detachActiveItemObservers() {
        queueRecovery?.cancel(); queueRecovery = nil
        itemObservations.removeAll()
        itemNotifications.forEach { NotificationCenter.default.removeObserver($0) }
        itemNotifications.removeAll()
    }

    private func releaseActiveMedia(clearPlayerItem: Bool) {
        endHold()
        detachActiveItemObservers()
        activeItem = nil
        if clearPlayerItem {
            queuePlayer?.pause()
            queuePlayer?.removeAllItems()
            isPlaying = false; buffering = false
        }
        activeMedia = nil // the rolling window owns and retires the underlying media
    }

    private func releasePlayer() {
        releaseActiveMedia(clearPlayerItem: true)
        if let periodic, let queuePlayer { queuePlayer.removeTimeObserver(periodic) }; periodic = nil
        playerObservations.removeAll()
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }; interruptionObserver = nil
        queuePlayer?.replaceCurrentItem(with: nil)
        queuePlayer = nil
        player = nil
        surfaceDisplayed = false
    }

    func stop() {
        guard !stopped else { return }
        saveProgress(flush: true)
        stopped = true; onSlide = nil; resumeAfterGesture = false
        sleepTimer.stop()
        teardownRemoteCommands()
        requestTask?.cancel(); requestTask = nil
        qualityNoticeTask?.cancel(); qualityNoticeTask = nil; qualityNotice = nil
        removeQueuedItem()
        preloads.stop()
        playID = UUID()
        releasePlayer()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func setupRemoteCommands() {
        #if os(iOS)
        guard remoteCommandTokens.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        let playToken = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPlaying else { return }
                self.toggle()
            }
            return .success
        }
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        let nextToken = center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        let prevToken = center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let target = posEvent.positionTime
            Task { @MainActor in
                guard let self, self.duration > 0 else { return }
                self.previewPosition = min(max(0, target), self.duration)
                self.setSeeking(false)
                self.updateNowPlayingInfo()
            }
            return .success
        }
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = detail.episodes.count > 1
        center.previousTrackCommand.isEnabled = detail.episodes.count > 1
        center.changePlaybackPositionCommand.isEnabled = true
        remoteCommandTokens = [
            (center.playCommand, playToken),
            (center.pauseCommand, pauseToken),
            (center.togglePlayPauseCommand, toggleToken),
            (center.nextTrackCommand, nextToken),
            (center.previousTrackCommand, prevToken),
            (center.changePlaybackPositionCommand, seekToken),
        ]
        updateNowPlayingInfo()
        #endif
    }

    private func teardownRemoteCommands() {
        #if os(iOS)
        for (command, token) in remoteCommandTokens {
            command.removeTarget(token)
        }
        remoteCommandTokens.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #endif
    }

    private func updateNowPlayingInfo() {
        #if os(iOS)
        guard !stopped else { return }
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = index + 1 < detail.episodes.count
        center.previousTrackCommand.isEnabled = index > 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: detail.drama.title,
            MPMediaItemPropertyArtist: "第 \(episode.index) 集 / 共 \(detail.episodes.count) 集",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, position),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(holding ? holdSpeed : app.speed) : 0.0,
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #endif
    }
}
