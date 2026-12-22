import XCTest
@testable import ReformCore

final class SecurityHardeningTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reform_security_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    // MARK: - XML

    func testXMLWithEntityDeclarationsIsRejected() async throws {
        let xxeURL = tmpDir.appendingPathComponent("xxe.xml")
        try """
        <?xml version="1.0"?>
        <!DOCTYPE root [<!ENTITY secret SYSTEM "file:///etc/hosts">]>
        <root>&secret;</root>
        """.write(to: xxeURL, atomically: true, encoding: .utf8)
        let xxeItem = await FormatDetector.inspect(url: xxeURL)!
        XCTAssertEqual(xxeItem.detectedFormat, .xml)

        do {
            _ = try await DataConverter.convert(item: xxeItem, to: .json, options: ConversionOptions()) { _, _ in }
            XCTFail("XML entity declarations should be rejected")
        } catch {
            // expected
        }

        // Internal entity expansion ("billion laughs") is rejected as well.
        let laughsURL = tmpDir.appendingPathComponent("laughs.xml")
        try """
        <!DOCTYPE root [<!ENTITY a "lol"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">]>
        <root>&b;</root>
        """.write(to: laughsURL, atomically: true, encoding: .utf8)
        let laughsItem = await FormatDetector.inspect(url: laughsURL)!
        do {
            _ = try await DataConverter.convert(item: laughsItem, to: .json, options: ConversionOptions()) { _, _ in }
            XCTFail("Internal entity declarations should be rejected")
        } catch {
            // expected
        }
    }

    func testPlainXMLStillConverts() async throws {
        let xmlURL = tmpDir.appendingPathComponent("plain.xml")
        try """
        <?xml version="1.0"?>
        <root><name>Reform &amp; Friends</name><count>3</count></root>
        """.write(to: xmlURL, atomically: true, encoding: .utf8)
        let item = await FormatDetector.inspect(url: xmlURL)!
        let outs = try await DataConverter.convert(item: item, to: .json, options: ConversionOptions()) { _, _ in }
        let data = try Data(contentsOf: outs[0])
        let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(dict?["name"] as? String, "Reform & Friends")
        XCTAssertEqual(dict?["count"] as? Int, 3)
    }

    // MARK: - CSV formula injection

    func testCSVFormulaInjectionIsNeutralized() async throws {
        let jsonURL = tmpDir.appendingPathComponent("formulas.json")
        let payload = """
        [{"formula":"=1+1","cmd":"+cmd","neg":"-2","at":"@SUM(A1)","tab":"\\t=hi","safe":"hello"}]
        """
        try payload.write(to: jsonURL, atomically: true, encoding: .utf8)
        let item = await FormatDetector.inspect(url: jsonURL)!
        let outs = try await DataConverter.convert(item: item, to: .csv, options: ConversionOptions()) { _, _ in }
        let csv = try String(contentsOf: outs[0], encoding: .utf8)

        XCTAssertTrue(csv.contains("'=1+1"), csv)
        XCTAssertTrue(csv.contains("'+cmd"), csv)
        XCTAssertTrue(csv.contains("'@SUM(A1)"), csv)
        XCTAssertTrue(csv.contains("'\t=hi"), csv)
        XCTAssertTrue(csv.contains("-2"), csv)
        XCTAssertFalse(csv.contains("'-2"), csv)
        XCTAssertFalse(csv.contains(",=1+1"), csv)
    }

    // MARK: - YAML scalar round-trip

    func testYAMLRoundTripsAmbiguousScalarsAsStrings() async throws {
        let jsonURL = tmpDir.appendingPathComponent("ambiguous.json")
        let payload = """
        {"date":"2024-01-01","version":"1.2","hex":"0x10","plain":"hello"}
        """
        try payload.write(to: jsonURL, atomically: true, encoding: .utf8)
        let jsonItem = await FormatDetector.inspect(url: jsonURL)!
        let options = ConversionOptions()

        let yamlOuts = try await DataConverter.convert(item: jsonItem, to: .yaml, options: options) { _, _ in }
        let yaml = try String(contentsOf: yamlOuts[0], encoding: .utf8)
        XCTAssertTrue(yaml.contains("\"2024-01-01\""), yaml)
        XCTAssertTrue(yaml.contains("\"1.2\""), yaml)
        XCTAssertTrue(yaml.contains("\"0x10\""), yaml)
        XCTAssertTrue(yaml.contains("plain: hello"), yaml)

        let yamlItem = await FormatDetector.inspect(url: yamlOuts[0])!
        let jsonOuts = try await DataConverter.convert(item: yamlItem, to: .json, options: options) { _, _ in }
        let data = try Data(contentsOf: jsonOuts[0])
        let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(dict?["date"] as? String, "2024-01-01")
        XCTAssertEqual(dict?["version"] as? String, "1.2")
        XCTAssertEqual(dict?["hex"] as? String, "0x10")
        XCTAssertEqual(dict?["plain"] as? String, "hello")
    }

    // MARK: - Markdown HTML sanitization

    func testMarkdownJavascriptLinksAreNotRenderedAsAnchors() {
        let html = DocumentConverter.renderMarkdownToHTML(
            "[click](javascript:alert(1)) and [ok](https://example.com)",
            title: "Test"
        )
        XCTAssertFalse(html.contains("javascript:"), html)
        XCTAssertTrue(html.contains("<a href=\"https://example.com\">ok</a>"), html)
    }

    // MARK: - dotLottie archive safety

    private func runZip(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "zip failed with args \(arguments)")
    }

    func testDotLottieWithPathTraversalEntryIsRejected() async throws {
        let workDir = tmpDir.appendingPathComponent("trav-src")
        let subDir = workDir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try "x".write(to: workDir.appendingPathComponent("outside.txt"), atomically: true, encoding: .utf8)
        let archive = tmpDir.appendingPathComponent("trav.lottie")
        try runZip(["-q", "-y", archive.path, "../outside.txt"], in: subDir)

        let item = await FormatDetector.inspect(url: archive)!
        do {
            _ = try await LottieConverter.convert(item: item, to: .json, options: ConversionOptions()) { _, _ in }
            XCTFail("Archive with '..' path should be rejected")
        } catch {
            // expected
        }
    }

    func testDotLottieWithSymlinkEntryIsRejected() async throws {
        let archive = tmpDir.appendingPathComponent("symlink.lottie")
        let srcDir = tmpDir.appendingPathComponent("sym-src")
        let payloadDir = srcDir.appendingPathComponent("animations")
        try FileManager.default.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        try "{}".write(to: payloadDir.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: payloadDir.appendingPathComponent("link.json"),
            withDestinationURL: URL(fileURLWithPath: "/etc/hosts")
        )
        try runZip(["-q", "-r", "-y", archive.path, "animations"], in: srcDir)

        let item = await FormatDetector.inspect(url: archive)!
        do {
            _ = try await LottieConverter.convert(item: item, to: .json, options: ConversionOptions()) { _, _ in }
            XCTFail("Archive with symlink should be rejected")
        } catch {
            // expected
        }
    }

    func testPackDotLottieSanitizesStem() async throws {
        let jsonURL = tmpDir.appendingPathComponent(".. weird !.json")
        let sample = """
        {"v":"5.7.4","fr":15,"ip":0,"op":10,"w":64,"h":64,"nm":"Tiny","ddd":0,"assets":[],"layers":[]}
        """
        try sample.write(to: jsonURL, atomically: true, encoding: .utf8)
        let item = await FormatDetector.inspect(url: jsonURL)!
        XCTAssertEqual(item.detectedFormat, .lottieJson)

        let outs = try await LottieConverter.convert(item: item, to: .lottie, options: ConversionOptions()) { _, _ in }
        XCTAssertEqual(outs.count, 1)
        let packed = await FormatDetector.inspect(url: outs[0])!
        let unpacked = try await LottieConverter.convert(item: packed, to: .json, options: ConversionOptions()) { _, _ in }
        XCTAssertEqual(unpacked.count, 1)
    }

    // MARK: - Destination safety

    func testOverwriteNeverTargetsExistingDirectory() throws {
        let src = tmpDir.appendingPathComponent("photo.png")
        try Data("png".utf8).write(to: src)
        let dirCollision = tmpDir.appendingPathComponent("photo.webp")
        try FileManager.default.createDirectory(at: dirCollision, withIntermediateDirectories: true)

        let options = ConversionOptions(conflictPolicy: .overwrite)
        let dest = options.destinationURL(for: src, targetFormat: .webp)
        XCTAssertNotEqual(dest.standardizedFileURL, dirCollision.standardizedFileURL)
        XCTAssertEqual(dest.lastPathComponent, "photo (1).webp")
    }

    // MARK: - ProcessRunner output cap

    func testProcessRunnerStopsExcessiveOutput() async throws {
        do {
            _ = try await ProcessRunner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "head -c 70000000 /dev/zero"]
            )
            XCTFail("Excessive process output should be stopped")
        } catch let error as ConversionError {
            guard case .processFailed(let message) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertTrue(message.contains("more output"), message)
        }
    }
}
