import SwiftUI
import AppKit

final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSURL, NSImage>()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()

    /// Calls back on the main thread with the thumbnail, or nil if none could be made.
    func image(for url: URL, completion: @escaping (NSImage?) -> Void) {
        if let img = cache.object(forKey: url as NSURL) {
            completion(img)
            return
        }
        queue.addOperation {
            let img = ImageLoader.thumbnail(for: url)
            if let img = img { self.cache.setObject(img, forKey: url as NSURL) }
            DispatchQueue.main.async { completion(img) }
        }
    }
}

/// Photo browser column on the right.
struct FilmstripView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var ratings = PhotoMetaStore.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(sourceTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if let sel = model.selected, let i = model.files.firstIndex(of: sel) {
                    Text("\(i + 1) of \(model.files.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color(white: 0.13))
            if model.filters.isActive {
                HStack {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundColor(.accentColor)
                    Text("Filtered: \(model.files.count) of \(model.sourceFiles.count)")
                    Spacer()
                    Button("Clear") { model.filters = FilterState() }.buttonStyle(.plain).foregroundColor(.accentColor)
                }
                .font(.system(size: 11))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color(white: 0.16))
            }

            if model.files.isEmpty {
                Text(model.folder == nil ? "No folder open" : "No photos in this folder")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 10) {
                            ForEach(model.files, id: \.self) { url in
                                ThumbnailCell(url: url,
                                              selected: url == model.selected,
                                              rating: ratings.rating(for: url),
                                              colorTag: ratings.colorTag(for: url),
                                              onRate: { model.setRating($0, for: url) },
                                              onTag: { model.setColorTag($0, for: url) })
                                .id(url)
                                .onTapGesture { model.open(url) }
                                .contextMenu { cellMenu(url) }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: model.selected) { sel in
                        if let sel = sel {
                            withAnimation { proxy.scrollTo(sel, anchor: .center) }
                        }
                    }
                    // The list can be rebuilt (new ratings, filters, full screen, panels);
                    // keep the photo being edited in view instead of jumping to the top.
                    .onChange(of: model.files) { _ in
                        if let sel = model.selected {
                            DispatchQueue.main.async { proxy.scrollTo(sel, anchor: .center) }
                        }
                    }
                    .onAppear {
                        if let sel = model.selected {
                            DispatchQueue.main.async { proxy.scrollTo(sel, anchor: .center) }
                        }
                    }
                }
            }
            Divider()
            KeywordsBox()
        }
        .background(Color(white: 0.12))
    }

    private var sourceTitle: String {
        switch model.source {
        case .album(let id): return LibraryStore.shared.albums.first { $0.id == id }?.name ?? "Album"
        case .folder(let url): return url.lastPathComponent
        case .none: return "Browser"
        }
    }

    @ViewBuilder
    private func cellMenu(_ url: URL) -> some View {
        Menu("Rating") {
            ForEach(0...5, id: \.self) { n in
                Button(n == 0 ? "None" : String(repeating: "★", count: n)) { model.setRating(n, for: url) }
            }
        }
        Menu("Color Tag") {
            ForEach(ColorTag.allCases) { t in
                Button(t.name) { model.setColorTag(t, for: url) }
            }
        }
        Menu("Add to Album") {
            ForEach(LibraryStore.shared.albums) { album in
                Button(album.name) { LibraryStore.shared.add([url], to: album.id) }
            }
            Divider()
            Button("New Album…") {
                model.open(url)
                model.newAlbum(addingCurrent: true)
            }
        }
        if case .album(let id) = model.source {
            Button("Remove from This Album") {
                LibraryStore.shared.remove([url], from: id)
                if let album = LibraryStore.shared.albums.first(where: { $0.id == id }) { model.openAlbum(album) }
            }
        }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

/// Keywords of the selected photo, kept by Capture.
struct KeywordsBox: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var meta = PhotoMetaStore.shared
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("KEYWORDS").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
            if let url = model.selected {
                let words = meta.meta(for: url).keywords
                if !words.isEmpty {
                    FlowWords(words: words) { model.removeKeyword($0, for: url) }
                }
                TextField("Add keyword…", text: $text, onCommit: {
                    model.addKeyword(text, for: url)
                    text = ""
                })
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
            }
        }
        .padding(8)
    }
}

/// Keyword chips; click the x to remove.
struct FlowWords: View {
    let words: [String]
    let onRemove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(words, id: \.self) { w in
                HStack(spacing: 4) {
                    Text(w).lineLimit(1)
                    Button { onRemove(w) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .font(.system(size: 8, weight: .bold))
                }
                .font(.system(size: 11))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color(white: 0.24), in: Capsule())
            }
        }
    }
}

struct ThumbnailCell: View {
    let url: URL
    let selected: Bool
    let rating: Int
    let colorTag: ColorTag
    let onRate: (Int) -> Void
    let onTag: (ColorTag) -> Void
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Color(white: 0.16)
                if let image = image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else if failed {
                    Image(systemName: "photo").font(.system(size: 22)).foregroundColor(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 124)
            .overlay(alignment: .bottomTrailing) {
                if EditStore.hasEdits(for: url) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 8, weight: .bold))
                        .padding(3)
                        .background(Color.black.opacity(0.6), in: Circle())
                        .padding(4)
                }
            }
            HStack(spacing: 6) {
                ColorTagMenu(tag: colorTag, size: 10, onSet: onTag)
                StarRatingView(rating: rating, size: 10, onSet: onRate)
            }
            Text(url.lastPathComponent)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundColor(selected ? .primary : .secondary)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color(white: 0.24) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(selected ? Color(white: 0.6) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onAppear {
            guard image == nil else { return }
            ThumbnailCache.shared.image(for: url) { img in
                self.image = img
                self.failed = img == nil
            }
        }
    }
}
