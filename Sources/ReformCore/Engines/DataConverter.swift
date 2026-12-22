import Foundation

public enum DataConverter {
    public static func convert(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        onProgress(0.25, "Parsing \(item.detectedFormat.shortName)…")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: item.url.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > 100 * 1024 * 1024 {
            throw ConversionError.invalidInput("Data file is too large to convert (maximum 100 MB).")
        }
        let rawData = try Data(contentsOf: item.url)

        let parsed = try parseData(rawData, format: item.detectedFormat)
        let destURL = options.destinationURL(for: item.url, targetFormat: target)

        onProgress(0.65, "Formatting as \(target.shortName)…")

        switch target {
        case .json, .lottieJson:
            let outData = try encodeJSON(parsed, pretty: options.quality != .compact)
            try outData.write(to: destURL, options: .atomic)

        case .yaml:
            let yamlText = encodeYAML(parsed)
            try yamlText.write(to: destURL, atomically: true, encoding: .utf8)

        case .csv:
            let csvText = encodeDelimited(parsed, delimiter: ",")
            try csvText.write(to: destURL, atomically: true, encoding: .utf8)

        case .tsv:
            let tsvText = encodeDelimited(parsed, delimiter: "\t")
            try tsvText.write(to: destURL, atomically: true, encoding: .utf8)

        case .plist:
            let sanitized = sanitizeForPlist(parsed)
            let plistData = try PropertyListSerialization.data(fromPropertyList: sanitized, format: .xml, options: 0)
            try plistData.write(to: destURL, options: .atomic)

        case .xml:
            let xmlText = encodeXML(parsed, rootName: sanitizeXMLTag(item.url.deletingPathExtension().lastPathComponent))
            try xmlText.write(to: destURL, atomically: true, encoding: .utf8)

        case .toml:
            let tomlText = encodeTOML(parsed)
            try tomlText.write(to: destURL, atomically: true, encoding: .utf8)

        case .md:
            let mdText = encodeMarkdown(parsed, title: item.url.deletingPathExtension().lastPathComponent)
            try mdText.write(to: destURL, atomically: true, encoding: .utf8)

        case .html:
            let htmlText = encodeHTML(parsed, title: item.url.deletingPathExtension().lastPathComponent)
            try htmlText.write(to: destURL, atomically: true, encoding: .utf8)

        case .txt:
            let outData = try encodeJSON(parsed, pretty: true)
            try outData.write(to: destURL, options: .atomic)

        case .pdf:
            let htmlText = encodeHTML(parsed, title: item.url.deletingPathExtension().lastPathComponent)
            let pdfData = try await WebKitRenderer.shared.renderHTMLToPDF(html: htmlText)
            try pdfData.write(to: destURL, options: .atomic)

        default:
            throw ConversionError.unsupportedConversion(from: item.detectedFormat, to: target)
        }

        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - Parsing

    public static func parseData(_ data: Data, format: FileFormat) throws -> Any {
        switch format {
        case .json, .lottieJson:
            return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])

        case .plist:
            var fmt = PropertyListSerialization.PropertyListFormat.xml
            return try PropertyListSerialization.propertyList(from: data, options: [], format: &fmt)

        case .csv:
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw ConversionError.invalidInput("Unable to decode CSV text.")
            }
            return parseDelimited(text, delimiter: ",")

