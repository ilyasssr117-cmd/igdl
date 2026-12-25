import AVFoundation
import ImageIO
import SwiftUI
import UIKit

/// What a preview needs. Opens instantly with the poster; media
/// either arrives already resolved (direct grid items) or is
/// resolved in the background while the poster is on screen.
/// `category` is the tapped context (reels tab, story, post) so
/// cached items can be upgrade-retagged, never downgraded.
struct PreviewRequest: Identifiable {
    let id = UUID()
    var shortcode: String = ""
    var title: String = ""
    var posterUrl: String = ""
    var items: [MediaItem] = []
    var startIndex: Int = 0
    var category: MediaCategory = .posts
    var resolve: (() async -> [MediaItem])? = nil
}

/// Swipeable preview across a whole profile grid.
struct PreviewPager: Identifiable {
    let id = UUID()
    var requests: [PreviewRequest]
    var startIndex: Int
}

struct PreviewPagerView: View {
    var pager: PreviewPager
    @State private var index: Int

    init(pager: PreviewPager) {
        self.pager = pager
        _index = State(initialValue: pager.startIndex)
    }

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(pager.requests.enumerated()),
                    id: \.element.id) { pair in
                PreviewView(request: pair.element,
                            isCurrent: pair.offset == index)
                    .tag(pair.offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color.black)
        .ignoresSafeArea()
    }
}

/// Remote preview, Dart media_preview.dart: black, swipe pages,
/// top row inset 12 (round back 38 black 0.4 icon 20, spacing
/// 10, title 16 w600, count white70), bottom buttons inset 16,
/// bottom safe+16, RedButton + SoftButton spacing 8.
/// Video is a plain AVPlayerLayer — no AVKit chrome — so a tap
/// on the media toggles play/pause and can never swallow the
/// back button. Back keeps its 38 visual circle but its hit
/// target is 44.
struct PreviewView: View {
    var request: PreviewRequest
    var isCurrent: Bool = true
    @Environment(\.dismiss) private var dismiss
    @State private var items: [MediaItem]
    @State private var index: Int

