import XCTest
@testable import ReformCore

final class DataConverterTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_data_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testJSONToAllDataFormatsAndRoundTrips() async throws {
        let jsonURL = tmpDir.appendingPathComponent("users.json")
        let jsonText = """
        [
          {"id": 1, "name": "Alice, Bob", "active": true},
          {"id": 2, "name": "Charlie", "active": false}
        ]
        """
        try jsonText.write(to: jsonURL, atomically: true, encoding: .utf8)
        let item = await FormatDetector.inspect(url: jsonURL)!
        let options = ConversionOptions()

        for target: FileFormat in [.yaml, .csv, .tsv, .xml, .plist, .md, .html, .txt] {
            let outs = try await DataConverter.convert(item: item, to: target, options: options) { _, _ in }
            XCTAssertEqual(outs.count, 1)
            let outURL = outs[0]
            XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path), "Missing \(target)")
            let content = try String(contentsOf: outURL, encoding: .utf8)
            XCTAssertFalse(content.isEmpty)

            // Verify round-trip back to JSON for structured formats
            if [.yaml, .csv, .tsv, .xml, .plist].contains(target) {
                let backItem = await FormatDetector.inspect(url: outURL)!
                let jsonOuts = try await DataConverter.convert(item: backItem, to: .json, options: options) { _, _ in }
                let roundData = try Data(contentsOf: jsonOuts[0])
                let parsed = try JSONSerialization.jsonObject(with: roundData)
                XCTAssertNotNil(parsed)
            }
        }
    }

    func testTOMLRoundTripAndPDFExport() async throws {
        let tomlURL = tmpDir.appendingPathComponent("app.toml")
        let tomlText = """
        title = "Reform"
        version = 2

        [server]
        port = 8080
        enabled = true
        """
        try tomlText.write(to: tomlURL, atomically: true, encoding: .utf8)
        let tomlItem = await FormatDetector.inspect(url: tomlURL)!
        let options = ConversionOptions()

        let jsonOuts = try await DataConverter.convert(item: tomlItem, to: .json, options: options) { _, _ in }
        let jsonData = try Data(contentsOf: jsonOuts[0])
        let dict = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        XCTAssertEqual(dict?["title"] as? String, "Reform")
        XCTAssertEqual((dict?["server"] as? [String: Any])?["port"] as? Int, 8080)

        let jsonItem = await FormatDetector.inspect(url: jsonOuts[0])!
        let tomlBack = try await DataConverter.convert(item: jsonItem, to: .toml, options: options) { _, _ in }
        let tomlContent = try String(contentsOf: tomlBack[0], encoding: .utf8)
        XCTAssertTrue(tomlContent.contains("port = 8080"))

        let pdfOuts = try await DataConverter.convert(item: jsonItem, to: .pdf, options: options) { _, _ in }
        let pdfData = try Data(contentsOf: pdfOuts[0])
        XCTAssertTrue(pdfData.starts(with: Array("%PDF-".utf8)))
    }
}
