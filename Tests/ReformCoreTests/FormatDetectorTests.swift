import XCTest
import AppKit
import ImageIO
import PDFKit
@testable import ReformCore

final class FormatDetectorTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_det_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testDistinguishesPlainJSONFromLottieJSON() async throws {
        let plainURL = tmpDir.appendingPathComponent("config.json")
        try #"{"name": "reform", "version": 1, "items": ["a", "b"]}"#.write(to: plainURL, atomically: true, encoding: .utf8)

        let lottieURL = tmpDir.appendingPathComponent("anim.json")
        let lottieJSON = """
        {
          "v": "5.7.4",
          "fr": 30,
          "ip": 0,
          "op": 60,
          "w": 256,
          "h": 256,
          "nm": "TestAnim",
          "layers": [{"ty": 4, "nm": "Shape"}]
        }
        """
        try lottieJSON.write(to: lottieURL, atomically: true, encoding: .utf8)

        let plainItem = await FormatDetector.inspect(url: plainURL)
        XCTAssertEqual(plainItem?.detectedFormat, .json)
        XCTAssertEqual(plainItem?.isAnimated, false)

        let lottieItem = await FormatDetector.inspect(url: lottieURL)
        XCTAssertEqual(lottieItem?.detectedFormat, .lottieJson)
        XCTAssertEqual(lottieItem?.isAnimated, true)
        XCTAssertEqual(lottieItem?.pixelSize, CGSize(width: 256, height: 256))
        XCTAssertEqual(lottieItem?.frameRate, 30)
        XCTAssertEqual(lottieItem?.duration ?? 0, 2.0, accuracy: 0.01)
    }

    func testSniffsExtensionlessPNG() async throws {
        let url = tmpDir.appendingPathComponent("noext_image")
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let pngData = rep.representation(using: .png, properties: [:])!
        try pngData.write(to: url)

        let item = await FormatDetector.inspect(url: url)
        XCTAssertEqual(item?.detectedFormat, .png)
        XCTAssertEqual(item?.pixelSize, CGSize(width: 40, height: 30))
    }

    func testFolderScannerRecursesAndSkipsUnsupportedAndHidden() async throws {
        let sub = tmpDir.appendingPathComponent("assets/icons")
        let gitDir = tmpDir.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)

        try "hello".write(to: tmpDir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "{}".write(to: sub.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
        try "binary".write(to: tmpDir.appendingPathComponent("app.dmg"), atomically: true, encoding: .utf8)
        try "ignored".write(to: gitDir.appendingPathComponent("config.txt"), atomically: true, encoding: .utf8)

        let result = await FolderScanner.scan(urls: [tmpDir])
        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.rootFolderURL?.standardizedFileURL, tmpDir.standardizedFileURL)
    }
}
