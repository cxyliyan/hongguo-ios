import SwiftUI
import UIKit

private struct CatalogColumns<Controls: View, Results: View>: View {
    let spacing: CGFloat
    @ViewBuilder var controls: Controls
    @ViewBuilder var results: Results

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640 || (geometry.size.width >= 600 && geometry.size.width > geometry.size.height)
            HStack(alignment: .top, spacing: 0) {
                if wide {
                    ScrollView {
                        VStack(alignment: .leading, spacing: spacing) { controls }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                    }.frame(width: min(340, geometry.size.width * 0.44))
                    Divider()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: spacing) {
                        if !wide { controls }
                        results
                    }
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
                }
            }
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @StateObject private var loader = CatalogLoader()
    @State private var feed = "guess"
    @State private var guessPager: GuessPager?
    // 推荐 is the default channel and sits at the far right; the row opens scrolled to it.
    private let feeds = [("recommend", "热度精选"), ("latest", "最新短剧"), ("comic", "漫剧榜单"), ("guess", "推荐")]
    private var recentHistory: [LibraryEntry] { library.visibleHistory(owner: account.historyOwner, cloud: account.history) }
    private var gridDramas: [Drama] {
        let featuredCount = model.theme == .warm ? 1 : model.theme == .cards ? 3 : 0
        return Array(loader.dramas.dropFirst(featuredCount))
    }

    var body: some View {
        Group {
            if model.appearance == .immersive {
                ImmersiveFeed(loader: loader, feed: $feed, feeds: [("recommend", "热度"), ("latest", "最新"), ("comic", "漫剧"), ("guess", "推荐")],
                              load: { load(reset: $0) }).toolbar(.hidden, for: .navigationBar)
            } else {
                classicHome.appBackground(model.appearance).tabRoot(model.appearance)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { if loader.dramas.isEmpty { load(reset: true) } }
        .onChange(of: feed) { _ in load(reset: true) }
        // Login, logout or switching account changes whose feed 猜你喜欢 shows.
        .onChange(of: account.guessOwner) { _ in if feed == "guess" { load(reset: true) } }
    }

    private var refreshButton: some View {
        Button { load(reset: true) } label: { HeaderIcon(symbol: "arrow.clockwise") }.buttonStyle(.plain).accessibilityLabel("刷新首页")
    }

    private var classicHome: some View {
        CatalogColumns(spacing: 22) {
            HStack(spacing: 10) {
                Image("BrandLogo").resizable().scaledToFit().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) { Text("红果剧场").font(.title2.bold()).foregroundStyle(model.appearance.ink); Text("好故事，随时接着看").font(.caption).foregroundStyle(model.appearance.muted) }
                Spacer()
                refreshButton
            }
            SearchEntry()
            if let first = loader.dramas.first, model.appearance == .warm {
                featured(first).onAppear { loader.itemAppeared(first) { load() } }
            }
            if !recentHistory.isEmpty { continueWatching }
        } results: {
            feedSelector
            if model.appearance == .cards && !loader.dramas.isEmpty {
                ranking.onAppear { if let last = loader.dramas.prefix(3).last { loader.itemAppeared(last) { load() } } }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: model.appearance == .warm ? 104 : 145), spacing: 12)], alignment: .leading, spacing: 20) {
                ForEach(gridDramas) { drama in NavigationLink { DetailView(drama: drama) } label: { DramaPoster(drama: drama) }.buttonStyle(.plain).accessibilityIdentifier("home.grid.\(drama.id)").onAppear { loader.itemAppeared(drama) { load() } } }
            }
            if loader.dramas.isEmpty && !loader.isLoading && loader.error == nil { EmptyStateView(symbol: "sparkles.tv", title: "这一页暂时没有剧集", message: "可以刷新，或切换上方的内容类型。") }
            LoadMoreView(loader: loader) { load(reset: loader.dramas.isEmpty) }
        }.refreshable { load(reset: true) }
    }

    @ViewBuilder private var feedSelector: some View {
        if #available(iOS 17, *) {
            feedSelectorScroll.defaultScrollAnchor(.trailing)
        } else {
            ScrollViewReader { proxy in
                feedSelectorScroll.onAppear {
                    if let trailing = feeds.last?.0 { proxy.scrollTo(trailing, anchor: .trailing) }
                }
            }
        }
    }

    private var feedSelectorScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(feeds, id: \.0) { value, name in
                    ChoiceChip(title: name, selected: feed == value) { feed = value }.id(value)
                }
            }
        }
    }

    private func featured(_ drama: Drama) -> some View {
        NavigationLink { DetailView(drama: drama) } label: {
            ZStack(alignment: .bottomLeading) {
                AsyncImage(url: URL(string: drama.coverURL)) { image in image.resizable().scaledToFill() } placeholder: { model.appearance.soft }
                    .frame(height: 210).frame(maxWidth: .infinity).clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 7) {
                    Text("今日推荐").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                    Text(drama.title).font(.title3.bold()).foregroundStyle(.white).lineLimit(2)
                    HStack { Text(drama.episodeCount > 0 ? "全 \(drama.episodeCount) 集" : "精彩短剧").font(.caption).foregroundStyle(.white.opacity(0.8)); Spacer(); Button { model.play(drama) } label: { Label("立即播放", systemImage: "play.fill").font(.caption.bold()).padding(.horizontal, 13).padding(.vertical, 10).background(.white, in: Capsule()).foregroundStyle(Color(hex: 0xA9341F)) }.buttonStyle(.plain) }
                }.padding(18)
            }.frame(height: 210).clipShape(RoundedRectangle(cornerRadius: 20))
        }.buttonStyle(.plain).accessibilityIdentifier("home.featured.\(drama.id)")
    }

    private var continueWatching: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { SectionHeading(title: "继续观看", subtitle: account.historyOwner == nil ? "本机" : ""); NavigationLink("全部") { PlayHistoryView() }.font(.caption).foregroundStyle(model.appearance.muted) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(recentHistory.prefix(8))) { entry in
                        Button { model.play(entry.drama, resume: entry) } label: {
                            HStack(spacing: 11) {
                                PosterView(drama: entry.drama, ratio: 0.8).frame(width: 57)
                                VStack(alignment: .leading, spacing: 7) { Text(entry.drama.title).font(.subheadline.weight(.semibold)).foregroundStyle(model.appearance.ink).lineLimit(2); Text(entry.progressLabel ?? "").font(.caption).foregroundStyle(model.appearance.muted); Label(entry.seriesCompleted ? "重看末集" : "接着看", systemImage: "play.fill").font(.caption.weight(.semibold)).foregroundStyle(model.appearance.accent) }.frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(12).frame(width: 264).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var ranking: some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionHeading(title: feed == "guess" ? "为你推荐" : "热度榜", subtitle: feed == "guess" ? "猜你喜欢" : "大家都在追")
            ForEach(Array(loader.dramas.prefix(3).enumerated()), id: \.element.id) { index, drama in
                NavigationLink { DetailView(drama: drama) } label: { HStack(spacing: 12) { Text("\(index + 1)").font(.title2.bold().italic()).foregroundStyle(model.appearance.accent).frame(width: 24); Text(drama.title).font(.subheadline.weight(.medium)).foregroundStyle(model.appearance.ink).lineLimit(1); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(model.appearance.muted) }.frame(minHeight: 38).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityIdentifier("home.ranking.\(drama.id)")
            }
        }.padding(16).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private func load(reset: Bool = false) {
        let selected = feed
        guard selected == "guess" else { loader.load(reset: reset) { try await DramaAPI.shared.home(feed: selected, offset: $0) }; return }
        // Signed in: the account's own feed; otherwise the anonymous one. A changed owner restarts the round.
        let owner = account.guessOwner
        let restart = reset || guessPager == nil || guessPager?.owner != owner
        if restart { guessPager = GuessPager(owner: owner, previous: guessPager, history: .shared, historyKey: account.guessHistoryKey,
            fetch: { cursor in try await AccountService.shared.guessBatch(owner: owner, cursor: cursor) },
            direct: { cursor in try await AccountService.shared.guessBatch(owner: owner, cursor: cursor, direct: true) }) }
        guard let pager = guessPager else { return }
        loader.load(reset: restart) { _ in try await pager.next() }
    }
}

/// 沉浸暗场首页：一屏一部，上下滑动切换（对齐 Android ImmersiveHome）。
private struct ImmersiveFeed: View {
    private struct PreviewDiscussion {
        var id = UUID()
        let drama: Drama
        var episode: Episode?
        var error: String?
    }

    @ObservedObject var loader: CatalogLoader
    @Binding var feed: String
    let feeds: [(String, String)]
    let load: (Bool) -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var current: String?
    @State private var legacyDetail: Drama?
    @State private var discussion: PreviewDiscussion?
    @StateObject private var preview = FeedPreview()
    @State private var visible = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            ZStack(alignment: .top) {
                Color.black
                if loader.dramas.isEmpty {
                    placeholder.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let size = CGSize(width: outer.size.width + insets.leading + insets.trailing,
                                      height: outer.size.height + insets.top + insets.bottom)
                    let drawerHeight = discussion == nil ? 0 : EpisodeCommentsPanel.height(in: outer.size.height)
                    let videoAreaHeight = discussion == nil ? size.height : max(0, size.height - drawerHeight - insets.bottom)
                    VStack(spacing: 0) {
                        ZStack(alignment: .top) {
                            if discussion != nil {
                                // The playback area stays in the accessibility tree while the pager is locked.
                                Color.black
                                    .frame(height: max(0, videoAreaHeight - insets.top))
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("试播画面")
                                    .accessibilityAddTraits(.isImage)
                                    .accessibilityIdentifier("immersive.commentVideo")
                                    .padding(.top, insets.top)
                            }
                            // Keep the pager at full snap height and resize the picture inside the current card.
                            pages(size: size, insets: insets, videoAreaHeight: videoAreaHeight)
                                .frame(width: size.width, height: size.height)
                                .frame(height: videoAreaHeight, alignment: .top)
                                .clipped()
                                .allowsHitTesting(discussion == nil)
                                .accessibilityHidden(discussion != nil)
                                .accessibilityIdentifier("immersive_feed")
                        }
                        if let discussion {
                            VStack(spacing: 0) {
                                commentsDrawer(discussion)
                                    .frame(height: drawerHeight)
                                    .padding(.leading, insets.leading)
                                    .padding(.trailing, insets.trailing)
                                EpisodeCommentsPanel.footerBackground.frame(height: insets.bottom)
                            }
                            .transition(.move(edge: .bottom))
                            .task(id: discussion.id) { await loadCommentsEpisode(discussion) }
                        }
                    }
                    .frame(width: size.width, height: size.height, alignment: .top)
                    if discussion == nil, isLast, let banner { endBanner(banner).padding(.top, insets.top + 64) }
                }
                // Side insets too: the iPhone Duo cover screen puts the status bar and camera along the trailing edge.
                if discussion == nil {
                    topBar
                        .padding(.top, insets.top).padding(.leading, insets.leading).padding(.trailing, insets.trailing)
                        .opacity(preview.holding ? 0.14 : 1)
                        .animation(.easeOut(duration: 0.2), value: preview.holding)
                }
            }.ignoresSafeArea(.container)
        }
        .toolbar(discussion == nil ? .automatic : .hidden, for: .tabBar)
        .onChange(of: current) { id in
            if let discussion {
                guard let id else { return }
                if discussion.drama.id != id { closeComments() }
            }
            prefetch(); syncPreview()
        }
        .onChange(of: loader.dramas.first?.id) { first in
            closeComments()
            current = first; syncPreview()
        }
        .onChange(of: feed) { _ in closeComments() }
        // Only the visible, foreground feed plays: pushing a page, switching tab, opening the full player or
        // backgrounding releases the preview, and coming back starts the current page again.
        .onAppear { visible = true; model.feedOnScreen = true; syncPreview() }
        .onDisappear {
            discussion = nil; visible = false; model.feedOnScreen = false
            model.refreshSystemAppearance(); preview.stop()
        }
        .onChange(of: model.playback == nil) { onFeed in
            if !onFeed { closeComments() }
            syncPreview()
        }
        .onChange(of: scenePhase) { _ in syncPreview() }
        .navigationDestination(isPresented: Binding(get: { legacyDetail != nil }, set: { if !$0 { legacyDetail = nil } })) {
            if let legacyDetail { DetailView(drama: legacyDetail) }
        }
    }

    @ViewBuilder private func pages(size: CGSize, insets: EdgeInsets, videoAreaHeight: CGFloat) -> some View {
        if #available(iOS 17, *) {
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(loader.dramas.enumerated()), id: \.element.id) { index, drama in
                        page(drama, index: index, size: size, insets: insets, videoAreaHeight: videoAreaHeight).id(drama.id)
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollDisabled(discussion != nil)
            // Keep the current page whole when the device folds or unfolds.
            .scrollPosition(id: $current, anchor: .top)
        } else {
            LegacyImmersivePager(dramas: loader.dramas, current: $current, pagingLocked: discussion != nil) { index, drama in
                page(drama, index: index, size: size, insets: insets, videoAreaHeight: videoAreaHeight,
                     openDetail: { legacyDetail = drama })
                    .environmentObject(model)
                    .environmentObject(library)
                    .environment(\.colorScheme, colorScheme)
                    .ignoresSafeArea()
            }
        }
    }

    private func page(_ drama: Drama, index: Int, size: CGSize, insets: EdgeInsets, videoAreaHeight: CGFloat,
                      openDetail: (() -> Void)? = nil) -> some View {
        let commentsOpen = discussion?.drama.id == drama.id
        let top = commentsOpen ? insets.top : 0
        let pictureHeight = commentsOpen ? max(0, videoAreaHeight - top) : size.height
        return ImmersivePage(drama: drama, index: index, insets: insets, roomy: size.height >= 640, wide: size.width >= 600,
                             preview: preview, openDetail: openDetail, commentsOpen: commentsOpen,
                             openComments: { showComments(drama) })
            .frame(width: size.width, height: pictureHeight)
            .clipped()
            .padding(.top, top)
            .frame(width: size.width, height: size.height, alignment: .top)
    }

    private func showComments(_ drama: Drama) {
        guard discussion == nil, isCurrentDiscussion(drama) else { return }
        preview.endHold()
        let detail = preview.detail
        let episode = preview.dramaID == drama.id && detail?.drama.id == drama.id ? detail?.episodes.first : nil
        withAnimation(.easeInOut(duration: 0.25)) {
            discussion = PreviewDiscussion(drama: drama, episode: episode)
        }
    }

    private func closeComments() {
        guard discussion != nil else { return }
        withAnimation(.easeInOut(duration: 0.25)) { discussion = nil }
    }

    private func isCurrentDiscussion(_ drama: Drama) -> Bool {
        visible && model.playback == nil && loader.dramas.indices.contains(index) && loader.dramas[index].id == drama.id
    }

    private func loadCommentsEpisode(_ request: PreviewDiscussion) async {
        guard request.episode == nil, isCurrentDiscussion(request.drama) else { return }
        do {
            let detail = try await DramaAPI.shared.detail(drama: request.drama)
            try Task.checkCancellation()
            guard discussion?.id == request.id, isCurrentDiscussion(request.drama) else { return }
            guard detail.drama.id == request.drama.id, let first = detail.episodes.first else {
                throw HGError.message("暂时没有可查看评论的试播分集。")
            }
            discussion?.episode = first
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, discussion?.id == request.id, isCurrentDiscussion(request.drama) else { return }
            discussion?.error = friendlyError(error)
        }
    }

    @ViewBuilder private func commentsDrawer(_ request: PreviewDiscussion) -> some View {
        if let episode = request.episode {
            EpisodeCommentsPanel(seriesID: request.drama.id, episodeID: episode.id, episodeNumber: episode.index,
                                 onClose: closeComments)
        } else {
            EpisodeCommentsDrawer(canRefresh: request.error != nil, onRefresh: retryCommentsEpisode, onClose: closeComments) {
                Group {
                    if let error = request.error {
                        EpisodeCommentsLoadFailure(message: error, onRetry: retryCommentsEpisode)
                    } else {
                        ProgressView("正在获取试播分集…")
                    }
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func retryCommentsEpisode() {
        discussion?.error = nil
        discussion?.id = UUID()
    }

    private func syncPreview() {
        guard visible, scenePhase == .active, model.playback == nil, loader.dramas.indices.contains(index) else { preview.stop(); return }
        preview.play(loader.dramas[index])
    }

    private var index: Int { current.flatMap { id in loader.dramas.firstIndex { $0.id == id } } ?? 0 }
    private var isLast: Bool { index >= loader.dramas.count - 1 }

    private func prefetch() {
        let index = self.index
        loader.preloadCovers(after: index)
        if index >= loader.dramas.count - 3 && loader.hasMore && loader.error == nil && !loader.isLoading { load(false) }
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            Button { load(true) } label: { Image(systemName: "arrow.clockwise").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44).shadow(color: .black.opacity(0.55), radius: 4, y: 1) }
                .accessibilityLabel("刷新推荐")
            HStack(spacing: 18) {
                ForEach(feeds, id: \.0) { value, name in
                    let selected = feed == value
                    Button { feed = value } label: {
                        VStack(spacing: 4) {
                            Text(name).font(.system(size: selected ? 17 : 15, weight: selected ? .bold : .medium))
                                .foregroundStyle(.white.opacity(selected ? 1 : 0.72)).fixedSize()
                                .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
                            Capsule().fill(selected ? Color(hex: 0xFF805F) : .clear).frame(width: 16, height: 3)
                        }.frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.frame(maxWidth: .infinity)
            NavigationLink { SearchView() } label: { Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44).shadow(color: .black.opacity(0.55), radius: 4, y: 1) }
                .accessibilityLabel("搜索")
        }.foregroundStyle(.white).padding(.horizontal, 8).padding(.top, 2)
    }

    @ViewBuilder private var placeholder: some View {
        if loader.isLoading {
            HStack(spacing: 12) { ProgressView().tint(.white); Text("正在准备推荐…").font(.subheadline).foregroundStyle(.white.opacity(0.8)) }
        } else {
            VStack(spacing: 12) {
                Text(loader.error ?? "这一组暂时没有剧集").font(.subheadline).foregroundStyle(.white).multilineTextAlignment(.center)
                Button("重新加载") { load(true) }.buttonStyle(.bordered).tint(.white)
            }.padding(24)
        }
    }

    private var banner: (String, String?, () -> Void)? {
        if let error = loader.error { return (error, "重试", { load(false) }) }
        if loader.isLoading { return ("正在加载更多…", nil, {}) }
        if !loader.hasMore { return ("已经看到最后一部了", "刷新", { load(true) }) }
        return nil
    }

    private func endBanner(_ banner: (String, String?, () -> Void)) -> some View {
        HStack(spacing: 4) {
            Text(banner.0).font(.footnote).foregroundStyle(.white).lineLimit(2).padding(.vertical, 8)
            if let action = banner.1 { Button(action, action: banner.2).font(.footnote.weight(.semibold)).foregroundStyle(Color(hex: 0xFFC56B)) }
        }.padding(.leading, 16).padding(.trailing, banner.1 == nil ? 16 : 8).frame(minHeight: 40)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 24)
    }
}

/// UIKit supplies vertical paging on iOS 16. Only the current and adjacent cards are hosted.
private struct LegacyImmersivePager<Page: View>: UIViewControllerRepresentable {
    let dramas: [Drama]
    @Binding var current: String?
    let pagingLocked: Bool
    let page: (Int, Drama) -> Page

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .vertical, options: nil)
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .black
        updatePagingLock(in: controller)
        context.coordinator.showCurrentPage(in: controller)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        updatePagingLock(in: controller)
        context.coordinator.showCurrentPage(in: controller)
    }

    private func updatePagingLock(in controller: UIPageViewController) {
        for case let scroll as UIScrollView in controller.view.subviews { scroll.isScrollEnabled = !pagingLocked }
    }

    @MainActor final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: LegacyImmersivePager
        private var swipingFrom: String?
        private var firstDramaAtSwipe: String?

        init(_ parent: LegacyImmersivePager) { self.parent = parent }

        func showCurrentPage(in controller: UIPageViewController) {
            guard swipingFrom == nil, !parent.dramas.isEmpty else { return }
            let index = parent.dramas.firstIndex { $0.id == parent.current } ?? 0
            let drama = parent.dramas[index]
            if let visible = controller.viewControllers?.first as? HostingPage, visible.dramaID == drama.id {
                visible.rootView = parent.page(index, drama)
                let nextID = parent.dramas.dropFirst(index + 1).first?.id
                if visible.nextDramaID != nextID {
                    // The data source may have already reported the end before more recommendations loaded.
                    visible.nextDramaID = nextID
                    controller.setViewControllers([visible], direction: .forward, animated: false)
                }
            } else {
                controller.setViewControllers([hostingPage(at: index)], direction: .forward, animated: false)
            }
        }

        func pageViewController(_ controller: UIPageViewController, viewControllerBefore page: UIViewController) -> UIViewController? {
            adjacentPage(to: page, step: -1)
        }

        func pageViewController(_ controller: UIPageViewController, viewControllerAfter page: UIViewController) -> UIViewController? {
            adjacentPage(to: page, step: 1)
        }

        func pageViewController(_ controller: UIPageViewController, willTransitionTo pending: [UIViewController]) {
            swipingFrom = parent.current ?? parent.dramas.first?.id
            firstDramaAtSwipe = parent.dramas.first?.id
            if let page = pending.first as? HostingPage, let index = index(of: page) {
                page.rootView = parent.page(index, parent.dramas[index])
            }
        }

        func pageViewController(_ controller: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            let feedUnchanged = firstDramaAtSwipe == parent.dramas.first?.id
            let expectedPage = parent.current ?? parent.dramas.first?.id
            let previousPageID = (previousViewControllers.first as? HostingPage)?.dramaID
            let selectionUnchanged = swipingFrom == expectedPage && previousPageID == expectedPage
            swipingFrom = nil
            firstDramaAtSwipe = nil
            if completed, feedUnchanged, selectionUnchanged,
               let page = controller.viewControllers?.first as? HostingPage, index(of: page) != nil {
                parent.current = page.dramaID
            } else {
                showCurrentPage(in: controller)
            }
        }

        private func index(of page: HostingPage) -> Int? {
            parent.dramas.firstIndex { $0.id == page.dramaID }
        }

        private func adjacentPage(to page: UIViewController, step: Int) -> UIViewController? {
            guard let page = page as? HostingPage, let index = index(of: page),
                  parent.dramas.indices.contains(index + step) else { return nil }
            return hostingPage(at: index + step)
        }

        private func hostingPage(at index: Int) -> HostingPage {
            let drama = parent.dramas[index]
            return HostingPage(dramaID: drama.id, nextDramaID: parent.dramas.dropFirst(index + 1).first?.id,
                               rootView: parent.page(index, drama))
        }
    }

    private final class HostingPage: UIHostingController<Page> {
        let dramaID: String
        var nextDramaID: String?

        init(dramaID: String, nextDramaID: String?, rootView: Page) {
            self.dramaID = dramaID
            self.nextDramaID = nextDramaID
            super.init(rootView: rootView)
        }

        @MainActor required dynamic init?(coder aDecoder: NSCoder) { nil }
    }
}

