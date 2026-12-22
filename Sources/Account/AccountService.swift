// SPDX-License-Identifier: GPL-3.0-only
// Protocol behavior adapted from hongguo-android 72d5531 / tsukiyo-zero/hongguoTV.
import Foundation
import Combine
import CryptoKit
import Security
#if os(iOS)
import UIKit
#endif

struct CloudReservation: Identifiable, Codable, Equatable {
    var id: String { drama.id }
    let drama: Drama
    let online: Bool
    let publishText: String
    /// `schedule_publish_time` in milliseconds; absent in data saved before 0.1.22.
    var publishAt: Int64?
}

struct AccountCredentials: Codable {
    var cookie: String
    var source: String
    var deviceID: String = ""
    var installID: String = ""
    var device: [String: String] = [:]
    var appDeviceCookie: String = ""
}

private struct AccountSnapshot: Codable {
    var credentials: AccountCredentials
    var profileID: String
    var nickname: String
    var avatarURL: String?
    var favorites: [Drama]
    var history: [LibraryEntry]
    var reservations: [CloudReservation]
    var pendingProgress: [CloudProgressUpload]?
    var likes: [Drama]?
    var lastProgressUpload: ProgressReceipt?
}

struct ProgressReceipt: Codable {
    let date: Date
    let dramaID: String
    let title: String
    let episodeIndex: Int
}

private struct CloudProgressUpload: Codable {
    let drama: Drama
    let episode: Episode
    let positionMS: Int64
    let durationMS: Int64
    let observedAtMS: Int64
    let revision: UUID?
}

private final class AccountTransport: NSObject, URLSessionTaskDelegate {
    static let shared = AccountTransport()
    lazy var session: URLSession = {
        makeSession()
    }()
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }
    func cancelAndReset() {
        let previous = session
        session = makeSession()
        previous.invalidateAndCancel()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Credentials and one-shot writes never follow redirects.
    }
}

private enum AccountVault {
    static let keyService = "com.ooiua.hongguo.ios.account-key"
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hongguo/account-v1.enc")
    }
    static func key(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [kSecClass as String:kSecClassGenericPassword,
                                   kSecAttrService as String:keyService, kSecAttrAccount as String:"encryption-v1"]
        var read = query
        read[kSecReturnData as String] = true; read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 { return SymmetricKey(data: bytes) }
        guard create, status == errSecItemNotFound else { throw HGError.message("账号安全存储暂不可用") }
        let bytes = HGCrypto.random(32)
        var add = query
        add[kSecValueData as String] = bytes
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw HGError.message("账号加密密钥保存失败") }
        return SymmetricKey(data: bytes)
    }
    static func save(_ snapshot: AccountSnapshot) throws {
        let plaintext = try JSONEncoder().encode(snapshot)
        guard let data = try AES.GCM.seal(plaintext, using: key(create: true)).combined else { throw HGError.message("账号加密失败") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        var file = url; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }
    static func load() throws -> AccountSnapshot? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.count <= 8 * 1024 * 1024 else { throw HGError.message("账号缓存文件过大") }
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(create: false))
        return try JSONDecoder().decode(AccountSnapshot.self, from: clear)
    }
    static func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
                                  kSecAttrService as String:keyService,kSecAttrAccount as String:"encryption-v1"]
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw HGError.message("账号密钥清理失败") }
    }
}

@MainActor
final class AccountService: ObservableObject {
    static let shared = AccountService()
    static let website = URL(string: "https://hongguoduanju.com")!
    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"
    @Published private(set) var state = "未登录"
    @Published private(set) var nickname = ""
    @Published private(set) var avatarURL = ""
    @Published private(set) var authenticated = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var favorites: [Drama] = []
    @Published private(set) var history: [LibraryEntry] = []
    @Published private(set) var reservations: [CloudReservation] = []
    @Published private(set) var likes: [Drama] = []
    @Published private(set) var stats: AccountStats?
    @Published private(set) var listErrors: [String] = []
    @Published private(set) var pendingFavorites = Set<String>()
    @Published private(set) var favoriteBusyIDs = Set<String>()
    @Published private(set) var pendingProgressCount = 0
    @Published private(set) var lastProgressUpload: ProgressReceipt?
    @Published private(set) var lastHistoryRefreshAt: Date?
    @Published var progressUploadsEnabled = AccountRules.uploadsEnabled(in: .standard) {
        didSet {
            UserDefaults.standard.set(progressUploadsEnabled, forKey: "account.progressUploadsEnabled")
            if !progressUploadsEnabled {
                cancelUploads(); uploadPolicy = ProgressUploadPolicy()
                pendingProgress = [:]; lastProgressUpload = nil; try? persist()
            }
        }
    }
    private var credentials: AccountCredentials?
    private(set) var profileID = ""
    private var generation = UUID() {
        didSet {
            cancelAutomaticReads()
            lastRead.removeAll()
            uploadPolicy = ProgressUploadPolicy()
            verifyingHistory = false
            lastProgressUpload = nil
            lastHistoryRefreshAt = nil
        }
    }
    enum ListKind: String, CaseIterable {
        case history = "账户历史", favorites = "收藏", reservations = "账户预约", likes = "账户点赞"
    }
    private var automaticReads: [ListKind: Task<Void, Never>] = [:]
    private var lastRead: [ListKind: Date] = [:]
    private var retryUpload: Task<Void, Never>?
    private var retryDelay = 5
    private var uploadPolicy = ProgressUploadPolicy()
    private static let progressRefusedMessage = "进度未能上传，可在账号设置中重试。"
    private var verifyingHistory = false
    private var historyMetadata: Task<Void, Never>?
    private var favoriteOptimistic = [String: (drama: Drama, add: Bool)]()
    private var pendingProgress = [String:CloudProgressUpload]() {
        didSet { if pendingProgressCount != pendingProgress.count { pendingProgressCount = pendingProgress.count } }
    }
    private var uploadTask: Task<Void,Never>?
    private var uploadEpoch = UUID()
    private var uploadWaiting = false
    private var forceUploadPending = false
    #if os(iOS)
    private var backgroundUpload: UIBackgroundTaskIdentifier = .invalid
    #endif
    private var session: URLSession { AccountTransport.shared.session }

    #if PROGRESS_SYNC_TESTS
    // Host tests use two isolated clients, no Keychain, signing or external requests.
    private var testRequest: ((String, Data?) async throws -> [String: Any])!
    init(testRequest: @escaping (String, Data?) async throws -> [String: Any]) {
        self.testRequest = testRequest
        credentials = AccountCredentials(cookie: "", source: "APP")
        profileID = "test"
        authenticated = true
    }
    #endif

