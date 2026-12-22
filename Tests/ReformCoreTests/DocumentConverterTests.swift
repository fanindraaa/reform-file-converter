import XCTest
import PDFKit
@testable import ReformCore

final class DocumentConverterTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_doc_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testMarkdownToHTMLDOCXRTFAndPDF() async throws {
        let mdURL = tmpDir.appendingPathComponent("readme.md")
        let md = """
        # Reform Title

        This is **bold** and *italic* with `inline code`.

        - Item one
        - Item two
        """
        try md.write(to: mdURL, atomically: true, encoding: .utf8)
        let mdItem = await FormatDetector.inspect(url: mdURL)!
        let options = ConversionOptions()

        let htmlOuts = try await DocumentConverter.convert(item: mdItem, to: .html, options: options) { _, _ in }
        let html = try String(contentsOf: htmlOuts[0], encoding: .utf8)
        XCTAssertTrue(html.contains("<h1>Reform Title</h1>"))

        let docxOuts = try await DocumentConverter.convert(item: mdItem, to: .docx, options: options) { _, _ in }
        let docxItem = await FormatDetector.inspect(url: docxOuts[0])!
        XCTAssertEqual(docxItem.detectedFormat, .docx)

        // Word (DOCX) -> PDF & RTF & Markdown
        let pdfOuts = try await DocumentConverter.convert(item: docxItem, to: .pdf, options: options) { _, _ in }
        let pdfDoc = PDFDocument(url: pdfOuts[0])
        XCTAssertNotNil(pdfDoc)
        XCTAssertGreaterThanOrEqual(pdfDoc?.pageCount ?? 0, 1)

        let rtfOuts = try await DocumentConverter.convert(item: docxItem, to: .rtf, options: options) { _, _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: rtfOuts[0].path))

        let mdBackOuts = try await DocumentConverter.convert(item: docxItem, to: .md, options: options) { _, _ in }
        let mdBack = try String(contentsOf: mdBackOuts[0], encoding: .utf8)
        XCTAssertTrue(mdBack.contains("Reform Title"))

        // PDF -> PNG & TXT & DOCX
        let pdfItem = await FormatDetector.inspect(url: pdfOuts[0])!
        let pngOuts = try await DocumentConverter.convert(item: pdfItem, to: .png, options: options) { _, _ in }
        XCTAssertFalse(pngOuts.isEmpty)

        let txtOuts = try await DocumentConverter.convert(item: pdfItem, to: .txt, options: options) { _, _ in }
        let txt = try String(contentsOf: txtOuts[0], encoding: .utf8)
        XCTAssertTrue(txt.contains("Reform Title"))
    }
}
