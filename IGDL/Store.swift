import Combine
import Foundation

/// Persistent state: settings, bulk done-state, library scanning,
/// and the shared downloads-changed signal.
///
/// Library freshness is structural, not remembered: every completed
/// download bumps `downloadsVersion`, Library observes it and also
/// reloads on every appear. A stale list cannot survive either.
final class Store: ObservableObject {
    static let shared = Store()

    @Published var saveToPhotos: Bool {
        didSet { defaults.set(saveToPhotos, forKey: "saveToPhotos") }
    }
    @Published var dark: Bool {
        didSet { defaults.set(dark, forKey: "dark") }
    }
    @Published var glass: Bool {
        didSet { defaults.set(glass, forKey: "glass") }
    }
    /// Bumped after every completed (and verified) download/delete.
    @Published private(set) var downloadsVersion: Int = 0

    private let defaults = UserDefaults.standard
    private var done: [String: Set<String>] = [:]

    private init() {
        // Downloads stay in the app unless the user turns this on.
        saveToPhotos = defaults.bool(forKey: "saveToPhotos")
        dark = defaults.object(forKey: "dark") as? Bool ?? true
        glass = defaults.object(forKey: "glass") as? Bool ?? true
        if let data = defaults.data(forKey: "bulkDone2"),
           let decoded = try? JSONDecoder().decode(
               [String: [String]].self, from: data) {
            done = decoded.mapValues { Set($0) }
        }
    }

    func downloadsChanged() {
        if Thread.isMainThread {
            downloadsVersion += 1
        } else {
            DispatchQueue.main.async { self.downloadsVersion += 1 }
        }
    }

    // MARK: - Bulk resume state

    func isDone(_ username: String, _ shortcode: String) -> Bool {
        done[username.lowercased()]?.contains(shortcode) ?? false
    }

    private var doneSaveTask: Task<Void, Never>?

    func markDone(_ username: String, _ shortcode: String) {
        done[username.lowercased(), default: []].insert(shortcode)
        scheduleDoneSave()
    }

    /// Deleted files must be downloadable again.
    func forgetDone(_ stems: [String]) {
        let codes = Set(stems + stems.map {
            $0.replacingOccurrences(of: "_\\d+$", with: "", options: .regularExpression) })
        done = done.mapValues { $0.subtracting(codes) }
        scheduleDoneSave()
    }

    func clearDone() {
        done = [:]
        scheduleDoneSave()
    }

    private func scheduleDoneSave() {
        // Debounced: encoding the whole dict per post in a bulk
        // loop is main-thread work that grows with history.
        doneSaveTask?.cancel()
        doneSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled else { return }
            let snapshot = self.done.mapValues { Array($0) }
            let data = await Task.detached(priority: .utility) {
                try? JSONEncoder().encode(snapshot)
            }.value
            if let data { self.defaults.set(data, forKey: "bulkDone2") }
        }
    }
}

// MARK: - Library on disk

/// Documents/IGDL/<category>/<username>/...
func libraryRoot() -> URL {
    let docs = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask)[0]
    let root = docs.appendingPathComponent("IGDL", isDirectory: true)
    try? FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: true)
    return root
}

/// Path components of `url` relative to the library root.
/// The enumerator returns /private/var/... while libraryRoot()
/// is /var/... (symlink), so a plain prefix strip fails and
/// every file parsed as username "private", category Posts —
/// reels included. Resolve symlinks on both sides, and fall
/// back to the last IGDL component.
func libraryRelativeParts(_ url: URL) -> [String] {
    let rootParts = libraryRoot().resolvingSymlinksInPath().pathComponents
    let parts = url.resolvingSymlinksInPath().pathComponents
    if parts.count > rootParts.count,
       Array(parts.prefix(rootParts.count)) == rootParts {
        return Array(parts.dropFirst(rootParts.count))
    }
    if let i = parts.lastIndex(of: "IGDL"), i + 1 < parts.count {
        return Array(parts.dropFirst(i + 1))
    }
    return [url.lastPathComponent]
}

struct LibraryFile: Identifiable {
    var url: URL
    var modified: Date
    var size: Int
    var category: MediaCategory
    var username: String

    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var isVideo: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")
    }
}

private let mediaExtensions: Set<String> = [
    "jpg", "jpeg", "png", "webp", "mp4", "mov",
]