    private init() {
        do {
            if let snapshot = try AccountVault.load() {
                credentials = snapshot.credentials; profileID = snapshot.profileID; nickname = snapshot.nickname
                avatarURL = snapshot.avatarURL.flatMap(AccountRules.safeImageURL) ?? ""
                favorites = snapshot.favorites; history = snapshot.history; reservations = snapshot.reservations; likes = snapshot.likes ?? []
                if progressUploadsEnabled {
                    lastProgressUpload = snapshot.lastProgressUpload
                    for entry in snapshot.pendingProgress ?? [] { pendingProgress[entry.drama.id] = entry }
                }
                pendingProgressCount = pendingProgress.count
                state = "登录态待验证"
            }
        } catch { message = "账号缓存暂时无法读取，可重新登录；未登录记录不受影响。" }
    }
    var hasCredentials: Bool { credentials != nil }
    var playbackToken: UUID { generation }
    var historyOwner: String? { authenticated && !profileID.isEmpty ? profileID : nil }
    var statusPill: String {
        if authenticated { return progressUploadsEnabled ? "同步已开" : "已登录" }
        if busy { return "确认中" }
        if hasCredentials { return state.contains("官网已登录") ? "待连接" : "待验证" }
        return "未登录"
    }
    func clearMessage() { message = nil }
    func flushPendingUploads(manual: Bool = false) {
        if manual {
            uploadPolicy.allowManualRetry()
            retryUpload?.cancel(); retryUpload = nil
        }
        scheduleUploads(force: true)
    }

    /// The player has already saved its latest position. Only cover the pending network work.
    func finishUploadsInBackground() {
        flushPendingUploads()
        #if os(iOS)
        guard uploadTask != nil, backgroundUpload == .invalid else { return }
        backgroundUpload = UIApplication.shared.beginBackgroundTask(withName: "Playback progress") { [weak self] in
            self?.endBackgroundUpload()
        }
        #endif
    }

    private func endBackgroundUpload() {
        #if os(iOS)
        guard backgroundUpload != .invalid else { return }
        let identifier = backgroundUpload
        backgroundUpload = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
        #endif
    }

