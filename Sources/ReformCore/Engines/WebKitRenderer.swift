import Foundation
import WebKit
import AppKit

@MainActor
public final class WebKitRenderer {
    public static let shared = WebKitRenderer()

    private init() {}

    // Content rule list that blocks all remote network loads (http/https/ws/ftp) from rendered documents.
    private static let blockRemoteContentRuleList = """
    [
      {"trigger":{"url-filter":"^https?://","url-filter-is-case-sensitive":false},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://","url-filter-is-case-sensitive":false},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ftp://","url-filter-is-case-sensitive":false},"action":{"type":"block"}}
    ]
    """

    private var cachedBlockRuleList: WKContentRuleList?
    private var didAttemptRuleListCompile = false

    /// Builds a locked-down WebView configuration: no persistent data store, remote network blocked,
    /// and JavaScript disabled unless the caller explicitly needs it (Lottie rendering only).
    private func makeConfiguration(allowsJavaScript: Bool) async throws -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = allowsJavaScript
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        if !didAttemptRuleListCompile {
            didAttemptRuleListCompile = true
            cachedBlockRuleList = await withCheckedContinuation { (continuation: CheckedContinuation<WKContentRuleList?, Never>) in
                WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "reform-block-remote-network",
                    encodedContentRuleList: Self.blockRemoteContentRuleList
                ) { ruleList, _ in
                    continuation.resume(returning: ruleList)
                }
            }
        }
        // Fail closed: never render untrusted documents/animations with network access available.
        guard let cachedBlockRuleList else {
            throw ConversionError.processFailed("Unable to initialize network blocking rules for safe rendering.")
        }
        config.userContentController.add(cachedBlockRuleList)
        return config
    }

    // MARK: - HTML -> PDF

    public func renderHTMLToPDF(html: String, baseURL: URL? = nil, pageSize: CGSize = CGSize(width: 612, height: 792)) async throws -> Data {
        let config = try await makeConfiguration(allowsJavaScript: false)

        let webView = WKWebView(frame: NSRect(origin: .zero, size: CGSize(width: pageSize.width, height: pageSize.height)), configuration: config)
        let loader = NavigationWaiter()
        webView.navigationDelegate = loader

        try await loader.loadHTML(html, baseURL: baseURL, in: webView)

        // Give WebKit a brief moment for layout & local font readiness (JavaScript is disabled)
        _ = try? await webView.evaluateJavaScript("document.fonts ? document.fonts.ready.then(() => true) : true")
        try? await Task.sleep(nanoseconds: 80_000_000)

        // Use default WKPDFConfiguration() to allow multi-page natural pagination
        let multiPageConfig = WKPDFConfiguration()
        return try await withCheckedThrowingContinuation { continuation in
            webView.createPDF(configuration: multiPageConfig) { result in
                continuation.resume(with: result)
            }
        }
    }

    // MARK: - SVG -> PNG Data

    public func renderSVGToPNG(svgURL: URL, targetSize: CGSize) async throws -> Data {
        let svgData = try Data(contentsOf: svgURL)
        guard let svgString = String(data: svgData, encoding: .utf8) else {
            throw ConversionError.invalidInput("Unable to decode SVG as UTF-8.")
        }

        guard targetSize.width.isFinite, targetSize.height.isFinite,
              targetSize.width > 0, targetSize.height > 0 else {
            throw ConversionError.invalidInput("Invalid SVG render size.")
        }
        let w = Int(min(8192, max(1, targetSize.width.rounded())))
        let h = Int(min(8192, max(1, targetSize.height.rounded())))

        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body {
            margin: 0;
            padding: 0;
            width: \(w)px;
            height: \(h)px;
            background: transparent;
            overflow: hidden;
            display: flex;
            align-items: center;
            justify-content: center;
          }
          svg {
            width: \(w)px;
            height: \(h)px;
            display: block;
          }
        </style>
        </head>
        <body>
        \(svgString)
        </body>
        </html>
        """

        let config = try await makeConfiguration(allowsJavaScript: false)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: w, height: h), configuration: config)
        webView.setValue(false, forKey: "drawsBackground")

        let loader = NavigationWaiter()
        webView.navigationDelegate = loader
        try await loader.loadHTML(html, baseURL: svgURL.deletingLastPathComponent(), in: webView)

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(x: 0, y: 0, width: w, height: h)
        snapConfig.snapshotWidth = NSNumber(value: w)

        let image = try await webView.takeSnapshot(configuration: snapConfig)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw ConversionError.processFailed("Failed allocating bitmap for SVG.")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw ConversionError.processFailed("Failed to encode rendered SVG as PNG.")
        }
        return pngData
    }

    // MARK: - Lottie JSON -> PNG Frame Sequence

    public func renderLottieFrames(
        lottieJSONString: String,
        width: Int,
        height: Int,
        fps: Double,
        totalDuration: Double,
        singleFrame: Bool = false,
        onFrame: @escaping @Sendable (Int, Int, Data) async throws -> Void
    ) async throws {
        guard let lottieJSURL = ToolLocator.resourceURL(named: "lottie.min", withExtension: "js"),
              let lottieJS = try? String(contentsOf: lottieJSURL, encoding: .utf8) else {
            throw ConversionError.missingTool(name: "lottie.min.js", hint: "Lottie renderer resource is missing from bundle.")
        }

        let w = max(16, min(8192, width))
        let h = max(16, min(8192, height))
        let safeFPS = max(1.0, min(60.0, fps))
        let frameCount: Int
        if singleFrame {
            frameCount = 1
        } else {
            let rawFrameCount = (totalDuration * safeFPS).rounded()
            guard rawFrameCount.isFinite, rawFrameCount >= 1, rawFrameCount <= 10_000 else {
                throw ConversionError.invalidInput("Animation is too long to render safely.")
            }
            frameCount = max(1, Int(rawFrameCount))
        }

        // Escape JSON string safely via JSONSerialization as a single-element array
        let wrapperData = try JSONSerialization.data(withJSONObject: [lottieJSONString], options: [])
        let wrapperLiteral = String(data: wrapperData, encoding: .utf8) ?? "[\"{}\"]"

        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body { margin: 0; padding: 0; background: transparent; overflow: hidden; }
          #stage { width: \(w)px; height: \(h)px; }
        </style>
        </head>
        <body>
        <div id="stage"></div>
        <script>\(lottieJS)</script>
        <script>
          const rawJson = \(wrapperLiteral)[0];
          const animData = JSON.parse(rawJson);
          const container = document.getElementById('stage');
          window._anim = lottie.loadAnimation({
            container: container,
            renderer: 'canvas',
            loop: false,
            autoplay: false,
            animationData: animData,
            rendererSettings: {
              clearCanvas: true,
              preserveAspectRatio: 'xMidYMid meet',
              dpr: 1
            }
          });
          window._totalFrames = Math.max(1, (window._anim.totalFrames || (animData.op - animData.ip) || 1));
          window._renderFrameAt = function(progressFraction) {
            const target = Math.min(window._totalFrames - 0.001, Math.max(0, progressFraction * window._totalFrames));
            window._anim.goToAndStop(target, true);
            const canvas = container.querySelector('canvas');
            if (!canvas) { throw new Error('Lottie canvas not initialized'); }
            return canvas.toDataURL('image/png');
          };
        </script>
        </body>
        </html>
        """

        // Lottie rendering needs JavaScript for the bundled lottie-web runtime, but remote
        // network loads remain blocked and the data store is ephemeral.
        let config = try await makeConfiguration(allowsJavaScript: true)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: w, height: h), configuration: config)
        let loader = NavigationWaiter()
        webView.navigationDelegate = loader
        try await loader.loadHTML(html, baseURL: nil, in: webView)

        // Wait briefly for Lottie canvas initialization
        for _ in 0..<20 {
            let ready = (try? await webView.evaluateJavaScript("Boolean(document.querySelector('#stage canvas'))") as? Bool) ?? false
            if ready { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        for index in 0..<frameCount {
            try Task.checkCancellation()
            let fraction = frameCount == 1 ? 0.5 : Double(index) / Double(frameCount)
            guard let dataURL = try await webView.evaluateJavaScript("window._renderFrameAt(\(fraction))") as? String,
                  let commaRange = dataURL.range(of: "base64,") else {
                throw ConversionError.processFailed("Lottie frame rendering failed at frame \(index + 1).")
            }
            let base64 = String(dataURL[commaRange.upperBound...])
            guard let pngData = Data(base64Encoded: base64) else {
                throw ConversionError.processFailed("Failed to decode rendered Lottie frame \(index + 1).")
            }
            try await onFrame(index, frameCount, pngData)
        }
    }
}

@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?

    func loadHTML(_ html: String, baseURL: URL?, in webView: WKWebView, timeoutSeconds: Double = 20) async throws {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            self.timeoutTask?.cancel()
            self.timeoutTask = Task { @MainActor [weak self, weak webView] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                webView?.stopLoading()
                self.finish(throwing: ConversionError.processFailed("Timed out while rendering the document."))
            }
            webView.loadHTMLString(html, baseURL: baseURL)
        }
    }

    private func finish(throwing error: Error? = nil) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let cont = continuation else { return }
        continuation = nil
        if let error {
            cont.resume(throwing: error)
        } else {
            cont.resume()
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Only allow local/inert schemes; cancel remote and hand-off style navigations.
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? "about"
        if ["about", "file", "data", "blob"].contains(scheme) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(throwing: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(throwing: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(throwing: ConversionError.processFailed("The web content process terminated unexpectedly."))
    }
}
