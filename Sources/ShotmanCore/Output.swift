import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

public enum Output {
    public static let version = "0.1.5"

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Shotman", isDirectory: true)
    }

    public static func newFileURL(prefix: String, ext: String) throws -> URL {
        let dir = defaultDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss.SSS"
        let stem = "\(prefix) \(formatter.string(from: Date()))"
        var number = 1
        while true {
            let suffix = number == 1 ? "" : "-\(number)"
            let url = dir.appendingPathComponent("\(stem)\(suffix).\(ext)")
            if try reserve(url) { return url }
            number += 1
        }
    }

    public static func resolve(_ url: URL?, prefix: String, ext: String, overwrite: Bool = false) throws -> URL {
        guard let url else { return try newFileURL(prefix: prefix, ext: ext) }
        guard url.isFileURL else { throw ShotmanError.writeFailed(url.path) }
        if !overwrite {
            try url.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw ShotmanError.writeFailed(url.path) }
                var info = stat()
                if lstat(path, &info) == 0 { throw ShotmanError.fileExists(url.path) }
                guard errno == ENOENT else { throw ShotmanError.writeFailed(url.path) }
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    public static func writePNG(_ image: CGImage, to url: URL?, overwrite: Bool = false) throws -> URL {
        let dest = try resolve(url, prefix: "Shot", ext: "png", overwrite: overwrite)
        let reserved = url == nil || !overwrite
        if url != nil, reserved, try !reserve(dest) { throw ShotmanError.fileExists(dest.path) }
        do {
            guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw ShotmanError.writeFailed(dest.path)
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw ShotmanError.writeFailed(dest.path) }
            return dest
        } catch {
            if reserved { try? FileManager.default.removeItem(at: dest) }
            throw error
        }
    }

    private static func reserve(_ url: URL) throws -> Bool {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw ShotmanError.writeFailed(url.path) }
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
            if fd >= 0 {
                close(fd)
                return true
            }
            if errno == EEXIST { return false }
            throw ShotmanError.writeFailed(url.path)
        }
    }

    static func withRecordingURL<T>(_ url: URL?, create: (URL) throws -> T) throws -> T {
        if let url { return try create(resolve(url, prefix: "Recording", ext: "mp4")) }

        let directory = defaultDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = directory.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else { throw ShotmanError.writeFailed(directory.path) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw ShotmanError.writeFailed(directory.path) }

        let dest = try resolve(nil, prefix: "Recording", ext: "mp4")
        try FileManager.default.removeItem(at: dest)
        return try create(dest)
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