    func importCookie(_ cookie: String, source: String = "WEBSITE", deviceID: String = "", installID: String = "") async {
        guard !busy else { return }
        guard cookie.count <= 131072, !cookie.isEmpty,
              !cookie.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            message = "登录态格式无效"; return
        }
        guard source == "WEBSITE" || (source == "APP" && ProtocolJSON.identifier(deviceID) != nil && ProtocolJSON.identifier(installID) != nil) else {
            message = "App 登录态需提供有效且对应的设备和安装标识。"; return
        }
        do { try AccountVault.clear() } catch { message = "旧账号安全存储无法清理，请稍后重试。"; return }
        AccountTransport.shared.cancelAndReset()
        cancelUploads(); pendingProgress = [:]
        generation = UUID(); authenticated = false
        profileID = ""; nickname = ""; avatarURL = ""; favorites = []; history = []; reservations = []; likes = []; stats = nil; pendingFavorites = []; favoriteBusyIDs = []; favoriteOptimistic = [:]
        credentials = AccountCredentials(cookie: cookie, source: source, deviceID: deviceID, installID: installID)
        await verify()
    }

    func verify() async {
        guard var candidate = credentials, !busy else { return }
        cancelAutomaticReads(); cancelUploads(); authenticated = false
        let ticket = generation
        busy = true; message = nil; state = "正在验证账号"
        var websiteVerified = false
        var website: (avatar: String?, name: String?) = (nil, nil)
        defer { if ticket == generation { busy = false } }
        do {
            if candidate.source == "WEBSITE" {
                website = try await validateWebsite(candidate)
                guard ticket == generation else { return }
                websiteVerified = true
                // Shown on 我的 even if the cloud account cannot connect yet; the app profile overrides below.
                if nickname.isEmpty, let name = website.name { nickname = name }
                if avatarURL.isEmpty, let avatar = website.avatar { avatarURL = avatar }
                state = "官网已登录，正在连接云账号"
            }
            if ProtocolJSON.identifier(candidate.deviceID) == nil || ProtocolJSON.identifier(candidate.installID) == nil {
                let identity = try await PlaybackRegistration.register(session: session)
                guard ticket == generation else { return }
                candidate.deviceID = identity.deviceID; candidate.installID = identity.installID
                candidate.device = identity.device; candidate.appDeviceCookie = identity.appDeviceCookie
                credentials = candidate
            }
            let (json, response) = try await appJSON(candidate, path: "/reading/user/info/v1/")
            let data = ProtocolJSON.dictionary(json["data"])
            guard let rawID = AccountRules.businessID(data["biz_user_id"]) else {
                // A valid session on a number that never opened the official App has no business account (hongguoTV 0.1.18).
                throw HGError.message(candidate.source == "APP" && ProtocolJSON.text(data["biz_user_id"]).isEmpty ? "该账号还没有红果账号资料，请先用官方红果 App 登录一次后再试" : "账号资料未返回有效的业务身份，请重新验证。")
            }
            let gateway = response.value(forHTTPHeaderField: "X-Tt-Agw-Login")
            guard rawID != candidate.deviceID, rawID != candidate.installID,
                  ProtocolJSON.identifier(rawID) != nil || gateway == "1" else {
                throw HGError.message("官网会话已确认，但手机云账号未接通。可稍后重新验证。")
            }
            guard ticket == generation else { return }
            if !profileID.isEmpty && profileID != rawID {
                expire(); message = "账号身份发生变化，请重新登录后再同步数据。"; return
            }
            profileID = rawID; nickname = ProtocolJSON.text(data["user_name"])
            if nickname.isEmpty { nickname = website.name ?? "红果用户" }
            avatarURL = AccountRules.avatarURL(data) ?? website.avatar ?? ""
            credentials = candidate
            try persist()
            authenticated = true; state = "云账号已连接"
            busy = false
            await refresh()
        } catch {
            guard ticket == generation else { return }
            authenticated = false
            state = websiteVerified ? "官网已登录，手机云账号未接通" : "登录态待验证"
            message = safeMessage(error)
            if let failure = error as? AccountFailure, failure.expired {
                expire()
            } else if websiteVerified { try? persist() }
        }
    }

    func logout() {
        cancelUploads(); pendingProgress = [:]
        AccountTransport.shared.cancelAndReset()
        generation = UUID(); credentials = nil; profileID = ""; nickname = ""; avatarURL = ""
        authenticated = false; busy = false; state = "未登录"
        favorites = []; history = []; reservations = []; likes = []; stats = nil; listErrors = []; pendingFavorites = []; favoriteBusyIDs = []; favoriteOptimistic = [:]
        do { try AccountVault.clear(); message = nil } catch { message = "账号已退出，但本机加密缓存清理失败，请重试退出。" }
    }

    private func cancelAutomaticReads() {
        for task in automaticReads.values { task.cancel() }
        automaticReads.removeAll()
        historyMetadata?.cancel(); historyMetadata = nil
    }

    /// Silent, coalesced reads. They never block a favorite/reservation write or clear its feedback.
    func requestSync(_ kinds: [ListKind] = ListKind.allCases, minimumAge: TimeInterval = 2) {
        guard authenticated, let candidate = credentials else { return }
        let ticket = generation
        for kind in kinds {
            guard (!busy || (kind == .history && !verifyingHistory)), automaticReads[kind] == nil,
                  Date().timeIntervalSince(lastRead[kind] ?? .distantPast) >= minimumAge,
                  kind != .favorites || favoriteBusyIDs.isEmpty else { continue }
            lastRead[kind] = Date()
            automaticReads[kind] = Task { [weak self] in
                guard let self, ticket == self.generation, !Task.isCancelled else { return }
                defer {
                    if ticket == self.generation && !Task.isCancelled { self.automaticReads[kind] = nil }
                }
                do {
                    let changed = try await self.readList(kind, candidate: candidate, ticket: ticket)
                    if !self.listErrors.isEmpty { self.listErrors.removeAll { $0.hasPrefix(kind.rawValue + "：") } }
                    if changed { try? self.persist() }
                } catch {
                    guard ticket == self.generation, !Task.isCancelled else { return }
                    // Keep the last usable snapshot on a transient network failure.
                    if self.handleExpired(error) { return }
                    if kind == .history && !self.listErrors.contains(where: { $0.hasPrefix(kind.rawValue) }) {
                        self.listErrors.append("账户历史：刷新失败，请检查网络后重试。")
                    }
                }
            }
        }
    }

    func refreshHistory() async {
        requestSync([.history], minimumAge: 0)
        await automaticReads[.history]?.value
    }

    /// Skip the wait for posters. A slow network must not prevent offline resume.
    func waitForHistory(until deadline: ContinuousClock.Instant) async throws {
        while ContinuousClock.now < deadline {
            let restoring = busy && !authenticated && !profileID.isEmpty
            guard restoring || verifyingHistory || automaticReads[.history] != nil else { break }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    private func readList(_ kind: ListKind, candidate: AccountCredentials, ticket: UUID) async throws -> Bool {
        func validate() throws {
            guard !Task.isCancelled, ticket == generation, authenticated else { throw CancellationError() }
        }
        try validate()
        switch kind {
        case .history:
            let before = history
            let result = try await fetchHistory(candidate, ticket: ticket)
            try validate()
            if history != result { history = result }
            lastHistoryRefreshAt = Date()
            enrichHistory(candidate, ticket: ticket)
            return before != result
        case .favorites:
            let result = try await fetchFavorites(candidate)
            try validate()
            let merged = mergingOptimisticFavorites(result)
            if !pendingFavorites.isEmpty { pendingFavorites.formIntersection(favoriteBusyIDs) }
            guard favorites != merged else { return false }
            favorites = merged
        case .reservations:
            let online = try await fetchReservations(candidate, online: true)
            try validate()
            let upcoming = try await fetchReservations(candidate, online: false)
            try validate()
            let result = online + upcoming
            guard reservations != result else { return false }
            reservations = result
        case .likes:
            let result = try await fetchLikes(candidate)
            try validate()
            guard likes != result else { return false }
            likes = result
        }
        return true
    }

    func refresh() async {
        guard authenticated, let candidate = credentials, !busy else { return }
        cancelAutomaticReads()
        busy = true; let ticket = generation; listErrors = []; message = nil
        defer { if ticket == generation { busy = false } }
        for kind in ListKind.allCases {
            verifyingHistory = kind == .history
            defer { if ticket == generation { verifyingHistory = false } }
            do {
                _ = try await readList(kind, candidate: candidate, ticket: ticket)
                lastRead[kind] = Date()
                if kind == .history { scheduleUploads(force: false) }
            } catch {
                guard ticket == generation, !Task.isCancelled else { return }
                if handleExpired(error) { return }
                listErrors.append(kind.rawValue + "：" + safeMessage(error))
            }
        }
        if let (raw,_) = try? await appJSON(candidate, path: "/reading/user/basic_info/get/v1/"), ticket == generation { stats = AccountRules.stats(raw) }
        if ticket == generation {
            try? persist(); scheduleUploads(force: false)
        }
    }

    /// Whose 猜你喜欢 a new round shows: the verified app account's session, or nil for the anonymous feed.
    var guessOwner: UUID? { authenticated && credentials != nil ? generation : nil }
    var guessHistoryKey: String { authenticated && !profileID.isEmpty ? "account:" + profileID : "anonymous" }

    /// One 猜你喜欢 batch, or the continuation-first form when `direct` is set. A non-nil owner carries that account's
    /// login cookie only while the same login session is still active, so an old round's pagination never mixes into a
    /// new account.
    func guessBatch(owner: UUID?, cursor: GuessCursor, direct: Bool = false) async throws -> GuessBatch {
        var account: GuessAccount?
        if let owner {
            guard owner == generation, authenticated, let candidate = credentials else { throw HGError.message("账号已变化，请刷新猜你喜欢") }
            account = GuessAccount(cookie: candidate.cookie, device: candidate.device)
        }
        let session = self.session
        return try await GuessFeed.batch(account: account, cursor: cursor,
                                         identity: { try await GuessIdentity.shared.identity(session: session) },
                                         forget: { await GuessIdentity.shared.forget($0) },
                                         directFlow: direct ? GuessFeed.directFlow : nil) { request in
            let (bytes, response) = try await session.data(for: request)
            try Task.checkCancellation()
            if let owner, owner != generation { throw CancellationError() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw HGError.message("猜你喜欢暂时不可用（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
            }
            guard !bytes.isEmpty else { throw GuessEmptyResponse() }
            return try ProtocolJSON.object(bytes)
        }
    }

    func isFavorite(_ drama: Drama) -> Bool { favorites.contains { $0.id == drama.id } }
    func resumePendingUploads() {
        endBackgroundUpload()
        scheduleUploads(force: false)
    }
    /// Called only for the current player after a displayed frame; never scans local history.
    func observePlayback(drama: Drama, episode: Episode, position: Double, duration: Double, token: UUID, force: Bool) {
        guard progressUploadsEnabled, authenticated, token == generation, position.isFinite, duration.isFinite,
              position >= 0, duration > 0, position < 1e10, duration < 1e10,
              ProtocolJSON.identifier(drama.id) != nil, ProtocolJSON.identifier(episode.id) != nil else { return }
        let now = Date()
        uploadPolicy.observed(drama.id, now: now)
        pendingProgress[drama.id] = CloudProgressUpload(drama: drama, episode: episode,
            positionMS: Int64(min(position, duration) * 1000), durationMS: Int64(duration * 1000),
            observedAtMS: Int64(now.timeIntervalSince1970 * 1000), revision: UUID())
        if pendingProgress.count > 200, let oldest = pendingProgress.values.min(by: { $0.observedAtMS < $1.observedAtMS }) {
            pendingProgress.removeValue(forKey: oldest.drama.id)
        }
        try? persist()
        if !uploadPolicy.blocked(drama.id) { scheduleUploads(force: force) }
    }
    private func scheduleUploads(force: Bool) {
        guard progressUploadsEnabled, authenticated, retryUpload == nil,
              let newest = pendingProgress.values.filter({ !uploadPolicy.blocked($0.drama.id) })
                .max(by: { $0.observedAtMS < $1.observedAtMS }) else { return }
        // Never interrupt a submitted write. A flush can supersede a sleeping timer.
        if uploadTask != nil {
            guard force else { return }
            guard uploadWaiting else { forceUploadPending = true; return }
            uploadTask?.cancel()
        }
        let ticket = generation
        let epoch = UUID(); uploadEpoch = epoch
        let delay = uploadPolicy.delay(episodeID: newest.episode.id, now: Date(), force: force)
        uploadWaiting = delay > 0
        uploadTask = Task { [weak self] in
            guard let self else { return }
            var failed = false
            defer {
                if ticket == self.generation && epoch == self.uploadEpoch {
                    self.uploadTask = nil; self.uploadWaiting = false
                    let flush = self.forceUploadPending
                    self.forceUploadPending = false
                    if !failed && !self.pendingProgress.isEmpty { self.scheduleUploads(force: flush) }
                    if self.uploadTask == nil || self.uploadWaiting { self.endBackgroundUpload() }
                }
            }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, ticket == self.generation, epoch == self.uploadEpoch, self.authenticated else { return }
            self.uploadWaiting = false
            guard let candidate = self.credentials else { return }
            let entries = self.pendingProgress.values.sorted { $0.observedAtMS > $1.observedAtMS }
            var remote: [LibraryEntry]?
            for entry in entries where !self.uploadPolicy.blocked(entry.drama.id) {
                guard !Task.isCancelled, ticket == self.generation, epoch == self.uploadEpoch, self.authenticated, self.progressUploadsEnabled else { return }
                @MainActor func stillPending() -> Bool {
                    guard let current = self.pendingProgress[entry.drama.id] else { return false }
                    return current.revision == entry.revision
                }
                var submitted = false
                do {
                    guard stillPending() else { continue }
                    // Revalidate delayed uploads before replaying them over another device's newer progress.
                    let age = Date().timeIntervalSince1970 - Double(entry.observedAtMS) / 1000
                    if (age > 10 || self.retryDelay > 5) && remote == nil {
                        async let records = self.fetchHistoryFeed(.records, candidate: candidate)
                        let progress = try await self.fetchProgressList(candidate)
                        remote = progress + (try await records ?? [])
                    }
                    guard !Task.isCancelled, ticket == self.generation, epoch == self.uploadEpoch else { return }
                    guard stillPending() else { continue }
                    if AccountRules.newerCloudProgress((remote ?? []) + self.history, dramaID: entry.drama.id, observedAtMS: entry.observedAtMS) {
                        self.pendingProgress.removeValue(forKey: entry.drama.id)
                        try? self.persist()
                        self.requestSync([.history], minimumAge: 0)
                        continue
                    }
                    let record: [String:Any] = ["book_id":entry.drama.id,"item_id":entry.episode.id,
                        "vid_index":entry.episode.index,"current_play_time":entry.positionMS,"current_total_time":entry.durationMS,
                        "episode_count":entry.drama.episodeCount,"read_timestamp_ms":entry.observedAtMS,"book_type":2,
                        "progress_rate":String(Double(entry.positionMS) / Double(max(1,entry.durationMS))),
                        "player_cumulative_total_duration":entry.positionMS]
                    self.uploadPolicy.started(episodeID: entry.episode.id, now: Date())
                    submitted = true
                    _ = try await self.appJSON(candidate, path:"/reading/bookapi/read_progress/upload/v1/", body:ProtocolJSON.data(["books":[record],"write_mode":1]))
                    guard ticket == self.generation, epoch == self.uploadEpoch, self.authenticated else { return }
                    if stillPending() { self.pendingProgress.removeValue(forKey: entry.drama.id) }
                    self.lastProgressUpload = ProgressReceipt(date: Date(), dramaID: entry.drama.id,
                                                              title: entry.drama.title, episodeIndex: entry.episode.index)
                    if self.pendingProgress.isEmpty, self.message == Self.progressRefusedMessage { self.message = nil }
                    self.retryDelay = 5
                    try? self.persist()
                } catch {
                    guard !Task.isCancelled, ticket == self.generation, epoch == self.uploadEpoch else { return }
                    if self.handleExpired(error) { return }
                    if submitted && error is AccountFailure {
                        self.uploadPolicy.refused(entry.drama.id, now: Date())
                        self.message = Self.progressRefusedMessage
                        continue
                    }
                    failed = true
                    self.retryLater()
                    return
                }
            }
        }
    }
    private func retryLater() {
        let delay = retryDelay
        retryDelay = min(delay * 2, 60)
        retryUpload?.cancel()
        retryUpload = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.retryUpload = nil
            self.scheduleUploads(force: false)
        }
    }

    private func cancelUploads() {
        retryUpload?.cancel(); retryUpload = nil; retryDelay = 5
        uploadEpoch = UUID(); uploadTask?.cancel(); uploadTask = nil; uploadWaiting = false
        forceUploadPending = false
        endBackgroundUpload()
    }
    func isReserved(_ id: String) -> Bool { reservations.contains { $0.id == id || $0.id == "reservation:" + id } }

    /// Reserves an upcoming work. The write is followed by a separate read, because code 0 only acknowledges it; a failure is never retried.
    func reserve(_ work: RelatedWork) async {
        guard authenticated, let candidate = credentials, !busy, work.upcoming, let itemID = Int64(work.id), itemID > 0 else { return }
        automaticReads.removeValue(forKey: .reservations)?.cancel()
        let ticket = generation; busy = true; message = nil
        defer { if ticket == generation { busy = false } }
        var submitted = false
        var acknowledged = false
        func read() async throws -> [CloudReservation] {
            let online = try await fetchReservations(candidate, online: true)
            let upcoming = try await fetchReservations(candidate, online: false)
            return online + upcoming
        }
        do {
            let before = try await read()
            guard ticket == generation else { return }
            reservations = before
            if isReserved(work.id) { message = "已在云端预约"; return }
            submitted = true
            _ = try await appJSON(candidate, path: "/reading/bookapi/search/uncover_subscribe/v1/",
                                  body: ProtocolJSON.data(["item_id":itemID,"item_type":3,"op_type":1,"subscribe_source":0]), gzip: true)
            acknowledged = true
            let after = try await read()
            guard ticket == generation else { return }
            reservations = after; try? persist()
            message = isReserved(work.id) ? "已确认云端预约成功" : "云端未确认本次预约，请稍后刷新核对；不会自动重试"
        } catch {
            guard ticket == generation else { return }
            if !handleExpired(error) {
                if submitted, !acknowledged, let refusal = error as? AccountFailure { message = AccountRules.reserveRefusal(code: refusal.code) }
                else { message = submitted ? "预约结果不确定，请稍后刷新核对；不会自动重试" : safeMessage(error) }
            }
        }
    }

    func toggleFavorite(_ drama: Drama) async {
        await setFavorite(drama, add: !isFavorite(drama))
    }

    func setFavorite(_ drama: Drama, add: Bool) async {
        guard authenticated, let candidate = credentials else { return }
        guard !favoriteBusyIDs.contains(drama.id) else { return }
        guard !pendingFavorites.contains(drama.id) else { await refresh(); return }
        let ticket = generation
        automaticReads.removeValue(forKey: .favorites)?.cancel()
        let wasPresent = favorites.contains { $0.id == drama.id }
        favoriteBusyIDs.insert(drama.id)
        favoriteOptimistic[drama.id] = (drama, add)
        favorites = mergingOptimisticFavorites(favorites)
        message = nil
        var submitted = false
        var acknowledged = false
        defer {
            if ticket == generation {
                favoriteBusyIDs.remove(drama.id)
                favoriteOptimistic.removeValue(forKey: drama.id)
            }
        }
        do {
            let before = try await fetchFavoriteShelf(candidate, extraKnown: [drama])
            guard ticket == generation else { return }
            if before.contains(where: { $0.id == drama.id }) == add {
                favoriteOptimistic.removeValue(forKey: drama.id)
                favorites = mergingOptimisticFavorites(before)
                try persist()
                message = add ? "已收藏" : "已取消收藏"
                return
            }
            var entry: [String: Any] = ["book_id": drama.id, "book_type": 2, "modify_time": Int64(Date().timeIntervalSince1970 * 1000), "video_shelf_operate_type": add ? 0 : 1]
            if !add { entry["group_name"] = "" }
            var body: [String: Any] = ["is_cancelled": false, "update_bookshelf_video_list": [entry]]
            if add { body["shark_extra"] = ["enter_from": "MainFragmentActivity", "previous_page": "", "page_list": "MainFragmentActivity", "is_active_behavior": "true", "inactive_type": "0"] }
            submitted = true
            pendingFavorites.insert(drama.id)
            _ = try await appJSON(candidate, path: "/reading/bookapi/bookshelf/video/update/v1/", body: ProtocolJSON.data(body))
            acknowledged = true
            var confirmed = try await fetchFavoriteShelf(candidate, extraKnown: [drama])
            guard ticket == generation else { return }
            if confirmed.contains(where: { $0.id == drama.id }) != add {
                try? await Task.sleep(for: .milliseconds(600))
                guard ticket == generation else { return }
                confirmed = (try? await fetchFavoriteShelf(candidate, extraKnown: [drama])) ?? confirmed
                guard ticket == generation else { return }
            }
            favoriteOptimistic.removeValue(forKey: drama.id)
            favorites = mergingOptimisticFavorites(confirmed)
            guard confirmed.contains(where: { $0.id == drama.id }) == add else {
                throw HGError.message("收藏请求已提交，云端尚未确认。请刷新核对，不要重复提交。")
            }
            pendingFavorites.remove(drama.id); try persist(); message = add ? "已收藏" : "已取消收藏"
        } catch {
            guard ticket == generation else { return }
            favoriteOptimistic.removeValue(forKey: drama.id)
            if submitted, !acknowledged, let refusal = error as? AccountFailure, !refusal.expired {
                pendingFavorites.remove(drama.id)
                if wasPresent {
                    if !favorites.contains(where: { $0.id == drama.id }) { favorites.insert(drama, at: 0) }
                } else {
                    favorites.removeAll { $0.id == drama.id }
                }
                message = AccountRules.favoriteRefusal(code: refusal.code)
                return
            }
            if !pendingFavorites.contains(drama.id) {
                if wasPresent {
                    if !favorites.contains(where: { $0.id == drama.id }) { favorites.insert(drama, at: 0) }
                } else {
                    favorites.removeAll { $0.id == drama.id }
                }
            }
            if !handleExpired(error) { message = safeMessage(error) }
        }
    }

    private func mergingOptimisticFavorites(_ base: [Drama]) -> [Drama] {
        var result = base
        for (id, op) in favoriteOptimistic {
            if op.add {
                if !result.contains(where: { $0.id == id }) { result.insert(op.drama, at: 0) }
            } else {
                result.removeAll { $0.id == id }
            }
        }
        return unique(result)
    }

    /// Returns the website profile's avatar and name, used when the app profile has none.
    private func validateWebsite(_ candidate: AccountCredentials) async throws -> (avatar: String?, name: String?) {
        let ticket = generation
        var components = URLComponents(url: Self.website.appendingPathComponent("passport/account/info/v2/"), resolvingAgainstBaseURL: false)!
        components.queryItems = ["aid":"513755","passport_jssdk_version":"3.4.10","passport_jssdk_type":"normal","account_sdk_source":"web","is_from_ttaccountsdk":"1","language":"zh"].sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!); request.httpShouldHandleCookies = false
        request.setValue(candidate.cookie, forHTTPHeaderField: "Cookie")
        request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.website.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(Self.website.absoluteString + "/", forHTTPHeaderField: "Referer")
        let cookies = cookiePairs(candidate.cookie)
        request.setValue(cookies["passport_csrf_token"] ?? cookies["passport_csrf_token_default"], forHTTPHeaderField: "x-tt-passport-csrf-token")
        let (bytes, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw HGError.message("官网登录验证暂时不可用") }
        let reply = try ProtocolJSON.object(bytes), data = ProtocolJSON.dictionary(reply["data"])
        let code = ProtocolJSON.integer(data["error_code"])
        guard ProtocolJSON.text(reply["message"]) == "success" else { throw AccountFailure(expired: [13,1003].contains(code), code: code) }
        guard AccountRules.websiteAuthenticated(reply) else { throw HGError.message("官网尚未确认登录，请先在官方页面完成验证") }
        return (AccountRules.avatarURL(data), AccountRules.displayName(data))
    }

    private func appJSON(_ candidate: AccountCredentials, path: String, params: [String:String] = [:], body plainBody: Data? = nil, gzip: Bool = false) async throws -> ([String:Any], HTTPURLResponse) {
        #if PROGRESS_SYNC_TESTS
        let json = try await testRequest(path, plainBody)
        let response = HTTPURLResponse(url: Self.website, statusCode: 200, httpVersion: nil, headerFields: nil)!
        #else
        let body = gzip ? try plainBody.map(HGCrypto.gzip) : plainBody
        let ticket = generation
        try Task.checkCancellation()
        var device = PlaybackRegistration.deviceProfile.merging(candidate.device) { _,new in new }
        device["device_id"] = candidate.deviceID; device["iid"] = candidate.installID
        for key in ["version_code","manifest_version_code","update_version_code","pv_player"] { device[key] = body == nil ? "72232" : "73932" }
        device["version_name"] = body == nil ? "7.2.2.32" : "7.3.9.32"
        device["ts"] = String(Int64(Date().timeIntervalSince1970))
        let query = device.merging(params) { _,new in new }.sorted { $0.key < $1.key }.map { [$0.key,$0.value] }
        let signed = try await ProtocolSigner.shared.signedRequest(baseURL: "https://api5-normal-sinfonlinea.fqnovel.com" + path, query: query, body: body, device: device)
        try Task.checkCancellation()
        guard ticket == generation, credentials?.cookie == candidate.cookie else { throw CancellationError() }
        var request = URLRequest(url: signed.url); request.httpShouldHandleCookies = false
        request.httpMethod = body == nil ? "GET" : "POST"; request.httpBody = body
        for (key,value) in signed.headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue(body == nil
            ? "com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)"
            : "com.phoenix.read/71332 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3; Cronet/TTNetVersion:04657795 2026-01-23 QuicVersion:c67e9834 2025-09-08)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json; charset=utf-8,application/x-protobuf", forHTTPHeaderField: "Accept")
        for (key,value) in ["x-tt-request-tag":"t=0;n=0","sdk-version":"2","passport-sdk-version":"50561","x-xs-from-web":"0","x-tt-dt":""] { request.setValue(value,forHTTPHeaderField:key) }
        if body != nil { request.setValue("3.7.2.cn",forHTTPHeaderField:"x-vc-bdturing-sdk-version") }
        request.setValue(appCookie(candidate), forHTTPHeaderField: "Cookie")
        if body != nil { request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type") }
        if gzip { request.setValue("gzip", forHTTPHeaderField: "Content-Encoding") }
        let (bytes,response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse else { throw HGError.message("账号请求未完成") }
        guard response.statusCode == 200 else { throw HGError.message("账号服务暂时不可用（HTTP \(response.statusCode)）") }
        let json = try ProtocolJSON.object(bytes)
        #endif
        guard json["code"] != nil else { throw HGError.message("账号服务数据格式发生变化") }
        let code = ProtocolJSON.integer(json["code"])
        guard code == 0 else { throw AccountFailure(expired: code == 1003, code: code) }
        return (json,response)
    }

    /// Lightweight shelf read without multi-detail enrichment, used by favorite write confirmation.
    private func fetchFavoriteShelf(_ candidate: AccountCredentials, extraKnown: [Drama] = []) async throws -> [Drama] {
        let ticket = generation
        let light: [String]?
        do { light = try AccountRules.favoriteList(try await appJSON(candidate, path: "/reading/bookapi/bookshelf/video/list/v1/").0) }
        catch let failure as AccountFailure where failure.expired { throw failure }
        catch is CancellationError { throw CancellationError() }
        catch { light = nil }
        let rawRows: [Drama]
        if let ids = light {
            if ids.isEmpty {
                do { rawRows = try await fetchLegacyFavoriteShelf(candidate, ticket: ticket) }
                catch let failure as AccountFailure where failure.expired { throw failure }
                catch is CancellationError { throw CancellationError() }
                catch { rawRows = [] }
            } else {
                rawRows = Array(ids.prefix(200)).map { Drama(id: $0, title: "剧集 \($0)", coverURL: "", summary: "", episodeCount: 0) }
            }
        } else {
            rawRows = try await fetchLegacyFavoriteShelf(candidate, ticket: ticket)
        }
        var known = [String: Drama]()
        for item in favorites + history.map(\.drama) + likes + reservations.map(\.drama) + extraKnown {
            known[item.id] = known[item.id].map { AccountRules.mergingMetadata(item, update: $0) } ?? item
        }
        return rawRows.map { AccountRules.mergingMetadata(known[$0.id] ?? $0, update: $0) }
    }

    /// Current official clients read the light `video/list` shelf and name it from the detail batch; `video/info`
    /// stays as the fallback when the light list fails, or is empty for an account still on the old logic.
    private func fetchFavorites(_ candidate: AccountCredentials) async throws -> [Drama] {
        let ticket = generation
        let shelf = try await fetchFavoriteShelf(candidate)
        let missing = shelf.filter(AccountRules.needsMetadata)
        guard !missing.isEmpty else { return shelf }
        let filled = try await enrich(missing, candidate: candidate, ticket: ticket)
        let byID = Dictionary(uniqueKeysWithValues: filled.map { ($0.id, $0) })
        return shelf.map { AccountRules.mergingMetadata($0, update: byID[$0.id]) }
    }

    private func fetchLegacyFavoriteShelf(_ candidate: AccountCredentials, ticket: UUID) async throws -> [Drama] {
        guard ticket == generation else { throw CancellationError() }
        let (raw,_) = try await appJSON(candidate, path: "/reading/bookapi/bookshelf/video/info/v1/")
        let data = ProtocolJSON.dictionary(raw["data"])
        guard data["video_shelf_info"] != nil else { throw HGError.message("账户收藏数据格式发生变化") }
        let rows = ProtocolJSON.array(data["video_shelf_info"])
        let result = rows.compactMap { value -> Drama? in
            let row = ProtocolJSON.dictionary(value), video = ProtocolJSON.dictionary(row["video_data"])
            return drama(row: row, video: video)
        }
        guard rows.isEmpty || !result.isEmpty else { throw HGError.message("账户收藏条目格式发生变化") }
        return unique(result)
    }
    /// The endpoint intermittently answers with an empty body, so one read is repeated once.
    private func fetchLikes(_ candidate: AccountCredentials) async throws -> [Drama] {
        let ticket = generation
        let params = ["count":"50","object_type_list":"6,15,10","offset":"0","action_type":"3"]
        let liked: [Drama]
        do { liked = AccountRules.likes(try await appJSON(candidate, path: "/reading/ugc/action/mget/v1/", params: params).0) }
        catch let failure as AccountFailure where failure.expired { throw failure }
        catch is CancellationError { throw CancellationError() }
        catch {
            guard ticket == generation else { throw CancellationError() }
            liked = AccountRules.likes(try await appJSON(candidate, path: "/reading/ugc/action/mget/v1/", params: params).0)
        }
        guard !liked.isEmpty else { return liked }
        return try await fillMissing(liked, candidate: candidate, ticket: ticket)
    }

    private enum HistoryFeed: CaseIterable, Sendable { case progress, records }

    /// Either feed may be temporarily unavailable. Authentication and cancellation still apply to both.
    private func fetchHistoryFeed(_ feed: HistoryFeed, candidate: AccountCredentials) async throws -> [LibraryEntry]? {
        do {
            if feed == .progress { return try await fetchProgressList(candidate) }
            let (raw,_) = try await appJSON(candidate, path: "/reading/bookapi/read_history/list/v1/", params: ["book_type":"2","limit":"0","offset":"0",
                "last_min_read_timestamp_ms":"0","full_field":"true","is_first_load":"true","query_soft_deleted":"false"])
            return try AccountRules.readHistory(raw)
        } catch let failure as AccountFailure where failure.expired { throw failure }
        catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return nil }
    }

    private func fetchProgressList(_ candidate: AccountCredentials) async throws -> [LibraryEntry] {
        let (raw, _) = try await appJSON(candidate, path: "/reading/bookapi/read_progress/list/v1/", params: ["book_types":"2","limit":"50"])
        return try AccountRules.progressList(raw)
    }

    private func fetchHistory(_ candidate: AccountCredentials, ticket: UUID) async throws -> [LibraryEntry] {
        try await withThrowingTaskGroup(of: (HistoryFeed, [LibraryEntry]?).self) { group in
            for feed in HistoryFeed.allCases {
                group.addTask { (feed, try await self.fetchHistoryFeed(feed, candidate: candidate)) }
            }
            var feeds = [HistoryFeed: [LibraryEntry]]()
            for try await (feed, rows) in group {
                guard ticket == generation, authenticated, !Task.isCancelled else { throw CancellationError() }
                guard let rows else { continue }
                feeds[feed] = rows
                if feeds.count == 1 {
                    let early = AccountRules.refreshedHistory(rows, cached: history, complete: false)
                    if early != history { history = early }
                }
            }
            guard !feeds.isEmpty else { throw HGError.message("刷新失败，请检查网络后重试。") }
            return AccountRules.refreshedHistory((feeds[.progress] ?? []) + (feeds[.records] ?? []),
                                                 cached: history, complete: feeds.count == HistoryFeed.allCases.count)
        }
    }

    /// Late poster requests may only fill missing metadata, never replace a newer position.
    private func enrichHistory(_ candidate: AccountCredentials, ticket: UUID) {
        let missing = history.map(\.drama).filter(AccountRules.needsMetadata)
        guard !missing.isEmpty, historyMetadata == nil else { return }
        historyMetadata = Task { [weak self] in
            guard let self, !Task.isCancelled, ticket == self.generation else { return }
            defer { if !Task.isCancelled && ticket == self.generation { self.historyMetadata = nil } }
            do {
                let enriched = try await self.fillMissing(missing, candidate: candidate, ticket: ticket)
                guard !Task.isCancelled, ticket == self.generation else { return }
                let byID = Dictionary(uniqueKeysWithValues: enriched.map { ($0.id, $0) })
                let updated = self.history.map { item in
                    guard let fallback = byID[item.id] else { return item }
                    return LibraryEntry(drama: AccountRules.mergingMetadata(fallback, update: item.drama),
                                        episodeID: item.episodeID, episodeIndex: item.episodeIndex,
                                        position: item.position, updatedAt: item.updatedAt, completed: item.completed)
                }
                if self.history != updated { self.history = updated; try? self.persist() }
            } catch {
                guard !Task.isCancelled, ticket == self.generation else { return }
                _ = self.handleExpired(error)
            }
        }
    }

    /// Polling changes positions much more often than it changes titles or posters.
    private func fillMissing(_ values: [Drama], candidate: AccountCredentials, ticket: UUID) async throws -> [Drama] {
        guard ticket == generation else { throw CancellationError() }
        var known = [String: Drama]()
        for drama in history.map(\.drama) + favorites + likes + reservations.map(\.drama) {
            known[drama.id] = AccountRules.mergingMetadata(known[drama.id] ?? drama, update: drama)
        }
        let rows = values.map { AccountRules.mergingMetadata(known[$0.id] ?? $0, update: $0) }
        let missing = rows.filter(AccountRules.needsMetadata)
        guard !missing.isEmpty else { return rows }
        let enriched = try await enrich(missing, candidate: candidate, ticket: ticket)
        let byID = Dictionary(enriched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.map { AccountRules.mergingMetadata($0, update: byID[$0.id]) }
    }

    private func fetchReservations(_ candidate: AccountCredentials, online: Bool) async throws -> [CloudReservation] {
        var collected: [CloudReservation] = []
        var seen = Set<String>()
        let pageSize = 20
        for page in 0..<5 {
            let offset = page * pageSize
            let raw: [String: Any]
            do {
                raw = try await appJSON(candidate, path: "/reading/user/subscribe/list/v0/", params: [
                    "offset": String(offset), "limit": String(pageSize), "is_online": String(online), "tab_type": "13",
                    "subscribe_order_type": "0", "swipe_type": "0", "need_calendar_schema": "false", "subscribe_offset": String(offset)
                ]).0
            } catch let failure as AccountFailure where failure.expired { throw failure }
            catch is CancellationError { throw CancellationError() }
            catch {
                if page == 0 { throw error }
                break
            }
            let data = ProtocolJSON.dictionary(raw["data"])
            guard data["subscribe_items"] != nil else {
                if page == 0 { throw HGError.message("预约数据格式发生变化") }
                break
            }
            let rows = ProtocolJSON.array(data["subscribe_items"])
            var added = 0
            for value in rows {
                let row = ProtocolJSON.dictionary(value)
                let video = ProtocolJSON.dictionary(row["subscribe_data"] ?? row["video_data"] ?? row)
                var item = drama(row: row, video: video)
                if item == nil, !online, let id = ProtocolJSON.identifier(row["item_id"]) {
                    let title = ProtocolJSON.text(row["name"])
                    item = Drama(id: "reservation:" + id, title: title, coverURL: ProtocolJSON.text(row["thumb_url"]), summary: ProtocolJSON.text(row["item_desc"]), episodeCount: 0)
                }
                guard let item, !item.title.isEmpty, seen.insert(item.id).inserted else { continue }
                let publishText = [
                    row["expected_rec_text"], video["expected_rec_text"],
                    row["sub_info"], video["sub_info"],
                    row["release_time_text"], video["release_time_text"],
                    row["online_time_text"], video["online_time_text"],
                ].map { ProtocolJSON.text($0).trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
                let publishAt = [
                    row["schedule_publish_time"], video["schedule_publish_time"],
                    row["expected_publish_time"], video["expected_publish_time"],
                    row["publish_time"], video["publish_time"],
                    row["online_time"], video["online_time"],
                ].map { DramaAPI.publishMilliseconds($0) }.first { $0 > 0 } ?? 0
                collected.append(CloudReservation(drama: item, online: online, publishText: publishText, publishAt: publishAt))
                added += 1
            }
            if rows.count < pageSize || added == 0 { break }
        }
        guard !online else { return collected }
        var enriched = 0
        for index in collected.indices {
            if (collected[index].publishAt ?? 0) > 0 || !collected[index].publishText.isEmpty || enriched >= 12 { continue }
            let rawID = collected[index].drama.id.replacingOccurrences(of: "reservation:", with: "")
            guard ProtocolJSON.identifier(rawID) != nil else { continue }
            enriched += 1
            if let text = try? await DramaAPI.shared.upcomingRelease(id: rawID, title: collected[index].drama.title), !text.isEmpty {
                collected[index] = CloudReservation(drama: collected[index].drama, online: false, publishText: text, publishAt: collected[index].publishAt)
            }
        }
        return collected
    }

    private func drama(row: [String:Any], video: [String:Any]) -> Drama? {
        guard let item = AccountRules.metadataDrama(row: row, video: video), !item.title.isEmpty else { return nil }
        return item
    }

    private func enrich(_ values: [Drama], candidate: AccountCredentials, ticket: UUID) async throws -> [Drama] {
        guard ticket == generation else { throw CancellationError() }
        let previous = favorites + history.map(\.drama) + likes + reservations.map(\.drama)
        return try await AccountRules.enrichDramas(values, previous: previous) { ids in
            guard ticket == self.generation else { throw CancellationError() }
            do {
                let (raw,_) = try await self.appJSON(candidate, path: "/reading/bookapi/multi-detail/v1/",
                                                    params: ["book_id":ids.joined(separator: ","), "book_type":"2"])
                guard ticket == self.generation else { throw CancellationError() }
                return raw
            } catch let failure as AccountFailure where failure.expired { throw failure }
            catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); return [:] }
        }
    }
    private func unique(_ values: [Drama]) -> [Drama] {
        var seen = Set<String>(); return Array(values.filter { seen.insert($0.id).inserted }.prefix(200))
    }
    /// Website session plus the registered app-device cookies; the account's stable iid is authoritative.
    private func appCookie(_ candidate: AccountCredentials) -> String {
        var cookie = cookiePairs(candidate.cookie)
        for (key,value) in cookiePairs(candidate.appDeviceCookie) where ["install_id","ttreq","store-region","store-region-src"].contains(key) { cookie[key] = value }
        cookie["install_id"] = candidate.installID
        return cookie.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }
    private func cookiePairs(_ value: String) -> [String:String] {
        var result = [String:String]()
        for part in value.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty { result[pair[0]] = pair[1] }
        }
        return result
    }
    private func persist() throws {
        #if !PROGRESS_SYNC_TESTS
        guard let credentials else { return }
        try AccountVault.save(AccountSnapshot(credentials: credentials, profileID: profileID, nickname: nickname, avatarURL: avatarURL, favorites: favorites, history: history, reservations: reservations, pendingProgress:Array(pendingProgress.values), likes: likes, lastProgressUpload: lastProgressUpload))
        #endif
    }
    private func handleExpired(_ error: Error) -> Bool {
        guard let failure = error as? AccountFailure, failure.expired else { return false }
        expire(); return true
    }
    private func expire() {
        cancelUploads(); pendingProgress = [:]
        generation = UUID(); AccountTransport.shared.cancelAndReset()
        credentials = nil; authenticated = false; busy = false; state = "登录已过期"
        nickname = ""; avatarURL = ""; profileID = ""; favorites = []; history = []; reservations = []; likes = []; stats = nil; pendingFavorites = []; favoriteBusyIDs = []; favoriteOptimistic = [:]
        message = "登录会话已失效，请重新登录。"
        try? AccountVault.clear()
    }
    private func safeMessage(_ error: Error) -> String {
        if let error = error as? HGError { return error.localizedDescription }
        if let error = error as? AccountFailure { return error.localizedDescription }
        return "账号请求未完成，请检查网络后重试。"
    }
}