    init(request: PreviewRequest, isCurrent: Bool = true) {
        self.request = request
        self.isCurrent = isCurrent
        // Normalize once before establishing the selected page. The old
        // index was clamped against the unfiltered count, so removing
        // duplicate CDN renditions could leave TabView pointing past the
        // final real page.
        let normalized = uniqueMediaItems(scopedToPost(
            request.items, shortcode: request.shortcode).map {
            $0.with(category: request.category)
        })
        _items = State(initialValue: normalized)
        _index = State(initialValue: min(
            max(0, request.startIndex), max(0, normalized.count - 1)))
    }
    @State private var loading = false
    @State private var downloading = false
    @State private var savedKeys: Set<String> = []


    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if items.isEmpty {
                RemoteImage(request.posterUrl, maxPixel: 1200,
                            contentMode: .fit)
                    .ignoresSafeArea()
                if loading {
                    ProgressView().tint(.white)
                }
            } else {
                TabView(selection: $index) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { pair in
                        MediaPage(item: pair.element,
                                  isCurrent: isCurrent && pair.offset == index)
                            .tag(pair.offset)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    RoundButton(icon: "chevron.left") { dismiss() }
                    Text(request.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer()
                    if items.count > 1 {
                        Text("\(index + 1)/\(items.count)")
                            .foregroundColor(.white.opacity(0.7))
                            .font(.system(size: 14))
                    }
                }
                .padding(.horizontal, 12)
                .background(Color.black.opacity(0.001))
                .contentShape(Rectangle())
                .onTapGesture {}
                Spacer()
                if !items.isEmpty {
                    VStack(alignment: .center, spacing: 8) {
                        RedButton(
                            label: downloading ? "Downloading…"
                                : (savedKeys.contains(
                                    items[min(index, items.count - 1)].key)
                                   ? "Saved" : "Download"),
                            icon: savedKeys.contains(
                                items[min(index, items.count - 1)].key)
                                ? "checkmark.circle.fill"
                                : "arrow.down.circle.fill",
                            busy: downloading
                        ) {
                            download([items[min(index, items.count - 1)]])
                        }
                        if items.count > 1 {
                            SoftButton(label: "Download all (\(items.count))",
                                       enabled: !downloading,
                                       expand: false) {
                                download(items)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .background(Color.black.opacity(0.001))
                    .contentShape(Rectangle())
                    .onTapGesture {}
                }
            }
        }
        .overlay { ToastView() }
        .task(id: request.id) {
            // Neighbour pages must not resolve (or play) early:
            // that pressure is what mixed previews up.
            guard isCurrent else { return }
            await load()
        }
        .onChange(of: isCurrent) { current in
            if current { Task { await load() } }
        }
    }

    private func load() async {
        guard isCurrent, !loading, items.isEmpty else { return }
        loading = true
        defer { loading = false }

        if !request.shortcode.isEmpty,
           let cached = ResolvedCache.shared.get(request.shortcode) {
            let normalized = uniqueMediaItems(scopedToPost(
                cached, shortcode: request.shortcode).map {
                $0.with(category: request.category)
            })
            if !normalized.isEmpty {
                items = normalized
                return
            }
        }

        guard let resolve = request.resolve else { return }
        let resolved = await resolve()
        guard !Task.isCancelled else { return }
        let tagged = uniqueMediaItems(scopedToPost(
            resolved, shortcode: request.shortcode).map {
            $0.with(category: request.category)
        })
        if !request.shortcode.isEmpty && !tagged.isEmpty {
            ResolvedCache.shared.set(request.shortcode, tagged)
        }
        items = tagged
        if items.isEmpty {
            ToastCenter.shared.show("Could not open this.")
            dismiss()
        }
    }

    private func download(_ selection: [MediaItem]) {
        guard !downloading, !selection.isEmpty else { return }
        downloading = true
        Task {
            let jobs = await DownloadManager.shared.downloadAll(selection) { item, i in
                let base = !item.shortcode.isEmpty
                    ? item.shortcode
                    : (!item.username.isEmpty ? item.username : "igdl")
                return selection.count > 1 ? "\(base)_\(i + 1)" : base
            }
            downloading = false
            for job in jobs where job.savedVerified {
                savedKeys.insert(job.item.key)
            }
            let saved = jobs.filter { $0.savedVerified }.count
            if saved == jobs.count && saved > 0 {
                ToastCenter.shared.show("Saved to Library")
                hapticSuccess()
            } else if saved > 0 {
                ToastCenter.shared.show("Saved \(saved) of \(jobs.count)")
            } else {
                ToastCenter.shared.show("Could not save. Try again.")
            }
        }
    }
}

/// 38 visual circle, black 0.4, icon 20 — 44 hit target.
private struct RoundButton: View {
    var icon: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 38, height: 38)
                .background(Color.black.opacity(0.4), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct MediaPage: View {
    var item: MediaItem
    var isCurrent: Bool

    var body: some View {
        if item.isVideo {
            VideoPage(urlString: item.url, posterUrl: item.thumbUrl,
                      isCurrent: isCurrent)
        } else {
            ZoomableImage(candidates: [item.url, item.thumbUrl]
                .filter { !$0.isEmpty }, maxScale: 4)
        }
    }
}

private struct ZoomableImage: View {
    var candidates: [String]
    var maxScale: CGFloat = 4
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .scaleEffect(scale)
                        .offset(offset)
                        .contentShape(Rectangle())
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    scale = min(max(lastScale * value, 1), maxScale)
                                    offset = clamped(offset, in: geometry.size)
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    offset = clamped(offset, in: geometry.size)
                                    lastOffset = offset
                                })
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { value in
                                    guard scale > 1 else { return }
                                    let proposed = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height)
                                    offset = clamped(proposed, in: geometry.size)
                                }
                                .onEnded { _ in lastOffset = offset })
                        .onTapGesture(count: 2) {
                            withAnimation(.easeOut(duration: 0.2)) {
                                scale = scale > 1 ? 1 : 2
                                lastScale = scale
                                if scale == 1 {
                                    offset = .zero
                                    lastOffset = .zero
                                } else {
                                    offset = clamped(offset, in: geometry.size)
                                    lastOffset = offset
                                }
                            }
                        }
                } else if failed {
                    VStack(spacing: 9) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 30, weight: .light))
                        Text("Image unavailable")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.62))
                } else {
                    VStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("Loading image")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.58))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: candidates.joined(separator: "|")) {
            image = nil
            failed = false
            scale = 1
            lastScale = 1
            offset = .zero
            lastOffset = .zero
            let loaded = await ImageLoader.shared.load(candidates, maxPixel: 2048)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
        .accessibilityLabel("Image preview. Pinch to zoom and drag to move.")
    }

    private func clamped(_ value: CGSize, in size: CGSize) -> CGSize {
        let horizontalLimit = max(0, size.width * (scale - 1) / 2)
        let verticalLimit = max(0, size.height * (scale - 1) / 2)
        return CGSize(
            width: min(max(value.width, -horizontalLimit), horizontalLimit),
            height: min(max(value.height, -verticalLimit), verticalLimit))
    }
}

