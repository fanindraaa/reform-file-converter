import Foundation
import AppKit
import PDFKit

public enum DocumentConverter {
    public static func convert(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        // 1. PDF -> Images or Text/Word
        if item.detectedFormat == .pdf {
            if target.category == .image {
                return try await convertPDFToImages(item: item, to: target, options: options, onProgress: onProgress)
            }
            return try await convertPDFToDocument(item: item, to: target, options: options, onProgress: onProgress)
        }

        // 2. Document / Markup -> PDF
        if target == .pdf {
            return try await convertToPDF(item: item, options: options, onProgress: onProgress)
        }

        // 3. Document -> Markdown
        if target == .md {
            return try await convertToMarkdown(item: item, options: options, onProgress: onProgress)
        }

        // 4. Markdown -> HTML / Word / RTF / TXT
        if item.detectedFormat == .md {
            return try await convertMarkdown(item: item, to: target, options: options, onProgress: onProgress)
        }

        // 5. Native textutil matrix (docx, doc, odt, rtf, html, txt)
        let textutil = try ToolLocator.require(.textutil)
        let textutilFmt = try textutilFormat(for: target)
        let destURL = options.destinationURL(for: item.url, targetFormat: target)

        onProgress(0.4, "Converting \(item.detectedFormat.shortName) to \(target.shortName)…")
        try await AtomicOutput.produce(at: destURL) { tempURL in
            let res = try await ProcessRunner.run(
                executable: textutil,
                arguments: ["-convert", textutilFmt, item.url.path, "-output", tempURL.path]
            )
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("textutil failed: \(res.stderr)")
            }
        }
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - PDF -> Images

