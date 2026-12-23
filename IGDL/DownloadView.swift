import SwiftUI
import UIKit

/// Download tab, Dart layout (download_page.dart): title,
/// link field with Paste, clipboard banner, Get opens the
/// preview directly. No selection grid, no reports, no
/// technical words.
struct DownloadView: View {
    @ObservedObject private var state = AppState.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var field = ""
    @State private var busy = false
    @State private var clipboardLink: String?
    @State private var preview: PreviewRequest?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("IGDL").largeTitleStyle()
                Spacer().frame(height: 24)

                HStack(spacing: 8) {
                    TextField("Paste a link or @username", text: $field)
                        .font(.system(size: 16))
                        .foregroundColor(Theme.text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.go)
                        .onSubmit { get() }
                    SoftButton(label: "Paste", expand: false) { paste() }
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .background(Theme.fill)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard,
                                            style: .continuous))

                if let clipboardLink {
                    Spacer().frame(height: 10)
                    Button {
                        field = clipboardLink
                        self.clipboardLink = nil
                        get()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "link")
                                .font(.system(size: 18))
                                .foregroundColor(Theme.red)
                            Text("Open the link you copied").labelStyle()
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(Theme.sub)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .background(Theme.fill)
                        .clipShape(RoundedRectangle(
                            cornerRadius: Theme.radiusCard, style: .continuous))
                        .contentShape(RoundedRectangle(
                            cornerRadius: Theme.radiusCard, style: .continuous))
                    }
                    .buttonStyle(PressStyle())
                }

                Spacer().frame(height: 14)
                RedButton(label: busy ? "Loading…" : "Get",
                          icon: "arrow.down.circle.fill", busy: busy) {
                    get()
                }

                let active = downloads.jobs.filter { $0.isActive }
                if !active.isEmpty {
                    Spacer().frame(height: 28)
                    Text("Downloading").headStyle()
                    Spacer().frame(height: 10)
                    ForEach(active) { job in
                        HStack(spacing: 8) {
                            Text(job.title).labelStyle().lineLimit(1)
                            Spacer()
                            Text(job.progress >= 0
                                 ? "\(Int((job.progress * 100).rounded()))%" : "…")
                                .captionStyle()
                        }
                        Spacer().frame(height: 6)
                        ThinProgress(value: job.progress)
                        Spacer().frame(height: 14)
                    }
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 18)
            .padding(.bottom, Theme.pageBottom)
        }
        .background(Theme.bg)
        .onAppear { checkClipboard() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { checkClipboard() }
        }
        .fullScreenCover(item: $preview) { request in
            PreviewView(request: request).id(request.id)
        }
    }

    private func checkClipboard() {
        guard let text = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            text.contains("instagram.com"), text != field
        else {
            clipboardLink = nil
            return
        }
        clipboardLink = text
    }

    private func paste() {
        guard let text = UIPasteboard.general.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else {
            ToastCenter.shared.show("Clipboard is empty")
            return
        }
        field = text
        clipboardLink = nil
    }

    private func get() {
        let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        let link = classifyLink(text)
        switch link.kind {
        case .profile:
            state.openProfile(link.value)
            return
        case .unknown:
            ToastCenter.shared.show("Paste an Instagram link")
            return
        case .post, .story, .highlight:
            break
        }
        busy = true
        Task {
            let engine = state.engine
            var resolved: [MediaItem] = []
            switch link.kind {
            case .post:
                // URL form is only a hint. A clip shared as /p/
                // still lands in Reels because collectMedia
                // reads product_type; a /reel/ link resolved by
                // a metadata-less surface keeps the hint.
                let hint: MediaCategory = isReelUrl(text) ? .reels : .posts
                if let result = try? await engine.resolvePost(
                    link.value, expectVideo: hint == .reels, hint: hint) {
                    resolved = result.items
                }
            case .story:
                resolved = await engine.stories(link.value)
            case .highlight:
                resolved = await engine.highlight(link.value)
            case .profile, .unknown:
                break
            }
            busy = false
            if resolved.isEmpty {
                ToastCenter.shared.show("Could not get this. It may be private.")
                return
            }
            // A reel proved by metadata also fixes any older
            // copy sitting in Posts.
            let reelCodes = Set(resolved.filter { $0.category == .reels }
                .map { $0.shortcode }.filter { !$0.isEmpty })
            if !reelCodes.isEmpty {
                let user = resolved.first?.username ?? ""
                Task.detached(priority: .utility) {
                    reclassifyExisting(shortcodes: reelCodes, to: .reels,
                                       username: user)
                }
            }
            ImageLoader.shared.prefetch(
                resolved.map { $0.thumbUrl }, maxPixel: 500)
            hapticSuccess()
            preview = PreviewRequest(
                shortcode: link.kind == .post ? link.value : "",
                title: resolved.first?.username.isEmpty == false
                    ? "@\(resolved.first!.username)" : "",
                posterUrl: resolved.first?.thumbUrl ?? "",
                items: resolved,
                category: resolved.first?.category ?? .posts)
        }
    }
}
