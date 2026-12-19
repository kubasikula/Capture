import SwiftUI

enum LeftTab: String, CaseIterable, Identifiable {
    case library, lens, color, exposure, details
    var id: String { rawValue }
}

/// Left side: a tab bar switching between the library and the adjustment tools.
struct LeftPanel: View {
    @AppStorage("leftToolTab") private var tab: LeftTab = .exposure

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                tabButton(.library, icon: "folder", filled: "folder.fill", help: "Library: albums, folders and filters")
                tabButton(.lens, icon: "camera.aperture", filled: "camera.aperture", help: "Lens: lens correction, crop, rotation, keystone, grid")
                tabButton(.color, icon: "paintpalette", filled: "paintpalette.fill", help: "Color: white balance, color editor, color balance, black & white")
                tabButton(.exposure, icon: "sun.max", filled: "sun.max.fill", help: "Exposure: exposure, levels, curve, clarity, dehaze, vignetting")
                tabButton(.details, icon: "magnifyingglass", filled: "magnifyingglass", help: "Details: sharpening, noise, crop")
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(Color(white: 0.11))
            Divider()
            switch tab {
            case .library: LibraryPanel()
            case .lens: AdjustmentsPanel(page: .lens)
            case .color: AdjustmentsPanel(page: .color)
            case .exposure: AdjustmentsPanel(page: .exposure)
            case .details: AdjustmentsPanel(page: .details)
            }
        }
    }

    private func tabButton(_ t: LeftTab, icon: String, filled: String, help: String) -> some View {
        Button { tab = t } label: {
            Image(systemName: tab == t ? filled : icon)
                .font(.system(size: 14))
                .foregroundColor(tab == t ? .accentColor : .secondary)
                .frame(width: 34, height: 26)
                .background(tab == t ? Color(white: 0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct LibraryPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var meta = PhotoMetaStore.shared
    @State private var selectedFolder: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                PanelSection(title: "Albums", onReset: nil, accessory: AnyView(
                    Button { model.newAlbum(addingCurrent: false) } label: { Image(systemName: "plus") }
                        .buttonStyle(.plain).foregroundColor(.secondary).help("New album")
                )) {
                    if library.albums.isEmpty {
                        Text("No albums yet. Use + to create one, then add photos from the browser (right-click).")
                            .font(.caption).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(library.albums) { album in
                        row(icon: "rectangle.stack", title: album.name, count: album.paths.count,
                            selected: model.source == .album(album.id)) {
                            model.openAlbum(album)
                        }
                        .contextMenu {
                            Button("Rename…") { model.renameAlbum(album) }
                            Button("Add Current Photo") {
                                if let u = model.selected { library.add([u], to: album.id) }
                            }
                            .disabled(model.selected == nil)
                            Divider()
                            Button("Delete Album") { library.delete(album.id) }
                        }
                    }
                }

                PanelSection(title: "Folders", onReset: nil, accessory: AnyView(
                    HStack(spacing: 10) {
                        Button { model.addFolderToLibrary() } label: { Image(systemName: "plus") }
                            .help("Add a folder")
                        Button {
                            if let f = selectedFolder { library.removeFolder(f); selectedFolder = nil }
                        } label: { Image(systemName: "minus") }
                            .disabled(selectedFolder == nil)
                            .help("Remove the selected folder from the list (files stay on disk)")
                    }
                    .buttonStyle(.plain).foregroundColor(.secondary)
                )) {
                    ForEach(library.folders, id: \.self) { path in
                        let url = URL(fileURLWithPath: path, isDirectory: true)
                        row(icon: "folder", title: url.lastPathComponent, count: nil,
                            selected: model.source == .folder(url.standardizedFileURL) || model.folder?.standardizedFileURL.path == path) {
                            selectedFolder = path
                            model.setFolder(url, select: nil)
                        }
                        .help(path)
                    }
                }

                filters
            }
            .padding(10)
        }
        .background(Color(white: 0.14))
    }

    // MARK: - Filters

    private var filters: some View {
        PanelSection(title: "Filters", onReset: { model.filters = FilterState() }) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Search name or keyword", text: $model.filters.search)
                    .textFieldStyle(.plain)
                if !model.filters.search.isEmpty {
                    Button { model.filters.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                }
            }
            .padding(6)
            .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 6))

            FilterGroup(title: "Color Tag") {
                ForEach(ColorTag.allCases) { tag in
                    filterRow(selected: model.filters.colorTags.contains(tag),
                              count: model.sourceFiles.filter { meta.colorTag(for: $0) == tag }.count,
                              label: { HStack(spacing: 6) { ColorTagSwatch(tag: tag); Text(tag.name) } }) {
                        toggle(&model.filters.colorTags, tag)
                    }
                }
            }
            FilterGroup(title: "Rating") {
                ForEach((0...5).reversed(), id: \.self) { n in
                    filterRow(selected: model.filters.ratings.contains(n),
                              count: model.sourceFiles.filter { meta.rating(for: $0) == n }.count,
                              label: { Text(n == 0 ? "No rating" : String(repeating: "★", count: n)) }) {
                        toggle(&model.filters.ratings, n)
                    }
                }
            }
            FilterGroup(title: "Date", startExpanded: false) {
                let days = counts { url in model.facts[url]?.day.map { d in [d] } ?? [] }
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    filterRow(selected: model.filters.days.contains(day), count: days[day] ?? 0,
                              label: { Text(day) }) {
                        toggle(&model.filters.days, day)
                    }
                }
                if days.isEmpty { emptyNote }
            }
            FilterGroup(title: "Keywords", startExpanded: false) {
                let words = counts { url in
                    PhotoMetaStore.shared.meta(for: url).keywords + (model.facts[url]?.keywords ?? [])
                }
                ForEach(words.keys.sorted(), id: \.self) { w in
                    filterRow(selected: model.filters.keywords.contains(w), count: words[w] ?? 0,
                              label: { Text(w) }) {
                        toggle(&model.filters.keywords, w)
                    }
                }
                if words.isEmpty {
                    Text("No keywords. Add them to a photo in the Keywords box under the browser.")
                        .font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            FilterGroup(title: "ISO") {
                let isos = countsInt { url in model.facts[url]?.iso }
                ForEach(isos.keys.sorted(), id: \.self) { iso in
                    filterRow(selected: model.filters.isos.contains(iso), count: isos[iso] ?? 0,
                              label: { Text("\(iso)") }) {
                        toggle(&model.filters.isos, iso)
                    }
                }
                if isos.isEmpty { emptyNote }
            }
        }
    }

    private var emptyNote: some View {
        Text("Reading photo information…").font(.caption).foregroundColor(.secondary)
    }

    private func counts(_ values: (URL) -> [String]) -> [String: Int] {
        var d: [String: Int] = [:]
        for u in model.sourceFiles { for v in Set(values(u)) { d[v, default: 0] += 1 } }
        return d
    }

    private func countsInt(_ value: (URL) -> Int?) -> [Int: Int] {
        var d: [Int: Int] = [:]
        for u in model.sourceFiles { if let v = value(u) { d[v, default: 0] += 1 } }
        return d
    }

    private func toggle<T: Hashable>(_ set: inout Set<T>, _ v: T) {
        if set.contains(v) { set.remove(v) } else { set.insert(v) }
    }

    // MARK: - Rows

    private func row(icon: String, title: String, count: Int?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundColor(.secondary).frame(width: 16)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let c = count {
                    Text("\(c)").font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(selected ? Color(white: 0.27) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func filterRow<L: View>(selected: Bool, count: Int, @ViewBuilder label: () -> L,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .foregroundColor(selected ? .accentColor : .secondary)
                label()
                Spacer()
                Text("\(count)")
                    .font(.system(size: 11).monospacedDigit())
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(selected ? Color.accentColor.opacity(0.35) : Color(white: 0.22), in: Capsule())
            }
            .font(.system(size: 12))
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .opacity(count == 0 && !selected ? 0.5 : 1)
        }
        .buttonStyle(.plain)
    }
}

/// Collapsible group inside the Filters section.
struct FilterGroup<Content: View>: View {
    let title: String
    var startExpanded = true
    @ViewBuilder let content: () -> Content
    @State private var expanded: Bool?

    var body: some View {
        let open = expanded ?? startExpanded
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded = !open } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold)).frame(width: 10)
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 2) { content() }
                    .padding(.leading, 16)
            }
            Divider()
        }
    }
}
