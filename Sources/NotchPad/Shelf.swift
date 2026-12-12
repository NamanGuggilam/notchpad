import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Files kept in the notch until you take them out. The shelf holds references: the files stay where they are.
/// Pictures that arrived as data (no file of their own) are kept in the shelf's own folder and deleted with their tile.
final class ShelfStore: NSObject, ObservableObject, NSSharingServicePickerDelegate {
    static let shared = ShelfStore(key: "shelf")

    @Published private(set) var items: [URL]
    private let key: String?

    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("NotchPad/Shelf", isDirectory: true)
    }()

    /// `key` nil: nothing is read or saved (snapshots and checks).
    init(key: String?, items: [URL] = []) {
        self.key = key
        let saved = key.flatMap { UserDefaults.standard.stringArray(forKey: $0) }?.map { URL(fileURLWithPath: $0) } ?? items
        self.items = saved.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// New files go to the end; one already on the shelf is not added twice.
    static func merged(_ old: [URL], adding new: [URL]) -> [URL] {
        var seen = Set(old.map(\.standardizedFileURL.path))
        return old + new.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    func add(_ urls: [URL]) {
        items = Self.merged(items, adding: urls.map(adopt))
        save()
    }

    func remove(_ urls: Set<URL>) {
        for u in urls where u.path.hasPrefix(Self.folder.path) { try? FileManager.default.removeItem(at: u) }
        items.removeAll { urls.contains($0) }
        save()
    }

    /// Drops any file that has since been moved or deleted.
    func refresh() {
        let live = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if live.count != items.count { items = live; save() }
    }

    /// A dropped picture sits in the drops cache, which is cleared after a week: the shelf keeps its own copy.
    private func adopt(_ url: URL) -> URL {
        guard key != nil, url.path.hasPrefix(DropReader.folder.path) else { return url }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        var dest = Self.folder.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            let stem = url.deletingPathExtension().lastPathComponent
            dest = Self.folder.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(4).lowercased())").appendingPathExtension(url.pathExtension)
        }
        return (try? fm.moveItem(at: url, to: dest)) != nil ? dest : url
    }

    private func save() {
        if let key { UserDefaults.standard.set(items.map(\.path), forKey: key) }
    }

    // MARK: Actions on files

    func copy(_ urls: [URL]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
    }

    /// The system share menu, at the pointer. The notch stays open while it is up.
    func share(_ urls: [URL]) {
        guard !urls.isEmpty, let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0 is NotchKeyPanel }),
              let view = window.contentView else { return }
        let picker = NSSharingServicePicker(items: urls)
        picker.delegate = self
        NotchController.shared.suppressAutoClose = true
        let p = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        picker.show(relativeTo: NSRect(x: p.x, y: p.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        // Called with nil when the menu is dismissed. A chosen service opens its own window next.
        DispatchQueue.main.asyncAfter(deadline: .now() + (service == nil ? 0.2 : 1.5)) { NotchController.shared.suppressAutoClose = false }
    }
}

struct ShelfView: View {
    @ObservedObject var store = ShelfStore.shared
    @ViewState private var selected = Set<URL>()

