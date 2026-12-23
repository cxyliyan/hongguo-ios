// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

private let pickerAccent = Color(hex: 0xFF936D)
private let pickerTile = Color.white.opacity(0.08)

struct PlayerEpisodePicker: View {
    let current: DramaDetail
    let playingIndex: Int
    let seasons: [RelatedWork]
    let seriesFailed: Bool
    let retrySeries: () -> Void
    let play: (DramaDetail, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var preview = EpisodePreview()
    @State private var showAll = false
    @State private var locate = 0
    @State private var playingVisible = true

    private var currentID: String { current.drama.id }
    private var playingSeason: RelatedWork? { seasons.first { $0.id == currentID } }
    private var selection: RelatedWork? { preview.selected ?? playingSeason }
    private var detail: DramaDetail? { preview.selected == nil ? current : preview.loaded }

    var body: some View {
        VStack(spacing: 0) {
            if !seasons.isEmpty { nowPlaying }
            header
            if showAll {
                seasonList(expanded: true)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    if !seasons.isEmpty {
                        seasonList(expanded: false).frame(width: 86)
                    }
                    episodePane
                }
            }
        }
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .background(Color(hex: 0x171719).ignoresSafeArea())
        .buttonStyle(.plain)
        .task(id: preview.request?.id) {
            guard let request = preview.request else { return }
            let result = try? await DramaAPI.shared.detail(drama: request.work.drama)
            guard !Task.isCancelled else { return }
            preview.finish(request, with: result)
        }
    }

    private var nowPlaying: some View {
        Button {
            preview = EpisodePreview()
            showAll = false
            locate += 1
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "waveform").foregroundStyle(pickerAccent)
                Text(current.drama.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(playingSeason?.season ?? "本季") · 第 \(current.episodes[playingIndex].index) 集")
                    .font(.caption).foregroundStyle(.white.opacity(0.76)).layoutPriority(1)
                Spacer(minLength: 0)
                if preview.selected != nil || showAll || !playingVisible {
                    Text("回到当前").font(.caption).foregroundStyle(pickerAccent).layoutPriority(1)
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 46).contentShape(Rectangle())
        }
        .background(Color(hex: 0x0E0E11))
        .accessibilityHint("定位到正在播放的剧集")
        .accessibilityIdentifier("player.episodes.current")
    }

