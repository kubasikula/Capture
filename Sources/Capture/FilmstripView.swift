import SwiftUI
import AppKit

final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSURL, NSImage>()
    private let queue = DispatchQueue(label: "capture.thumbs", qos: .utility, attributes: .concurrent)

    func image(for url: URL, completion: @escaping (NSImage?) -> Void) {
        if let img = cache.object(forKey: url as NSURL) {
            completion(img)
            return
        }
        queue.async {
            let img = ImageLoader.thumbnail(for: url)
            if let img = img { self.cache.setObject(img, forKey: url as NSURL) }
            DispatchQueue.main.async { completion(img) }
        }
    }
}

struct FilmstripView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.files.isEmpty {
            HStack {
                Text(model.folder == nil ? "No folder open" : "No photos in this folder")
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.12))
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 6) {
                        ForEach(model.files, id: \.self) { url in
                            ThumbnailCell(url: url, selected: url == model.selected)
                                .id(url)
                                .onTapGesture { model.open(url) }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .onChange(of: model.selected) { sel in
                    if let sel = sel {
                        withAnimation { proxy.scrollTo(sel, anchor: .center) }
                    }
                }
            }
            .background(Color(white: 0.12))
        }
    }
}

struct ThumbnailCell: View {
    let url: URL
    let selected: Bool
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Color(white: 0.18)
                if let image = image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 104, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .overlay(alignment: .topTrailing) {
                if EditStore.hasEdits(for: url) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 8, weight: .bold))
                        .padding(3)
                        .background(Color.black.opacity(0.6), in: Circle())
                        .padding(3)
                }
            }
            Text(url.lastPathComponent)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundColor(selected ? .primary : .secondary)
                .frame(width: 104)
        }
        .onAppear {
            ThumbnailCache.shared.image(for: url) { self.image = $0 }
        }
    }
}
