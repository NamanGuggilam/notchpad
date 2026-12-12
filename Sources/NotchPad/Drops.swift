import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Turns whatever a drag carries into files Claude Code can read.
/// Finder drags carry file URLs. Photos, browsers and the screenshot thumbnail carry a promised file or
/// the picture itself, so those are saved into a cache folder first and that file's path is used.
enum DropReader {
    private static let keptTypes: [(NSPasteboard.PasteboardType, String)] = [
        (.png, "png"), (.init("public.jpeg"), "jpg"), (.init("com.compuserve.gif"), "gif"), (.init("org.webmproject.webp"), "webp"),
    ]
    private static let otherImageTypes: [NSPasteboard.PasteboardType] = [.tiff, .init("public.heic")]
    private static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// Every drag type a drop target should register for.
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + promiseTypes + keptTypes.map(\.0) + otherImageTypes

    static func canRead(_ pb: NSPasteboard) -> Bool { pb.availableType(from: types) != nil }

    /// Where dropped pictures are kept. Anything older than a week is cleared on the next drop.
    static let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("NotchPad/Drops", isDirectory: true)
    }()

    /// Calls `done` on the main queue with the files; empty when the drag held nothing usable.
    /// The pasteboard is read before this returns; only promised files arrive later.
    static func read(_ pb: NSPasteboard, done: @escaping ([URL]) -> Void) {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return done(urls.map(usable))
        }
        let picture = pictureFile(pb) // read now: the drag pasteboard is not ours once the drop returns
        guard let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
              !receivers.isEmpty, let dir = dropFolder() else {
            return done(picture.map { [$0] } ?? [])
        }
        var left = receivers.reduce(0) { $0 + max($1.fileTypes.count, 1) }
        var got = [URL]()
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            if got.isEmpty { done(picture.map { [$0] } ?? []) } else {
                if let picture { try? FileManager.default.removeItem(at: picture) }
                done(got.map(usable))
            }
        }
        for r in receivers {
            r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: .main) { url, error in
                if error == nil { got.append(url) }
                left -= 1
                if left <= 0 { finish() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { finish() } // a source that never delivers
    }

    /// Claude Code attaches PNG, JPEG, GIF and WebP. Other picture formats (HEIC from Photos, TIFF) become a JPEG copy.
    static func usable(_ url: URL) -> URL {
        guard ["heic", "heif", "tiff", "tif", "bmp"].contains(url.pathExtension.lowercased()),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let out = convert(src, name: url.deletingPathExtension().lastPathComponent, to: .jpeg) else { return url }
        return out
    }

    /// The picture a drag carries as data, saved to a file.
    private static func pictureFile(_ pb: NSPasteboard) -> URL? {
        for (type, ext) in keptTypes {
            guard let data = pb.data(forType: type), let dir = dropFolder() else { continue }
            let out = dir.appendingPathComponent("image.\(ext)")
            if (try? data.write(to: out)) != nil { return out }
        }
        for type in otherImageTypes {
            // PNG, not JPEG: a dragged picture may be see-through.
            if let data = pb.data(forType: type), let src = CGImageSourceCreateWithData(data as CFData, nil),
               let out = convert(src, name: "image", to: .png) { return out }
        }
        return nil
    }

    private static func convert(_ src: CGImageSource, name: String, to type: UTType) -> URL? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // keep the photo upright
            kCGImageSourceThumbnailMaxPixelSize: 3000,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), let dir = dropFolder() else { return nil }
        let out = dir.appendingPathComponent(name).appendingPathExtension(type.preferredFilenameExtension ?? "png")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out : nil
    }

    /// A new folder per drop, so two drops of "image.png" never overwrite each other.
    private static func dropFolder() -> URL? {
        let fm = FileManager.default
        if let old = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let cutoff = Date().addingTimeInterval(-7 * 86400)
            for item in old where ((try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now) < cutoff {
                try? fm.removeItem(at: item)
            }
        }
        let dir = folder.appendingPathComponent(UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        return (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil ? dir : nil
    }

    /// `NotchPad --drop-test`: checks the reader against private pasteboards; nothing on screen, nothing kept.
    static func selfTest() -> Never {
        var fails = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "ok   \(name)" : "FAIL \(name)"); if !ok { fails += 1 } }
        let image = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { r in NSColor.systemOrange.setFill(); r.fill(); return true }
        let tiff = image.tiffRepresentation!
        let png = NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
        var made = [URL]()
        func drop(_ fill: (NSPasteboard) -> Void) -> [URL] {
            let pb = NSPasteboard.withUniqueName()
            pb.clearContents(); fill(pb)
            var out: [URL]?
            read(pb) { out = $0 }
            pb.releaseGlobally()
            made += (out ?? []).filter { $0.path.hasPrefix(folder.path) }
            return out ?? []
        }
        func isPicture(_ u: URL?) -> Bool { u.flatMap { NSImage(contentsOf: $0) }.map { $0.size.width > 0 } ?? false }

        let a = drop { $0.setData(png, forType: .png) }
        check("a dragged PNG picture is saved as a .png file", a.count == 1 && a[0].pathExtension == "png" && isPicture(a.first))
        let b = drop { $0.setData(tiff, forType: .tiff) }
        check("a dragged TIFF picture is saved as a .png file", b.count == 1 && b[0].pathExtension == "png" && isPicture(b.first))
        let file = a.first ?? folder
        let c = drop { $0.writeObjects([file as NSURL]) }
        check("a dragged file keeps its own path", c == [file])
        let d = drop { $0.setString("hello", forType: .string) }
        check("dragged text is not taken", d.isEmpty)
        let pb = NSPasteboard.withUniqueName(); pb.clearContents(); pb.setString("x", forType: .string)
        check("a text drag does not open the drop zones", !canRead(pb))
        pb.clearContents(); pb.setData(png, forType: .png)
        check("a picture drag opens the drop zones", canRead(pb))
        pb.releaseGlobally()
        if let dir = dropFolder() {
            let t = dir.appendingPathComponent("photo.tiff")
            try? tiff.write(to: t)
            let u = usable(t)
            check("a TIFF file becomes a JPEG copy", u.pathExtension == "jpeg" || u.pathExtension == "jpg")
            check("a PNG file is left alone", usable(file) == file)
            made.append(dir)
        }
        for u in made { try? FileManager.default.removeItem(at: u.path.hasPrefix(folder.path) && u.pathExtension.isEmpty ? u : u.deletingLastPathComponent()) }
        print(fails == 0 ? "all passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}

/// An AppKit drop target for SwiftUI views. SwiftUI's own `onDrop` only sees file URLs here.
final class DropCatcherView: NSView {
    var onTarget: (Bool) -> Void = { _ in }
    var onDrop: ([URL]) -> Void = { _ in }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard DropReader.canRead(sender.draggingPasteboard) else { return [] }
        onTarget(true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { onTarget(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onTarget(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        guard DropReader.canRead(pb) else { return false }
        let handler = onDrop
        DropReader.read(pb) { urls in if !urls.isEmpty { handler(urls) } }
        return true
    }
}
