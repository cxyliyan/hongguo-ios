// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The sheet's selection is independent of playback. Closing the sheet discards every preview.
struct EpisodePreview {
    struct Request: Identifiable {
        let id = UUID()
        let work: RelatedWork
    }

    private(set) var selected: RelatedWork?
    private(set) var request: Request?
    private(set) var loaded: DramaDetail?

    mutating func select(_ work: RelatedWork, currentID: String) {
        guard !work.upcoming else { return }
        if work.id == currentID {
            self = EpisodePreview()
        } else if work.id != selected?.id || (request == nil && loaded == nil) {
            selected = work
            loaded = nil
            request = Request(work: work)
        }
    }

    mutating func finish(_ pending: Request, with detail: DramaDetail?) {
        // Even A → B → A must ignore the first A's late response.
        guard request?.id == pending.id else { return }
        request = nil
        if let detail, detail.drama.id == pending.work.id, !detail.episodes.isEmpty { loaded = detail }
    }
}

struct EpisodeRange: Identifiable {
    let offsets: Range<Int>
    let label: String
    var id: Int { offsets.lowerBound }

    static func groups(for episodes: [Episode]) -> [EpisodeRange] {
        guard episodes.count > 40 else { return [] }
        let step = episodes.count > 90 ? 30 : 20
        return stride(from: 0, to: episodes.count, by: step).map { start in
            let end = min(start + step, episodes.count)
            let first = episodes[start].index, last = episodes[end - 1].index
            return EpisodeRange(offsets: start..<end, label: first == last ? "\(first)" : "\(first)–\(last)")
        }
    }
}