private struct ImmersivePage: View {
    let drama: Drama
    let index: Int
    let insets: EdgeInsets
    let roomy: Bool
    let wide: Bool
    @ObservedObject var preview: FeedPreview
    let openDetail: (() -> Void)?
    let commentsOpen: Bool
    let openComments: () -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @State private var summaryExpanded = false

    var body: some View {
        ZStack(alignment: .bottom) {
            // The cover only paints the page; a fill-scaled image must not widen the layout of the overlays.
            Color.black.overlay {
                AsyncImage(url: URL(string: drama.coverURL)) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { LinearGradient(colors: [Color(hex: 0x3A2A26), Color(hex: 0x141416)], startPoint: .top, endPoint: .bottom) }
                }.opacity(active && preview.rendered ? 0 : 1)
            }.clipped()
            if active, let player = preview.player {
                PlayerLayerView(player: player) { preview.markRendered() }
                    .opacity(preview.rendered ? 1 : 0)
            }
            if !commentsOpen && active && preview.player != nil {
                FeedGestureView(tap: preview.toggle, holdBegan: preview.beginHold, holdEnded: preview.endHold)
            } else if !commentsOpen && active && preview.failed {
                FeedGestureView(tap: { preview.play(drama) }, holdBegan: {}, holdEnded: {})
            }
            if !commentsOpen && active && preview.paused && !preview.ended {
                Image(systemName: "play.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .offset(x: 2)
                    .frame(width: 68, height: 68)
                    .background(.black.opacity(0.42), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.24), lineWidth: 0.75))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if !commentsOpen && active && preview.holding {
                HoldSpeedBadge()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, insets.top + 64)
                    .allowsHitTesting(false).transition(.opacity)
            }
            if !commentsOpen { chrome }
        }.animation(.easeOut(duration: 0.2), value: preview.holding)
    }

    @ViewBuilder private var chrome: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.52), .clear], startPoint: .top, endPoint: .bottom).frame(height: 108)
            Spacer(minLength: 0)
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.18), location: 0.44),
                .init(color: .black.opacity(0.88), location: 1)
            ], startPoint: .top, endPoint: .bottom).frame(height: roomy ? 236 : 196)
        }.allowsHitTesting(false)

        // Left column: status/heat badge + title + collapsible summary + play button with preview progress.
        // Right column: 收藏、评论、选集 aligned with the play button.
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                statusPill
                detailLink {
                    HStack(alignment: .center, spacing: 6) {
                        Text(drama.title)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                            .frame(width: 22, height: 22)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    .padding(.vertical, 1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看《\(drama.title)》详情")
                .accessibilityIdentifier("immersive_detail_\(index)")

                if roomy && !drama.summary.isEmpty {
                    Button { withAnimation(.easeOut(duration: 0.18)) { summaryExpanded.toggle() } } label: {
                        Text(drama.summary)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(summaryExpanded ? 3 : 1)
                            .multilineTextAlignment(.leading)
                            .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }

                playButton
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: roomy ? 14 : 8) {
                let favorite = model.isFavorite(drama)
                let favBusy = model.isFavoriteBusy(drama)
                Button { model.toggleFavorite(drama) } label: {
                    rail(favorite ? "star.fill" : "star", favorite ? "已收藏" : "收藏",
                         tint: favorite ? Color(hex: 0xFFC56B) : .white)
                        .opacity(favBusy ? 0.65 : 1)
                }
                .disabled(favBusy)
                .accessibilityLabel(favorite ? "取消收藏" : "收藏")
                .accessibilityIdentifier("immersive_favorite_\(index)")

                Button(action: openComments) { rail("bubble.left", "评论") }
                    .accessibilityLabel("评论")
                    .accessibilityIdentifier("immersive_comments_\(index)")

                detailLink {
                    rail("square.grid.2x2", "选集")
                }
                .accessibilityIdentifier("immersive_episodes_\(index)")
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: wide ? 560 : .infinity)
        .padding(.leading, 16 + insets.leading)
        .padding(.trailing, 12 + insets.trailing)
        .padding(.bottom, 16 + insets.bottom)
        .opacity(active && preview.holding ? 0.14 : 1)
    }

    @ViewBuilder private func detailLink<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        if let openDetail {
            Button(action: openDetail, label: label)
        } else {
            NavigationLink { DetailView(drama: drama) } label: { label() }
        }
    }

    private var active: Bool { preview.dramaID == drama.id }
    private var continueEpisode: Episode? {
        guard active, let detail = preview.detail else { return nil }
        if let index = watchedEntry?.resumeIndex(in: detail.episodes) { return detail.episodes[index] }
        return preview.ended ? detail.episodes.dropFirst().first : nil
    }
    private var totalEpisodes: Int { (active ? preview.detail?.episodes.count : nil) ?? drama.episodeCount }
    private var heatLabel: String {
        guard active, let detail = preview.detail else { return "" }
        return SeriesMetricFormat.heatDisplay(hotScore: detail.hotScore, heatText: detail.heatText)
    }
    private var watchedEntry: LibraryEntry? {
        guard let entry = model.progress(for: drama.id), !entry.episodeID.isEmpty else { return nil }
        return entry
    }

    private var statusPill: some View {
        let continues = continueEpisode != nil
        let statusText: String = {
            if let watched = watchedEntry { return "看至第 \(watched.episodeIndex) 集" }
            if continues { return "EP.01 已看完" }
            if active && preview.player != nil { return "试播 · EP.01" }
            if totalEpisodes > 0 { return "全 \(totalEpisodes) 集" }
            return "精选短剧"
        }()
        return HStack(spacing: 6) {
            Circle()
                .fill(continues ? Color(hex: 0xFFC56B) : Color(hex: 0xFF805F))
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            if !heatLabel.isEmpty {
                Text("|")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
                Text("\(heatLabel)热播")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xFFD0B8))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.46), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 0.75))
    }

    private var playButton: some View {
        let continues = continueEpisode != nil
        let clampedProgress = active ? min(max(continues ? 1.0 : preview.progress, 0), 1) : 0
        return Button { playFull() } label: {
            ZStack {
                HStack(spacing: 6) {
                    if model.openingDramaID == drama.id {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: continues ? "forward.end.fill" : "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text(continues ? "继续播放" : "立即播放")
                        .font(.system(size: 14, weight: .semibold))
                    if let next = continueEpisode {
                        Text(verbatim: "· 第 \(next.index) 集")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.88))
                    } else if totalEpisodes > 0 {
                        Text(verbatim: "· 全 \(totalEpisodes) 集")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .id(continues)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
                .frame(maxWidth: .infinity, minHeight: roomy ? 46 : 42)
                .padding(.horizontal, 12)
            }
            .foregroundStyle(.white)
            .background {
                ZStack(alignment: .leading) {
                    if continues {
                        Color(hex: 0xC94426)
                    } else {
                        Color.white.opacity(0.16)
                        if active && preview.player != nil {
                            GeometryReader { bar in
                                LinearGradient(
                                    colors: [
                                        Color(hex: 0xC94426).opacity(0.46),
                                        Color(hex: 0xFF805F).opacity(0.68),
                                        Color(hex: 0xFFD099).opacity(0.76)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: bar.size.width * CGFloat(clampedProgress), height: bar.size.height)
                                .animation(.linear(duration: 0.26), value: clampedProgress)
                            }
                            .allowsHitTesting(false)
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(continues ? Color(hex: 0xFFC58A).opacity(0.45) : .white.opacity(0.22), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(continues ? 1.02 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(continues ? "继续播放" : "立即播放")
        .accessibilityIdentifier("immersive_play_\(index)")
        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: continues)
    }

    /// Only use the preview's position when there is no actual viewing history.
    private func playFull() {
        guard active, let detail = preview.detail, !detail.episodes.isEmpty else { model.play(drama); return }
        let fallback = PlaybackRequest(detail: detail, index: preview.ended && detail.episodes.count > 1 ? 1 : 0,
                                       position: preview.ended ? 0 : preview.position, recordsLocalHistory: true)
        model.play(drama, resume: watchedEntry, preview: fallback)
    }

    private func rail(_ symbol: String, _ label: String, tint: Color = .white) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(tint)
                .frame(height: 30)
                .shadow(color: .black.opacity(0.55), radius: 5, y: 2)
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
        }
        .frame(minWidth: 48, minHeight: 48)
        .contentShape(Rectangle())
    }
}

struct DiscoverView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var loader = CatalogLoader()
    @State private var genre = "short_play"
    @State private var groups: [FilterGroup] = []
    @State private var selection: [String: String] = [:]
    @State private var draft: [String: String] = [:]
    @State private var filtersVisible = false
    @State private var filtersError: String?
    @State private var filtersLoading = false
    private let genres = [("short_play", "短剧"), ("comic_series", "漫剧"), ("ai_series", "AI 剧")]

    var body: some View {
        CatalogColumns(spacing: 20) {
            TabHeader(title: "发现")
            HStack(spacing: 8) {
                SearchEntry(title: "搜索剧名或关键词")
                NavigationLink { NewDramaCalendarView() } label: {
                    Label("上新", systemImage: "calendar").font(.subheadline.weight(.semibold)).foregroundStyle(model.appearance.accent)
                        .padding(.horizontal, 11).frame(minHeight: 44).background(model.appearance.surface, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("新剧上新日历")
                NavigationLink { RankView() } label: {
                    Label("榜单", systemImage: "chart.bar.fill").font(.subheadline.weight(.semibold)).foregroundStyle(model.appearance.accent)
                        .padding(.horizontal, 11).frame(minHeight: 44).background(model.appearance.surface, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("榜单")
            }
            HStack(spacing: 10) { ForEach(genres, id: \.0) { value, name in ChoiceChip(title: name, selected: genre == value) { genre = value } }; Spacer(minLength: 0) }
            Button { draft = selection; filtersVisible = true } label: {
                HStack(spacing: 12) { Image(systemName: "slider.horizontal.3").font(.title3); VStack(alignment: .leading, spacing: 4) { Text("筛选条件").font(.subheadline.weight(.semibold)); Text(selection.isEmpty ? "按题材、排序等条件查找" : "已应用 \(selection.count) 项条件").font(.caption).foregroundStyle(model.appearance.muted) }; Spacer(); Text("筛选").font(.subheadline.weight(.medium)); Image(systemName: "chevron.down").font(.caption) }.foregroundStyle(model.appearance.ink).padding(17).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 17))
            }.buttonStyle(.plain)
        } results: {
            if model.appearance == .cards {
                LazyVStack(spacing: 12) { ForEach(loader.dramas) { drama in DramaListRow(drama: drama).onAppear { loader.itemAppeared(drama) { load() } } } }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: model.appearance == .immersive ? 100 : 140), spacing: 12)], spacing: 20) { ForEach(loader.dramas) { drama in NavigationLink { DetailView(drama: drama) } label: { DramaPoster(drama: drama) }.buttonStyle(.plain).onAppear { loader.itemAppeared(drama) { load() } } } }
            }
            if loader.dramas.isEmpty && !loader.isLoading && loader.error == nil { EmptyStateView(symbol: "line.3.horizontal.decrease.circle", title: "没有符合条件的剧集", message: "试试减少筛选条件，或切换内容类型。") }
            LoadMoreView(loader: loader) { load(reset: loader.dramas.isEmpty) }
        }.navigationTitle("发现")
            .appBackground(model.appearance).tabRoot(model.appearance)
            .refreshable { load(reset: true) }
            .task(id: genre) { selection = [:]; draft = [:]; load(reset: true); await loadFilters() }
            .sheet(isPresented: $filtersVisible) { filterSheet }
    }

    private var filterSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    if filtersLoading { ProgressView("正在读取筛选条件…") }
                    if let filtersError { FailureView(message: filtersError) { Task { await loadFilters() } } }
                    ForEach(groups, id: \.id) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.name).font(.headline).foregroundStyle(model.appearance.ink)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ChoiceChip(title: "全部", selected: draft[group.id] == nil) { draft.removeValue(forKey: group.id) }
                                    ForEach(group.options.filter { !$0.id.isEmpty }, id: \.id) { option in ChoiceChip(title: option.name, selected: draft[group.id] == option.id) { if draft[group.id] == option.id { draft.removeValue(forKey: group.id) } else { draft[group.id] = option.id } } }
                                }
                            }
                        }
                    }
                    if groups.isEmpty && !filtersLoading && filtersError == nil { Text("当前类型暂无更多筛选条件。").foregroundStyle(model.appearance.muted) }
                }.padding(20)
            }.appBackground(model.appearance).navigationTitle("筛选").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { filtersVisible = false } } }
                .safeAreaInset(edge: .bottom) { HStack(spacing: 12) { Button("重置") { draft = [:] }.buttonStyle(.bordered).frame(maxWidth: .infinity); Button("查看结果") { selection = draft; filtersVisible = false; load(reset: true) }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity) }.tint(model.appearance.accent).controlSize(.large).padding().background(model.appearance.surface) }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func load(reset: Bool = false) { let kind = genre, filters = selection; loader.load(reset: reset) { try await DramaAPI.shared.browse(genre: kind, filters: filters, offset: $0) } }
    private func loadFilters() async {
        filtersLoading = true; filtersError = nil
        let selected = genre
        do { let result = try await DramaAPI.shared.filters(genre: selected); guard !Task.isCancelled, selected == genre else { return }; groups = result; filtersLoading = false }
        catch { guard !Task.isCancelled, selected == genre else { return }; filtersError = friendlyError(error); groups = []; filtersLoading = false }
    }
}

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var loader = CatalogLoader()
    @State private var query = ""
    @State private var submitted = ""
    @State private var initialSearchPending: Bool
    @State private var suggestions: [String] = []
    @FocusState private var focused: Bool
    init(initialQuery: String = "") {
        let term = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        _query = State(initialValue: term)
        _submitted = State(initialValue: term)
        _initialSearchPending = State(initialValue: !term.isEmpty)
    }
    var body: some View {
        CatalogColumns(spacing: 18) {
            HStack(spacing: 10) {
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(model.appearance.muted); TextField("搜索剧名或关键词", text: $query).submitLabel(.search).focused($focused).onSubmit(submit); if !query.isEmpty { Button { query = ""; submitted = ""; suggestions = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(model.appearance.muted) }.accessibilityLabel("清空搜索词") } }.padding(13).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 14))
                Button("搜索", action: submit).font(.subheadline.bold()).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(.borderedProminent).tint(model.appearance.accent)
            }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button { query = suggestion; submit() } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "magnifyingglass").font(.footnote).foregroundStyle(model.appearance.muted)
                                Text(suggestion).font(.subheadline).foregroundStyle(model.appearance.ink).lineLimit(1)
                                Spacer(minLength: 0)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 12).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 14))
            }
            if submitted.isEmpty && suggestions.isEmpty && !model.searchHistory.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("最近搜索").font(.subheadline.bold()).foregroundStyle(model.appearance.ink)
                        Spacer()
                        Button("清空") { model.clearSearchHistory() }
                            .font(.caption)
                            .foregroundStyle(model.appearance.muted)
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search.historyClear")
                    }
                    WrapFlowLayout(spacing: 8) {
                        ForEach(model.searchHistory, id: \.self) { term in
                            HStack(spacing: 4) {
                                Button { query = term; submit() } label: {
                                    Text(term).font(.caption).foregroundStyle(model.appearance.ink).lineLimit(1)
                                }.buttonStyle(.plain)
                                Button { model.removeSearchHistory(term) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(model.appearance.muted)
                                        .frame(width: 18, height: 18)
                                }.buttonStyle(.plain).accessibilityLabel("删除搜索记录 \(term)")
                            }
                            .padding(.leading, 11)
                            .padding(.trailing, 5)
                            .padding(.vertical, 5)
                            .background(model.appearance.surface, in: Capsule())
                        }
                    }
                }
                .accessibilityIdentifier("search.history")
            }
        } results: {
            if submitted.isEmpty {
                if model.searchHistory.isEmpty {
                    EmptyStateView(symbol: "magnifyingglass", title: "寻找你的下一部好剧", message: "输入剧名或关键词，发现喜欢的故事。")
                }
            }
            else {
                SectionHeading(title: "“\(submitted)”的结果", subtitle: "\(loader.dramas.count) 部")
                LazyVStack(spacing: 12) { ForEach(loader.dramas) { drama in DramaListRow(drama: drama).onAppear { loader.itemAppeared(drama) { load() } } } }
                if loader.dramas.isEmpty && !loader.isLoading && loader.error == nil { EmptyStateView(symbol: "doc.text.magnifyingglass", title: "没有找到相关短剧", message: "换一个关键词再试试。") }
                LoadMoreView(loader: loader) { load(reset: loader.dramas.isEmpty) }
            }
        }.navigationTitle("搜索").navigationBarTitleDisplayMode(.inline).appBackground(model.appearance).onDisappear { focused = false }
            .onAppear {
                guard initialSearchPending else { return }
                initialSearchPending = false
                load(reset: true)
            }
            // Optional help while typing: a failure simply shows no suggestions.
            .task(id: query) {
                let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, value != submitted else { suggestions = []; return }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                let rows = (try? await DramaAPI.shared.suggestions(query: value)) ?? []
                if !Task.isCancelled { suggestions = rows }
            }
    }
    private func submit() { let value = query.trimmingCharacters(in: .whitespacesAndNewlines); guard !value.isEmpty else { return }; suggestions = []; focused = false; submitted = value; model.recordSearchHistory(value); load(reset: true) }
    private func load(reset: Bool = false) { let value = submitted; loader.load(reset: reset) { try await DramaAPI.shared.search(query: value, offset: $0) } }
}

struct DramaListRow: View {
    let drama: Drama
    @EnvironmentObject private var model: AppModel
    var body: some View {
        NavigationLink { DetailView(drama: drama) } label: {
            HStack(alignment: .top, spacing: 14) {
                PosterView(drama: drama).frame(width: 88)
                VStack(alignment: .leading, spacing: 9) {
                    Text(drama.title).font(.headline).foregroundStyle(model.appearance.ink).lineLimit(2)
                    if drama.episodeCount > 0 { Text("全 \(drama.episodeCount) 集").font(.caption).foregroundStyle(model.appearance.accent) }
                    Text(drama.summary.isEmpty ? "点开查看剧集，开启一段新故事。" : drama.summary).font(.caption).foregroundStyle(model.appearance.muted).lineLimit(3)
                    Label("查看选集", systemImage: "play.circle").font(.caption.weight(.semibold)).foregroundStyle(model.appearance.accent)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(.plain)
    }
}
