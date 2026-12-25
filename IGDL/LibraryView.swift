import ImageIO
import AVFoundation
import SwiftUI
import UIKit

/// Local media collection with category filters, batch actions,
/// preview, share and Photos export. Scanning is asynchronous
/// and coalesced; legacy migration runs away from the UI thread.
struct LibraryView: View {
    var isActive: Bool
    @ObservedObject private var store = Store.shared
    @State private var files: [LibraryFile] = []
    @State private var filter: MediaCategory = .posts
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var preview: LibraryFile?
    @State private var showShare = false
    @State private var confirmDelete = false
    @State private var reloadTask: Task<Void, Never>?
    @State private var migrationStarted = false
    @State private var loadedOnce = false
    @State private var suppressTapUntil = Date.distantPast

    private var visible: [LibraryFile] {
        files.filter { $0.category == filter }
    }
    private var selectedFiles: [LibraryFile] {
        files.filter { selected.contains($0.id) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 7) {
                        StudioMark(compact: true)
                        StudioEyebrow(text: "YOUR COLLECTION")
                        Text("Downloads")
                            .font(.system(size: 31, weight: .black, design: .rounded))
                            .tracking(-1.2)
                            .foregroundColor(Theme.text)
                    }
                    Spacer()
                    if !files.isEmpty {
                        Button(selecting ? "Done" : "Select") {
                            selecting.toggle()
                            selected.removeAll()
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.red)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .buttonStyle(PressStyle())
                    }
                }
                Spacer().frame(height: 6)
                Text("\(files.count) · \(fmtBytes(files.reduce(0) { $0 + $1.size }))")
                    .bodyStyle()
                Spacer().frame(height: 16)
                Segments(values: MediaCategory.allCases, selected: $filter,
                         labelOf: { $0.label })

                if selecting && !selected.isEmpty {
                    Spacer().frame(height: 14)
                    HStack(spacing: 0) {
                        Text("\(selected.count) selected").labelStyle()
                        Spacer()
                        iconButton("square.and.arrow.up") { showShare = true }
                        iconButton("photo.on.rectangle") { saveSelected() }
                        iconButton("trash", danger: true) { confirmDelete = true }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background { GlassBackground(radius: 18) }
                }

                Spacer().frame(height: 16)
                if !loadedOnce {
                    ProgressView().tint(Theme.red)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else if visible.isEmpty {
                    EmptyState(icon: "rectangle.stack",
                               title: "Nothing here yet",
                               message: "Your downloads will show here.")
                } else {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: 8), count: 3),
                        spacing: 8
                    ) {
                        ForEach(visible) { file in
                            cell(file)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 18)
            .padding(.bottom, Theme.dockInset)
        }
        .background { StudioBackdrop() }
        .refreshable { await reloadNow() }
        .onAppear {
            reload()
            startMigrationIfNeeded()
        }
        .onChange(of: isActive) { active in
            if active { reload() }
        }
        .onChange(of: store.downloadsVersion) { _ in reload() }
        .fullScreenCover(item: $preview) { file in
            LocalPreviewPager(files: visible, startId: file.id)
                .id(file.id)
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: selectedFiles.map { $0.url })
        }
        .alert("Delete \(selected.count)?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { deleteSelected() }
        }
    }

    /// Dart selection-bar icon: size 20, padding 9 — 44 hit here.
    private func iconButton(_ name: String, danger: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 20))
                .foregroundColor(danger ? Theme.red : Theme.text)
                .padding(9)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private func cell(_ file: LibraryFile) -> some View {
        let isSelected = selected.contains(file.id)
        return Button {
            // The tap that ends a long press must not also open
            // the preview or toggle the selection back off.
            guard Date() > suppressTapUntil else { return }
            if selecting {
                hapticSelection()
                if isSelected { selected.remove(file.id) }
                else { selected.insert(file.id) }
            } else {
                preview = file
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .aspectRatio(0.8, contentMode: .fit)
                    .overlay { LocalThumb(file: file) }
                    .clipped()
                if file.isVideo {
                    // Dart glass play badge, centered.
                    Image(systemName: "play.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white)
                        .padding(10)
                        .background { GlassBackground(radius: 22,
                                                      shadow: false) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
                VStack {
                    Spacer()
                    HStack {
                        Tag(label: fmtBytes(file.size))
                        Spacer()
                    }
                }
                .padding(7)
                .allowsHitTesting(false)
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
                    .padding(8)
                    .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14,
                                           style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(file.isVideo ? "Video" : "Photo"), \(file.name), \(fmtBytes(file.size))")
        .accessibilityHint("Opens saved media. Long press to select.")
        // Simultaneous: plain onLongPressGesture makes the Button
        // wait out the 0.45s recognizer before firing the tap.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                suppressTapUntil = Date().addingTimeInterval(0.6)
                hapticLight()
                selecting = true
                selected.insert(file.id)
            })
    }

    /// Coalesced async reload: a burst of download completions
    /// becomes one scan, off the main thread.
    private func reload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            await reloadNow()
        }
    }

    private func reloadNow() async {
        files = await scanLibraryAsync()
        loadedOnce = true
    }

    private func startMigrationIfNeeded() {
        guard !migrationStarted else { return }
        migrationStarted = true
        let engine = AppState.shared.engine
        Task(priority: .utility) {
            let moved = await migrateLegacyLibrary(engine: engine)
            if moved > 0 {
                await reloadNow()
                ToastCenter.shared.show("Library sorted")
            }
        }
    }

    @State private var saving = false

    private func saveSelected() {
        guard !saving else { return }
        saving = true
        let chosen = selectedFiles
        Task {
            var ok = 0
            for file in chosen {
                if await DownloadManager.saveToPhotos(
                    file.url, isVideo: file.isVideo) {
                    ok += 1
                }
            }
            ToastCenter.shared.show(
                ok == chosen.count ? "Saved to Photos"
                    : "Saved \(ok) of \(chosen.count)")
            saving = false
        }
    }

    private func deleteSelected() {
        let chosen = selectedFiles
        selected.removeAll()
        selecting = false
        Store.shared.forgetDone(chosen.map {
            ($0.name as NSString).deletingPathExtension })
        Task.detached(priority: .userInitiated) {
            for file in chosen {
                try? FileManager.default.removeItem(at: file.url)
            }
            Store.shared.downloadsChanged()
        }
        ToastCenter.shared.show("Deleted")
    }
}