private struct AccountFailure: LocalizedError {
    let expired: Bool
    let code: Int
    var errorDescription: String? { expired ? "登录会话已失效，请重新登录。" : "账号验证未完成（错误码 \(code)），请稍后重试。" }
}

extension AccountService {
    func episodeComments(seriesID: String, episodeID: String, cursor: String?) async throws -> EpisodeCommentPage {
        let body = try EpisodeCommentProtocol.listBody(seriesID: seriesID, episodeID: episodeID, cursor: cursor)
        let account = authenticated ? credentials : nil
        let ticket = generation
        let path = EpisodeCommentProtocol.listPath(episodeID: episodeID)
        let root = try await episodeCommentJSON(path: path, body: body, account: account, ticket: ticket)
        try checkEpisodeCommentAccount(account, ticket: ticket)
        do {
            return try EpisodeCommentProtocol.page(root, seriesID: seriesID, episodeID: episodeID, cursor: cursor)
        } catch EpisodeCommentError.loginExpired {
            if account != nil { expire() }
            throw EpisodeCommentError.loginExpired
        }
    }

    func sendEpisodeComment(seriesID: String, episodeID: String, text: String) async throws -> EpisodeComment? {
        guard authenticated, let account = credentials else { throw EpisodeCommentError.notSignedIn }
        let body = try EpisodeCommentProtocol.sendBody(seriesID: seriesID, episodeID: episodeID, text: text)
        let path = EpisodeCommentProtocol.sendPath
        let ticket = generation
        let root = try await episodeCommentJSON(path: path, body: body, account: account, ticket: ticket)
        try checkEpisodeCommentAccount(account, ticket: ticket)
        do {
            return try EpisodeCommentProtocol.postedComment(root, seriesID: seriesID, episodeID: episodeID)
        } catch EpisodeCommentError.loginExpired {
            expire()
            throw EpisodeCommentError.loginExpired
        }
    }

