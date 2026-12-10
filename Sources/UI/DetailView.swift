import SwiftUI

struct DetailView: View {
    let drama: Drama
    var resume: LibraryEntry? = nil
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @State private var detail: DramaDetail?
    @State private var loading = false
    @State private var error: String?
    private var latestProgress: LibraryEntry? { model.latestProgress(for: drama.id, fallback: resume) }
    @State private var selected = 0
    @State private var reverseEpisodes = false
    @State private var showFullSummary = false
    @State private var related: [RelatedWork] = []
    @State private var reserving: RelatedWork?
    @State private var castIntroID: String?
    @State private var visibleEpisodeID: String?
    @State private var showReviews = false
    @State private var showPosterPreview = false
    @StateObject private var reviews = SeriesReviewsModel()

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640 || (geometry.size.width >= 600 && geometry.size.width > geometry.size.height)
            ZStack(alignment: wide ? .trailing : .bottom) {
                HStack(alignment: .top, spacing: 0) {
                    if wide {
                        ScrollView { information.padding(16) }.frame(width: geometry.size.width * 0.47)
                        Divider()
                    }
                    episodeScroll(wide: wide).frame(maxWidth: .infinity)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { playButton }
                .accessibilityHidden(showReviews)
                if showReviews {
                    Color.black.opacity(0.28).ignoresSafeArea().onTapGesture { showReviews = false }
                        .accessibilityHidden(true)
                    SeriesReviewsPanel(reviews: reviews, title: drama.title, close: { showReviews = false })
                        .frame(width: wide ? min(430, geometry.size.width * 0.55) : geometry.size.width,
                               height: wide ? geometry.size.height : geometry.size.height * 0.8)
                        .background(model.appearance.background, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { showReviews = false }
                }
            }
        }.appBackground(model.appearance).navigationTitle("剧集详情").navigationBarTitleDisplayMode(.inline)
            .task(id: drama.id) { await reviews.open(seriesID: drama.id) }
            .task(id: drama.id) {
                account.requestSync([.history, .favorites, .reservations])
                reverseEpisodes = false
                await load()
            }
            .onChange(of: latestProgress) { entry in
                guard let detail, let next = entry?.resumeIndex(in: detail.episodes) else { return }
                selected = next
            }
            // Secondary content: a failure leaves the section out without affecting the drama itself.
            .task(id: drama.id) {
                related = (try? await DramaAPI.shared.related(id: drama.id)) ?? []
                // The related plan carries no release date; look up the few upcoming works one by one.
                for work in related.filter(\.upcoming).prefix(3) {
                    guard let text = try? await DramaAPI.shared.upcomingRelease(id: work.id, title: work.drama.title), !text.isEmpty,
                          !Task.isCancelled, let index = related.firstIndex(where: { $0.id == work.id }) else { continue }
                    related[index].releaseText = text
                }
            }
            .alert("预约这部作品？", isPresented: Binding(get: { reserving != nil }, set: { if !$0 { reserving = nil } }), presenting: reserving) { work in
                Button("预约") { Task { await account.reserve(work) } }
                Button("取消", role: .cancel) { }
            } message: { work in Text("将在红果账号中预约《\(work.drama.title)》\(work.releaseText.isEmpty ? "" : "（\(work.releaseText)）")，上线后可在账号的预约列表查看。") }
            .fullScreenCover(isPresented: $showPosterPreview) {
                PosterOriginalPreview(drama: detail?.drama ?? drama)
            }
    }