        case .tsv:
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw ConversionError.invalidInput("Unable to decode TSV text.")
            }
            return parseDelimited(text, delimiter: "\t")

        case .xml:
            // Reject entity declarations entirely: libxml2 still expands internal entities
            // ("billion laughs" memory exhaustion) even when external entities are disabled.
            if containsXMLEntityDeclaration(data) {
                throw ConversionError.invalidInput("XML files containing DTD entity declarations are not supported.")
            }
            // Never resolve external entities: prevents XXE local file disclosure / SSRF.
            let doc = try XMLDocument(data: data, options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever])
            guard let root = doc.rootElement() else {
                throw ConversionError.invalidInput("XML file has no root element.")
            }
            return xmlElementToObject(root)

        case .yaml:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ConversionError.invalidInput("Unable to decode YAML as UTF-8.")
            }
            return try parseYAML(text)

        case .toml:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ConversionError.invalidInput("Unable to decode TOML as UTF-8.")
            }
            return parseTOML(text)

        default:
            throw ConversionError.unsupportedConversion(from: format, to: .json)
        }
    }

    /// Detects `<!ENTITY` in UTF-8/16/32 input before handing the bytes to libxml2.
    private static func containsXMLEntityDeclaration(_ data: Data) -> Bool {
        let marker = "<!ENTITY"
        let encodings: [String.Encoding] = [
            .utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian
        ]
        for encoding in encodings {
            if let needle = marker.data(using: encoding), data.range(of: needle) != nil {
                return true
            }
        }
        return false
    }

    // MARK: - JSON Encoding

    private static func encodeJSON(_ object: Any, pretty: Bool) throws -> Data {
        let valid = normalizeForJSON(object)
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try JSONSerialization.data(withJSONObject: valid, options: opts)
    }

    private static func normalizeForJSON(_ obj: Any) -> Any {
        if let dict = obj as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = normalizeForJSON(v) }
            return out
        }
        if let arr = obj as? [Any] {
            return arr.map { normalizeForJSON($0) }
        }
        if let date = obj as? Date {
            return ISO8601DateFormatter().string(from: date)
        }
        if let data = obj as? Data {
            return data.base64EncodedString()
        }
        if obj is String || obj is NSNumber || obj is NSNull {
            return obj
        }
        return String(describing: obj)
    }

    private static func sanitizeForPlist(_ obj: Any) -> Any {
        if let dict = obj as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict {
                if v is NSNull { continue }
                out[k] = sanitizeForPlist(v)
            }
            return out
        }
        if let arr = obj as? [Any] {
            return arr.compactMap { $0 is NSNull ? nil : sanitizeForPlist($0) }
        }
        if obj is NSNull { return "" }
        return obj
    }

    // MARK: - CSV / TSV (RFC 4180)

    public static func parseDelimited(_ rawText: String, delimiter: Character) -> [[String: Any]] {
        var text = rawText
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let rows = parseCSVRows(text, delimiter: delimiter)
        guard let headers = rows.first, !headers.isEmpty else { return [] }

        var result: [[String: Any]] = []
        for row in rows.dropFirst() {
            if row.count == 1 && row[0].isEmpty { continue }
            var dict: [String: Any] = [:]
            for (idx, key) in headers.enumerated() {
                let cleanKey = key.isEmpty ? "col_\(idx + 1)" : key
                let rawVal = idx < row.count ? row[idx] : ""
                dict[cleanKey] = inferScalar(rawVal)
            }
            result.append(dict)
        }
        return result
    }

    private static func parseCSVRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var buffered: Character? = iterator.next()

        while let ch = buffered {
            let next = iterator.next()
            if inQuotes {
                if ch == "\"" {
                    if next == "\"" {
                        currentField.append("\"")
                        buffered = iterator.next()
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\r" && next == "\n" {
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                    buffered = iterator.next()
                    continue
                } else if ch == "\n" || ch == "\r" {
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
            buffered = next
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }
        return rows
    }

    public static func encodeDelimited(_ object: Any, delimiter: String) -> String {
        let rows: [[String: Any]]
        if let arr = object as? [[String: Any]] {
            rows = arr.map { flattenDictionary($0) }
        } else if let arr = object as? [Any] {
            rows = arr.map { item -> [String: Any] in
                if let d = item as? [String: Any] { return flattenDictionary(d) }
                return ["value": item]
            }
        } else if let dict = object as? [String: Any] {
            rows = [flattenDictionary(dict)]
        } else {
            rows = [["value": object]]
        }

        var headerSet = Set<String>()
        var headers: [String] = []
        for row in rows {
            for key in row.keys.sorted() where headerSet.insert(key).inserted {
                headers.append(key)
            }
        }
        guard !headers.isEmpty else { return "" }

        var lines: [String] = []
        lines.append(headers.map { escapeCSVField($0, delimiter: delimiter) }.joined(separator: delimiter))
        for row in rows {
            let line = headers.map { key -> String in
                let val = row[key].map(scalarToString) ?? ""
                return escapeCSVField(val, delimiter: delimiter)
            }.joined(separator: delimiter)
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func flattenDictionary(_ dict: [String: Any], prefix: String = "") -> [String: Any] {
        var flat: [String: Any] = [:]
        for (k, v) in dict {
            let key = prefix.isEmpty ? k : "\(prefix).\(k)"
            if let nested = v as? [String: Any] {
                for (nk, nv) in flattenDictionary(nested, prefix: key) {
                    flat[nk] = nv
                }
            } else if let arr = v as? [Any] {
                if let jsonData = try? JSONSerialization.data(withJSONObject: normalizeForJSON(arr)),
                   let jsonStr = String(data: jsonData, encoding: .utf8) {
                    flat[key] = jsonStr
                }
            } else {
                flat[key] = v
            }
        }
        return flat
    }

    private static func escapeCSVField(_ field: String, delimiter: String) -> String {
        // Neutralize spreadsheet formula injection (=, +, -, @, tab, CR) while leaving
        // ordinary negative numbers and plain numeric values untouched.
        var safeField = field
        let trimmed = field.trimmingCharacters(in: .whitespaces)
        if let first = trimmed.first, ["=", "+", "-", "@"].contains(first),
           Double(trimmed) == nil {
            safeField = "'" + field
        } else if let first = field.first, first == "\t" || first == "\r" {
            safeField = "'" + field
        }
        if safeField.contains(delimiter) || safeField.contains("\"") || safeField.contains("\n") || safeField.contains("\r") {
            return "\"" + safeField.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return safeField
    }

    // MARK: - YAML Parser & Encoder

    public static func parseYAML(_ text: String) throws -> Any {
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let lines: [(indent: Int, content: String)] = rawLines.compactMap { raw in
            let stripped = stripYAMLComment(raw)
            let trimmed = stripped.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "---" || trimmed == "..." { return nil }
            let indent = stripped.prefix(while: { $0 == " " }).count
            return (indent, trimmed)
        }
        guard !lines.isEmpty else { return [String: Any]() }
        var index = 0
        return parseYAMLNode(lines: lines, index: &index, minIndent: 0)
    }

    private static func parseYAMLNode(lines: [(indent: Int, content: String)], index: inout Int, minIndent: Int) -> Any {
        guard index < lines.count else { return NSNull() }
        let first = lines[index]
        if first.content.hasPrefix("- ") || first.content == "-" {
            return parseYAMLArray(lines: lines, index: &index, arrayIndent: first.indent)
        }
        if splitYAMLKeyValue(first.content) != nil {
            return parseYAMLMap(lines: lines, index: &index, mapIndent: first.indent)
        }
        index += 1
        return parseYAMLScalar(first.content)
    }

    private static func parseYAMLArray(lines: [(indent: Int, content: String)], index: inout Int, arrayIndent: Int) -> [Any] {
        var arr: [Any] = []
        while index < lines.count {
            let line = lines[index]
            if line.indent < arrayIndent || !(line.content.hasPrefix("- ") || line.content == "-") {
                break
            }
            if line.indent > arrayIndent { break }

            let rest = line.content == "-" ? "" : String(line.content.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            index += 1

            if rest.isEmpty {
                if index < lines.count && lines[index].indent > arrayIndent {
                    arr.append(parseYAMLNode(lines: lines, index: &index, minIndent: lines[index].indent))
                } else {
                    arr.append(NSNull())
                }
            } else if let (k, v) = splitYAMLKeyValue(rest) {
                var itemMap: [String: Any] = [:]
                if v.isEmpty {
                    if index < lines.count && lines[index].indent > arrayIndent + 1 {
                        itemMap[k] = parseYAMLNode(lines: lines, index: &index, minIndent: lines[index].indent)
                    } else {
                        itemMap[k] = NSNull()
                    }
                } else {
                    itemMap[k] = parseYAMLScalar(v)
                }
                if index < lines.count && lines[index].indent > arrayIndent && !lines[index].content.hasPrefix("- ") {
                    if let extra = parseYAMLNode(lines: lines, index: &index, minIndent: lines[index].indent) as? [String: Any] {
                        for (ek, ev) in extra { itemMap[ek] = ev }
                    }
                }
                arr.append(itemMap)
            } else {
                arr.append(parseYAMLScalar(rest))
            }
        }
        return arr
    }

    private static func parseYAMLMap(lines: [(indent: Int, content: String)], index: inout Int, mapIndent: Int) -> [String: Any] {
        var dict: [String: Any] = [:]
        while index < lines.count {
            let line = lines[index]
            if line.indent < mapIndent || line.content.hasPrefix("- ") || line.content == "-" {
                break
            }
            if line.indent > mapIndent { break }
            guard let (key, val) = splitYAMLKeyValue(line.content) else {
                index += 1
                continue
            }
            index += 1
            if val.isEmpty {
                if index < lines.count && (lines[index].indent > mapIndent || (lines[index].indent == mapIndent && lines[index].content.hasPrefix("- "))) {
                    dict[key] = parseYAMLNode(lines: lines, index: &index, minIndent: lines[index].indent)
                } else {
                    dict[key] = NSNull()
                }
            } else {
                dict[key] = parseYAMLScalar(val)
            }
        }
        return dict
    }

    private static func splitYAMLKeyValue(_ content: String) -> (String, String)? {
        var inSingle = false
        var inDouble = false
        for idx in content.indices {
            let ch = content[idx]
            if ch == "'" && !inDouble { inSingle.toggle() }
            else if ch == "\"" && !inSingle { inDouble.toggle() }
            else if ch == ":" && !inSingle && !inDouble {
                let nextIdx = content.index(after: idx)
                if nextIdx == content.endIndex || content[nextIdx] == " " {
                    let rawKey = String(content[..<idx]).trimmingCharacters(in: .whitespaces)
                    let key = unquote(rawKey)
                    let val = nextIdx == content.endIndex ? "" : String(content[nextIdx...]).trimmingCharacters(in: .whitespaces)
                    return (key, val)
                }
            }
        }
        return nil
    }

    private static func stripYAMLComment(_ line: String) -> String {
        var inSingle = false
        var inDouble = false
        for idx in line.indices {
            let ch = line[idx]
            if ch == "'" && !inDouble { inSingle.toggle() }
            else if ch == "\"" && !inSingle { inDouble.toggle() }
            else if ch == "#" && !inSingle && !inDouble {
                if idx == line.startIndex || line[line.index(before: idx)] == " " {
                    return String(line[..<idx])
                }
            }
        }
        return line
    }

    private static func parseYAMLScalar(_ raw: String) -> Any {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s == "null" || s == "~" { return NSNull() }
        if s.hasPrefix("[") && s.hasSuffix("]") {
            let inner = String(s.dropFirst().dropLast())
            if inner.trimmingCharacters(in: .whitespaces).isEmpty { return [Any]() }
            return splitTopLevel(inner, separator: ",").map { parseYAMLScalar($0) }
        }
        if s.hasPrefix("{") && s.hasSuffix("}") {
            let inner = String(s.dropFirst().dropLast())
            var map: [String: Any] = [:]
            for pair in splitTopLevel(inner, separator: ",") {
                if let (k, v) = splitYAMLKeyValue(pair) {
                    map[k] = parseYAMLScalar(v)
                }
            }
            return map
        }
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            return unquote(s)
        }
        return inferScalar(s)
    }

    public static func encodeYAML(_ object: Any, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        if let dict = object as? [String: Any] {
            if dict.isEmpty { return "{}" }
            return dict.keys.sorted().map { key in
                let safeKey = yamlKeyString(key)
                let val = dict[key]!
                if let nested = val as? [String: Any], !nested.isEmpty {
                    return "\(pad)\(safeKey):\n\(encodeYAML(nested, indent: indent + 1))"
                }
                if let arr = val as? [Any], !arr.isEmpty {
                    return "\(pad)\(safeKey):\n\(encodeYAML(arr, indent: indent + 1))"
                }
                return "\(pad)\(safeKey): \(yamlScalar(val))"
            }.joined(separator: "\n")
        }
        if let arr = object as? [Any] {
            if arr.isEmpty { return "[]" }
            return arr.map { item in
                if let nested = item as? [String: Any], !nested.isEmpty {
                    let sub = encodeYAML(nested, indent: indent + 1)
                    let trimmed = sub.trimmingCharacters(in: .whitespaces)
                    let lines = sub.components(separatedBy: "\n")
                    if let first = lines.first {
                        let firstClean = first.trimmingCharacters(in: .whitespaces)
                        let rest = lines.dropFirst().joined(separator: "\n")
                        return rest.isEmpty ? "\(pad)- \(firstClean)" : "\(pad)- \(firstClean)\n\(rest)"
                    }
                    return "\(pad)- \(trimmed)"
                }
                if let nestedArr = item as? [Any], !nestedArr.isEmpty {
                    return "\(pad)-\n\(encodeYAML(nestedArr, indent: indent + 1))"
                }
                return "\(pad)- \(yamlScalar(item))"
            }.joined(separator: "\n")
        }
        return "\(pad)\(yamlScalar(object))"
    }

    private static func yamlQuoted(_ raw: String) -> String {
        var escaped = ""
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    escaped += String(format: "\\u%04X", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(escaped)\""
    }

    private static func isPlainYAMLKey(_ key: String) -> Bool {
        guard let first = key.first, first.isLetter || first == "_" else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.")
        guard key.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        return !["true", "false", "null", "yes", "no", "on", "off"].contains(key.lowercased())
    }

    private static func yamlKeyString(_ key: String) -> String {
        isPlainYAMLKey(key) ? key : yamlQuoted(key)
    }

    private static func yamlScalar(_ val: Any) -> String {
        if val is NSNull { return "null" }
        if let num = val as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        if let str = val as? String {
            let lower = str.lowercased()
            let plainAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./ -")
            let startsSafely = str.first.map { $0.isLetter || $0 == "_" } ?? false
            let isPlain = !str.isEmpty
                && startsSafely
                && str == str.trimmingCharacters(in: .whitespaces)
                && !str.contains("  ")
                && str.unicodeScalars.allSatisfy({ plainAllowed.contains($0) })
                && !["true", "false", "null", "yes", "no", "on", "off"].contains(lower)
                && Double(str) == nil
                && !str.hasPrefix("0x")
            if isPlain { return str }
            return yamlQuoted(str)
        }
        if let arr = val as? [Any], arr.isEmpty { return "[]" }
        if let dict = val as? [String: Any], dict.isEmpty { return "{}" }
        return yamlQuoted(String(describing: val))
    }

    // MARK: - XML Parser & Encoder

    private static func xmlElementToObject(_ element: XMLElement) -> Any {
        var dict: [String: Any] = [:]
        if let attrs = element.attributes {
            for attr in attrs {
                if let name = attr.name, let val = attr.stringValue {
                    dict["@\(name)"] = inferScalar(val)
                }
            }
        }
        let children = element.children?.compactMap { $0 as? XMLElement } ?? []
        if children.isEmpty {
            let text = (element.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if dict.isEmpty {
                return inferScalar(text)
            }
            if !text.isEmpty {
                dict["#text"] = inferScalar(text)
            }
            return dict
        }

        for child in children {
            let key = child.name ?? "item"
            let val = xmlElementToObject(child)
            if let existing = dict[key] {
                if var arr = existing as? [Any] {
                    arr.append(val)
                    dict[key] = arr
                } else {
                    dict[key] = [existing, val]
                }
            } else {
                dict[key] = val
            }
        }
        return dict
    }

    private static func encodeXML(_ object: Any, rootName: String) -> String {
        let root = XMLElement(name: rootName)
        appendXMLValue(object, to: root, itemTag: "item")
        let doc = XMLDocument(rootElement: root)
        doc.version = "1.0"
        doc.characterEncoding = "UTF-8"
        return doc.xmlString(options: [.nodePrettyPrint]) + "\n"
    }

    private static func appendXMLValue(_ value: Any, to parent: XMLElement, itemTag: String) {
        if let dict = value as? [String: Any] {
            for key in dict.keys.sorted() {
                let childVal = dict[key]!
                if key.hasPrefix("@") {
                    let attrName = sanitizeXMLTag(String(key.dropFirst()))
                    if let attr = XMLNode.attribute(withName: attrName, stringValue: scalarToString(childVal)) as? XMLNode {
                        parent.addAttribute(attr)
                    }
                } else if key == "#text" {
                    parent.stringValue = scalarToString(childVal)
                } else if let arr = childVal as? [Any] {
                    let tag = sanitizeXMLTag(key)
                    for elem in arr {
                        let node = XMLElement(name: tag)
                        appendXMLValue(elem, to: node, itemTag: "item")
                        parent.addChild(node)
                    }
                } else {
                    let node = XMLElement(name: sanitizeXMLTag(key))
                    appendXMLValue(childVal, to: node, itemTag: "item")
                    parent.addChild(node)
                }
            }
        } else if let arr = value as? [Any] {
            for elem in arr {
                let node = XMLElement(name: itemTag)
                appendXMLValue(elem, to: node, itemTag: "item")
                parent.addChild(node)
            }
        } else {
            parent.stringValue = scalarToString(value)
        }
    }

    private static func sanitizeXMLTag(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        if cleaned.isEmpty { return "root" }
        if let first = cleaned.first, first.isNumber { return "n_\(cleaned)" }
        return cleaned
    }

    // MARK: - TOML Parser & Encoder

    public static func parseTOML(_ text: String) -> [String: Any] {
        var root: [String: Any] = [:]
        var currentPath: [String] = []
        var isArrayTable = false

        for rawLine in text.components(separatedBy: .newlines) {
            let line = stripYAMLComment(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("[[") && line.hasSuffix("]]") {
                let inner = String(line.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                currentPath = inner.split(separator: ".").map { unquote(String($0).trimmingCharacters(in: .whitespaces)) }
                isArrayTable = true
                ensureTOMLArrayEntry(path: currentPath, in: &root)
                continue
            }

            if line.hasPrefix("[") && line.hasSuffix("]") {
                let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                currentPath = inner.split(separator: ".").map { unquote(String($0).trimmingCharacters(in: .whitespaces)) }
                isArrayTable = false
                continue
            }

            if let eqIdx = line.firstIndex(of: "=") {
                let key = unquote(String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces))
                let rawVal = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
                let val = parseYAMLScalar(rawVal)
                setTOMLValue(val, key: key, path: currentPath, isArrayTable: isArrayTable, in: &root)
            }
        }
        return root
    }

    private static func ensureTOMLArrayEntry(path: [String], in root: inout [String: Any]) {
        guard let last = path.last else { return }
        if path.count == 1 {
            var arr = (root[last] as? [[String: Any]]) ?? []
            arr.append([:])
            root[last] = arr
        }
    }

    private static func setTOMLValue(_ value: Any, key: String, path: [String], isArrayTable: Bool, in root: inout [String: Any]) {
        if path.isEmpty {
            root[key] = value
            return
        }
        if isArrayTable && path.count == 1, var arr = root[path[0]] as? [[String: Any]], !arr.isEmpty {
            arr[arr.count - 1][key] = value
            root[path[0]] = arr
            return
        }
        var current = root
        func insert(_ dict: inout [String: Any], pathIdx: Int) {
            if pathIdx == path.count {
                dict[key] = value
                return
            }
            let seg = path[pathIdx]
            var sub = (dict[seg] as? [String: Any]) ?? [:]
            insert(&sub, pathIdx: pathIdx + 1)
            dict[seg] = sub
        }
        insert(&current, pathIdx: 0)
        root = current
    }

    private static func encodeTOML(_ object: Any) -> String {
        guard let dict = object as? [String: Any] else {
            return "value = \(tomlScalar(object))\n"
        }
        var lines: [String] = []
        emitTOMLTable(dict, path: [], into: &lines)
        return lines.joined(separator: "\n") + "\n"
    }

    private static func emitTOMLTable(_ dict: [String: Any], path: [String], into lines: inout [String]) {
        let keys = dict.keys.sorted()
        let scalarKeys = keys.filter { !(dict[$0] is [String: Any]) && !(dict[$0] is [[String: Any]]) }
        let tableKeys = keys.filter { dict[$0] is [String: Any] }
        let arrayTableKeys = keys.filter { dict[$0] is [[String: Any]] }

        if !path.isEmpty && (!scalarKeys.isEmpty || (tableKeys.isEmpty && arrayTableKeys.isEmpty)) {
            lines.append("[\(path.joined(separator: "."))]")
        }
        for k in scalarKeys {
            if let v = dict[k], !(v is NSNull) {
                lines.append("\(tomlKey(k)) = \(tomlScalar(v))")
            }
        }
        for k in tableKeys {
            if let sub = dict[k] as? [String: Any] {
                if !lines.isEmpty { lines.append("") }
                emitTOMLTable(sub, path: path + [tomlKey(k)], into: &lines)
            }
        }
        for k in arrayTableKeys {
            if let arr = dict[k] as? [[String: Any]] {
                let fullPath = (path + [tomlKey(k)]).joined(separator: ".")
                for entry in arr {
                    if !lines.isEmpty { lines.append("") }
                    lines.append("[[\(fullPath)]]")
                    for ek in entry.keys.sorted() {
                        if let ev = entry[ek], !(ev is NSNull) {
                            lines.append("\(tomlKey(ek)) = \(tomlScalar(ev))")
                        }
                    }
                }
            }
        }
    }

    private static func tomlKey(_ k: String) -> String {
        let valid = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        if !k.isEmpty && k.unicodeScalars.allSatisfy({ valid.contains($0) }) { return k }
        return tomlQuoted(k)
    }

    private static func tomlQuoted(_ raw: String) -> String {
        var escaped = ""
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    escaped += String(format: "\\u%04X", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(escaped)\""
    }

    private static func tomlScalar(_ val: Any) -> String {
        if let num = val as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        if let arr = val as? [Any] {
            return "[\(arr.map { tomlScalar($0) }.joined(separator: ", "))]"
        }
        if let dict = val as? [String: Any] {
            let pairs = dict.keys.sorted().compactMap { k -> String? in
                guard let v = dict[k], !(v is NSNull) else { return nil }
                return "\(tomlKey(k)) = \(tomlScalar(v))"
            }
            return "{ \(pairs.joined(separator: ", ")) }"
        }
        return tomlQuoted(scalarToString(val))
    }

    // MARK: - Markdown & HTML Renderers

    private static func encodeMarkdown(_ object: Any, title: String) -> String {
        if let rows = object as? [[String: Any]], !rows.isEmpty {
            let flatRows = rows.map { flattenDictionary($0) }
            var headers: [String] = []
            var seen = Set<String>()
            for r in flatRows {
                for k in r.keys.sorted() where seen.insert(k).inserted {
                    headers.append(k)
                }
            }
            var lines = [
                "# \(title)",
                "",
                "| " + headers.joined(separator: " | ") + " |",
                "| " + headers.map { _ in "---" }.joined(separator: " | ") + " |"
            ]
            for r in flatRows {
                let cells = headers.map { scalarToString(r[$0] ?? "").replacingOccurrences(of: "|", with: "\\|") }
                lines.append("| " + cells.joined(separator: " | ") + " |")
            }
            return lines.joined(separator: "\n") + "\n"
        }

        let jsonStr = (try? encodeJSON(object, pretty: true)).flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: object)
        return "# \(title)\n\n```json\n\(jsonStr)\n```\n"
    }

    private static func encodeHTML(_ object: Any, title: String) -> String {
        if let rows = object as? [[String: Any]], !rows.isEmpty {
            let flatRows = rows.map { flattenDictionary($0) }
            var headers: [String] = []
            var seen = Set<String>()
            for r in flatRows {
                for k in r.keys.sorted() where seen.insert(k).inserted {
                    headers.append(k)
                }
            }
            let ths = headers.map { "<th>\(DocumentConverter.escapeHTML($0))</th>" }.joined()
            let trs = flatRows.map { row in
                let tds = headers.map { "<td>\(DocumentConverter.escapeHTML(scalarToString(row[$0] ?? "")))</td>" }.joined()
                return "<tr>\(tds)</tr>"
            }.joined(separator: "\n")

            let body = "<h1>\(DocumentConverter.escapeHTML(title))</h1>\n<table><thead><tr>\(ths)</tr></thead><tbody>\n\(trs)\n</tbody></table>"
            return DocumentConverter.wrapDocumentHTML(title: title, body: body)
        }

        let jsonStr = (try? encodeJSON(object, pretty: true)).flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: object)
        let body = "<h1>\(DocumentConverter.escapeHTML(title))</h1>\n<pre><code>\(DocumentConverter.escapeHTML(jsonStr))</code></pre>"
        return DocumentConverter.wrapDocumentHTML(title: title, body: body)
    }

    // MARK: - Utilities

    private static func inferScalar(_ raw: String) -> Any {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return "" }
        if s == "true" { return true }
        if s == "false" { return false }
        if s == "null" { return NSNull() }
        if let i = Int(s), String(i) == s { return i }
        if let d = Double(s), d.isFinite, s.contains(".") { return d }
        return s
    }

    private static func scalarToString(_ val: Any) -> String {
        if val is NSNull { return "" }
        if let num = val as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return String(describing: val)
    }

    private static func unquote(_ s: String) -> String {
        guard s.count >= 2 else { return s }
        if s.hasPrefix("'") && s.hasSuffix("'") {
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        guard s.hasPrefix("\"") && s.hasSuffix("\"") else { return s }
        let inner = String(s.dropFirst().dropLast())
        var out = ""
        var iterator = inner.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            guard scalar == "\\" else {
                out.unicodeScalars.append(scalar)
                continue
            }
            guard let next = iterator.next() else {
                out.append("\\")
                break
            }
            switch next {
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "t": out.append("\t")
            case "\"": out.append("\"")
            case "\\": out.append("\\")
            case "u":
                var hex = ""
                for _ in 0..<4 {
                    guard let h = iterator.next() else { break }
                    hex.unicodeScalars.append(h)
                }
                if let value = UInt32(hex, radix: 16), let decoded = Unicode.Scalar(value) {
                    out.unicodeScalars.append(decoded)
                } else {
                    out += "\\u" + hex
                }
            default:
                out.unicodeScalars.append(next)
            }
        }
        return out
    }

    private static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var cur = ""
        var inSingle = false
        var inDouble = false
        var depth = 0
        for ch in text {
            if ch == "'" && !inDouble { inSingle.toggle() }
            else if ch == "\"" && !inSingle { inDouble.toggle() }
            else if !inSingle && !inDouble {
                if ch == "[" || ch == "{" { depth += 1 }
                else if ch == "]" || ch == "}" { depth = max(0, depth - 1) }
                else if ch == separator && depth == 0 {
                    parts.append(cur)
                    cur = ""
                    continue
                }
            }
            cur.append(ch)
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }
}
