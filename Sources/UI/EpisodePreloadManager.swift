// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import AVFoundation

/// A session owns one rolling window. A foreground request can take over an
/// opening entry without cancelling its index request or recreating its loader.
@MainActor
final class EpisodePreloadManager {
    @MainActor
    final class Entry {
        let quality: String
        private(set) var stream: ProgressivePlayback?
        private(set) var file: URL?
        private(set) var definition = ""
        private(set) var complete = false
        private var openingBuffered = false
        private var opening: Task<Void, Error>?
        var ready: Bool { stream != nil || file != nil }

        init(quality: String) { self.quality = quality }

        func open(episode: Episode, seriesID: String) async throws {
            if ready { return }
            if let opening { return try await opening.value }
            let task = Task { [quality] in
                try Task.checkCancellation()
                let track = try await DramaAPI.shared.track(episodeID: episode.id, seriesID: seriesID, quality: quality)
                try Task.checkCancellation()
                definition = track.definition
                if let url = try await MediaPreparer.shared.cachedPlayback(track: track, episodeID: episode.id) {
                    await MediaPreparer.shared.pin(url)
                    if Task.isCancelled {
                        await MediaPreparer.shared.unpin(url)
                        throw CancellationError()
                    }
                    file = url
                    complete = true
                } else {
                    let opened = try await ProgressivePlayback.open(track: track, episodeID: episode.id)
                    guard !Task.isCancelled else { opened.close(); throw CancellationError() }
                    stream = opened
                }
            }
            opening = task
            defer { opening = nil }
            try await task.value
        }

        func item() -> AVPlayerItem? {
            if let file { return AVPlayerItem(url: file) }
            guard let stream else { return nil }
            stream.resume()
            let item = AVPlayerItem(asset: stream.asset)
            item.preferredForwardBufferDuration = 10
            return item
        }

        /// One block at a time so the foreground can reclaim bandwidth between requests.
        func fill(openingOnly: Bool = false, while permitted: @MainActor () -> Bool) async throws -> Bool {
            guard let stream, !complete else { return complete }
            if openingOnly && openingBuffered { return true }
            while permitted() {
                try Task.checkCancellation()
                if try await stream.source.prefetchNextBlock(openingOnly: openingOnly) {
                    if openingOnly { openingBuffered = true } else { complete = true }
                    return true
                }
            }
            return false
        }

        func close(discard: Bool) {
            opening?.cancel()
            stream?.close(discardCache: discard)
            stream = nil
            if let file { Task { await MediaPreparer.shared.unpin(file) } }
            file = nil
        }
    }

    private var entries: [Int: Entry] = [:]
    private var worker: Task<Void, Never>?
    private var retryAfter = Date.distantPast

    func entry(at index: Int, quality: String) -> Entry {
        if let existing = entries[index], existing.quality == quality { return existing }
        entries[index]?.close(discard: false)
        let new = Entry(quality: quality)
        entries[index] = new
        return new
    }

    func ready(at index: Int, quality: String) -> Entry? {
        guard let entry = entries[index], entry.quality == quality, entry.ready else { return nil }
        return entry
    }

    func move(to index: Int, ahead: Int, quality: String, reload: Bool = false) {
        worker?.cancel()
        worker = nil
        retryAfter = .distantPast
        for (i, entry) in entries {
            let keepPrevious = ahead > 0 && i == index - 1 && entry.ready
            let keepForward = i >= index && i <= index + ahead
            if entry.quality != quality || !(keepPrevious || keepForward) || (reload && i == index) {
                entries.removeValue(forKey: i)
                entry.close(discard: i < index - 1)
            }
        }
    }

    func start(detail: DramaDetail, index: Int, ahead: Int, quality: String, fill: Bool,
               permitted: @escaping @MainActor () -> Bool,
               onNextReady: @escaping @MainActor () -> Void) {
        let last = min(index + ahead, detail.episodes.count - 1)
        guard worker == nil, index < last, Date() >= retryAfter, permitted() else { return }
        if fill {
            guard !(index...last).allSatisfy({ entries[$0]?.complete == true }) else { return }
        } else if entries[index + 1]?.ready == true { return }
        worker = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.worker = nil } }
            do {
                for i in (index + 1)...last {
                    guard !Task.isCancelled, permitted() else { return }
                    let next = self.entry(at: i, quality: quality)
                    try await next.open(episode: detail.episodes[i], seriesID: detail.drama.id)
                    try Task.checkCancellation()
                    if i == index + 1 {
                        onNextReady()
                        // Queue the opening immediately. Finish the current episode
                        // before committing bandwidth to the rest of the window.
                        guard fill, let current = self.entries[index],
                              try await next.fill(openingOnly: true, while: permitted),
                              try await current.fill(while: permitted) else { return }
                    }
                    guard try await next.fill(while: permitted) else { return }
                }
            } catch {
                // A speculative failure must not interrupt playback. The next
                // periodic tick after the backoff will resume from cached blocks.
                if !Task.isCancelled { self.retryAfter = Date().addingTimeInterval(3) }
            }
        }
    }

    /// Resuming the same screen offline must not throw away verified episodes.
    func suspend(current: Int?) {
        worker?.cancel()
        worker = nil
        for (i, entry) in entries where i != current && !entry.complete {
            entries.removeValue(forKey: i)
            entry.close(discard: false)
        }
    }

    func stop() {
        worker?.cancel()
        worker = nil
        for entry in entries.values { entry.close(discard: false) }
        entries.removeAll()
    }
}
