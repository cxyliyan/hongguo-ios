// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

private enum NewDramaCalendarTab: String, CaseIterable, Identifiable {
    case recent7 = "近 7 天"
    case recent14 = "近 14 天"
    case upcoming = "即将上线"
    var id: String { rawValue }
}

/// Official recent new dramas (7d / 14d by online time) plus signed-in account's upcoming reservation schedule.
struct NewDramaCalendarView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AccountService.shared
    @StateObject private var loader = CatalogLoader()
    @State private var tab: NewDramaCalendarTab = .recent7
    @State private var genre = "short_play"
    private let genres = [("short_play", "短剧"), ("comic_series", "漫剧"), ("ai_series", "AI 剧")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("上新分类", selection: $tab) {
                    ForEach(NewDramaCalendarTab.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if tab != .upcoming {
                    HStack(spacing: 10) {
                        ForEach(genres, id: \.0) { value, title in
                            ChoiceChip(title: title, selected: genre == value) { genre = value }
                        }
                        Spacer(minLength: 0)
                    }
                    recentGrid
                } else {
                    upcomingSchedule
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .navigationTitle("新剧上新")
        .navigationBarTitleDisplayMode(.inline)
        .appBackground(model.appearance)
        .secondaryPage()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if tab == .upcoming, account.authenticated {
                    Button(account.busy ? "同步中…" : "同步预约") {
                        Task { await account.refresh() }
                    }
                    .disabled(account.busy)
                } else if tab != .upcoming {
                    Button { loadRecent(reset: true) } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(loader.isLoading)
                }
            }
        }
        .refreshable {
            if tab == .upcoming {
                if account.authenticated { await account.refresh() }
            } else {
                loadRecent(reset: true)
            }
        }
        .task(id: "\(tab.rawValue)-\(genre)") {
            if tab == .upcoming {
                account.requestSync([.reservations])
            } else {
                loadRecent(reset: true)
            }
        }
    }

    private func loadRecent(reset: Bool) {
        let days = tab == .recent7 ? "days_7" : "days_14"
        let selectedGenre = genre
        loader.load(reset: reset) { offset in
            try await DramaAPI.shared.browse(genre: selectedGenre, filters: ["sort": "online_time", "days": days], offset: offset)
        }
    }

    @ViewBuilder private var recentGrid: some View {
        if loader.isLoading && loader.dramas.isEmpty {
            ProgressView("正在加载新剧…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        } else if let error = loader.error, loader.dramas.isEmpty {
            FailureView(message: error) { loadRecent(reset: true) }
        } else if loader.dramas.isEmpty {
            EmptyStateView(symbol: "calendar", title: "暂无近期新剧", message: "可以切换分类或稍后刷新。")
        } else {
            LazyVGrid(columns: threePosterColumns, spacing: 16) {
                ForEach(loader.dramas) { drama in
                    NavigationLink { DetailView(drama: drama) } label: {
                        LibraryPosterCell(drama: drama, subtitle: drama.episodeCount > 0 ? "全 \(drama.episodeCount) 集" : nil)
                    }
                    .buttonStyle(.plain)
                    .onAppear { loader.itemAppeared(drama) { loadRecent(reset: false) } }
                }
            }
            LoadMoreView(loader: loader) { loadRecent(reset: false) }
        }
    }

    @ViewBuilder private var upcomingSchedule: some View {
        if !account.authenticated {
            VStack(spacing: 14) {
                EmptyStateView(symbol: "calendar.badge.clock", title: "登录后查看预约排期", message: "连接红果账号后，将自动同步你在官方与本机预约的待上线新剧及预计上线时间。")
                NavigationLink { AccountView() } label: {
                    Text("登录红果账号")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(model.appearance.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        } else {
            let upcoming = account.reservations
                .filter { !$0.online }
                .sorted { lhs, rhs in
                    let l = lhs.publishAt ?? 0, r = rhs.publishAt ?? 0
                    if (l > 0) != (r > 0) { return l > 0 }
                    return l < r
                }
            let online = account.reservations.filter(\.online)
            if upcoming.isEmpty && online.isEmpty {
                EmptyStateView(
                    symbol: "calendar",
                    title: account.busy ? "正在同步预约排期…" : "暂无预约中的新剧",
                    message: "在剧集详情页的相关待上线作品中预约后，这里会按上线日期自动分组展示。"
                )
            } else {
                let groups = groupedUpcoming(upcoming)
                ForEach(groups, id: \.heading) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Circle().fill(model.appearance.accent).frame(width: 7, height: 7)
                            Text(group.heading).font(.subheadline.bold()).foregroundStyle(model.appearance.ink)
                            Text("\(group.items.count) 部").font(.caption).foregroundStyle(model.appearance.muted)
                        }
                        LazyVGrid(columns: threePosterColumns, spacing: 16) {
                            ForEach(group.items) { item in
                                let label = releaseLabel(item.publishText, publishAtMs: item.publishAt ?? 0)
                                LibraryPosterCell(drama: item.drama, subtitle: label.isEmpty ? "待公布上线时间" : label)
                            }
                        }
                    }
                }
                if !online.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Circle().fill(Color.green).frame(width: 7, height: 7)
                            Text("已上线预约作品").font(.subheadline.bold()).foregroundStyle(model.appearance.ink)
                            Text("\(online.count) 部").font(.caption).foregroundStyle(model.appearance.muted)
                        }
                        LazyVGrid(columns: threePosterColumns, spacing: 16) {
                            ForEach(online) { item in
                                NavigationLink { DetailView(drama: item.drama) } label: {
                                    LibraryPosterCell(drama: item.drama, subtitle: "已上线 · 点击观看")
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func groupedUpcoming(_ items: [CloudReservation]) -> [(heading: String, items: [CloudReservation])] {
        var order: [String] = []
        var map: [String: [CloudReservation]] = [:]
        for item in items {
            let key = releaseDateHeading(item.publishText, publishAtMs: item.publishAt ?? 0)
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(item)
        }
        return order.map { ($0, map[$0] ?? []) }
    }
}