/// Recursive scan of the whole library. Category comes from the
/// first folder under IGDL/; legacy flat username folders (from
/// the Flutter version) count as Posts so old downloads still show.
func scanLibrary() -> [LibraryFile] {
    let root = libraryRoot()
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(
        at: root,
        includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles])
    else { return [] }

    var files: [LibraryFile] = []
    for case let url as URL in enumerator {
        let ext = url.pathExtension.lowercased()
        if ext == "part" || !mediaExtensions.contains(ext) { continue }
        let values = try? url.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0
        if size == 0 { continue }

        let parts = libraryRelativeParts(url)
        var category = MediaCategory.posts
        var username = ""
        if let first = parts.first,
           let parsed = MediaCategory(rawValue: first) {
            category = parsed
            if parts.count > 2 { username = parts[1] }
        } else if parts.count > 1 {
            username = parts[0]
        }
        files.append(LibraryFile(
            url: url,
            modified: values?.contentModificationDate ?? .distantPast,
            size: size,
            category: category,
            username: username))
    }
    // Self-heal: pictures bulk once filed under Reels move back
    // to Posts. A picture is never a reel.
    for i in files.indices
    where files[i].category == .reels && !files[i].isVideo {
        if let moved = moveLibraryFile(files[i], to: .posts,
                                       username: files[i].username) {
            files[i].url = moved
            files[i].category = .posts
        }
    }
    files.sort { $0.modified > $1.modified }
    return files
}

/// A download only counts as saved when the final file exists on
/// disk with size > 0. Checked before any "Saved" is shown.
func verifiedOnDisk(_ url: URL) -> Bool {
    let values = try? url.resourceValues(forKeys: [.fileSizeKey])
    return (values?.fileSize ?? 0) > 0
}

// MARK: - Library index + legacy migration
//
// Folder name is the category Library shows. The index is the
// audit trail: why each file sits in its folder (shortcode,
// product_type, source), so classification never has to be
// guessed from kind/extension again. It lives at
// IGDL/.igdl-index.json; scanLibrary skips hidden/non-media
// files, so it never appears in the grid.

private let indexQueue = DispatchQueue(label: "igdl.index", qos: .utility)

private func indexURL() -> URL {
    libraryRoot().appendingPathComponent(".igdl-index.json")
}

private func readIndex() -> [String: [String: String]] {
    guard let data = try? Data(contentsOf: indexURL()),
          let decoded = try? JSONSerialization.jsonObject(with: data)
            as? [String: [String: String]]
    else { return [:] }
    return decoded
}

private func writeIndex(_ index: [String: [String: String]]) {
    guard let data = try? JSONSerialization.data(
        withJSONObject: index, options: [.sortedKeys]) else { return }
    try? data.write(to: indexURL(), options: .atomic)
}

func recordInIndex(file: URL, item: MediaItem, source: String) {
    let relative = libraryRelativeParts(file).joined(separator: "/")
    indexQueue.async {
    var index = readIndex()
    index[relative] = [
        "category": item.category.rawValue,
        "shortcode": item.shortcode,
        "username": item.username,
        "productType": item.productType,
        "source": source,
    ]
    writeIndex(index)
    }
}

private func recordMovedInIndex(file: URL, category: MediaCategory,
                                shortcode: String, username: String) {
    recordInIndex(
        file: file,
        item: MediaItem(kind: .video, url: "", shortcode: shortcode,
                        username: username, category: category),
        source: "migration")
}

