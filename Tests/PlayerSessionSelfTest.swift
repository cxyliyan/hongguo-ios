import AVFoundation
import Foundation

// Host-only doubles for the iOS shell and transport. PlayerSession and AVQueuePlayer
// are the production ones, playing a locally generated, nine-second H.264 movie.
struct PlaybackRequest {
    let detail: DramaDetail
    var index = 0
    var position = 0.0
    var recordsLocalHistory = true
}
@MainActor final class AppModel {
    var preloadNext = true, autoNext = true, backgroundPlayback = false
    var preloadCount = 3
    var speed: Float = 1.5
    var playbackQuality = "auto"
    let library: LibraryStore
    init(root: URL) { library = LibraryStore(directory: root) }
    func play(_ drama: Drama) {}
}
struct AVAudioSession {
    enum Category { case playback }
    enum Mode { case moviePlayback }
    enum Options { case notifyOthersOnDeactivation }
    static let interruptionNotification = Notification.Name("test-interruption")
    static func sharedInstance() -> Self { Self() }
    func setCategory(_ category: Category, mode: Mode) {}
    func setActive(_ active: Bool, options: Options? = nil) {}
}
@MainActor final class AccountService {
    static let shared = AccountService()
    var playbackToken = UUID()
    var historyOwner: String?
    var progressUploadsEnabled = true
    var observations: [(episode: String, position: Double, duration: Double, force: Bool)] = []
    func flushPendingUploads() {}
    func observePlayback(drama: Drama, episode: Episode, position: Double, duration: Double, token: UUID, force: Bool) {
        precondition(token == playbackToken && historyOwner != nil && progressUploadsEnabled)
        observations.append((episode.id, position, duration, force))
    }
}
enum Haptics { static func holdSpeedBegan() {} }
func friendlyError(_ error: Error) -> String { error.localizedDescription }
struct RelatedWork { let id: String, drama: Drama, season: String, upcoming: Bool }
enum RelatedWorks { static func nextSeason(_ works: [RelatedWork]) -> RelatedWork? { nil } }
@MainActor final class DramaAPI {
    static let shared = DramaAPI()
    var movie: URL!
    var requests = [String]()
    var cancelledID: String?
    var offline = false
    var delayedID: String?
    func track(episodeID: String, seriesID: String, quality: String) async throws -> VideoTrack {
        requests.append(episodeID)
        if offline { throw URLError(.notConnectedToInternet) }
        if delayedID == episodeID { try await Task.sleep(for: .milliseconds(350)) }
        if episodeID == cancelledID { throw CancellationError() }
        return VideoTrack(url: movie, spadeA: "", encrypted: false, definition: quality)
    }
    func related(id: String) -> [RelatedWork] { [] }
    func upcomingRelease(id: String, title: String) -> String { "" }
}
@MainActor final class MediaPreparer {
    static let shared = MediaPreparer()
    var pins = 0
    var downloads = 0
    func cachedPlayback(track: VideoTrack, episodeID: String) -> URL? { nil }
    func pin(_ url: URL) { pins += 1 }
    func unpin(_ url: URL) { pins -= 1; precondition(pins >= 0) }
    func prepare(track: VideoTrack, episodeID: String, progress: (String, Double) -> Void) -> URL {
        downloads += 1
        return track.url
    }
}
@MainActor final class ProgressivePlayback {
    var source: ProgressivePlayback { self }
    func prefetchNextBlock(openingOnly: Bool = false) async throws -> Bool {
        if !openingOnly { Self.filled.append(id) }
        return true
    }
    static var filled = [String]()
    static var discarded = [String]()
    private let id: String
    let asset: AVURLAsset
    static var openStreams = 0
    private init(url: URL, id: String) { self.id = id; asset = AVURLAsset(url: url); Self.openStreams += 1 }
    static func open(track: VideoTrack, episodeID: String, progress: (String, Double) -> Void = { _, _ in }) -> ProgressivePlayback {
        progress("", 1)
        return ProgressivePlayback(url: track.url, id: episodeID)
    }
    func resume() {}
    func pause() {}
    func close(discardCache: Bool = false) { if discardCache { Self.discarded.append(id) }; Self.openStreams -= 1; precondition(Self.openStreams >= 0) }
}