/// Local thumbnail: downsampled image, or a generated video
/// frame. Cached by path; generation runs off the main thread
/// and a cache hit paints on the first frame.
private struct LocalThumb: View {
    var file: LibraryFile
    @State private var image: UIImage?

    init(file: LibraryFile) {
        self.file = file
        _image = State(initialValue: Self.cache.object(
            forKey: Self.cacheKey(file)))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Theme.surface2
                    Image(systemName: file.isVideo
                          ? "play.rectangle.fill" : "photo")
                        .font(.system(size: 28))
                        .foregroundColor(Theme.sub)
                }
            }
        }
        .task(id: file.id) {
            if image == nil {
                image = await Self.load(file)
            }
        }
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 100 * 1024 * 1024
        return cache
    }()

    /// Path + mtime + size: a replaced file never shows a
    /// stale thumb.
    private static func cacheKey(_ file: LibraryFile) -> NSString {
        "\(file.id)|\(file.modified.timeIntervalSince1970)|\(file.size)"
            as NSString
    }

    private static func load(_ file: LibraryFile) async -> UIImage? {
        if let hit = cache.object(forKey: cacheKey(file)) { return hit }
        let loaded: UIImage? = await Task.detached(priority: .utility) {
            if file.isVideo {
                let asset = AVURLAsset(url: file.url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 500, height: 500)
                if let cg = try? await generator.image(
                    at: CMTime(seconds: 0.1, preferredTimescale: 600)).image {
                    return UIImage(cgImage: cg)
                }
                return nil
            }
            guard let data = try? Data(contentsOf: file.url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [kCGImageSourceCreateThumbnailFromImageAlways: true,
                     kCGImageSourceThumbnailMaxPixelSize: 500,
                     kCGImageSourceCreateThumbnailWithTransform: true]
                        as CFDictionary)
            else { return nil }
            return UIImage(cgImage: cg)
        }.value
        if let loaded {
            cache.setObject(loaded, forKey: cacheKey(file),
                            cost: Int(loaded.size.width * loaded.size.height * 4))
        }
        return loaded
    }
}
