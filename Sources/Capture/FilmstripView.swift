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
    @ObservedObject private var ratings = RatingStore.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.folder?.lastPathComponent ?? "Browser")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if let sel = model.selected, let i = model.files.firstIndex(of: sel) {
                    Text("\(i + 1)/\(model.files.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color(white: 0.13))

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
                                              rating: ratings.rating(for: url)) { n in
                                    model.setRating(n, for: url)
                                }
                                .id(url)
                                .onTapGesture { model.open(url) }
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
                }
            }
        }
        .background(Color(white: 0.12))
    }
}

struct ThumbnailCell: View {
    let url: URL
    let selected: Bool
    let rating: Int
    let onRate: (Int) -> Void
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
            StarRatingView(rating: rating, size: 10, onSet: onRate)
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