    @ViewBuilder private func episodeScroll(wide: Bool) -> some View {
        // Keep the same scroll view and episode IDs while the metadata moves to its own column.
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !wide { information }
                episodePicker
            }.padding(wide ? 16 : 20)
        }
        if #available(iOS 17, *) {
            scroll.scrollPosition(id: $visibleEpisodeID, anchor: .top)
        } else {
            scroll
        }
    }

    @ViewBuilder private var playButton: some View {
        if let detail, !detail.episodes.isEmpty {
            Button { model.play(detail, index: selected, resume: latestProgress, recordsLocalHistory: true) } label: { Label("播放第 \(detail.episodes[min(selected, detail.episodes.count - 1)].index) 集", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).frame(height: 52) }.buttonStyle(.borderedProminent).tint(model.appearance.accent).padding(.horizontal, 20).padding(.vertical, 12).background(model.appearance.background)
        }
    }

    private var information: some View {
        let current = detail?.drama ?? drama
        let totalEpisodes = detail?.episodes.count ?? drama.episodeCount
        let episodesText = totalEpisodes > 0 ? "全 \(totalEpisodes) 集" : (loading ? "正在读取剧集" : "短剧详情")
        let progressEntry = resume ?? model.progress(for: drama.id)
        let watchedCaption: String? = {
            if let entry = progressEntry {
                if entry.seriesCompleted { return "全剧已看完" }
                if entry.episodeIndex > 0 { return "看至第 \(entry.episodeIndex) 集" }
            }
            return nil
        }()
        let posterWidth: CGFloat = 114
        let posterHeight: CGFloat = posterWidth / 0.7

        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Button { showPosterPreview = true } label: {
                    PosterView(drama: current)
                        .frame(width: posterWidth)
                        .overlay(alignment: .bottomTrailing) {
                            if !current.coverURL.isEmpty {
                                Text("看原图")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(.black.opacity(0.54), in: Capsule())
                                    .padding(6)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(model.isDark ? 0.16 : 0.45), lineWidth: 1))
                        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看《\(current.title)》海报原图")
                .accessibilityIdentifier("detail.poster")

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(current.title)
                            .font(.title3.bold())
                            .foregroundStyle(model.appearance.ink)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 5) {
                            Text(episodesText)
                                .foregroundStyle(model.appearance.muted)
                            if let watchedCaption {
                                Text("·")
                                    .foregroundStyle(model.appearance.muted)
                                Text(watchedCaption)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(model.appearance.accent)
                            }
                        }
                        .font(.caption)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 10)

                    SeriesReviewStats(
                        detail: detail,
                        reviewCount: reviews.total,
                        averageScore: reviews.averageScore,
                        onReviews: { showReviews = true }
                    )
                }
                .frame(maxWidth: .infinity, minHeight: posterHeight, alignment: .topLeading)
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .background {
                GeometryReader { bg in
                    ZStack {
                        AsyncImage(url: URL(string: current.coverURL)) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                                    .frame(width: bg.size.width, height: bg.size.height)
                                    .blur(radius: 28, opaque: true)
                                    .opacity(model.isDark ? 0.36 : 0.28)
                                    .clipped()
                            } else {
                                Color.clear
                            }
                        }
                        LinearGradient(
                            colors: [model.appearance.background.opacity(0.15), model.appearance.background.opacity(0.75), model.appearance.background],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                }
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            favoriteButton
            if let message = account.message, !message.isEmpty {
                HStack(spacing: 8) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(model.appearance.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("知道了") { account.clearMessage() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(model.appearance.accent)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            let summary = current.summary
            if !summary.isEmpty {
                VStack(alignment: .leading, spacing: 12) { SectionHeading(title: "故事简介"); Text(summary).font(.subheadline).foregroundStyle(model.appearance.muted).lineSpacing(5).lineLimit(showFullSummary ? nil : 4); if summary.count > 90 { Button(showFullSummary ? "收起" : "展开全部") { showFullSummary.toggle() }.font(.caption.weight(.semibold)).foregroundStyle(model.appearance.accent) } }
                    .padding(18).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 18))
            }
            if let cast = detail?.cast, !cast.isEmpty { castSection(cast) }
            if loading { ProgressView("正在获取完整选集…").frame(maxWidth: .infinity).padding(30) }
            if let error { FailureView(message: error) { Task { await load() } } }
            if !related.isEmpty { relatedSection }
        }
    }

    @ViewBuilder private var episodePicker: some View {
        if let detail {
            let indexed = Array(detail.episodes.enumerated())
            let displayed = reverseEpisodes ? Array(indexed.reversed()) : indexed
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    SectionHeading(title: "选集", subtitle: "共 \(detail.episodes.count) 集")
                    if detail.episodes.count > 1 {
                        Button { reverseEpisodes.toggle() } label: {
                            Label(reverseEpisodes ? "倒序" : "正序", systemImage: "arrow.up.arrow.down")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(model.appearance.muted)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(model.appearance.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("detail.episodes.sort")
                    }
                }
                if let label = latestProgress?.progressLabel {
                    Text(label).font(.caption).foregroundStyle(model.appearance.accent)
                }
                if detail.episodes.isEmpty { EmptyStateView(symbol: "film", title: "暂无可播放剧集", message: "可以稍后重试获取选集。") }
                let grid = LazyVGrid(columns: [GridItem(.adaptive(minimum: 47), spacing: 10)], spacing: 10) {
                    ForEach(displayed, id: \.element.id) { index, episode in
                        Button { selected = index; model.play(detail, index: index, resume: latestProgress, recordsLocalHistory: true) } label: {
                            Text("\(episode.index)").font(.subheadline.weight(selected == index ? .bold : .regular)).frame(maxWidth: .infinity).frame(height: 46)
                                .foregroundStyle(selected == index ? .white : model.appearance.ink)
                                .background(selected == index ? model.appearance.accent : model.appearance.surface, in: RoundedRectangle(cornerRadius: 11))
                        }.buttonStyle(.plain).id(episode.id).accessibilityLabel("播放第 \(episode.index) 集")
                    }
                }
                if #available(iOS 17, *) {
                    grid.scrollTargetLayout()
                } else {
                    grid
                }
            }
        }
    }

    /// Single unified favorite button; routes to cloud when signed in and clears both local and cloud on removal.
    private var favoriteButton: some View {
        let target = detail?.drama ?? drama
        let favorite = model.isFavorite(target)
        let busy = model.isFavoriteBusy(target)
        let pending = model.isFavoritePending(target)
        let title = pending ? "核对收藏状态" : (favorite ? "已收藏" : "收藏")
        return Button {
            model.toggleFavorite(target)
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .tint(favorite ? model.appearance.accent : model.appearance.ink)
                } else {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(favorite ? model.appearance.accent : model.appearance.ink)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(favorite ? model.appearance.accent : model.appearance.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(favorite ? model.appearance.soft : model.appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(favorite ? model.appearance.accent.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(pending ? "核对收藏状态" : (favorite ? "取消收藏" : "收藏"))
        .accessibilityIdentifier("detail.favorite")
    }

    /// Other seasons and same-IP works. An on-line work opens; an upcoming one can be reserved.
    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "相关作品")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(related) { work in
                        if work.upcoming { relatedCard(work) }
                        else { NavigationLink { DetailView(drama: work.drama) } label: { relatedCard(work) }.buttonStyle(.plain) }
                    }
                }
            }
        }
    }

    private func relatedCard(_ work: RelatedWork) -> some View {
        let reserved = account.isReserved(work.id)
        return VStack(alignment: .leading, spacing: 6) {
            ZStack {
                PosterView(drama: work.drama)
                    .frame(width: 104)
                VStack {
                    HStack {
                        Text(work.season.isEmpty ? "相关" : work.season)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 2.5)
                            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.16), lineWidth: 0.5))
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    Spacer(minLength: 0)
                    if work.upcoming {
                        ZStack(alignment: .bottom) {
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.45), .black.opacity(0.78)],
                                startPoint: .top, endPoint: .bottom
                            )
                            .frame(height: 58)
                            .allowsHitTesting(false)
                            reserveCapsule(work, reserved: reserved)
                                .padding(6)
                        }
                    }
                }
            }
            .frame(width: 104)
            .clipShape(RoundedRectangle(cornerRadius: 13))

            Text(work.drama.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(model.appearance.ink)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if work.upcoming {
                Text(work.releaseText.isEmpty ? "待上线" : work.releaseText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(model.appearance.accent)
                    .lineLimit(1)
            } else {
                Text("全 \(work.drama.episodeCount) 集")
                    .font(.caption2)
                    .foregroundStyle(model.appearance.muted)
                    .lineLimit(1)
            }
        }
        .frame(width: 104, alignment: .topLeading)
    }

    @ViewBuilder private func reserveCapsule(_ work: RelatedWork, reserved: Bool) -> some View {
        if reserved {
            reservePillLabel(symbol: "checkmark", text: "已预约", reserved: true)
        } else if account.authenticated {
            Button { reserving = work } label: {
                reservePillLabel(symbol: account.busy ? nil : "bookmark", text: account.busy ? "预约中…" : "预约", reserved: false)
            }
            .buttonStyle(.plain)
            .disabled(account.busy)
        } else {
            NavigationLink { AccountView() } label: {
                reservePillLabel(symbol: "bookmark", text: "登录预约", reserved: false)
            }
            .buttonStyle(.plain)
        }
    }

    private func reservePillLabel(symbol: String?, text: String, reserved: Bool) -> some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            }
            Text(text).font(.system(size: 11, weight: .bold)).lineLimit(1)
        }
        .foregroundStyle(reserved ? .white.opacity(0.9) : .white)
        .frame(maxWidth: .infinity).frame(height: 28)
        .background(reserved ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(model.appearance.accent), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(reserved ? 0.24 : 0), lineWidth: 0.75))
        .environment(\.colorScheme, .dark)
    }

    /// 演员表:来自上游详情响应的 celebrities 数据;点演员卡展开其简介,上游没给数据时整个区块不出现。
    private func castSection(_ cast: [CastMember]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "演员表", subtitle: "共 \(cast.count) 位")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(cast) { member in castCard(member) }
                }.padding(.vertical, 2)
            }
            if let member = cast.first(where: { $0.id == castIntroID }), !member.intro.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(member.nickname).font(.caption.weight(.semibold)).foregroundStyle(model.appearance.accent)
                    Text(member.intro).font(.caption).foregroundStyle(model.appearance.muted).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 2).transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(18).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 18))
        .animation(.easeOut(duration: 0.18), value: castIntroID)
    }

    private func castCard(_ member: CastMember) -> some View {
        Button {
            guard !member.intro.isEmpty else { return }
            castIntroID = castIntroID == member.id ? nil : member.id
        } label: {
            VStack(spacing: 6) {
                CastAvatar(member: member, highlighted: castIntroID == member.id)
                Text(member.nickname).font(.caption.weight(.semibold)).foregroundStyle(model.appearance.ink).lineLimit(1)
                Text(member.roleName.isEmpty ? "演员" : "饰 \(member.roleName)").font(.caption2).foregroundStyle(model.appearance.muted).lineLimit(1)
            }.frame(width: 72)
        }.buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(member.roleName.isEmpty ? "演员 \(member.nickname)" : "演员 \(member.nickname)，饰演 \(member.roleName)")
        .accessibilityHint(member.intro.isEmpty ? "" : "点按查看简介")
    }

    private func load() async {
        loading = true; error = nil
        do {
            let loaded = try await DramaAPI.shared.detail(drama: drama)
            try Task.checkCancellation()
            detail = loaded
            selected = latestProgress?.resumeIndex(in: loaded.episodes) ?? 0
            loading = false
        } catch is CancellationError { }
        catch { loading = false; self.error = friendlyError(error) }
    }
}