@main @MainActor enum PlayerSessionSelfTest {
    static func until(_ reason: String, check: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(9)
        while !check() {
            guard Date() < deadline else { throw HGError.message("Timeout: " + reason) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = root.appendingPathComponent("local.mp4")
        try await ProgressiveFixture.make().plain.write(to: movie)
        DramaAPI.shared.movie = movie
        let detail = DramaDetail(
            drama: Drama(id: "demo", title: "test", coverURL: "", summary: "", episodeCount: 3),
            episodes: (1...3).map { Episode(id: String($0), index: $0, title: "") })
        let app = AppModel(root: root)
        let session = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        session.start()
        try await until("initial item") { session.player?.currentItem != nil }
        let player = session.player as! AVQueuePlayer
        session.surfaceDisplayChanged(true)
        try await until("second item queued") { player.items().count == 2 }
        let first = player.currentItem!
        let second = player.items()[1]

        // AVFoundation can deliver the end notification before it updates currentItem.
        // Keep the queued item intact until that update and ignore a duplicate late notification.
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: first)
        try await Task.sleep(for: .milliseconds(80))
        precondition(player.items().contains(second), "end notification discarded a ready item")
        if player.currentItem === first { player.advanceToNextItem() }
        try await until("second episode playing") {
            session.index == 1 && session.rendered && !session.buffering && player.currentTime().seconds > 0.1
        }
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: first)
        precondition(player.currentItem === second && player.rate == app.speed)
        try await until("third item queued") { player.items().count == 2 }
        await player.seek(to: CMTime(seconds: 8.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await until("natural queue advancement") {
            session.index == 2 && session.rendered && !session.buffering && player.currentTime().seconds > 0.1
        }
        precondition(DramaAPI.shared.requests == ["1", "2", "3"])
        precondition(app.library.progress(for: detail.drama.id)?.episodeID == "3")
        session.stop()
        try await until("cache releases") { MediaPreparer.shared.pins == 0 && ProgressivePlayback.openStreams == 0 }
        print("PASS queued autoplay, early/late end notifications, speed, history and cache ownership")

        app.preloadNext = false
        let downloads = MediaPreparer.shared.downloads
        let pip = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        pip.start()
        try await until("inline player") { pip.player?.currentItem != nil }
        let inline = pip.player as! AVQueuePlayer
        pip.surfaceDisplayChanged(true)
        try await until("initial playback") { pip.rendered && pip.isPlaying }
        precondition(inline.items().count == 1)
        pip.setPictureInPicture(true)
        pip.surfaceDisplayChanged(false)
        try await until("PiP next stream") { inline.items().count == 2 }
        await inline.seek(to: CMTime(seconds: 8.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await until("PiP continued without inline surface") {
            pip.index == 1 && pip.isPlaying && pip.rendered && inline.items().count == 2
        }
        precondition(inline === pip.player && MediaPreparer.shared.downloads == downloads)
        app.autoNext = false
        pip.preferencesChanged()
        precondition(inline.items().count == 1 && inline.actionAtItemEnd == .pause)
        pip.setPictureInPicture(false)
        pip.stop()
        try await until("stream releases") { ProgressivePlayback.openStreams == 0 }
        print("PASS PiP queue with inline surface detached, no full-file preload, autoplay disabled")

        app.autoNext = true
        app.preloadNext = true
        let background = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        background.start()
        try await until("player before suspend") { background.player?.currentItem != nil }
        let queue = background.player as! AVQueuePlayer
        background.surfaceDisplayChanged(true)
        try await until("ready before suspend") { queue.items().count == 2 }
        let pending = queue.items()[1]
        queue.advanceToNextItem()
        background.suspend()
        precondition(background.index == 1 && queue.currentItem === pending && queue.rate == 0)
        background.stop()
        try await until("background releases") { MediaPreparer.shared.pins == 0 && ProgressivePlayback.openStreams == 0 }
        print("PASS suspend during queue advancement")

        let stalled = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        stalled.start()
        try await until("player before stall") { stalled.player?.currentItem != nil }
        let stuck = stalled.player as! AVQueuePlayer
        stalled.surfaceDisplayChanged(true)
        try await until("item before stall") { stuck.items().count == 2 }
        stuck.advanceToNextItem()
        try await until("adopted before stall") { stalled.index == 1 }
        // Model a stopped playback clock after AVQueuePlayer advances. There is
        // still autoplay intent, unlike a user pause through PlayerSession.
        stuck.pause()
        await stuck.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        let ticket = stalled.playID
        let lookups = DramaAPI.shared.requests.filter { $0 == "2" }.count
        try await until("resume pinned movie after stalled advancement") {
            stalled.playID != ticket && stalled.isPlaying && stuck.currentTime().seconds > 0.1
        }
        precondition(stalled.index == 1 && DramaAPI.shared.requests.filter { $0 == "2" }.count == lookups)
        stalled.stop()
        try await until("recovered pin released") { MediaPreparer.shared.pins == 0 && ProgressivePlayback.openStreams == 0 }
        print("PASS bounded recovery of stalled next episode without another lookup")

        // No currentItem transition at all: the fallback must also reuse the pin.
        let fallback = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        fallback.start()
        try await until("fallback player") { fallback.player?.currentItem != nil }
        let delayed = fallback.player as! AVQueuePlayer
        fallback.surfaceDisplayChanged(true)
        try await until("ready before missing advancement") { delayed.items().count == 2 }
        let count = DramaAPI.shared.requests.filter { $0 == "2" }.count
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: delayed.currentItem)
        try await until("ordinary load after missing advancement") {
            fallback.index == 1 && fallback.isPlaying && fallback.rendered
        }
        precondition(DramaAPI.shared.requests.filter { $0 == "2" }.count == count)
        app.preloadNext = false
        fallback.preferencesChanged()
        DramaAPI.shared.cancelledID = "3"
        fallback.load(index: 2)
        try await until("cancelled response leaves loading state") { fallback.error != nil && !fallback.preparing }
        fallback.stop()
        try await until("all media released") { MediaPreparer.shared.pins == 0 && ProgressivePlayback.openStreams == 0 }
        print("PASS missing queue advancement, disabling preloading and cancelled source request")

        DramaAPI.shared.cancelledID = nil
        try await verifyPreloadWindow(app: app)
        try await verifyProgressUploads(app: app)
        verifyLandscapeGestureRules()
        print("PASS landscape gesture rules, settings persistence and system status helpers")
    }

    private static func verifyProgressUploads(app: AppModel) async throws {
        let account = AccountService.shared
        precondition(account.observations.isEmpty, "guest playback leaked into the upload queue")
        account.historyOwner = "account-a"
        app.autoNext = false
        app.preloadNext = true
        let detail = DramaDetail(drama: Drama(id: "701", title: "test", coverURL: "", summary: "", episodeCount: 2),
                                 episodes: [Episode(id: "801", index: 1, title: ""), Episode(id: "802", index: 2, title: "")])
        let session = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        session.start()
        session.surfaceDisplayChanged(true)
        try await until("first displayed episode") { session.rendered && session.duration > 0 && session.position > 0.1 }
        session.pause()
        try await until("pause recorded") { account.observations.last?.force == true }
        precondition(account.observations.allSatisfy { $0.episode == "801" }, "preload should not upload")
        session.setSeeking(true)
        session.previewPosition = 4.25
        session.setSeeking(false)
        try await until("precise paused seek") {
            guard let last = account.observations.last else { return false }
            return last.force && abs(last.position - 4.25) < 0.05
        }
        let count = account.observations.count
        session.flushPlaybackProgress()
        precondition(account.observations.count == count, "stale pause overwrote a newer observation")
        account.progressUploadsEnabled = false
        session.setSeeking(true)
        session.previewPosition = 1.75
        session.setSeeking(false)
        try await until("opted-out seek saved locally") {
            abs((app.library.historyStore(for: "account-a").progress(for: "701")?.position ?? 0) - 1.75) < 0.05
        }
        account.progressUploadsEnabled = true
        account.playbackToken = UUID()
        account.historyOwner = "account-b"
        session.stop()
        precondition(account.observations.count == count, "old player uploaded to another account")
        let next = PlayerSession(request: PlaybackRequest(detail: detail, position: 4.25), app: app)
        next.start()
        next.surfaceDisplayChanged(true)
        try await until("new account resume") { next.rendered && next.position > 4.25 && next.duration > 0 }
        precondition((app.library.historyStore(for: "account-b").progress(for: "701")?.position ?? 0) >= 4.24)
        precondition(account.observations.dropFirst(count).allSatisfy { $0.position >= 4.24 }, "resume uploaded zero before seek")
        await next.player?.seek(to: CMTime(seconds: 8.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await until("completed episode upload") {
            guard let last = account.observations.last else { return false }
            return last.force && last.duration > 0 && last.position == last.duration
        }
        next.stop()
        account.historyOwner = nil
        print("PASS guest isolation, pause, exact seek, disabled uploads, stale player, account switch and completion")
    }

    private static func verifyPreloadWindow(app: AppModel) async throws {
        let detail = DramaDetail(
            drama: Drama(id: "window", title: "window", coverURL: "", summary: "", episodeCount: 8),
            episodes: (1...8).map { Episode(id: "w\($0)", index: $0, title: "") })
        let api = DramaAPI.shared
        api.requests = []
        ProgressivePlayback.filled = []
        ProgressivePlayback.discarded = []
        app.autoNext = true
        app.preloadNext = true
        app.preloadCount = 3
        let session = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        session.start()
        session.surfaceDisplayChanged(true)
        try await until("three future episodes fully cached") { ProgressivePlayback.filled.count == 4 }
        precondition(api.requests == ["w1","w2","w3","w4"])
        let queue = session.player as! AVQueuePlayer
        precondition(queue.items().count == 2)
        api.offline = true
        queue.advanceToNextItem()
        try await until("offline first handoff") { session.index == 1 && session.rendered && queue.items().count == 2 }
        let bufferedThird = queue.items()[1]
        session.holdForGesture()
        session.load(index: 2, startAt: 0)
        precondition(queue.currentItem === bufferedThird, "Swipe discarded the buffered next item")
        try await until("offline manual swipe") { session.index == 2 && session.rendered && queue.items().count == 2 }
        precondition(ProgressivePlayback.discarded == ["w1"])
        session.load(index: 1, startAt: 0)
        try await until("offline previous episode") { session.index == 1 && session.rendered }
        session.suspend()
        session.toggle()
        session.load(index: 3, startAt: 0)
        try await until("offline skip to last cached episode") { session.index == 3 && session.rendered }
        precondition(api.requests.filter { ["w1","w2","w3","w4"].contains($0) }.count == 4)
        session.stop()
        precondition(ProgressivePlayback.openStreams == 0)
        print("PASS three-episode window, offline queue, swiping, backtracking, no duplicate lookups, old episode released")

        api.offline = false
        api.requests = []
        api.delayedID = "w2"
        app.autoNext = false
        app.preloadCount = 1
        let manual = PlayerSession(request: PlaybackRequest(detail: detail), app: app)
        manual.start()
        manual.surfaceDisplayChanged(true)
        try await until("preparing second episode") { api.requests.contains("w2") }
        precondition((manual.player as! AVQueuePlayer).items().count == 1)
        manual.load(index: 1, startAt: 0)
        try await until("in-flight transfer") { manual.rendered && manual.index == 1 }
        precondition(api.requests.filter { $0 == "w2" }.count == 1)
        api.delayedID = nil
        app.preloadCount = 5
        manual.preferencesChanged()
        try await until("expanded window") { api.requests.contains("w7") }
        precondition(!api.requests.contains("w8"))
        app.preloadCount = 1
        manual.preferencesChanged()
        try await until("shrunk window") { ProgressivePlayback.openStreams == 3 }
        app.preloadNext = false
        manual.preferencesChanged()
        precondition(ProgressivePlayback.openStreams == 1)
        manual.stop()
        precondition(ProgressivePlayback.openStreams == 0)
        print("PASS in-flight takeover, manual-only playback, live resizing and disabling preloads")
    }

    private static func verifyLandscapeGestureRules() {
        let suite = "com.hongguo.test.gestures.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { preconditionFailure("Unable to create test UserDefaults") }
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = PlayerGestureSettings.load(from: defaults)
        precondition(initial.leftVertical == .brightness)
        precondition(initial.rightVertical == .volume)
        precondition(initial.horizontal == .seek)
        precondition(initial.hasAnyEnabled)

        let swapped = PlayerGestureSettings(leftVertical: .volume, rightVertical: .brightness, horizontal: .none)
        swapped.store(in: defaults)
        precondition(PlayerGestureSettings.load(from: defaults) == swapped)

        defaults.set("invalid", forKey: PlayerGestureSettings.leftVerticalKey)
        defaults.set("invalid", forKey: PlayerGestureSettings.rightVerticalKey)
        defaults.set("invalid", forKey: PlayerGestureSettings.horizontalKey)
        precondition(PlayerGestureSettings.load(from: defaults) == PlayerGestureSettings())

        precondition(PlayerGestureRules.mayStartLandscapeDrag(downX: 500, downY: 200, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 20, downY: 200, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 980, downY: 200, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 500, downY: 30, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 500, downY: 380, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))

        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 10, dy: -60, settings: initial) == .brightness)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 10, dy: -60, settings: initial) == .volume)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 80, dy: 12, settings: initial) == .horizontalSeek)

        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 250, width: 1000, dx: 0, dy: 50, settings: swapped) == .volume)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 750, width: 1000, dx: 0, dy: -50, settings: swapped) == .brightness)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 500, width: 1000, dx: 90, dy: 10, settings: swapped) == nil)

        let leftDisabled = PlayerGestureSettings(leftVertical: .none, rightVertical: .volume, horizontal: .seek)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 4, dy: -50, settings: leftDisabled) == nil)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 4, dy: -50, settings: leftDisabled) == .volume)

        let switchLeft = PlayerGestureSettings(leftVertical: .switchEpisode, rightVertical: .volume, horizontal: .seek)
        let switchRight = PlayerGestureSettings(leftVertical: .none, rightVertical: .switchEpisode, horizontal: .none)
        for settings in [switchLeft, switchRight] {
            settings.store(in: defaults)
            precondition(PlayerGestureSettings.load(from: defaults) == settings)
            precondition(settings.hasAnyEnabled)
        }
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 5, dy: -50, settings: switchLeft) == .switchEpisode)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 5, dy: -50, settings: switchLeft) == .volume)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 80, dy: -15, settings: switchLeft) == .horizontalSeek)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 5, dy: 50, settings: switchRight) == nil)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 5, dy: 50, settings: switchRight) == .switchEpisode)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: -80, dy: 15, settings: switchRight) == nil)

        // At 400 points tall, the projected drag must reach 120 points in either direction.
        precondition(PlayerGestureRules.episodeDirection(translation: -120, velocity: 0, height: 400) == 1)
        precondition(PlayerGestureRules.episodeDirection(translation: 120, velocity: 0, height: 400) == -1)
        precondition(PlayerGestureRules.episodeDirection(translation: -119, velocity: 0, height: 400) == 0)
        precondition(PlayerGestureRules.episodeDirection(translation: 119, velocity: 0, height: 400) == 0)
        precondition(PlayerGestureRules.episodeDirection(translation: -120, velocity: 0, height: 800) == 0)
        precondition(PlayerGestureRules.episodeDirection(translation: -30, velocity: -500, height: 400) == 1)
        precondition(PlayerGestureRules.episodeDirection(translation: 30, velocity: 500, height: 400) == -1)
        precondition(PlayerGestureRules.episodeDirection(translation: 150, velocity: -500, height: 400) == 0)

        precondition(abs(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.5, totalDy: -65, containerHeight: 400, maxSpan: 360) - 0.75) < 0.001)
        precondition(abs(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.5, totalDy: 65, containerHeight: 400, maxSpan: 360) - 0.25) < 0.001)
        precondition(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.8, totalDy: -500, containerHeight: 400, maxSpan: 360) == 1)
        precondition(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.2, totalDy: 500, containerHeight: 400, maxSpan: 360) == 0)
        precondition(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.5, totalDy: -180, containerHeight: 1200, maxSpan: 360) == 1)

        precondition(PlayerGestureRules.batteryPercent(from: 0.854) == 85)
        precondition(PlayerGestureRules.batteryPercent(from: 1.0) == 100)
        precondition(PlayerGestureRules.batteryPercent(from: -1.0) == nil)
        let utc = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 9 * 3600 + 5 * 60)
        precondition(PlayerGestureRules.formatClock(date, locale: Locale(identifier: "en_US_POSIX"), timeZone: utc) == "09:05")

        // Sleep timer rules: duration clamping, clock rollover, countdown formatting, and finish-episode policy.
        let dur = SleepTimerRules.durationDeadline(from: date, hours: 1, minutes: 20)
        precondition(dur.totalMinutes == 80 && dur.label == "1小时20分")
        precondition(SleepTimerRules.clampCustomDuration(hours: 0, minutes: 0).totalMinutes == 1)
        precondition(SleepTimerRules.clampCustomDuration(hours: 9, minutes: 0).totalMinutes == 300)
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = utc
        let sameDay = SleepTimerRules.clockDeadline(from: date, hour: 10, minute: 0, calendar: utcCal)
        precondition(!sameDay.isTomorrow && sameDay.label == "10:00" && SleepTimerRules.remainingSeconds(until: sameDay.deadline, from: date) == 55 * 60)
        let nextDay = SleepTimerRules.clockDeadline(from: date, hour: 9, minute: 0, calendar: utcCal)
        precondition(nextDay.isTomorrow && nextDay.label == "次日 09:00")
        precondition(SleepTimerRules.formatCountdown(75) == "01:15")
        precondition(SleepTimerRules.formatCountdown(3665) == "1:01:05")
        precondition(SleepTimerRules.expiryAction(finishCurrentEpisode: true, isActivelyPlaying: true) == .waitForEpisodeEnd)
        precondition(SleepTimerRules.expiryAction(finishCurrentEpisode: true, isActivelyPlaying: false) == .pauseImmediately)
        precondition(SleepTimerRules.expiryAction(finishCurrentEpisode: false, isActivelyPlaying: true) == .pauseImmediately)

        let timer = SleepTimerController()
        timer.setEndOfEpisode()
        precondition(timer.blocksAutoAdvance && timer.badgeText == "播完本集")
        precondition(timer.consumeEpisodeEnded() == true && !timer.isActive && !timer.blocksAutoAdvance)
        timer.stop()
    }
}