// MARK: - Video (plain layer, Dart tap-to-toggle, looping)

/// AVPlayerLayer host. No AVKit controls, no tap interception
/// beyond the explicit toggle the parent installs.
private struct PlayerLayerView: UIViewRepresentable {
    var player: AVPlayer
    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }
    func updateUIView(_ view: PlayerUIView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
    }
}

private final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct VideoPage: View {
    var urlString: String
    var posterUrl: String
    var isCurrent: Bool
    @State private var player: AVPlayer?
    @State private var ready = false
    @State private var playing = false
    @State private var failed = false
    @State private var attempt = 0
    @State private var currentNow = false

    var body: some View {
        ZStack {
            Color.black
            if !posterUrl.isEmpty && !ready {
                RemoteImage(posterUrl, maxPixel: 1200, contentMode: .fit)
            }
            if let player {
                PlayerLayerView(player: player)
                    .opacity(ready ? 1 : 0)
            }
            if failed {
                Button("Retry") { attempt += 1 }
                    .foregroundColor(.white)
                    .frame(minWidth: 88, minHeight: 44)
                    .background(Theme.redDark, in: Capsule())
            } else if !ready {
                ProgressView().tint(.white)
            } else if !playing {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.white)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard let player, ready else { return }
            if playing { player.pause() } else { player.play() }
            playing.toggle()
        }
        .onAppear { currentNow = isCurrent }
        .task(id: "\(urlString)#\(attempt)") {
            failed = false
            ready = false
            guard let url = URL(string: urlString) else {
                failed = true
                return
            }
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": ImageLoader.cdnHeaders,
            ])
            let item = AVPlayerItem(asset: asset)
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.actionAtItemEnd = .none
            player = newPlayer
            let loop = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item,
                queue: .main) { _ in
                newPlayer.seek(to: .zero)
                newPlayer.play()
            }
            for _ in 0..<100 {
                if item.status == .readyToPlay || item.status == .failed {
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if Task.isCancelled {
                NotificationCenter.default.removeObserver(loop)
                return
            }
            ready = item.status == .readyToPlay
            failed = !ready
            if ready && currentNow {
                newPlayer.play()
                playing = true
            }
            // Keep the observer alive for the page's lifetime;
            // removed when the task is cancelled on disappear.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            NotificationCenter.default.removeObserver(loop)
        }
        .onChange(of: isCurrent) { current in
            currentNow = current
            guard let player, ready else { return }
            if current {
                player.play()
                playing = true
            } else {
                player.pause()
                playing = false
            }
        }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            ready = false
            playing = false
        }
    }
}

/// Resolved media per post, so reopening a preview is instant.
final class ResolvedCache {
    static let shared = ResolvedCache()
    private var store: [String: [MediaItem]] = [:]
    private var accessOrder: [String] = []
    private let lock = NSLock()
    private let capacity = 240

    func get(_ shortcode: String) -> [MediaItem]? {
        lock.lock(); defer { lock.unlock() }
        guard let items = store[shortcode] else { return nil }
        accessOrder.removeAll { $0 == shortcode }
        accessOrder.append(shortcode)
        return items
    }

    func set(_ shortcode: String, _ items: [MediaItem]) {
        lock.lock(); defer { lock.unlock() }
        // Replace, never merge: merging accumulated stale foreign
        // items from earlier resolves into every later preview.
        store[shortcode] = uniqueMediaItems(
            scopedToPost(items, shortcode: shortcode))
        accessOrder.removeAll { $0 == shortcode }
        accessOrder.append(shortcode)
        while store.count > capacity, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            store.removeValue(forKey: oldest)
        }
    }
}

// MARK: - Local library preview (Dart preview_page.dart)

/// Tap media toggles controls. Top safe+10, inset 16: glass
/// icon buttons (radius 20, padding 9, icon 19, 44 hit),
/// spacing 12, filename 15 w600, detail 12 white 0.65,
/// spacing 10 between share/save. Video glass scrubber
/// radius 24, padding 14/10, bottom safe+18: play 24,
/// spacing 10, times 12, red slider. Image zoom max 5,
/// decoded off the main thread.
/// Swipe between downloaded files in the current Library filter.
struct LocalPreviewPager: View {
    var files: [LibraryFile]
    var startId: String
    @State private var index: Int