/// Move `file` into IGDL/<category>/<username>/, keeping its
/// name. On a name collision with an identical-size file the
/// duplicate is dropped; otherwise a _2/_3 suffix is added.
/// Returns the final URL, or nil when nothing moved.
@discardableResult
func moveLibraryFile(_ file: LibraryFile, to category: MediaCategory,
                     username: String) -> URL? {
    let fm = FileManager.default
    let safeUser = username.isEmpty ? "posts" : username
    let dir = libraryRoot()
        .appendingPathComponent(category.rawValue, isDirectory: true)
        .appendingPathComponent(safeUser, isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var target = dir.appendingPathComponent(file.name)
    if target.path == file.url.path { return nil }
    if verifiedOnDisk(target) {
        let existing = (try? target.resourceValues(
            forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if existing == file.size,
           fm.contentsEqual(atPath: file.url.path, andPath: target.path) {
            try? fm.removeItem(at: file.url)
            return target
        }
        let stem = (file.name as NSString).deletingPathExtension
        let ext = (file.name as NSString).pathExtension
        var n = 2
        while verifiedOnDisk(target) {
            target = dir.appendingPathComponent("\(stem)_\(n).\(ext)")
            n += 1
        }
    }
    do {
        try fm.moveItem(at: file.url, to: target)
        return target
    } catch {
        return nil
    }
}

/// Opportunistic correction: shortcodes just proved to be reels
/// (reels tab / resolved product_type) move any existing Posts
/// copy into Reels instead of leaving a misclassified duplicate.
func reclassifyExisting(shortcodes: Set<String>, to category: MediaCategory,
                        username: String) {
    guard !shortcodes.isEmpty else { return }
    var moved = 0
    for file in scanLibrary() where file.category.rank < category.rank {
        let stem = (file.name as NSString).deletingPathExtension
        let base = stem.replacingOccurrences(
            of: "_\\d+$", with: "", options: .regularExpression)
        guard shortcodes.contains(base) || shortcodes.contains(stem)
        else { continue }
        let user = file.username.isEmpty ? username : file.username
        if let target = moveLibraryFile(file, to: category, username: user) {
            recordMovedInIndex(file: target, category: category,
                               shortcode: base, username: user)
            moved += 1
        }
    }
    if moved > 0 { Store.shared.downloadsChanged() }
}

/// One pass over files downloaded before classification was
/// metadata-driven. What can be proved is moved; what cannot
/// stays in Posts — a post video is never guessed into Reels.
///
/// - story / highlight filename markers and the Flutter-era
///   highlights/ folder -> Stories (no network).
/// - Legacy flat username folders -> posts/<username>/.
/// - Posts videos whose filename stem is a shortcode are
///   re-resolved once; product_type clips/igtv -> Reels,
///   anything else confirmed stays Posts and is remembered in
///   `legacyChecked` so it is never re-asked. Failures retry on
///   a later launch, at most 3 attempts per shortcode.
/// - Username-stem and igdl-stem files carry no shortcode and
///   no marker: unrecoverable from disk, left where they are.
func migrateLegacyLibrary(engine: Engine) async -> Int {
    var moved = 0
    let defaults = UserDefaults.standard
    var checked = Set(defaults.stringArray(forKey: "legacyChecked2") ?? [])
    var attempts = defaults.dictionary(forKey: "legacyAttempts2")
        as? [String: Int] ?? [:]

    // Marker + legacy-flat pass (offline, instant).
    for file in scanLibrary() {
        let stem = (file.name as NSString).deletingPathExtension
        let isStoryMarker = stem == "story"
            || stem.range(of: "^story_\\d+$", options: .regularExpression) != nil
            || stem.range(of: "^highlight_\\d+(_\\d+)?$",
                          options: .regularExpression) != nil
            || file.username == "highlights"
        if isStoryMarker && file.category != .stories {
            let user = file.username == "highlights" ? "posts" : file.username
            if let target = moveLibraryFile(file, to: .stories, username: user) {
                recordMovedInIndex(file: target, category: .stories,
                                   shortcode: "", username: user)
                moved += 1
            }
            continue
        }
        // Legacy flat folder: first component was a username, not
        // a category. Normalise into posts/<username>/.
        let first = libraryRelativeParts(file.url).first ?? ""
        if MediaCategory(rawValue: first) == nil && !file.username.isEmpty {
            if let target = moveLibraryFile(file, to: .posts,
                                            username: file.username) {
                recordMovedInIndex(file: target, category: .posts,
                                   shortcode: "", username: file.username)
                moved += 1
            }
        }
    }

    // Shortcode re-resolve pass for Posts videos.
    var groups: [String: [LibraryFile]] = [:]
    for file in scanLibrary() where file.category == .posts && file.isVideo {
        let stem = (file.name as NSString).deletingPathExtension
        let base = stem.replacingOccurrences(
            of: "_\\d+$", with: "", options: .regularExpression)
        guard base != file.username, base != "igdl",
              base.range(of: "^[A-Za-z0-9_-]{5,}$",
                         options: .regularExpression) != nil,
              validShortcode(base),
              !checked.contains(base), (attempts[base] ?? 0) < 3
        else { continue }
        groups[base, default: []].append(file)
    }
    for (code, files) in groups {
        let result = try? await engine.resolvePost(code, hint: .posts)
        let items = result?.items ?? []
        if items.isEmpty {
            attempts[code, default: 0] += 1
            continue
        }
        // Only remember an answer the metadata actually proved.
        let proved = items.allSatisfy {
            !$0.isVideo || $0.category != .posts || !$0.productType.isEmpty }
        if proved { checked.insert(code) } else { attempts[code, default: 0] += 1 }
        if items.contains(where: { $0.category == .reels }) {
            for file in files {
                if let target = moveLibraryFile(file, to: .reels,
                                                username: file.username) {
                    recordMovedInIndex(file: target, category: .reels,
                                       shortcode: code,
                                       username: file.username)
                    moved += 1
                }
            }
        }
        // Be gentle: one resolve at a time, small gap between.
        try? await Task.sleep(nanoseconds: 300_000_000)
    }
    defaults.set(Array(checked), forKey: "legacyChecked2")
    defaults.set(attempts, forKey: "legacyAttempts2")
    if moved > 0 { Store.shared.downloadsChanged() }
    return moved
}

/// Library scan off the main thread: file enumeration must never
/// block a tap.
func scanLibraryAsync() async -> [LibraryFile] {
    await Task.detached(priority: .userInitiated) { scanLibrary() }.value
}