    private static func convertPDFToImages(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        guard let doc = PDFDocument(url: item.url), doc.pageCount > 0 else {
            throw ConversionError.invalidInput("Unable to open PDF or PDF has 0 pages.")
        }

        let scale: CGFloat
        switch options.quality {
        case .compact: scale = 1.5
        case .balanced: scale = 2.0
        case .high: scale = 2.5
        case .lossless: scale = 3.0
        }

        let pageCount = doc.pageCount
        guard pageCount <= 5000 else {
            throw ConversionError.invalidInput("PDF has too many pages to render.")
        }
        var outputs: [URL] = []

        for pageIndex in 0..<pageCount {
            try Task.checkCancellation()
            onProgress(Double(pageIndex) / Double(pageCount), "Rendering page \(pageIndex + 1) of \(pageCount)…")
            guard let page = doc.page(at: pageIndex) else { continue }

            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width.isFinite, bounds.height.isFinite,
                  bounds.width > 0, bounds.height > 0 else { continue }
            let rawW = bounds.width * scale
            let rawH = bounds.height * scale
            guard rawW.isFinite, rawH.isFinite, rawW <= 200_000, rawH <= 200_000 else {
                throw ConversionError.invalidInput("PDF page dimensions are too large to render.")
            }
            let pxW = max(1, Int(rawW.rounded()))
            let pxH = max(1, Int(rawH.rounded()))
            let requested = options.resize.targetPixelSize(for: pxW, height: pxH)
            let scaled: (width: Int, height: Int)
            let maxSide = 10_000
            if requested.width > maxSide || requested.height > maxSide {
                let ratio = Double(maxSide) / Double(max(requested.width, requested.height))
                scaled = (max(1, Int((Double(requested.width) * ratio).rounded())),
                          max(1, Int((Double(requested.height) * ratio).rounded())))
            } else {
                scaled = requested
            }

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: scaled.width,
                height: scaled.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw ConversionError.processFailed("Failed creating graphics context for PDF page.")
            }

            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: scaled.width, height: scaled.height))

            let scaleX = CGFloat(scaled.width) / bounds.width
            let scaleY = CGFloat(scaled.height) / bounds.height
            ctx.saveGState()
            ctx.scaleBy(x: scaleX, y: scaleY)
            ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()

            guard let cgImage = ctx.makeImage() else { continue }
            let suffix = pageCount == 1 ? nil : String(format: "_page_%02d", pageIndex + 1)
            let destURL = options.destinationURL(for: item.url, targetFormat: target, suffix: suffix)
            try await ImageConverter.writeCGImage(cgImage, to: destURL, format: target, options: options)
            outputs.append(destURL)
        }

        onProgress(1.0, nil)
        return outputs
    }

    // MARK: - PDF -> Text / Document

    private static func convertPDFToDocument(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        guard let doc = PDFDocument(url: item.url) else {
            throw ConversionError.invalidInput("Unable to open PDF document.")
        }

        onProgress(0.3, "Extracting PDF text…")
        var pageTexts: [String] = []
        for i in 0..<doc.pageCount {
            if let text = doc.page(at: i)?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pageTexts.append(text)
            }
        }
        let fullText = pageTexts.joined(separator: "\n\n")
        let destURL = options.destinationURL(for: item.url, targetFormat: target)

        if target == .txt {
            try fullText.write(to: destURL, atomically: true, encoding: .utf8)
            onProgress(1.0, nil)
            return [destURL]
        }

        if target == .md {
            let mdText = pageTexts.enumerated().map { idx, body in
                doc.pageCount > 1 ? "## Page \(idx + 1)\n\n\(body)" : body
            }.joined(separator: "\n\n---\n\n")
            try mdText.write(to: destURL, atomically: true, encoding: .utf8)
            onProgress(1.0, nil)
            return [destURL]
        }

        let htmlBody = pageTexts.map { text -> String in
            let paras = text.components(separatedBy: "\n\n")
                .map { "<p>\(escapeHTML($0).replacingOccurrences(of: "\n", with: "<br>"))</p>" }
                .joined(separator: "\n")
            return paras
        }.joined(separator: "\n<hr>\n")

        let html = wrapDocumentHTML(title: item.url.deletingPathExtension().lastPathComponent, body: htmlBody)
        if target == .html {
            try html.write(to: destURL, atomically: true, encoding: .utf8)
            onProgress(1.0, nil)
            return [destURL]
        }

        let textutil = try ToolLocator.require(.textutil)
        let fmt = try textutilFormat(for: target)
        let tmpHTML = FileManager.default.temporaryDirectory.appendingPathComponent("reform_pdf_\(UUID().uuidString).html")
        try html.write(to: tmpHTML, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpHTML) }

        onProgress(0.65, "Generating \(target.shortName)…")
        try await AtomicOutput.produce(at: destURL) { tempURL in
            let res = try await ProcessRunner.run(executable: textutil, arguments: ["-convert", fmt, tmpHTML.path, "-output", tempURL.path])
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("textutil failed: \(res.stderr)")
            }
        }
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - Documents / Markup -> PDF

    private static func convertToPDF(
        item: DroppedItem,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let destURL = options.destinationURL(for: item.url, targetFormat: .pdf)
        onProgress(0.25, "Preparing document layout…")

        let html: String
        var baseURL: URL? = item.url.deletingLastPathComponent()

        switch item.detectedFormat {
        case .html:
            html = try readTextFile(at: item.url)
        case .md:
            let md = try readTextFile(at: item.url)
            html = renderMarkdownToHTML(md, title: item.url.deletingPathExtension().lastPathComponent)
        case .txt:
            let txt = try readTextFile(at: item.url)
            let body = "<pre style=\"white-space: pre-wrap; word-wrap: break-word; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; line-height: 1.55;\">\(escapeHTML(txt))</pre>"
            html = wrapDocumentHTML(title: item.url.deletingPathExtension().lastPathComponent, body: body)
        default:
            // Word / RTF / ODT -> HTML via textutil (preserves styling & embedded assets)
            let textutil = try ToolLocator.require(.textutil)
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_doc2pdf_\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let tmpHTML = tmpDir.appendingPathComponent("doc.html")
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let res = try await ProcessRunner.run(executable: textutil, arguments: ["-convert", "html", item.url.path, "-output", tmpHTML.path])
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("Failed reading \(item.detectedFormat.shortName): \(res.stderr)")
            }
            let rawHTML = try readTextFile(at: tmpHTML)
            html = injectPrintStyles(into: rawHTML)
            baseURL = tmpDir
        }

        onProgress(0.65, "Rendering PDF…")
        let pdfData = try await WebKitRenderer.shared.renderHTMLToPDF(html: html, baseURL: baseURL)
        try pdfData.write(to: destURL, options: .atomic)
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - Markdown <-> Docs

    private static func convertMarkdown(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let md = try readTextFile(at: item.url)
        let destURL = options.destinationURL(for: item.url, targetFormat: target)

        if target == .txt {
            // Strip basic markdown syntax cleanly
            let plain = md
                .replacingOccurrences(of: #"(?m)^#{1,6}\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\*\*(.*?)\*\*"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"\*(.*?)\*"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
            try plain.write(to: destURL, atomically: true, encoding: .utf8)
            onProgress(1.0, nil)
            return [destURL]
        }

        let html = renderMarkdownToHTML(md, title: item.url.deletingPathExtension().lastPathComponent)
        if target == .html {
            try html.write(to: destURL, atomically: true, encoding: .utf8)
            onProgress(1.0, nil)
            return [destURL]
        }

        let textutil = try ToolLocator.require(.textutil)
        let fmt = try textutilFormat(for: target)
        let tmpHTML = FileManager.default.temporaryDirectory.appendingPathComponent("reform_md_\(UUID().uuidString).html")
        try html.write(to: tmpHTML, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpHTML) }

        onProgress(0.6, "Converting to \(target.shortName)…")
        try await AtomicOutput.produce(at: destURL) { tempURL in
            let res = try await ProcessRunner.run(executable: textutil, arguments: ["-convert", fmt, tmpHTML.path, "-output", tempURL.path])
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("textutil failed: \(res.stderr)")
            }
        }
        onProgress(1.0, nil)
        return [destURL]
    }

    private static func convertToMarkdown(
        item: DroppedItem,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let destURL = options.destinationURL(for: item.url, targetFormat: .md)
        onProgress(0.4, "Extracting content…")

        let htmlString: String
        if item.detectedFormat == .html {
            htmlString = try readTextFile(at: item.url)
        } else if item.detectedFormat == .txt {
            let txt = try readTextFile(at: item.url)
            try txt.write(to: destURL, atomically: true, encoding: .utf8)
            onProgress(1.0, nil)
            return [destURL]
        } else {
            let textutil = try ToolLocator.require(.textutil)
            let tmpHTML = FileManager.default.temporaryDirectory.appendingPathComponent("reform_2md_\(UUID().uuidString).html")
            defer { try? FileManager.default.removeItem(at: tmpHTML) }
            let res = try await ProcessRunner.run(executable: textutil, arguments: ["-convert", "html", item.url.path, "-output", tmpHTML.path])
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("textutil failed: \(res.stderr)")
            }
            htmlString = try readTextFile(at: tmpHTML)
        }

        let markdown = htmlToSimpleMarkdown(htmlString)
        try markdown.write(to: destURL, atomically: true, encoding: .utf8)
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - Helpers

    /// Reads a text document with a size cap and common encoding fallbacks, surfacing
    /// read failures instead of silently producing an empty output.
    private static func readTextFile(at url: URL) throws -> String {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > 100 * 1024 * 1024 {
            throw ConversionError.invalidInput("Document is too large to convert (maximum 100 MB).")
        }
        let data = try Data(contentsOf: url)
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        if let latin1 = String(data: data, encoding: .isoLatin1) { return latin1 }
        throw ConversionError.invalidInput("Unable to read text from '\(url.lastPathComponent)'.")
    }

    private static func textutilFormat(for format: FileFormat) throws -> String {
        switch format {
        case .txt: return "txt"
        case .rtf: return "rtf"
        case .html: return "html"
        case .doc: return "doc"
        case .docx: return "docx"
        case .odt: return "odt"
        default: throw ConversionError.unsupportedConversion(from: .txt, to: format)
        }
    }

    public static func renderMarkdownToHTML(_ markdown: String, title: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var bodyParts: [String] = []
        var inCodeBlock = false
        var codeBuffer: [String] = []
        var inList = false

        func closeListIfOpen() {
            if inList {
                bodyParts.append("</ul>")
                inList = false
            }
        }

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                closeListIfOpen()
                if inCodeBlock {
                    bodyParts.append("<pre><code>\(escapeHTML(codeBuffer.joined(separator: "\n")))</code></pre>")
                    codeBuffer.removeAll()
                    inCodeBlock = false
                } else {
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                codeBuffer.append(line)
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                closeListIfOpen()
                continue
            }

            if trimmed == "---" || trimmed == "***" {
                closeListIfOpen()
                bodyParts.append("<hr>")
            } else if trimmed.hasPrefix("### ") {
                closeListIfOpen()
                bodyParts.append("<h3>\(inlineMarkdown(String(trimmed.dropFirst(4))))</h3>")
            } else if trimmed.hasPrefix("## ") {
                closeListIfOpen()
                bodyParts.append("<h2>\(inlineMarkdown(String(trimmed.dropFirst(3))))</h2>")
            } else if trimmed.hasPrefix("# ") {
                closeListIfOpen()
                bodyParts.append("<h1>\(inlineMarkdown(String(trimmed.dropFirst(2))))</h1>")
            } else if trimmed.hasPrefix("> ") {
                closeListIfOpen()
                bodyParts.append("<blockquote>\(inlineMarkdown(String(trimmed.dropFirst(2))))</blockquote>")
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if !inList {
                    bodyParts.append("<ul>")
                    inList = true
                }
                bodyParts.append("<li>\(inlineMarkdown(String(trimmed.dropFirst(2))))</li>")
            } else {
                closeListIfOpen()
                bodyParts.append("<p>\(inlineMarkdown(trimmed))</p>")
            }
        }
        closeListIfOpen()
        if inCodeBlock && !codeBuffer.isEmpty {
            bodyParts.append("<pre><code>\(escapeHTML(codeBuffer.joined(separator: "\n")))</code></pre>")
        }
        return wrapDocumentHTML(title: title, body: bodyParts.joined(separator: "\n"))
    }

    private static func inlineMarkdown(_ text: String) -> String {
        var s = escapeHTML(text)
        s = s.replacingOccurrences(of: #"`([^`]+)`"#, with: "<code>$1</code>", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\*([^*]+)\*"#, with: "<em>$1</em>", options: .regularExpression)
        s = sanitizeMarkdownLinks(in: s)
        return s
    }

    /// Converts `[label](href)` into an anchor only when the URL scheme is safe
    /// (http, https, mailto, or a relative link). Dangerous schemes like `javascript:`
    /// are reduced to plain label text.
    private static func sanitizeMarkdownLinks(in text: String) -> String {
        let pattern = #"\[([^\]]+)\]\(([^)]+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard match.numberOfRanges == 3 else { continue }
            let label = ns.substring(with: match.range(at: 1))
            let href = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = href.lowercased()
            var isSafe = true
            if let colon = lowered.firstIndex(of: ":") {
                let prefix = lowered[..<colon]
                if !prefix.contains("/") && !prefix.contains("?") && !prefix.contains("#") {
                    let scheme = prefix.filter { !$0.isWhitespace && !$0.isNewline }
                    isSafe = ["http", "https", "mailto"].contains(scheme)
                }
            }
            let replacement = isSafe ? "<a href=\"\(href)\">\(label)</a>" : label
            if let range = Range(match.range, in: result) {
                result.replaceSubrange(range, with: replacement)
            }
        }
        return result
    }

    private static func htmlToSimpleMarkdown(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: #"(?is)<style[^>]*>.*?</style>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<script[^>]*>.*?</script>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<h1[^>]*>(.*?)</h1>"#, with: "\n# $1\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<h2[^>]*>(.*?)</h2>"#, with: "\n## $1\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<h3[^>]*>(.*?)</h3>"#, with: "\n### $1\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<li[^>]*>(.*?)</li>"#, with: "- $1\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<(strong|b)[^>]*>(.*?)</\1>"#, with: "**$2**", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<(em|i)[^>]*>(.*?)</\1>"#, with: "*$2*", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<code[^>]*>(.*?)</code>"#, with: "`$1`", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)</p>"#, with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)<[^>]+>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let lines = s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func wrapDocumentHTML(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
          @page { margin: 28pt 36pt; }
          body {
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
            font-size: 13px;
            line-height: 1.6;
            color: #1d1d1f;
            max-width: 720px;
            margin: 24px auto;
            padding: 0 16px;
          }
          h1, h2, h3 { font-weight: 600; margin-top: 1.2em; margin-bottom: 0.4em; }
          h1 { font-size: 22px; border-bottom: 1px solid #e5e5ea; padding-bottom: 6px; }
          h2 { font-size: 17px; }
          h3 { font-size: 14px; }
          code { background: #f2f2f7; padding: 2px 5px; border-radius: 4px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
          pre { background: #f5f5f7; padding: 12px 14px; border-radius: 8px; overflow-x: auto; }
          pre code { background: none; padding: 0; }
          blockquote { border-left: 3px solid #007aff; margin: 12px 0; padding: 4px 12px; color: #555; }
          table { border-collapse: collapse; width: 100%; margin: 12px 0; font-size: 12px; }
          th, td { border: 1px solid #d1d1d6; padding: 6px 10px; text-align: left; }
          th { background: #f2f2f7; font-weight: 600; }
          img { max-width: 100%; height: auto; }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    private static func injectPrintStyles(into html: String) -> String {
        let style = """
        <style>
          @page { margin: 28pt 36pt; }
          body { max-width: 720px; margin: 20px auto; padding: 0 12px; }
          img { max-width: 100%; height: auto; }
        </style>
        """
        if let range = html.range(of: "</head>", options: .caseInsensitive) {
            var copy = html
            copy.insert(contentsOf: style, at: range.lowerBound)
            return copy
        }
        return style + html
    }
}
