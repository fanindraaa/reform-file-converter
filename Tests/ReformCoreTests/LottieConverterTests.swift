import XCTest
@testable import ReformCore

final class LottieConverterTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_lottie_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeSampleLottieJSON() throws -> URL {
        // Minimal valid Lottie animation: an animated pulsing blue circle on 128x128 canvas
        let json = """
        {
          "v": "5.7.4",
          "fr": 15,
          "ip": 0,
          "op": 10,
          "w": 128,
          "h": 128,
          "nm": "Pulse",
          "ddd": 0,
          "assets": [],
          "layers": [
            {
              "ddd": 0,
              "ind": 1,
              "ty": 4,
              "nm": "Circle",
              "sr": 1,
              "ks": {
                "o": {"a": 0, "k": 100},
                "r": {"a": 0, "k": 0},
                "p": {"a": 0, "k": [64, 64, 0]},
                "a": {"a": 0, "k": [0, 0, 0]},
                "s": {
                  "a": 1,
                  "k": [
                    {"t": 0, "s": [60, 60, 100], "e": [100, 100, 100]},
                    {"t": 10, "s": [100, 100, 100]}
                  ]
                }
              },
              "ao": 0,
              "shapes": [
                {
                  "ty": "gr",
                  "it": [
                    {"ty": "el", "p": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [80, 80]}},
                    {"ty": "fl", "c": {"a": 0, "k": [0.1, 0.5, 0.95, 1]}, "o": {"a": 0, "k": 100}},
                    {"ty": "tr", "p": {"a": 0, "k": [0, 0]}, "a": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [100, 100]}, "r": {"a": 0, "k": 0}, "o": {"a": 0, "k": 100}}
                  ]
                }
              ],
              "ip": 0,
              "op": 10,
              "st": 0
            }
          ]
        }
        """
        let url = tmpDir.appendingPathComponent("pulse.json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testLottieJSONRoundTripAndRenderFormats() async throws {
        let jsonURL = try makeSampleLottieJSON()
        let jsonItem = await FormatDetector.inspect(url: jsonURL)!
        XCTAssertEqual(jsonItem.detectedFormat, .lottieJson)
        let options = ConversionOptions(quality: .compact)

        // Lottie JSON -> .lottie
        let dotLottieOuts = try await LottieConverter.convert(item: jsonItem, to: .lottie, options: options) { _, _ in }
        XCTAssertEqual(dotLottieOuts.count, 1)
        let dotLottieItem = await FormatDetector.inspect(url: dotLottieOuts[0])!
        XCTAssertEqual(dotLottieItem.detectedFormat, .lottie)

        // .lottie -> .json
        let unpackedOuts = try await LottieConverter.convert(item: dotLottieItem, to: .json, options: options) { _, _ in }
        let unpackedItem = await FormatDetector.inspect(url: unpackedOuts[0])!
        XCTAssertEqual(unpackedItem.detectedFormat, .lottieJson)

        // Lottie JSON -> PNG, GIF, WebP, MP4, WebM
        for target: FileFormat in [.png, .gif, .webp, .mp4, .webm] {
            let outs = try await LottieConverter.convert(item: jsonItem, to: target, options: options) { _, _ in }
            XCTAssertEqual(outs.count, 1)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: outs[0].path)[.size] as? Int64) ?? 0
            XCTAssertGreaterThan(bytes, 100, "Failed rendering Lottie to \(target)")
        }
    }
}
