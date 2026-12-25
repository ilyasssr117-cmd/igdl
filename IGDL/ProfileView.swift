import SwiftUI

/// Creator workspace: profile intelligence, clear Posts/Reels
/// separation, batch controls and a swipeable preview. Tapping
/// a grid item opens the preview; it never starts a download.
struct ProfileView: View {
    @ObservedObject private var state = AppState.shared
    @State private var field = ""
    @State private var loading = false
    @State private var working = false
    @State private var progress = ""
    @State private var info: ProfileInfo?
    @State private var posts: [GridPost] = []
    @State private var reels: [GridPost]?
    @State private var cursor = ""
    @State private var hasNext = false
    @State private var mode: BulkMode = .all
    @State private var gridTab: GridTab = .posts
    @State private var preview: PreviewRequest?
    @State private var pager: PreviewPager?
    @State private var selecting = false
    @State private var selectedPosts: Set<String> = []
    @State private var suppressTapUntil = Date.distantPast

    private enum GridTab: String, CaseIterable {
        case posts, reels
        var label: String { self == .posts ? "Posts" : "Reels" }
    }

    /// Posts = feed only. Reels = clips tab merged with clips
    /// found in the timeline, deduped — never empty when the
    /// timeline contained reels.
    private var grid: [GridPost] {
        // Only metadata-proved clips are excluded from Posts. A feed
        // video without clips/igtv/_reel evidence remains a Post.
        let uniquePosts = uniqueGridPosts(posts)
        if gridTab == .posts {
            let reelCodes = Set((reels ?? []).filter(\.isClip).map(\.shortcode))
            return uniquePosts.filter { !$0.isClip && !reelCodes.contains($0.shortcode) }
        }
        return uniqueGridPosts((reels ?? []).filter(\.isClip)
                               + uniquePosts.filter(\.isClip))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    StudioMark(compact: true)
                    Spacer()
                    StudioPill(title: "CREATOR SCAN", symbol: "viewfinder")
                }
                .padding(.bottom, 28)
                StudioEyebrow(text: "CREATOR INTELLIGENCE")
                Text("Explore a\nprofile.")
                    .font(.system(size: 37, weight: .black, design: .rounded))
                    .tracking(-1.5)
                    .foregroundColor(Theme.text)
                    .padding(.top, 9)
                Text("Posts, clips and story collections — organized into one clean view.")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.sub)
                    .lineSpacing(3)
                    .padding(.top, 7)
                    .padding(.bottom, 20)

                StudioPanel(padding: 12, radius: 21) {
                    HStack(spacing: 9) {
                        Image(systemName: "at")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(Theme.acid)
                            .frame(width: 38, height: 42)
                            .background(Theme.acid.opacity(0.09),
                                        in: RoundedRectangle(cornerRadius: 12))
                        TextField("Enter Instagram username", text: $field)
                            .foregroundColor(Theme.text)
                            .font(.system(size: 15, weight: .medium))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .onSubmit { load() }
                        Button { load() } label: {
                            Image(systemName: loading ? "hourglass" : "arrow.right")
                                .font(.system(size: 16, weight: .black))
                                .foregroundColor(.black)
                                .frame(width: 44, height: 42)
                                .background(Theme.acid,
                                            in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(PressStyle())
                        .disabled(loading)
                        .accessibilityLabel("Open profile")
                    }
                }

                if let info {
                    Spacer().frame(height: 22)
                    profileCard(info)
                    Spacer().frame(height: 16)
                    actionGrid(info)
                    if !info.isPrivate {
                        Spacer().frame(height: 18)
                        bulkSection(info)
                        Spacer().frame(height: 18)
                        Segments(values: GridTab.allCases, selected: $gridTab,
                                 labelOf: { $0.label }) { tab in
                            if tab == .reels { loadReelsIfNeeded() }
                        }
                        if selecting {
                            Spacer().frame(height: 12)
                            HStack(spacing: 10) {
                                Text("\(selectedPosts.count) selected")
                                    .labelStyle()
                                Spacer()
                                Button("Done") {
                                    selecting = false
                                    selectedPosts.removeAll()
                                }
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(Theme.red)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                                .buttonStyle(PressStyle())
                            }
                            .padding(.horizontal, 12)
                            .background { GlassBackground(radius: 18) }
                            Spacer().frame(height: 10)
                            RedButton(
                                label: working ? "Working…"
                                    : "Download selected (\(selectedPosts.count))",
                                icon: "arrow.down.circle.fill",
                                busy: working || selectedPosts.isEmpty) {
                                downloadSelected(info)
                            }
                        }
                        Spacer().frame(height: 12)
                        if grid.isEmpty && !loading {
                            Text("Nothing here").bodyStyle()
                                .frame(maxWidth: .infinity)
                                .padding(.top, 30)
                        } else {
                            LazyVGrid(
                                columns: Array(
                                    repeating: GridItem(.flexible(), spacing: 3),
                                    count: 3),
                                spacing: 3
                            ) {
                                ForEach(grid) { post in
                                    gridCell(post, info: info)
                                }
                            }
                        }
                        if gridTab == .posts && hasNext {
                            Spacer().frame(height: 14)
                            SoftButton(label: loading ? "Loading…" : "More",
                                       enabled: !loading) {
                                loadMore()
                            }
                        }
                    }
                } else if loading {
                    ProgressView()
                        .tint(Theme.red)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 18)
            .padding(.bottom, Theme.pageBottom)
        }
        .background { StudioBackdrop() }
        .onChange(of: state.pendingProfile) { pending in
            guard let pending, !pending.isEmpty else { return }
            state.pendingProfile = nil
            field = pending
            load()
        }
        .fullScreenCover(item: $preview) { request in
            PreviewView(request: request).id(request.id)
        }
        .fullScreenCover(item: $pager) { pager in
            PreviewPagerView(pager: pager).id(pager.id)
        }
    }

    // MARK: - Pieces

    private func profileCard(_ info: ProfileInfo) -> some View {
        StudioPanel(padding: 18, radius: 24) {
          VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Button { openPhoto(info) } label: {
                    RemoteImage(candidates: info.picCandidates, maxPixel: 600)
                        .frame(width: 84, height: 84)
                        .clipShape(Circle())
                        .overlay(
                            Circle().strokeBorder(
                                LinearGradient(
                                    colors: [Theme.red,
                                             Color(red: 1, green: 0.45, blue: 0.1)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing),
                                lineWidth: 3))
                        .contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("@\(info.username)").titleStyle()
                            .lineLimit(1)
                        if info.isVerified {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundColor(Theme.red)
                                .font(.system(size: 16))
                        }
                    }
                    if !info.fullName.isEmpty {
                        Text(info.fullName)
                            .font(.system(size: 17, design: .serif).italic())
                            .foregroundColor(Theme.sub)
                            .lineLimit(1)
                    }
                    if info.isPrivate {
                        Text("Private account").captionStyle()
                    }
                }
                Spacer()
            }
            Spacer().frame(height: 18)
            HStack(spacing: 0) {
                stat(max(info.posts, posts.count), "Posts")
                stat(info.followers, "Followers")
                stat(info.following, "Following")
            }
            if !info.bio.isEmpty {
                Spacer().frame(height: 14)
                Text(info.bio)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.text.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(fmtCount(value))
                .font(.system(size: 21, weight: .black, design: .rounded))
                .foregroundColor(Theme.text)
            Text(label)
                .font(.system(size: 14))
                .foregroundColor(Theme.sub)
        }
        .frame(maxWidth: .infinity)
    }

    private func actionGrid(_ info: ProfileInfo) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                SoftButton(label: "Profile pic", icon: "person.crop.rectangle",
                           enabled: !working) { openPhoto(info) }
                SoftButton(label: "Stories", icon: "circle",
                           enabled: !working && !info.isPrivate) {
                    openStories(info)
                }
            }
            HStack(spacing: 8) {
                SoftButton(label: "Highlights", icon: "star",
                           enabled: !working && !info.isPrivate) {
                    downloadHighlights(info)
                }
                SoftButton(label: "Bulk stories", icon: "square.stack.3d.up",
                           enabled: !working && !info.isPrivate) {
                    downloadBulkStories(info)
                }
            }
        }
    }

    private func bulkSection(_ info: ProfileInfo) -> some View {
        StudioPanel(padding: 16, radius: 22) {
          VStack(alignment: .leading, spacing: 0) {
            StudioEyebrow(text: "BATCH OPERATIONS")
            Text("Bulk download")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundColor(Theme.text)
                .padding(.top, 6)
            Spacer().frame(height: 12)
            Segments(values: BulkMode.allCases, selected: $mode,
                     labelOf: { $0.label })
            if !progress.isEmpty {
                Spacer().frame(height: 12)
                Text(progress).captionStyle()
            }
            Spacer().frame(height: 12)
            StudioActionButton(title: working ? "Preparing collection" : "Download collection",
                               symbol: "arrow.down.to.line", busy: working) {
                bulk(info)
            }
          }
        }
    }

    private func gridCell(_ post: GridPost, info: ProfileInfo) -> some View {
        let isSelected = selectedPosts.contains(post.shortcode)
        return Button {
            guard Date() > suppressTapUntil else { return }
            if selecting {
                hapticSelection()
                if isSelected { selectedPosts.remove(post.shortcode) }
                else { selectedPosts.insert(post.shortcode) }
            } else {
                openPost(post, info: info)
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { RemoteImage(post.thumbUrl, maxPixel: 500) }
                    .clipped()
                if selecting {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Theme.redDark
                                  : Color.black.opacity(0.45))
                            .overlay(Circle().strokeBorder(
                                Color.white.opacity(0.8), lineWidth: 1.2))
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                        }
                    }
                    .frame(width: 24, height: 24)
                    .padding(6)
                    .allowsHitTesting(false)
                }
                if post.isVideo || post.isCarousel {
                    Image(systemName: post.isCarousel
                          ? "square.stack.3d.up.fill" : "play.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.54), radius: 4)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(post.isClip ? "Reel" : (post.isCarousel ? "Carousel" : (post.isVideo ? "Video post" : "Photo post"))), @\(info.username)")
        .accessibilityHint("Opens media preview. Long press to select.")
        // Simultaneous: plain onLongPressGesture makes the Button
        // wait out the 0.45s recognizer before firing the tap.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                suppressTapUntil = Date().addingTimeInterval(0.6)
                hapticLight()
                selecting = true
                selectedPosts.insert(post.shortcode)
            })
    }

    // MARK: - Actions

    @State private var loadId = UUID()

    private func load() {
        guard let username = parseUsername(field) else {
            ToastCenter.shared.show("Enter a username")
            return
        }
        // Same account already open: re-searching only pressures
        // Instagram's rate limit and throws away the loaded grid.
        let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
            .lowercased()
        if let info, info.username.lowercased() == normalizedUsername {
            field = info.username
            return
        }
        guard !loading else { return }
        loading = true
        let request = UUID()
        loadId = request
        info = nil
        posts = []
        reels = nil
        gridTab = .posts
        Task {
            do {
                let loaded = try await state.engine.loadProfile(username)
                guard loadId == request else { return }
                info = loaded.info
                posts = loaded.posts
                cursor = loaded.cursor
                hasNext = loaded.hasNext
                ImageLoader.shared.prefetch(
                    loaded.posts.map { $0.thumbUrl }, maxPixel: 500)
                hapticSuccess()
            } catch {
                guard loadId == request else { return }
                ToastCenter.shared.show("Could not open @\(username)")
            }
            loading = false
        }
    }

    private func loadMore() {
        guard let info, hasNext, !loading else { return }
        loading = true
        let request = loadId
        Task {
            let next = await state.engine.nextPage(info, cursor: cursor)
            guard loadId == request else { return }
            posts = uniqueGridPosts(posts + next.posts)
            cursor = next.cursor
            hasNext = next.hasNext
            loading = false
            if gridTab == .reels { loadReelsIfNeeded() }
        }
    }

    private func loadReelsIfNeeded() {
        guard let info, reels == nil, !loading else { return }
        loading = true
        let request = loadId
        Task {
            let result = await state.engine.loadReels(info)
            guard loadId == request else { return }
            // Cache even an empty result: switching tabs must not repeat
            // the same username request over and over.
            reels = uniqueGridPosts(result)
            ImageLoader.shared.prefetch(
                (reels ?? []).map { $0.thumbUrl }, maxPixel: 500)
            loading = false
            // Reels proved by the tab fix any older Posts copies.
            let codes = Set((reels ?? []).map { $0.shortcode })
            let user = info.username
            Task.detached(priority: .utility) {
                reclassifyExisting(shortcodes: codes, to: .reels,
                                   username: user)
            }
        }
    }

    /// Tap = preview, instantly, swipeable across the whole
    /// current grid. Each page resolves only when shown.
    private func openPost(_ post: GridPost, info: ProfileInfo) {
        let currentGrid = grid
        let requests = currentGrid.map { makeRequest($0, info: info) }
        let start = currentGrid.firstIndex {
            $0.shortcode == post.shortcode
        } ?? 0
        pager = PreviewPager(requests: requests, startIndex: start)
    }

    private func makeRequest(_ post: GridPost,
                             info: ProfileInfo) -> PreviewRequest {
        let category = post.category
        if post.directComplete {
            return PreviewRequest(
                shortcode: post.shortcode,
                title: "@\(info.username)",
                posterUrl: post.thumbUrl,
                items: post.directItems.map {
                    $0.with(username: info.username,
                            shortcode: post.shortcode,
                            category: category,
                            thumbUrl: post.thumbUrl)
                },
                category: category)
        }
        let engine = state.engine
        return PreviewRequest(
            shortcode: post.shortcode,
            title: "@\(info.username)",
            posterUrl: post.thumbUrl,
            items: [],
            category: category,
            resolve: {
                guard let result = try? await engine.resolvePost(
                    post.shortcode, expectVideo: post.isVideo,
                    hint: category)
                else { return [] }
                return result.items.map {
                    $0.with(username: info.username,
                            shortcode: post.shortcode,
                            category: category,
                            thumbUrl: post.thumbUrl)
                }
            })
    }

    /// Long-press selection: download exactly the chosen posts.
    private func downloadSelected(_ info: ProfileInfo) {
        guard !working, !selectedPosts.isEmpty else { return }
        working = true
        let targets = (posts + (reels ?? [])).filter {
            selectedPosts.contains($0.shortcode)
        }
        var seen = Set<String>()
        let unique = targets.filter { seen.insert($0.shortcode).inserted }
        Task {
            var saved = 0
            for (index, post) in unique.enumerated() {
                progress = "\(index + 1) / \(unique.count)"
                var items = post.directComplete ? post.directItems : []
                if items.isEmpty {
                    if let result = try? await state.engine.resolvePost(
                        post.shortcode, expectVideo: post.isVideo,
                        hint: post.category) {
                        items = result.items
                    }
                }
                let tagged = items.map {
                    $0.with(username: info.username,
                            shortcode: post.shortcode,
                            category: post.category,
                            thumbUrl: post.thumbUrl)
                }
                guard !tagged.isEmpty else { continue }
                let jobs = await DownloadManager.shared.downloadAll(tagged) { _, i in
                    tagged.count == 1 ? post.shortcode
                        : "\(post.shortcode)_\(i + 1)"
                }
                saved += jobs.filter { $0.savedVerified }.count
            }
            progress = ""
            working = false
            selecting = false
            selectedPosts.removeAll()
            ToastCenter.shared.show(
                saved > 0 ? "Saved \(saved) to Library" : "Nothing saved")
            if saved > 0 { hapticSuccess() }
        }
    }

    private func openPhoto(_ info: ProfileInfo) {
        guard !working else { return }
        // Instant preview from the card picture; full-size loads in.
        let best = info.bestPic
        preview = PreviewRequest(
            title: "@\(info.username)",
            posterUrl: best,
            items: best.isEmpty ? [] : [
                MediaItem(kind: .picture, url: fullSizePic(best),
                          username: info.username, thumbUrl: best,
                          category: .posts),
            ])
    }

    private func openStories(_ info: ProfileInfo) {
        guard !working else { return }
        let engine = state.engine
        preview = PreviewRequest(
            title: "@\(info.username)",
            posterUrl: info.bestPic,
            items: [],
            category: .stories,
            resolve: { await engine.stories(info.username) })
    }

    private func downloadItems(_ items: [MediaItem], stemBase: String) async -> Int {
        guard !items.isEmpty else { return 0 }
        let jobs = await DownloadManager.shared.downloadAll(items) { _, i in
            items.count == 1 ? stemBase : "\(stemBase)_\(i + 1)"
        }
        return jobs.filter { $0.savedVerified }.count
    }

    private func downloadHighlights(_ info: ProfileInfo) {
        guard !working else { return }
        working = true
        Task {
            let ids = await state.engine.highlightIds(info.username)
            if ids.isEmpty {
                ToastCenter.shared.show("No highlights")
                working = false
                return
            }
            var saved = 0
            for (index, id) in ids.enumerated() {
                progress = "Highlight \(index + 1)/\(ids.count)"
                let items = await state.engine.highlight(
                    id, username: info.username)
                saved += await downloadItems(items, stemBase: "highlight_\(id)")
            }
            progress = ""
            working = false
            ToastCenter.shared.show(
                saved > 0 ? "Saved \(saved) to Library" : "Could not save.")
            if saved > 0 { hapticSuccess() }
        }
    }

    private func downloadBulkStories(_ info: ProfileInfo) {
        guard !working else { return }
        working = true
        Task {
            progress = "Stories…"
            var saved = await downloadItems(
                await state.engine.stories(info.username), stemBase: "story")
            let ids = await state.engine.highlightIds(info.username)
            for (index, id) in ids.enumerated() {
                progress = "Highlight \(index + 1)/\(ids.count)"
                let items = await state.engine.highlight(
                    id, username: info.username)
                saved += await downloadItems(items, stemBase: "highlight_\(id)")
            }
            progress = ""
            working = false
            ToastCenter.shared.show(
                saved > 0 ? "Saved \(saved) to Library" : "No stories")
            if saved > 0 { hapticSuccess() }
        }
    }

    private func bulk(_ info: ProfileInfo) {
        guard !working, !info.isPrivate else { return }
        working = true
        let bulkMode = mode
        Task {
            progress = "Collecting…"
            var all = uniqueGridPosts(posts)
            var nextCursor = cursor
            var more = hasNext
            while more {
                let next = await state.engine.nextPage(info, cursor: nextCursor)
                if next.posts.isEmpty { break }
                all = uniqueGridPosts(all + next.posts)
                nextCursor = next.cursor
                more = next.hasNext
                progress = "Collecting… \(all.count)"
            }
            if bulkMode != .pictures {
                let loadedReels: [GridPost]
                if let reels {
                    loadedReels = reels
                } else {
                    loadedReels = await state.engine.loadReels(info)
                    reels = loadedReels
                }
                // Merge by shortcode, reels copy upgrades the
                // timeline copy. The old filter dropped the
                // reels version, so bulk saved reels as posts.
                all = uniqueGridPosts(all + loadedReels)
                let codes = Set(loadedReels.map { $0.shortcode })
                let user = info.username
                Task.detached(priority: .utility) {
                    reclassifyExisting(shortcodes: codes, to: .reels,
                                       username: user)
                }
            }

            let targets = all.filter { bulkMode.acceptsPost($0) }
            var saved = 0
            for (index, post) in targets.enumerated() {
                if Store.shared.isDone(info.username, post.shortcode) { continue }
                progress = "\(index + 1) / \(targets.count)"
                var items = post.directItems.filter { bulkMode.accepts($0.kind) }
                var complete = items.count == post.directItems.count
                if items.isEmpty || post.isCarousel {
                    if let result = try? await state.engine.resolvePost(
                        post.shortcode,
                        expectVideo: post.isVideo && bulkMode == .videos,
                        hint: post.category) {
                        items = result.items.filter { bulkMode.accepts($0.kind) }
                        complete = result.items.count >= result.expected
                            && items.count == result.items.count
                    } else {
                        complete = false
                        items = []
                    }
                }
                let tagged = items.map {
                    $0.with(username: info.username,
                            shortcode: post.shortcode,
                            category: post.category,
                            thumbUrl: post.thumbUrl)
                }
                guard !tagged.isEmpty else { continue }
                let jobs = await DownloadManager.shared.downloadAll(tagged) { _, i in
                    tagged.count == 1 ? post.shortcode : "\(post.shortcode)_\(i + 1)"
                }
                let verified = jobs.filter { $0.savedVerified }.count
                if verified > 0 {
                    saved += verified
                }
                if complete && verified == jobs.count {
                    Store.shared.markDone(info.username, post.shortcode)
                }
            }
            progress = ""
            working = false
            ToastCenter.shared.show(
                saved > 0 ? "Saved \(saved) to Library" : "Nothing new")
            if saved > 0 { hapticSuccess() }
        }
    }
}
