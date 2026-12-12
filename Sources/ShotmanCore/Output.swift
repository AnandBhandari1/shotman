import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

public enum Output {
    public static let version = "0.1.15"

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
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw ShotmanError.writeFailed(url.path) }
            var info = stat()
            if lstat(path, &info) == 0 {
                let kind = info.st_mode & S_IFMT
                if kind == S_IFDIR || kind == S_IFLNK {
                    throw ShotmanError.writeFailed("refusing to overwrite directory or symlink: \(url.path)")
                }
                if !overwrite { throw ShotmanError.fileExists(url.path) }
            } else if errno != ENOENT {
                throw ShotmanError.writeFailed(url.path)
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    public static func writePNG(_ image: CGImage, to url: URL?, overwrite: Bool = false) throws -> URL {
        let dest = try resolve(url, prefix: "Shot", ext: "png", overwrite: overwrite)
        let atomicReplace = url != nil && overwrite
        let writeTarget: URL
        if atomicReplace {
            writeTarget = try reserveTempSibling(for: dest)
        } else {
            if url != nil, try !reserve(dest) { throw ShotmanError.fileExists(dest.path) }
            writeTarget = dest
        }
        do {
            guard let destination = CGImageDestinationCreateWithURL(writeTarget as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw ShotmanError.writeFailed(dest.path)
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw ShotmanError.writeFailed(dest.path) }
            writeTarget.withUnsafeFileSystemRepresentation { path in
                if let path { _ = Darwin.chmod(path, 0o600) }
            }
            if atomicReplace {
                let renamed = writeTarget.withUnsafeFileSystemRepresentation { src in
                    dest.withUnsafeFileSystemRepresentation { dst in
                        guard let src, let dst else { return false }
                        return Darwin.rename(src, dst) == 0
                    }
                }
                guard renamed else { throw ShotmanError.writeFailed(dest.path) }
            }
            return dest
        } catch {
            try? FileManager.default.removeItem(at: writeTarget)
            throw error
        }
    }

    private static func reserveTempSibling(for url: URL) throws -> URL {
        let dir = url.deletingLastPathComponent()
        for _ in 0..<64 {
            let candidate = dir.appendingPathComponent(".shotman-\(UUID().uuidString).tmp")
            if try reserve(candidate) { return candidate }
        }
        throw ShotmanError.writeFailed(url.path)
    }

    private static func reserve(_ url: URL) throws -> Bool {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw ShotmanError.writeFailed(url.path) }
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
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

    @discardableResult
    public static func copyToClipboard(fileURL: URL, to pasteboard: NSPasteboard = .general, localOnly: Bool = false) -> Bool {
        if fileURL.pathExtension.lowercased() == "png" {
            guard let png = try? Data(contentsOf: fileURL) else { return false }
            return copyPNG(png, to: pasteboard, localOnly: localOnly)
        }
        prepare(pasteboard, localOnly: localOnly)
        return pasteboard.writeObjects([fileURL as NSURL])
    }

    public static func copyImage(_ image: CGImage, to pasteboard: NSPasteboard = .general) -> Bool {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        return copyPNG(png, to: pasteboard)
    }

    private static func copyPNG(_ data: Data, to pasteboard: NSPasteboard, localOnly: Bool = false) -> Bool {
        prepare(pasteboard, localOnly: localOnly)
        return pasteboard.setData(data, forType: .png)
    }

    private static func prepare(_ pasteboard: NSPasteboard, localOnly: Bool) {
        if localOnly {
            pasteboard.prepareForNewContents(with: .currentHostOnly)
        } else {
            pasteboard.clearContents()
        }
    }

    public static func readClipboardImage(from pasteboard: NSPasteboard = .general) -> CGImage? {
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: data), let cg = rep.cgImage {
            return cg
        }
        if let image = NSImage(pasteboard: pasteboard) {
            var rect = NSRect(origin: .zero, size: image.size)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        return nil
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
