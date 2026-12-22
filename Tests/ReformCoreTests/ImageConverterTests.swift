import XCTest
import AppKit
import ImageIO
import PDFKit
@testable import ReformCore

final class ImageConverterTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_img_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeSamplePNG(named name: String, width: Int = 300, height: Int = 200) throws -> URL {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 20, y: 20, width: width - 40, height: height - 40).fill()
        NSGraphicsContext.restoreGraphicsState()

        let url = tmpDir.appendingPathComponent(name)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    func testPNGToAllMajorFormats() async throws {
        let pngURL = try makeSamplePNG(named: "sample.png")
        let item = await FormatDetector.inspect(url: pngURL)!
        let options = ConversionOptions()

        for target: FileFormat in [.jpg, .webp, .avif, .heic, .gif, .tiff, .bmp, .ico, .icns, .pdf] {
            let outs = try await ImageConverter.convert(item: item, to: target, options: options) { _, _ in }
            XCTAssertEqual(outs.count, 1)
            let size = (try? FileManager.default.attributesOfItem(atPath: outs[0].path)[.size] as? Int64) ?? 0
            XCTAssertGreaterThan(size, 50, "Empty output for \(target)")
        }
    }

    func testSVGToPNGAndPDF() async throws {
        let svgURL = tmpDir.appendingPathComponent("logo.svg")
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" width="120" height="120">
          <circle cx="60" cy="60" r="50" fill="#007aff"/>
        </svg>
        """
        try svg.write(to: svgURL, atomically: true, encoding: .utf8)
        let item = await FormatDetector.inspect(url: svgURL)!
        XCTAssertEqual(item.detectedFormat, .svg)

        let pngOuts = try await ImageConverter.convert(item: item, to: .png, options: ConversionOptions()) { _, _ in }
        let pngItem = await FormatDetector.inspect(url: pngOuts[0])!
        XCTAssertEqual(pngItem.detectedFormat, .png)
        XCTAssertEqual(pngItem.pixelSize, CGSize(width: 120, height: 120))

        let pdfOuts = try await ImageConverter.convert(item: item, to: .pdf, options: ConversionOptions()) { _, _ in }
        let pdfDoc = PDFDocument(url: pdfOuts[0])
        XCTAssertEqual(pdfDoc?.pageCount, 1)
    }

    func testMergeMultipleImagesIntoPDF() async throws {
        let url1 = try makeSamplePNG(named: "page1.png", width: 100, height: 100)
        let url2 = try makeSamplePNG(named: "page2.png", width: 100, height: 100)
        let item1 = await FormatDetector.inspect(url: url1)!
        let item2 = await FormatDetector.inspect(url: url2)!

        let opts = ConversionOptions(mergeImagesIntoPDF: true)
        let job = ConversionJob(sourceItems: [item1, item2], targetFormat: .pdf)
        let outs = try await ConversionRouter.execute(job: job, options: opts) { _, _ in }
        XCTAssertEqual(outs.count, 1)
        XCTAssertEqual(PDFDocument(url: outs[0])?.pageCount, 2)
    }

    func testAnimatedGIFToAnimatedWebPAndBack() async throws {
        let gifURL = tmpDir.appendingPathComponent("anim.gif")
        let dest = CGImageDestinationCreateWithURL(gifURL as CFURL, "com.compuserve.gif" as CFString, 3, nil)!
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for c in [NSColor.red, NSColor.green, NSColor.blue] {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            c.setFill()
            NSRect(x: 0, y: 0, width: 64, height: 64).fill()
            NSGraphicsContext.restoreGraphicsState()
            CGImageDestinationAddImage(dest, rep.cgImage!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let gifItem = await FormatDetector.inspect(url: gifURL)!
        XCTAssertEqual(gifItem.detectedFormat, .gif)
        XCTAssertTrue(gifItem.isAnimated)

        let webpOuts = try await ImageConverter.convert(item: gifItem, to: .webp, options: ConversionOptions()) { _, _ in }
        let webpItem = await FormatDetector.inspect(url: webpOuts[0])!
        XCTAssertEqual(webpItem.detectedFormat, .webp)
        XCTAssertTrue(webpItem.isAnimated)

        let gifBack = try await ImageConverter.convert(item: webpItem, to: .gif, options: ConversionOptions()) { _, _ in }
        let gifBackItem = await FormatDetector.inspect(url: gifBack[0])!
        XCTAssertEqual(gifBackItem.detectedFormat, .gif)
        XCTAssertTrue(gifBackItem.isAnimated)
    }
}
