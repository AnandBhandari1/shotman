import CoreGraphics
import Darwin
import Foundation
import XCTest
@testable import ShotmanCore

final class ShotmanCoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotman-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeImage(width: Int = 8, height: Int = 8) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(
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
        return try XCTUnwrap(ctx.makeImage())
    }

    func testWritePNGCreatesOwnerOnlyFileAndRefusesOverwriteByDefault() throws {
        let image = try makeImage()
        let dest = tempDir.appendingPathComponent("shot.png")
        let written = try Output.writePNG(image, to: dest, overwrite: false)
        XCTAssertEqual(written, dest)

        var info = stat()
        XCTAssertEqual(lstat(dest.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        XCTAssertThrowsError(try Output.writePNG(image, to: dest, overwrite: false)) { error in
            guard case ShotmanError.fileExists = error else {
                return XCTFail("Expected fileExists, got \(error)")
            }
        }
    }

    func testWritePNGAtomicOverwriteReplacesRegularFile() throws {
        let dest = tempDir.appendingPathComponent("replace.png")
        try Data("old".utf8).write(to: dest)

        let image = try makeImage(width: 16, height: 16)
        try Output.writePNG(image, to: dest, overwrite: true)

        let data = try Data(contentsOf: dest)
        XCTAssertEqual(Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // Ensure no stray temp files were left behind.
        let items = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertEqual(items, ["replace.png"])
    }

    func testResolveRefusesDirectoryAndSymlink() throws {
        let dir = tempDir.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let target = tempDir.appendingPathComponent("real.png")
        try Data("keep".utf8).write(to: target)
        let link = tempDir.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let image = try makeImage()
        XCTAssertThrowsError(try Output.writePNG(image, to: dir, overwrite: true))
        XCTAssertThrowsError(try Output.writePNG(image, to: link, overwrite: true))

        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertEqual(try Data(contentsOf: target), Data("keep".utf8))
    }

    func testIsAreaCoveredByDisplays() {
        let left = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

        XCTAssertTrue(Capture.isArea(CGRect(x: 100, y: 100, width: 400, height: 300), coveredBy: [left]))
        XCTAssertTrue(Capture.isArea(CGRect(x: 1200, y: 100, width: 500, height: 400), coveredBy: [left, right]))
        XCTAssertFalse(Capture.isArea(CGRect(x: 1200, y: 800, width: 500, height: 200), coveredBy: [left, right]))
        XCTAssertFalse(Capture.isArea(CGRect(x: 0, y: 0, width: 0, height: 100), coveredBy: [left]))
    }

    func testAreaLayoutRejectsInvalidDimensions() {
        let display = AreaLayout.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
        XCTAssertThrowsError(try AreaLayout(rect: CGRect(x: 0, y: 0, width: 0, height: 10), displays: [display]))
        XCTAssertThrowsError(try AreaLayout(rect: CGRect(x: 2000, y: 0, width: 100, height: 100), displays: [display]))
    }
}
