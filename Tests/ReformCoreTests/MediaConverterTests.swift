import XCTest
@testable import ReformCore

final class MediaConverterTests: XCTestCase {
    var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_media_tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testMP4ToMOVWebMGIFWebPAudioAndPoster() async throws {
        let ffmpeg = try ToolLocator.require(.ffmpeg)
        let mp4URL = tmpDir.appendingPathComponent("clip.mp4")

        // Generate 0.6s 160x120 test video + 440Hz sine audio
        let genRes = try await ProcessRunner.run(
            executable: ffmpeg,
            arguments: [
                "-y", "-hide_banner", "-loglevel", "error",
                "-f", "lavfi", "-i", "testsrc=duration=0.6:size=160x120:rate=15",
                "-f", "lavfi", "-i", "sine=frequency=440:duration=0.6",
                "-c:v", "libx264", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-shortest",
                mp4URL.path
            ]
        )
        XCTAssertEqual(genRes.exitCode, 0, genRes.stderr)

        let item = await FormatDetector.inspect(url: mp4URL)!
        XCTAssertEqual(item.detectedFormat, .mp4)
        let options = ConversionOptions(quality: .compact)

        for target: FileFormat in [.mov, .webm, .gif, .webp, .mp3, .wav, .m4a, .png] {
            let outs = try await MediaConverter.convert(item: item, to: target, options: options) { _, _ in }
            XCTAssertEqual(outs.count, 1)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: outs[0].path)[.size] as? Int64) ?? 0
            XCTAssertGreaterThan(bytes, 100, "Failed output for \(target)")
        }

        // Also test WAV -> MP3 / FLAC / OGG / Opus / AIFF
        let wavURL = tmpDir.appendingPathComponent("clip.wav")
        let wavItem = await FormatDetector.inspect(url: wavURL)!
        XCTAssertEqual(wavItem.detectedFormat, .wav)

        for audioTarget: FileFormat in [.mp3, .flac, .ogg, .opus, .aiff] {
            let outs = try await MediaConverter.convert(item: wavItem, to: audioTarget, options: options) { _, _ in }
            XCTAssertEqual(outs.count, 1)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: outs[0].path)[.size] as? Int64) ?? 0
            XCTAssertGreaterThan(bytes, 100, "Failed audio output for \(audioTarget)")
        }
    }
}
