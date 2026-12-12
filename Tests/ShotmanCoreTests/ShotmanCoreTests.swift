import AppKit
import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import ShotmanCore

struct ShotmanCoreTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotman-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func makeImage(width: Int = 8, height: Int = 8) throws -> CGImage {
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    @Test func writePNGCreatesOwnerOnlyFileAndRefusesOverwriteByDefault() throws {
        try withTempDir { tempDir in
            let image = try makeImage()
            let dest = tempDir.appendingPathComponent("shot.png")
            let written = try Output.writePNG(image, to: dest, overwrite: false)
            #expect(written == dest)

            var info = stat()
            #expect(lstat(dest.path, &info) == 0)
            #expect((info.st_mode & 0o777) == 0o600)

            do {
                _ = try Output.writePNG(image, to: dest, overwrite: false)
                Issue.record("Expected fileExists error")
            } catch ShotmanError.fileExists {
                // expected
            }
        }
    }

    @Test func writePNGAtomicOverwriteReplacesRegularFile() throws {
        try withTempDir { tempDir in
            let dest = tempDir.appendingPathComponent("replace.png")
            try Data("old".utf8).write(to: dest)

            let image = try makeImage(width: 16, height: 16)
            try Output.writePNG(image, to: dest, overwrite: true)

            let data = try Data(contentsOf: dest)
            #expect(Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

            let items = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            #expect(items == ["replace.png"])
        }
    }

    @Test func resolveRefusesDirectoryAndSymlink() throws {
        try withTempDir { tempDir in
            let dir = tempDir.appendingPathComponent("folder", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let target = tempDir.appendingPathComponent("real.png")
            try Data("keep".utf8).write(to: target)
            let link = tempDir.appendingPathComponent("link.png")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            let image = try makeImage()
            #expect(throws: Error.self) { _ = try Output.writePNG(image, to: dir, overwrite: true) }
            #expect(throws: Error.self) { _ = try Output.writePNG(image, to: link, overwrite: true) }

            #expect(FileManager.default.fileExists(atPath: dir.path))
            #expect(try Data(contentsOf: target) == Data("keep".utf8))
        }
    }

    @Test func isAreaCoveredByDisplays() {
        let left = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

        #expect(Capture.isArea(CGRect(x: 100, y: 100, width: 400, height: 300), coveredBy: [left]))
        #expect(Capture.isArea(CGRect(x: 1200, y: 100, width: 500, height: 400), coveredBy: [left, right]))
        #expect(!Capture.isArea(CGRect(x: 1200, y: 800, width: 500, height: 200), coveredBy: [left, right]))
        #expect(!Capture.isArea(CGRect(x: 0, y: 0, width: 0, height: 100), coveredBy: [left]))
    }

    @Test func areaLayoutRejectsInvalidDimensions() {
        let display = AreaLayout.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
        #expect(throws: Error.self) { _ = try AreaLayout(rect: CGRect(x: 0, y: 0, width: 0, height: 10), displays: [display]) }
        #expect(throws: Error.self) { _ = try AreaLayout(rect: CGRect(x: 2000, y: 0, width: 100, height: 100), displays: [display]) }
    }

    @Test func cropFromFrozenDisplays() async throws {
        let img = try makeImage(width: 200, height: 100)
        let frozen = Capture.FrozenDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 50), scale: 2, image: img)
        let cropped = try await Capture.crop(CGRect(x: 10, y: 5, width: 40, height: 20), from: [1: frozen])
        #expect(cropped.width == 80)
        #expect(cropped.height == 40)
    }

    @Test func readClipboardImageRoundTrip() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let img = try makeImage(width: 12, height: 10)
        #expect(Output.copyImage(img, to: pb))
        let read = try #require(Output.readClipboardImage(from: pb))
        #expect(read.width == 12)
        #expect(read.height == 10)
    }
}
