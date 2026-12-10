// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct Drama: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let coverURL: String
    let summary: String
    let episodeCount: Int
}

struct Episode: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let index: Int
    let title: String
}

/// One entry of the cast list from the upstream detail payload (`video_data.celebrities`).
struct CastMember: Identifiable, Hashable, Sendable {
    var id: String { celebrityID.isEmpty ? nickname : celebrityID }
    let celebrityID: String
    let nickname: String
    let roleName: String
    let avatarURL: String
    let intro: String
}

struct DramaDetail: Sendable {
    let drama: Drama
    let episodes: [Episode]
    /// Empty when the platform returns no cast data (also true for the web fallback).
    var cast: [CastMember] = []
    var hotScore: Int64 = 0
    var heatText: String = ""
    var favorites: Int64 = 0
}

enum SeriesMetricFormat {
    /// Detail-page counters: `8480 万`, `59 万`, `1 亿`; returns empty string for non-positive values.
    static func compactWan(_ value: Int64) -> String {
        guard value > 0 else { return "" }
        if value >= 100_000_000 {
            return "\((value + 50_000_000) / 100_000_000) 亿"
        }
        if value >= 10_000 {
            return "\((value + 5_000) / 10_000) 万"
        }
        return "\(value)"
    }

    static func heatDisplay(hotScore: Int64, heatText: String) -> String {
        if hotScore > 0 { return compactWan(hotScore) }
        var text = heatText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("红果热度值") { text = String(text.dropFirst("红果热度值".count)) }
        if text.hasSuffix("热度") { text = String(text.dropLast("热度".count)) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct DramaPage: Sendable {
    let dramas: [Drama]
    let hasMore: Bool
    let nextOffset: Int
}

enum WebEpisodeDuration: Equatable, Sendable {
    case declared(Double)
    case unlisted
}

struct VideoTrack: Sendable {
    let url: URL
    let spadeA: String
    let encrypted: Bool
    let definition: String
    var backupURLs: [URL] = []
    /// Only website tracks need to distinguish a full episode from a preview.
    var expectedDuration: WebEpisodeDuration? = nil
}

extension VideoTrack {
    static func allowsMediaURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), url.port == nil || url.port == 443 else { return false }
        return ["qznovelvod.com", "fqnovelvod.com", "douyinvod.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

enum PlaybackSpeed {
    static let options: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3]

    static func normalize(_ raw: Float) -> Float {
        options.contains(raw) ? raw : 1
    }

    static func holdRate(for currentSpeed: Float) -> Float {
        max(2, currentSpeed)
    }

    static func label(_ speed: Float) -> String {
        String(format: "%g×", speed)
    }
}

enum PlaybackQuality {
    static let options: [String] = ["", "480p", "720p", "1080p"]

    static func normalize(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return options.contains(trimmed) ? trimmed : ""
    }

    static func label(_ quality: String) -> String {
        let normalized = normalize(quality)
        return normalized.isEmpty ? "自动" : normalized
    }

    /// 取字符串里第一组连续数字（如 `1080p` / `超清 720P` -> 1080 / 720）；无则 0。
    static func pixels(of text: String) -> Int {
        guard let range = text.range(of: "[0-9]+", options: .regularExpression) else { return 0 }
        return Int(text[range]) ?? 0
    }

    /// 手动切换清晰度后若本集缺档发生了就近回退，返回一次轻量提示文案；无需提示时返回 nil。
    static func fallbackNotice(requested: String, actualDefinition: String) -> String? {
        let normalized = normalize(requested)
        let actual = actualDefinition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !actual.isEmpty else { return nil }
        let wantedPx = pixels(of: normalized)
        let actualPx = pixels(of: actual)
        guard wantedPx > 0, actualPx > 0, abs(actualPx - wantedPx) > 48 else { return nil }
        let isPureDigits = !actual.isEmpty && actual.utf8.allSatisfy { (48...57).contains($0) }
        let display = isPureDigits ? "\(actual)p" : actual
        return "本集无 \(normalized)，已自动切换为 \(display)"
    }
}

/// Configurable action for direct horizontal swipe (without holding first) during landscape full-screen playback.
enum LandscapeHorizontalGesture: String, CaseIterable, Identifiable, Codable, Sendable {
    case seek
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .seek: return "调节进度"
        case .none: return "关闭"
        }
    }

    static let preferenceKey = "playerGestureHorizontal"

    static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .seek
    }
}

enum PlayerPanAction {
    case switchEpisode
    case seek
}

enum PlayerGestureRules {
    static func panAction(dx: Double, dy: Double, canSeekHorizontally: Bool) -> PlayerPanAction? {
        guard dx != 0 || dy != 0 else { return nil }
        if abs(dy) >= abs(dx) { return .switchEpisode }
        return canSeekHorizontally ? .seek : nil
    }

    static func episodeDirection(translation: Double, velocity: Double, height: Double) -> Int {
        guard height > 0, abs(translation) >= 16 else { return 0 }
        let distance = min(84, max(48, height * 0.16))
        let flick = abs(velocity) >= 450
        if flick && (translation > 0) != (velocity > 0) { return 0 }
        guard abs(translation) >= distance || flick else { return 0 }
        return translation < 0 ? 1 : -1
    }

    static func batteryPercent(from level: Float) -> Int? {
        guard level.isFinite, level >= 0 else { return nil }
        return min(max(Int((level * 100).rounded()), 0), 100)
    }

    static func formatClock(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

struct FilterOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct FilterGroup: Identifiable, Sendable {
    let id: String
    let name: String
    let options: [FilterOption]
}

enum HGError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

struct LibraryEntry: Identifiable, Codable, Hashable, Sendable {
    var id: String { drama.id }
    let drama: Drama
    var episodeID: String
    var episodeIndex: Int
    var position: Double
    var updatedAt: Date
    var completed = false

    var seriesCompleted: Bool { completed && drama.episodeCount > 0 && episodeIndex >= drama.episodeCount }

    func resumeIndex(in episodes: [Episode]) -> Int? {
        guard let index = episodes.firstIndex(where: { $0.id == episodeID })
                ?? episodes.firstIndex(where: { $0.index == episodeIndex }) else { return nil }
        return completed && index + 1 < episodes.count ? index + 1 : index
    }
}

extension LibraryEntry {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        drama = try fields.decode(Drama.self, forKey: .drama)
        episodeID = try fields.decode(String.self, forKey: .episodeID)
        episodeIndex = try fields.decode(Int.self, forKey: .episodeIndex)
        position = try fields.decode(Double.self, forKey: .position)
        updatedAt = try fields.decode(Date.self, forKey: .updatedAt)
        completed = try fields.decodeIfPresent(Bool.self, forKey: .completed) ?? false
    }
}