    init(files: [LibraryFile], startId: String) {
        self.files = files
        self.startId = startId
        _index = State(initialValue:
            files.firstIndex { $0.id == startId } ?? 0)
    }

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(files.enumerated()), id: \.element.id) { pair in
                LocalPreviewView(file: pair.element,
                                 isCurrent: pair.offset == index)
                    .tag(pair.offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color.black)
        .ignoresSafeArea()
    }
}

struct LocalPreviewView: View {
    var file: LibraryFile
    var isCurrent: Bool = true
    @Environment(\.dismiss) private var dismiss
    @State private var showShare = false
    @State private var showControls = true
    @State private var player: AVPlayer?
    @State private var playing = false
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var scrubbing = false
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                if file.isVideo {
                    if let player {
                        PlayerLayerView(player: player)
                    } else {
                        ProgressView().tint(Theme.red)
                    }
                } else if let image {
                    ZoomableLocalImage(image: image)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(Theme.normal) { showControls.toggle() }
            }

            if showControls {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        glassIcon("chevron.left") { dismiss() }
                        Spacer().frame(width: 12)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(file.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("\(file.username.isEmpty ? file.category.rawValue : file.username) · \(fmtBytes(file.size))")
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                        Spacer()
                        glassIcon("square.and.arrow.up") { showShare = true }
                        Spacer().frame(width: 10)
                        glassIcon("photo.on.rectangle") { saveToPhotos() }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    Spacer()
                    if file.isVideo {
                        scrubber
                            .padding(.horizontal, 16)
                            .padding(.bottom, 18)
                    }
                }
                .transition(.opacity)
            }
        }
        .overlay { ToastView() }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: [file.url])
        }
        .task(id: file.id) {
            if file.isVideo {
                let newPlayer = AVPlayer(url: file.url)
                player = newPlayer
                if isCurrent {
                    newPlayer.play()
                    playing = true
                }
                while !Task.isCancelled {
                    if let item = newPlayer.currentItem {
                        let d = item.duration.seconds
                        if d.isFinite && d > 0 { duration = d }
                        if !scrubbing {
                            position = newPlayer.currentTime().seconds
                        }
                        playing = newPlayer.rate > 0
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            } else {
                image = await Self.loadImage(file.url)
            }
        }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
        }
    }

    private var scrubber: some View {
        HStack(spacing: 10) {
            Button {
                guard let player else { return }
                if playing { player.pause() } else { player.play() }
                playing.toggle()
                hapticLight()
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 24))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            Text(fmtTime(position))
                .font(.system(size: 12)).foregroundColor(.white)
            GeometryReader { geo in
                let fraction = duration > 0
                    ? min(max(position / duration, 0), 1) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                        .frame(height: 3)
                    Capsule().fill(Theme.red)
                        .frame(width: geo.size.width * fraction, height: 3)
                    Circle().fill(.white)
                        .frame(width: 12, height: 12)
                        .offset(x: geo.size.width * fraction - 6)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, let player else { return }
                        scrubbing = true
                        let f = min(max(value.location.x
                                        / geo.size.width, 0), 1)
                        position = f * duration
                        player.seek(to: CMTime(seconds: position,
                                               preferredTimescale: 600))
                    }
                    .onEnded { _ in scrubbing = false })
            }
            .frame(height: 44)
            Text(fmtTime(duration))
                .font(.system(size: 12)).foregroundColor(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background { GlassBackground(radius: 24) }
    }

    private func glassIcon(_ icon: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background { GlassBackground(radius: 20) }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private func fmtTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    @State private var saving = false

    private func saveToPhotos() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            let ok = await DownloadManager.saveToPhotos(
                file.url, isVideo: file.isVideo)
            ToastCenter.shared.show(ok ? "Saved to Photos" : "Could not save.")
        }
    }

    /// Downsampled decode off the main thread — the old
    /// UIImage(contentsOfFile:) in body froze the tap that
    /// opened the preview.
    private static func loadImage(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [kCGImageSourceCreateThumbnailFromImageAlways: true,
                     kCGImageSourceThumbnailMaxPixelSize: 2048,
                     kCGImageSourceCreateThumbnailWithTransform: true]
                        as CFDictionary)
            else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }
}

private struct ZoomableLocalImage: View {
    var image: UIImage
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value, 1), 5)
                    }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= 1 { offset = .zero; lastOffset = .zero }
                    })
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard scale > 1 else { return }
                        offset = CGSize(
                            width: lastOffset.width + value.translation.width,
                            height: lastOffset.height + value.translation.height)
                    }
                    .onEnded { _ in lastOffset = offset })
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController,
                                context: Context) {}
}
