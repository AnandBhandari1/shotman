import AppKit
import Foundation
import UniformTypeIdentifiers

public enum Output {
    public static let version = "0.1.4"

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Shotman", isDirectory: true)
    }

    public static func newFileURL(prefix: String, ext: String) throws -> URL {
        let dir = defaultDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return dir.appendingPathComponent("\(prefix) \(f.string(from: Date())).\(ext)")
    }

    public static func resolve(_ url: URL?, prefix: String, ext: String) throws -> URL {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return url
        }
        return try newFileURL(prefix: prefix, ext: ext)
    }

    @discardableResult
    public static func writePNG(_ image: CGImage, to url: URL?) throws -> URL {
        let dest = try resolve(url, prefix: "Shot", ext: "png")
        guard let d = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ShotmanError.writeFailed(dest.path)
        }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw ShotmanError.writeFailed(dest.path) }
        return dest
    }

    public static func copyToClipboard(fileURL: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        var items: [NSPasteboardWriting] = [fileURL as NSURL]
        if fileURL.pathExtension.lowercased() == "png", let img = NSImage(contentsOf: fileURL) {
            items.insert(img, at: 0)
        }
        pb.writeObjects(items)
    }

    public static func latestShot() -> URL? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: defaultDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        return files.filter { $0.pathExtension.lowercased() == "png" }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
    }
}