    /// What the buttons act on: the selection, or everything when nothing is selected.
    private var targets: [URL] { selected.isEmpty ? store.items : store.items.filter(selected.contains) }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                Text(store.items.isEmpty ? "Shelf" : "Click to select. Drag out, or right-click for more.")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if !store.items.isEmpty {
                    Text(selected.isEmpty ? "\(store.items.count)" : "\(targets.count) selected")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button { store.share(targets) } label: { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(.plain).help(selected.isEmpty ? "Share all" : "Share the selected files")
                    Button { store.remove(Set(targets)); selected = [] } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain)
                        .help(selected.isEmpty ? "Clear the shelf (the files themselves stay)" : "Take the selected files off the shelf (the files stay)")
                }
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.85))

            if store.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray").font(.system(size: 26, weight: .medium))
                    Text("Drag files or pictures to the notch and drop them on \u{201C}Keep on the shelf\u{201D}.")
                        .font(.system(size: 12)).multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 10)], alignment: .leading, spacing: 12) {
                        ForEach(store.items, id: \.self) { url in
                            ShelfTile(url: url, selected: selected.contains(url))
                                .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
                                .onTapGesture { select(url) }
                                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                                .contextMenu { menu(for: url) }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .onAppear { store.refresh() }
    }

    /// A click selects just that file; with Command or Shift held it adds to (or takes from) the selection.
    private func select(_ url: URL) {
        if NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
            selected = selected == [url] ? [] : [url]
        } else if !selected.insert(url).inserted {
            selected.remove(url)
        }
    }

    @ViewBuilder private func menu(for url: URL) -> some View {
        // Right-clicking a selected file acts on the whole selection, as in Finder.
        let urls = selected.contains(url) ? targets : [url]
        Button("Open") { urls.forEach { NSWorkspace.shared.open($0) } }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        Button("Copy") { store.copy(urls) }
        Button("Add to Claude chat") { TerminalHost.shared.addToCurrent(urls) }
        Button("Share\u{2026}") { store.share(urls) }
        Divider()
        Button("Take off the shelf") { store.remove(Set(urls)); selected.subtract(urls) }
    }
}

private struct ShelfTile: View {
    let url: URL
    let selected: Bool
    @ViewState private var image: NSImage?

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
                .resizable().aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .padding(8)
                .frame(maxWidth: .infinity).frame(height: 70)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(selected ? 0.16 : 0.07)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? accent : Color.clear, lineWidth: 1.5))
            Text(url.lastPathComponent)
                .font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(Color.white.opacity(selected ? 1 : 0.8))
        }
        .contentShape(Rectangle())
        .help(url.path)
        .onAppear { ShelfThumbs.load(url) { image = $0 } }
    }
}

enum ShelfThumbs {
    private static let cache = NSCache<NSURL, NSImage>()

    static func load(_ url: URL, done: @escaping (NSImage) -> Void) {
        if let hit = cache.object(forKey: url as NSURL) { return done(hit) }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 200, height: 140),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            guard let image = rep?.nsImage else { return }
            cache.setObject(image, forKey: url as NSURL)
            DispatchQueue.main.async { done(image) }
        }
    }
}

extension ShelfStore {
    /// `NotchPad --shelf-shot <out.png> [files…]`: draws the shelf tab offscreen with the given files. Nothing is saved.
    static func snapshot(arguments: [String]) -> Never {
        _ = NSApplication.shared
        let files = arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        let store = ShelfStore(key: nil, items: Array(files))
        let size = NotchState.normalSize
        let view = NSHostingView(rootView: ShelfView(store: store).foregroundStyle(.white)
            .padding(.horizontal, 22).padding(.vertical, 16)
            .frame(width: size.width, height: size.height - 80, alignment: .top)
            .background(Color.black).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height - 80), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        RunLoop.main.run(until: Date().addingTimeInterval(2)) // thumbnails arrive a moment later
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[0]))

        var fails = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "ok   \(name)" : "FAIL \(name)"); if !ok { fails += 1 } }
        let a = URL(fileURLWithPath: "/tmp/a.png"), b = URL(fileURLWithPath: "/tmp/b.png")
        check("shelf: a new file goes to the end", merged([a], adding: [b]) == [a, b])
        check("shelf: a file already there is not added twice", merged([a, b], adding: [a, a]) == [a, b])
        check("shelf: files that no longer exist are left out", ShelfStore(key: nil, items: [URL(fileURLWithPath: "/nonexistent/x.png")]).items.isEmpty)
        if let first = files.first {
            store.remove([first])
            check("shelf: taking a file off leaves the file itself alone", !store.items.contains(first) && FileManager.default.fileExists(atPath: first.path))
        }
        exit(fails == 0 ? 0 : 1)
    }
}