/// 演员头像;缺失或加载失败时显示名字首字,占位与海报使用同一组暖色。
private struct CastAvatar: View {
    let member: CastMember
    var highlighted = false
    var body: some View {
        AsyncImage(url: URL(string: member.avatarURL)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(hex: 0xDDC3AF), Color(hex: 0x8E7062)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(member.nickname.prefix(1))).font(.system(size: 22, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                }
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color(hex: 0x8E7062).opacity(highlighted ? 0.55 : 0.25), lineWidth: highlighted ? 1.5 : 1))
        .animation(.easeOut(duration: 0.18), value: highlighted)
    }
}

/// 原生全屏海报原图查看器，支持双指缩放、双击缩放与轻点关闭。
private struct PosterOriginalPreview: View {
    let drama: Drama
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
                .onTapGesture { dismiss() }
            AsyncImage(url: URL(string: drama.coverURL)) { phase in
                if let image = phase.image {
                    zoomablePoster(image)
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                scale = scale > 1.1 ? 1 : 2.2
                                lastScale = scale
                            }
                        }
                        .onTapGesture { dismiss() }
                } else {
                    PosterView(drama: drama).frame(maxWidth: 280)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .padding(18)
            .accessibilityLabel("关闭海报预览")
            .accessibilityIdentifier("detail.posterClose")
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func zoomablePoster(_ image: Image) -> some View {
        let poster = image.resizable().scaledToFit().scaleEffect(scale)
        if #available(iOS 17, *) {
            poster.gesture(
                MagnifyGesture()
                    .onChanged { updateScale($0.magnification) }
                    .onEnded { _ in lastScale = scale }
            )
        } else {
            poster.gesture(
                MagnificationGesture()
                    .onChanged { updateScale($0) }
                    .onEnded { _ in lastScale = scale }
            )
        }
    }

    private func updateScale(_ magnification: CGFloat) {
        scale = min(max(lastScale * magnification, 1), 3.5)
    }
}