    private func episodeCommentJSON(path: String, body: Data, account: AccountCredentials?, ticket: UUID) async throws -> [String: Any] {
        let session = self.session
        let sending = path == EpisodeCommentProtocol.sendPath
        let device: [String: String]
        let cookie: String
        if let account {
            var profile = PlaybackRequestProfile.parameters
            for key in ["cdid", "klink_egdi"] { profile[key] = account.device[key] }
            profile["device_id"] = account.deviceID; profile["iid"] = account.installID
            device = profile
            cookie = appCookie(account)
        } else {
            guard let identity = try await GuessIdentity.shared.identity(session: session) else {
                throw HGError.message("暂时无法连接匿名评论服务，请稍后重试。")
            }
            device = identity.device
            cookie = identity.appDeviceCookie
        }
        try checkEpisodeCommentAccount(account, ticket: ticket)
        guard let deviceID = ProtocolJSON.identifier(device["device_id"]), ProtocolJSON.identifier(device["iid"]) != nil else {
            throw HGError.message("评论服务的设备资料无效，请稍后重试。")
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let query = device.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        let host = EpisodeCommentProtocol.host
        let signed = try await ProtocolSigner.shared.signedPlaybackV5(baseURL: "https://" + host + path,
                                                                          query: query, body: body, device: device, now: now)
        try checkEpisodeCommentAccount(account, ticket: ticket)
        guard let components = URLComponents(url: signed.url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == host, components.path == path,
              components.port == nil, components.user == nil, components.password == nil,
              let encodedQuery = components.percentEncodedQuery,
              let requestTicket = components.queryItems?.first(where: { $0.name == "_rticket" })?.value else {
            throw EpisodeCommentError.invalidResponse
        }

        var headers = try PlayerSign.headers(query: encodedQuery, body: body, nowMs: now, deviceID: deviceID)
        headers.merge(signed.headers) { $1 }
        headers["x-ss-req-ticket"] = requestTicket
        headers["x-xs-from-web"] = "0"

        var request = URLRequest(url: signed.url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue(PlaybackRequestProfile.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("4", forHTTPHeaderField: "Comment-Source")
        request.setValue("18", forHTTPHeaderField: "Server-Channel")
        request.setValue("2", forHTTPHeaderField: "Sdk-Version")
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        // There is no fallback host or replay here. The server may already have accepted a send whose response we lost.
        do {
            let (bytes, response) = try await session.bytes(for: request)
            try checkEpisodeCommentAccount(account, ticket: ticket)
            guard let response = response as? HTTPURLResponse else { throw EpisodeCommentError.invalidResponse }
            guard response.statusCode == 200 else { throw EpisodeCommentError.http(response.statusCode) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < EpisodeCommentProtocol.maximumResponseBytes else { throw EpisodeCommentError.invalidResponse }
                data.append(byte)
            }
            try checkEpisodeCommentAccount(account, ticket: ticket)
            return try ProtocolJSON.object(data)
        } catch {
            try checkEpisodeCommentAccount(account, ticket: ticket)
            if !sending { throw error }
            if case .http(let status)? = error as? EpisodeCommentError, [400, 401, 403, 404, 429].contains(status) { throw error }
            throw EpisodeCommentError.sendUnconfirmed
        }
    }

    private func checkEpisodeCommentAccount(_ account: AccountCredentials?, ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == generation, (authenticated ? credentials?.cookie : nil) == account?.cookie else {
            throw CancellationError()
        }
    }
}