    private var header: some View {
        HStack(spacing: 8) {
            if showAll {
                Button { showAll = false } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("返回选集")
            }
            Text(showAll ? "全部系列" : "选集").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Group {
                if showAll {
                    Text("共 \(seasons.count) 季")
                } else if let selection {
                    Text("\(selection.season) · \(countLabel(selection))")
                } else {
                    Text("共 \(current.episodes.count) 集")
                }
            }
            .font(.caption).foregroundStyle(.white.opacity(0.66)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            if !showAll && !seasons.isEmpty {
                Button { showAll = true } label: {
                    HStack(spacing: 3) {
                        Text("全系列 \(seasons.count) 季")
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .font(.footnote).frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("player.episodes.series")
            } else if seriesFailed {
                Button("重新加载系列", action: retrySeries).font(.footnote).foregroundStyle(pickerAccent)
                    .frame(minHeight: 44)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold))
                    .frame(width: 30, height: 30).background(pickerTile, in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("关闭选集")
        }
        .padding(.leading, showAll ? 4 : 16).padding(.trailing, 8).padding(.vertical, 4)
    }

    private func countLabel(_ work: RelatedWork) -> String {
        if work.upcoming { return "待上线" }
        if work.id == currentID { return "\(current.episodes.count) 集" }
        let count = preview.loaded.flatMap { $0.drama.id == work.id ? $0.episodes.count : nil }
        return "\(count ?? work.drama.episodeCount) 集"
    }

    private func seasonList(expanded: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: expanded ? 0 : 5) {
                    ForEach(seasons) { work in
                        let selected = work.id == selection?.id
                        Button {
                            preview.select(work, currentID: currentID)
                            showAll = false
                            if work.id == currentID { locate += 1 }
                        } label: {
                            if expanded {
                                HStack(spacing: 10) {
                                    Text(work.season).font(.footnote)
                                    Text(work.drama.title).font(.subheadline.weight(.medium))
                                        .multilineTextAlignment(.leading).lineLimit(2)
                                    Spacer(minLength: 0)
                                    if work.id == currentID { Image(systemName: "waveform").foregroundStyle(pickerAccent) }
                                    Text(countLabel(work)).font(.caption).foregroundStyle(.secondary)
                                    if !work.upcoming { Image(systemName: "chevron.right").font(.caption) }
                                }
                                .frame(minHeight: 58).contentShape(Rectangle()).overlay(alignment: .bottom) { Divider() }
                            } else {
                                VStack(spacing: 3) {
                                    HStack(spacing: 3) {
                                        if work.id == currentID { Image(systemName: "waveform").font(.caption2).foregroundStyle(pickerAccent) }
                                        Text(work.season).font(.subheadline.weight(selected ? .semibold : .regular))
                                    }
                                    Text(countLabel(work)).font(.caption2).opacity(0.8)
                                }
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .background(selected ? pickerAccent.opacity(0.15) : pickerTile, in: RoundedRectangle(cornerRadius: 11))
                                .overlay { if selected { RoundedRectangle(cornerRadius: 11).stroke(pickerAccent.opacity(0.55)) } }
                            }
                        }
                        .foregroundStyle(selected ? pickerAccent : .white)
                        .disabled(work.upcoming)
                        .accessibilityLabel("\(work.season)，\(work.drama.title)，\(countLabel(work))\(work.id == currentID ? "，正在播放" : "")")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("player.season.\(work.id)")
                        .id(work.id)
                    }
                }
                .padding(.vertical, 3).padding(.horizontal, expanded ? 16 : 6)
            }
            .task(id: selection?.id) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(selection?.id ?? currentID, anchor: .center)
            }
        }
    }

    @ViewBuilder private var episodePane: some View {
        if let detail {
            PlayerEpisodeGrid(episodes: detail.episodes,
                              playingIndex: detail.drama.id == currentID ? playingIndex : nil,
                              locate: locate, playingVisible: $playingVisible) { index in
                play(detail, index)
            }
            .id(detail.drama.id)
        } else if preview.request != nil {
            ProgressView("正在加载选集").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let work = preview.selected {
            VStack(spacing: 10) {
                Text("选集加载失败").foregroundStyle(.secondary)
                Button("重新加载") { preview.select(work, currentID: currentID) }
                    .foregroundStyle(pickerAccent).frame(minHeight: 44)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct VisibleEpisodes: PreferenceKey {
    static let defaultValue: ClosedRange<Int>? = nil

    static func reduce(value: inout ClosedRange<Int>?, nextValue: () -> ClosedRange<Int>?) {
        guard let next = nextValue() else { return }
        guard let old = value else { value = next; return }
        value = min(old.lowerBound, next.lowerBound)...max(old.upperBound, next.upperBound)
    }
}

private struct PlayerEpisodeGrid: View {
    let episodes: [Episode]
    let playingIndex: Int?
    let locate: Int
    @Binding var playingVisible: Bool
    let play: (Int) -> Void
    @State private var firstVisible = 0
    @State private var target: Int?

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                let groups = EpisodeRange.groups(for: episodes)
                if !groups.isEmpty {
                    shortcuts(groups) { offset in
                        target = offset
                        proxy.scrollTo(episodes[offset].id, anchor: .top)
                    }
                }
                GeometryReader { bounds in
                    ScrollView(showsIndicators: false) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 9) {
                            ForEach(Array(episodes.enumerated()), id: \.element.id) { offset, episode in
                                let active = playingIndex == offset
                                Button { play(offset) } label: {
                                    HStack(spacing: 3) {
                                        if active && episode.index < 100 {
                                            Image(systemName: "waveform").font(.caption2).accessibilityHidden(true)
                                        }
                                        Text("\(episode.index)").font(.subheadline.weight(.semibold))
                                    }
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(active ? Color(hex: 0xC94426) : pickerTile, in: RoundedRectangle(cornerRadius: 11))
                                }
                                .accessibilityLabel("\(episode.index)")
                                .accessibilityHint("播放第 \(episode.index) 集")
                                .accessibilityAddTraits(active ? .isSelected : [])
                                .id(episode.id)
                                .background {
                                    GeometryReader { cell in
                                        let y = cell.frame(in: .named("episodeGrid")).midY
                                        Color.clear.preference(key: VisibleEpisodes.self,
                                                               value: (0...bounds.size.height).contains(y) ? offset...offset : nil)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    .coordinateSpace(name: "episodeGrid")
                    .onPreferenceChange(VisibleEpisodes.self) { visible in
                        guard let visible else { return }
                        firstVisible = visible.lowerBound
                        if let target, !visible.contains(target) { self.target = nil }
                        if let playingIndex { playingVisible = visible.contains(playingIndex) }
                    }
                    .task(id: bounds.size.width) {
                        // Wait for the adaptive column count, including when the season rail arrives late.
                        await Task.yield()
                        if !Task.isCancelled { scrollToPlaying(proxy) }
                    }
                    .onChange(of: locate) { _ in scrollToPlaying(proxy) }
                    .onChange(of: playingIndex) { _ in
                        // Autoplay shouldn't pull someone away from a distant range they're browsing.
                        if playingVisible { scrollToPlaying(proxy) }
                    }
                }
            }
        }
    }

    private func scrollToPlaying(_ proxy: ScrollViewProxy) {
        guard let playingIndex, episodes.indices.contains(playingIndex) else { return }
        target = playingIndex
        proxy.scrollTo(episodes[playingIndex].id, anchor: .center)
    }

    private func shortcuts(_ groups: [EpisodeRange], jump: @escaping (Int) -> Void) -> some View {
        let selected = groups.first { $0.offsets.contains(target ?? firstVisible) }?.id
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(groups) { group in
                        let active = group.id == selected
                        Button { jump(group.id) } label: {
                            Text(group.label).font(.caption.weight(active ? .semibold : .regular))
                                .foregroundStyle(.white.opacity(active ? 1 : 0.66))
                                .padding(.horizontal, 8).frame(minWidth: 50, minHeight: 44)
                                .overlay(alignment: .bottom) {
                                    if active { Capsule().fill(pickerAccent).frame(width: 20, height: 3) }
                                }
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("第 \(group.label) 集")
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(group.id)
                    }
                }.padding(.horizontal, 10)
            }
            .task(id: selected) {
                await Task.yield()
                if let selected, !Task.isCancelled { proxy.scrollTo(selected, anchor: .center) }
            }
        }
    }
}
