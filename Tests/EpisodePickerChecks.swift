// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension NetworkSelfTest {
    static func checkEpisodePicker() {
        func drama(_ title: String, _ id: String = "current") -> Drama {
            Drama(id: id, title: title, coverURL: "", summary: "", episodeCount: 120)
        }
        func work(_ n: Int, upcoming: Bool = false) -> RelatedWork {
            RelatedWork(drama: drama("续作", "\(n)-\(upcoming)"), season: n == 0 ? "同IP" : "第\(n)季",
                        upcoming: upcoming, seasonNumber: n)
        }
        let current = drama("首作")
        let upcoming = work(4, upcoming: true)
        let seasons = RelatedWorks.seasons(for: current, among: [upcoming, work(3), work(0), work(2, upcoming: true), work(2)])
        precondition(seasons.map(\.seasonNumber) == [1, 2, 3, 4])
        precondition(seasons.first?.id == current.id && !seasons[1].upcoming && seasons.last?.upcoming == true)
        precondition(RelatedWorks.seasons(for: current, among: [work(0)]).isEmpty)
        precondition(RelatedWorks.seasons(for: current, among: []).isEmpty)
        precondition(RelatedWorks.seasons(for: current, among: [work(1), work(2)]).last?.seasonNumber == 3)
        precondition(RelatedWorks.seasons(for: current, among: [work(1), work(4)]).first?.season == "本季")
        let explicit = RelatedWorks.seasons(for: drama("故事第十二季"), among: [work(14), work(12), work(8)])
        precondition(explicit.map(\.seasonNumber) == [8, 12, 14] && explicit[1].id == current.id)

        let episodes = (1...120).map { Episode(id: "e\($0)", index: $0, title: "") }
        let groups = EpisodeRange.groups(for: episodes)
        precondition(groups.map(\.label) == ["1–30", "31–60", "61–90", "91–120"])
        precondition(groups.last?.offsets.contains(109) == true && episodes[109].index == 110)
        precondition(EpisodeRange.groups(for: Array(episodes.prefix(40))).isEmpty)
        precondition(EpisodeRange.groups(for: Array(episodes.prefix(91))).last?.label == "91")
        let sparse = Array(episodes.dropFirst(2).prefix(64))
        let ranges = EpisodeRange.groups(for: sparse)
        precondition(ranges.last?.label == "63–66" && ranges.flatMap(\.offsets) == Array(sparse.indices))

        var preview = EpisodePreview()
        preview.select(upcoming, currentID: current.id)
        precondition(preview.selected == nil && preview.request == nil)
        preview.select(seasons[1], currentID: current.id)
        let first = preview.request!
        preview.select(seasons[2], currentID: current.id)
        let second = preview.request!
        preview.select(seasons[1], currentID: current.id)
        let last = preview.request!
        let other = DramaDetail(drama: seasons[1].drama, episodes: sparse)
        preview.finish(first, with: other)
        preview.finish(second, with: nil)
        precondition(preview.request?.id == last.id && preview.loaded == nil)
        preview.finish(last, with: nil)
        precondition(preview.request == nil && preview.loaded == nil && preview.selected?.id == other.drama.id)
        preview.select(seasons[1], currentID: current.id)
        preview.finish(preview.request!, with: DramaDetail(drama: seasons[2].drama, episodes: episodes))
        precondition(preview.loaded == nil)
        preview.select(seasons[1], currentID: current.id)
        preview.finish(preview.request!, with: DramaDetail(drama: seasons[1].drama, episodes: []))
        precondition(preview.loaded == nil)
        preview.select(seasons[1], currentID: current.id)
        preview.finish(preview.request!, with: other)
        precondition(preview.loaded?.episodes[0].index == 3 && preview.loaded?.drama.id == seasons[1].id)
        preview.select(seasons[2], currentID: current.id)
        let abandoned = preview.request!
        precondition(preview.loaded == nil)
        preview.select(seasons[0], currentID: current.id)
        preview.finish(abandoned, with: DramaDetail(drama: seasons[2].drama, episodes: episodes))
        precondition(preview.request == nil && preview.selected == nil && preview.loaded == nil)
        print("PASS: season list, episode ranges, preview races, retry and return to current.")
    }
}
