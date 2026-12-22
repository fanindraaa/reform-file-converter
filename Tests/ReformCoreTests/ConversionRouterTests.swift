import XCTest
import AppKit
@testable import ReformCore

final class ConversionRouterTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_router_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testAutoRenameCollisionPrevention() throws {
        let src = tmpDir.appendingPathComponent("photo.png")
        try Data("png".utf8).write(to: src)

        let existing = tmpDir.appendingPathComponent("photo.webp")
        try Data("existing".utf8).write(to: existing)

        let opts = ConversionOptions(conflictPolicy: .autoRename)
        let dest = opts.destinationURL(for: src, targetFormat: .webp)
        XCTAssertEqual(dest.lastPathComponent, "photo (1).webp")
    }

    @MainActor
    func testCoordinatorUnifiedAndMixedBatchFlow() async throws {
        let img1 = tmpDir.appendingPathComponent("a.png")
        let img2 = tmpDir.appendingPathComponent("b.jpg")
        let jsonURL = tmpDir.appendingPathComponent("data.json")

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        try rep.representation(using: .png, properties: [:])!.write(to: img1)
        try rep.representation(using: .jpeg, properties: [:])!.write(to: img2)
        try #"{"hello": "world"}"#.write(to: jsonURL, atomically: true, encoding: .utf8)

        let settings = ReformSettings()
        settings.outputLocation = .sameAsSource
        let coordinator = ConversionCoordinator(settings: settings)

        // 1. Unified batch (PNG + JPG -> WebP)
        coordinator.ingest(urls: [img1, img2])
        for _ in 0..<40 where coordinator.phase != .ready {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(coordinator.phase, .ready)
        XCTAssertTrue(coordinator.isUnifiedMode)
        XCTAssertEqual(coordinator.items.count, 2)

        coordinator.selectedCommonTarget = .webp
        coordinator.startConversion()
        for _ in 0..<120 where coordinator.phase != .completed {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(coordinator.phase, .completed)
        XCTAssertEqual(coordinator.succeededCount, 2)
        XCTAssertEqual(coordinator.failedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("a.webp").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("b.webp").path))

        // 2. Mixed category batch (PNG + JSON)
        coordinator.ingest(urls: [img1, jsonURL])
        for _ in 0..<40 where coordinator.phase != .ready {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(coordinator.phase, .ready)
        XCTAssertFalse(coordinator.isUnifiedMode)
        XCTAssertEqual(coordinator.categoryBuckets.count, 2)

        coordinator.categoryTargets[.image] = .avif
        coordinator.categoryTargets[.data] = .yaml
        coordinator.startConversion()
        for _ in 0..<120 where coordinator.phase != .completed {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(coordinator.succeededCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("a.avif").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("data.yaml").path))
    }
}
