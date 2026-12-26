import Foundation
import PDFKit
import UIKit

struct ParsedBookMeta {
    var title: String = ""
    var author: String = ""
    var totalUnits: Int = 1
    var coverData: Data? = nil
}

struct ParsedBookDocument {
    var title: String
    var author: String
    var chapters: [DocumentChapter]
    var isImageBased: Bool = false
    var pageCount: Int
}

enum IosDocumentParser {
    private static var docCache: [String: ParsedBookDocument] = [:]
    private static var cacheOrder: [String] = []
    private static let cacheLock = NSLock()

    private static let headingRegex = try! NSRegularExpression(
        pattern: #"^(?:chương|hồi|quyển|tập|phần|tiết|mục|chapter|part|book|volume|vol\.?|section|prologue|epilogue|lời\s+mở\s+đầu|mở\s+đầu|lời\s+kết|ngoại\s+truyện|phiên\s+ngoại|giới\s+thiệu|第[0-9一二三四五六七八九十百千万]+[章节回卷集])(?:\s+[0-9ivxlcdm]+|\s+thứ\s+[0-9a-zà-ỹ]+|\s*[:.\-–—]|$)"#,
        options: [.caseInsensitive]
    )

    static func decodeTextSmart(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .utf16) { return s }
        if let s = String(data: data, encoding: .utf16LittleEndian) { return s }
        if let s = String(data: data, encoding: .utf16BigEndian) { return s }
        let cp1258 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsVietnamese.rawValue)))
        if let s = String(data: data, encoding: cp1258) { return s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    static func extractMetadata(url: URL, format: BookFormat) -> ParsedBookMeta {
        switch format {
        case .pdf:
            guard let doc = PDFDocument(url: url) else {
                return ParsedBookMeta(title: url.deletingPathExtension().lastPathComponent, author: "Tài liệu PDF", totalUnits: 1)
            }
            var cover: Data? = nil
            if let page = doc.page(at: 0) {
                let img = page.thumbnail(of: CGSize(width: 300, height: 440), for: .mediaBox)
                cover = img.jpegData(compressionQuality: 0.8)
            }
            return ParsedBookMeta(
                title: url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " "),
                author: "Tài liệu PDF",
                totalUnits: max(1, doc.pageCount),
                coverData: cover
            )
        case .epub:
            guard let zip = SimpleZipReader(url: url),
                  let opfPath = findOpfPath(in: zip),
                  let opfEntry = zip.entry(named: opfPath),
                  let opfData = zip.readData(for: opfEntry) else {
                return ParsedBookMeta(title: url.deletingPathExtension().lastPathComponent, author: "EPUB", totalUnits: 1)
            }
            let opfDir = parentDir(of: opfPath)
            let info = parseOpf(data: opfData)
            var coverData: Data? = nil
            if let href = info.coverHref {
                let resolved = resolvePath(baseDir: opfDir, relative: href)
                if let ce = zip.entry(named: resolved) {
                    coverData = zip.readData(for: ce)
                }
            }
            return ParsedBookMeta(
                title: info.title.isEmpty ? url.deletingPathExtension().lastPathComponent : info.title,
                author: info.author.isEmpty ? "Không rõ tác giả" : info.author,
                totalUnits: max(1, info.spineHrefs.count),
                coverData: coverData
            )
        case .cbz:
            let imgs = listCbzImages(url: url)
            var coverData: Data? = nil
            if let first = imgs.first, let zip = SimpleZipReader(url: url), let e = zip.entry(named: first) {
                coverData = zip.readData(for: e)
            }
            return ParsedBookMeta(
                title: url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " "),
                author: "Truyện tranh CBZ",
                totalUnits: max(1, imgs.count),
                coverData: coverData
            )
        default:
            let parsed = parseDocument(url: url, format: format)
            return ParsedBookMeta(
                title: parsed.title,
                author: parsed.author,
                totalUnits: max(1, parsed.chapters.count),
                coverData: nil
            )
        }
    }

    static func parseDocument(url: URL, format: BookFormat) -> ParsedBookDocument {
        let key = "\(url.path):\(format.rawValue)"
        cacheLock.lock()
        if let cached = docCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let doc: ParsedBookDocument
        switch format {
        case .epub: doc = parseEpub(url: url)
        case .docx: doc = parseDocx(url: url)
        case .fb2: doc = parseFb2(url: url)
        case .rtf: doc = parseRtf(url: url)
        case .txt: doc = parseTxt(url: url)
        case .md: doc = parseMarkdown(url: url)
        case .html: doc = parseHtml(url: url)
        case .pdf:
            doc = ParsedBookDocument(
                title: url.deletingPathExtension().lastPathComponent,
                author: "Tài liệu PDF",
                chapters: [],
                isImageBased: true,
                pageCount: PDFDocument(url: url)?.pageCount ?? 1
            )
        case .cbz:
            let count = listCbzImages(url: url).count
            doc = ParsedBookDocument(
                title: url.deletingPathExtension().lastPathComponent,
                author: "Truyện tranh CBZ",
                chapters: [],
                isImageBased: true,
                pageCount: max(1, count)
            )
        }

        if !doc.isImageBased && !doc.chapters.isEmpty {
            cacheLock.lock()
            docCache[key] = doc
            cacheOrder.removeAll { $0 == key }
            cacheOrder.append(key)
            if cacheOrder.count > 2, let old = cacheOrder.first {
                cacheOrder.removeFirst()
                docCache.removeValue(forKey: old)
            }
            cacheLock.unlock()
        }
        return doc
    }

    static func pdfPageCount(url: URL) -> Int {
        PDFDocument(url: url)?.pageCount ?? 1
    }

    static func listCbzImages(url: URL) -> [String] {
        guard let zip = SimpleZipReader(url: url) else { return [] }
        let exts = ["jpg", "jpeg", "png", "webp", "gif"]
        return zip.entries
            .map(\.name)
            .filter { name in
                let ext = (name as NSString).pathExtension.lowercased()
                return exts.contains(ext)
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func readCbzImage(url: URL, entryName: String) -> UIImage? {
        guard let zip = SimpleZipReader(url: url),
              let entry = zip.entry(named: entryName),
              let data = zip.readData(for: entry) else { return nil }
        return UIImage(data: data)
    }

    // MARK: - EPUB
    private struct OpfInfo {
        var title = ""
        var author = ""
        var spineHrefs: [String] = []
        var coverHref: String?
        var ncxHref: String?
        var navHref: String?
    }

    private static func parseEpub(url: URL) -> ParsedBookDocument {
        let fallbackTitle = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        guard let zip = SimpleZipReader(url: url),
              let opfPath = findOpfPath(in: zip),
              let opfEntry = zip.entry(named: opfPath),
              let opfData = zip.readData(for: opfEntry) else {
            return ParsedBookDocument(
                title: fallbackTitle,
                author: "EPUB",
                chapters: [DocumentChapter(id: 0, title: "Lỗi", paragraphs: ["Không thể giải nén file EPUB này."])],
                pageCount: 1
            )
        }

        let opfDir = parentDir(of: opfPath)
        let info = parseOpf(data: opfData)
        let bookTitleNorm = info.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Parse real chapter titles from EPUB2 toc.ncx & EPUB3 nav.xhtml
        var tocMap: [String: String] = [:]
        if let ncx = info.ncxHref {
            for (k, v) in parseTocNcx(zip: zip, opfDir: opfDir, href: ncx) where tocMap[k] == nil {
                tocMap[k] = v
            }
        }
        if let nav = info.navHref {
            for (k, v) in parseNavXhtml(zip: zip, opfDir: opfDir, href: nav) where tocMap[k] == nil {
                tocMap[k] = v
            }
        }

        var chapters: [DocumentChapter] = []
        chapters.reserveCapacity(max(16, info.spineHrefs.count))

        for (idx, href) in info.spineHrefs.enumerated() {
            let cleanHref = href.components(separatedBy: "#").first ?? href
            let resolved = resolvePath(baseDir: opfDir, relative: cleanHref)
            guard let entry = zip.entry(named: resolved),
                  let htmlData = zip.readData(for: entry) else { continue }
            let html = decodeTextSmart(htmlData)
            let (htmlHeading, rawParas) = fastHtmlToParagraphs(html)
            guard !rawParas.isEmpty else { continue }

            let decodedResolved = resolved.removingPercentEncoding ?? resolved
            let tocTitle = tocMap[resolved] ?? tocMap[decodedResolved] ?? ""
            var paras = rawParas

            let headingInParasIdx = rawParas.prefix(3).firstIndex(where: { isChapterHeading($0) })
            let paraHeading = headingInParasIdx.map {
                rawParas[$0].trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            } ?? ""

            let validToc = tocTitle.isEmpty || tocTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == bookTitleNorm ? nil : tocTitle
            let validHtml = htmlHeading.isEmpty || htmlHeading.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == bookTitleNorm ? nil : htmlHeading

            let chosenTitle: String
            if let t = validToc {
                chosenTitle = t
            } else if let h = validHtml {
                chosenTitle = h
            } else if !paraHeading.isEmpty {
                chosenTitle = paraHeading
            } else {
                chosenTitle = "Chương \(idx + 1)"
            }

            if let hIdx = headingInParasIdx, hIdx <= 1,
               rawParas[hIdx].trimmingCharacters(in: CharacterSet(charactersIn: ": ")).caseInsensitiveCompare(chosenTitle) == .orderedSame {
                paras.remove(at: hIdx)
            }

            if !paras.isEmpty {
                chapters.append(DocumentChapter(id: chapters.count, title: chosenTitle, paragraphs: paras))
            }
        }

        if chapters.isEmpty {
            chapters.append(DocumentChapter(id: 0, title: "Nội dung", paragraphs: ["Không tìm thấy nội dung văn bản trong file EPUB."]))
        }

        return ParsedBookDocument(
            title: info.title.isEmpty ? fallbackTitle : info.title,
            author: info.author.isEmpty ? "Không rõ tác giả" : info.author,
            chapters: chapters,
            pageCount: chapters.count
        )
    }

    private static func findOpfPath(in zip: SimpleZipReader) -> String? {
        guard let e = zip.entry(named: "META-INF/container.xml"),
              let d = zip.readData(for: e) else { return nil }
        let xml = decodeTextSmart(d)
        guard let regex = try? NSRegularExpression(pattern: #"full-path\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..<xml.endIndex, in: xml)),
              let range = Range(match.range(at: 1), in: xml) else {
            return zip.entries.first { $0.name.lowercased().hasSuffix(".opf") }?.name
        }
        return String(xml[range])
    }

    private static func parseOpf(data: Data) -> OpfInfo {
        let handler = OpfXmlHandler()
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()
        return handler.result
    }

    private final class OpfXmlHandler: NSObject, XMLParserDelegate {
        var result = OpfInfo()
        private var manifest: [String: String] = [:]
        private var manifestMedia: [String: String] = [:]
        private var spineIds: [String] = []
        private var coverId: String?
        private var ncxId: String?
        private var navId: String?
        private var currentTag = ""
        private var textBuf = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let tag = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
            currentTag = tag
            textBuf = ""
            switch tag {
            case "meta":
                if attributeDict["name"]?.lowercased() == "cover", let c = attributeDict["content"], !c.isEmpty {
                    coverId = c
                }
            case "item":
                if let id = attributeDict["id"], let href = attributeDict["href"] {
                    let mt = attributeDict["media-type"] ?? ""
                    let props = attributeDict["properties"] ?? ""
                    manifest[id] = href
                    manifestMedia[id] = mt
                    if props.contains("cover-image") { coverId = id }
                    if props.contains("nav") { navId = id }
                    if mt.lowercased().contains("dtbncx") || href.lowercased().hasSuffix(".ncx") {
                        ncxId = id
                    }
                }
            case "spine":
                if let toc = attributeDict["toc"], !toc.isEmpty { ncxId = toc }
            case "itemref":
                if let idref = attributeDict["idref"] { spineIds.append(idref) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentTag == "title" || currentTag == "creator" {
                textBuf += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let t = textBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty {
                if currentTag == "title" && result.title.isEmpty { result.title = t }
                if currentTag == "creator" && result.author.isEmpty { result.author = t }
            }
            currentTag = ""
            textBuf = ""
        }

        func parserDidEndDocument(_ parser: XMLParser) {
            result.spineHrefs = spineIds.compactMap { id in
                guard let href = manifest[id] else { return nil }
                let mt = manifestMedia[id] ?? ""
                return (mt.isEmpty || mt.contains("html") || mt.contains("xml")) ? href : nil
            }
            if let cid = coverId {
                result.coverHref = manifest[cid]
            } else {
                result.coverHref = manifest.first { k, v in
                    k.lowercased().contains("cover") && (v.lowercased().hasSuffix(".jpg") || v.lowercased().hasSuffix(".jpeg") || v.lowercased().hasSuffix(".png"))
                }?.value
            }
            result.ncxHref = ncxId.flatMap { manifest[$0] } ?? manifest.values.first { $0.lowercased().hasSuffix(".ncx") }
            result.navHref = navId.flatMap { manifest[$0] }
        }
    }

    private static func parseTocNcx(zip: SimpleZipReader, opfDir: String, href: String) -> [String: String] {
        let path = resolvePath(baseDir: opfDir, relative: href)
        guard let e = zip.entry(named: path), let data = zip.readData(for: e) else { return [:] }
        let handler = NcxHandler(baseDir: parentDir(of: path))
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()
        return handler.map
    }

    private final class NcxHandler: NSObject, XMLParserDelegate {
        let baseDir: String
        var map: [String: String] = [:]
        private var inNavLabel = false
        private var inText = false
        private var labelBuf = ""
        private var lastLabel = ""

        init(baseDir: String) { self.baseDir = baseDir }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let tag = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
            if tag == "navlabel" { inNavLabel = true; labelBuf = "" }
            else if tag == "text" && inNavLabel { inText = true }
            else if tag == "content", let src = attributeDict["src"] {
                let clean = src.components(separatedBy: "#").first ?? src
                if !clean.isEmpty && !lastLabel.isEmpty {
                    let resolved = IosDocumentParser.resolvePath(baseDir: baseDir, relative: clean)
                    let decoded = resolved.removingPercentEncoding ?? resolved
                    if map[resolved] == nil { map[resolved] = lastLabel }
                    if map[decoded] == nil { map[decoded] = lastLabel }
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { labelBuf += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let tag = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
            if tag == "text" { inText = false }
            else if tag == "navlabel" {
                inNavLabel = false
                lastLabel = labelBuf.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private static func parseNavXhtml(zip: SimpleZipReader, opfDir: String, href: String) -> [String: String] {
        let path = resolvePath(baseDir: opfDir, relative: href)
        guard let e = zip.entry(named: path), let data = zip.readData(for: e) else { return [:] }
        let navDir = parentDir(of: path)
        let html = decodeTextSmart(data)
        var map: [String: String] = [:]
        guard let regex = try? NSRegularExpression(pattern: #"<a[^>]+href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return map
        }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html))
        for m in matches {
            guard let hr = Range(m.range(at: 1), in: html),
                  let tr = Range(m.range(at: 2), in: html) else { continue }
            let cleanHref = String(html[hr]).components(separatedBy: "#").first ?? ""
            let rawText = String(html[tr]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let label = decodeHtmlEntities(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanHref.isEmpty && !label.isEmpty {
                let resolved = resolvePath(baseDir: navDir, relative: cleanHref)
                let decoded = resolved.removingPercentEncoding ?? resolved
                if map[resolved] == nil { map[resolved] = label }
                if map[decoded] == nil { map[decoded] = label }
            }
        }
        return map
    }

    // MARK: - DOCX
    private static func parseDocx(url: URL) -> ParsedBookDocument {
        let fallback = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        guard let zip = SimpleZipReader(url: url),
              let e = zip.entry(named: "word/document.xml"),
              let data = zip.readData(for: e) else {
            return ParsedBookDocument(title: fallback, author: "DOCX", chapters: [DocumentChapter(id: 0, title: "Lỗi", paragraphs: ["Không đọc được file DOCX."])], pageCount: 1)
        }
        let handler = DocxHandler()
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()

        let chapters = splitByHeading(handler.paragraphs)
        return ParsedBookDocument(title: fallback, author: "Tài liệu Word", chapters: chapters, pageCount: chapters.count)
    }

    private final class DocxHandler: NSObject, XMLParserDelegate {
        var paragraphs: [String] = []
        private var inP = false
        private var inT = false
        private var buf = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let tag = elementName.components(separatedBy: ":").last ?? elementName
            if tag == "p" { inP = true; buf = "" }
            else if tag == "t" && inP { inT = true }
            else if tag == "br" && inP { buf += "\n" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inT { buf += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let tag = elementName.components(separatedBy: ":").last ?? elementName
            if tag == "t" { inT = false }
            else if tag == "p" {
                inP = false
                let line = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty { paragraphs.append(line) }
            }
        }
    }

    // MARK: - FB2
    private static func parseFb2(url: URL) -> ParsedBookDocument {
        let fallback = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        guard let data = try? Data(contentsOf: url) else {
            return ParsedBookDocument(title: fallback, author: "FB2", chapters: [DocumentChapter(id: 0, title: "Lỗi", paragraphs: ["Không đọc được file FB2."])], pageCount: 1)
        }
        let xml = decodeTextSmart(data)
        let (_, paras) = fastHtmlToParagraphs(xml)
        let chapters = splitByHeading(paras)
        return ParsedBookDocument(title: fallback, author: "Sách FB2", chapters: chapters, pageCount: chapters.count)
    }

    // MARK: - RTF
    private static func parseRtf(url: URL) -> ParsedBookDocument {
        let fallback = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        if let attr = try? NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            let paras = attr.string.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let chapters = splitByHeading(paras)
            return ParsedBookDocument(title: fallback, author: "Tài liệu RTF", chapters: chapters, pageCount: chapters.count)
        }
        return parseTxt(url: url)
    }

    // MARK: - TXT / MD / HTML
    private static func parseTxt(url: URL) -> ParsedBookDocument {
        let fallback = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        guard let data = try? Data(contentsOf: url) else {
            return ParsedBookDocument(title: fallback, author: "TXT", chapters: [DocumentChapter(id: 0, title: "Lỗi", paragraphs: ["Không đọc được file TXT."])], pageCount: 1)
        }
        let raw = decodeTextSmart(data)
        let paras = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let chapters = splitByHeading(paras)
        return ParsedBookDocument(title: fallback, author: "Văn bản TXT", chapters: chapters, pageCount: chapters.count)
    }

    private static func parseMarkdown(url: URL) -> ParsedBookDocument {
        let fallback = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        guard let data = try? Data(contentsOf: url) else {
            return ParsedBookDocument(title: fallback, author: "Markdown", chapters: [DocumentChapter(id: 0, title: "Lỗi", paragraphs: ["Không đọc được file Markdown."])], pageCount: 1)
        }
        let lines = decodeTextSmart(data).components(separatedBy: .newlines)
        var chapters: [DocumentChapter] = []
        var title = "Giới thiệu"
        var paras: [String] = []

        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if t.hasPrefix("#") {
                if !paras.isEmpty {
                    chapters.append(DocumentChapter(id: chapters.count, title: title, paragraphs: paras))
                    paras.removeAll()
                }
                title = t.drop(while: { $0 == "#" || $0 == " " }).description
            } else {
                let clean = t
                    .replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: "__", with: "")
                    .replacingOccurrences(of: "`", with: "")
                paras.append(clean)
            }
        }
        if !paras.isEmpty {
            chapters.append(DocumentChapter(id: chapters.count, title: title, paragraphs: paras))
        }
        if chapters.isEmpty {
            chapters.append(DocumentChapter(id: 0, title: fallback, paragraphs: ["Tài liệu trống."]))
        }
        return ParsedBookDocument(title: fallback, author: "Markdown", chapters: chapters, pageCount: chapters.count)
    }

    private static func parseHtml(url: URL) -> ParsedBookDocument {
        let fallback = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        guard let data = try? Data(contentsOf: url) else {
            return ParsedBookDocument(title: fallback, author: "HTML", chapters: [DocumentChapter(id: 0, title: "Lỗi", paragraphs: ["Không đọc được file HTML."])], pageCount: 1)
        }
        let (heading, paras) = fastHtmlToParagraphs(decodeTextSmart(data))
        let chapters = splitByHeading(paras)
        return ParsedBookDocument(title: heading.isEmpty ? fallback : heading, author: "Tài liệu HTML", chapters: chapters, pageCount: chapters.count)
    }

    // MARK: - Helpers
    private static func isChapterHeading(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 && trimmed.count <= 140 else { return false }
        if trimmed.hasPrefix("\"") || trimmed.hasPrefix("“") || trimmed.hasPrefix("-") { return false }
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("!") || trimmed.hasSuffix(",") { return false }
        if trimmed.hasSuffix(".") && trimmed.count > 65 { return false }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return headingRegex.firstMatch(in: trimmed, range: range) != nil
    }

    private static func splitByHeading(_ paragraphs: [String]) -> [DocumentChapter] {
        guard !paragraphs.isEmpty else {
            return [DocumentChapter(id: 0, title: "Nội dung", paragraphs: ["File trống."])]
        }
        var chapters: [DocumentChapter] = []
        var title = "Mở đầu"
        var buffer: [String] = []
        var headingCount = 0

        for p in paragraphs {
            if isChapterHeading(p) {
                headingCount += 1
                if !buffer.isEmpty {
                    chapters.append(DocumentChapter(id: chapters.count, title: title, paragraphs: buffer))
                    buffer.removeAll()
                }
                title = p.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            } else {
                buffer.append(p)
            }
        }
        if !buffer.isEmpty {
            chapters.append(DocumentChapter(id: chapters.count, title: title, paragraphs: buffer))
        }
        if headingCount >= 1 && !chapters.isEmpty {
            return chapters
        }

        var chunked: [DocumentChapter] = []
        let step = 28
        var idx = 0
        while idx < paragraphs.count {
            let slice = Array(paragraphs[idx..<min(idx + step, paragraphs.count)])
            chunked.append(DocumentChapter(id: chunked.count, title: "Phần \(chunked.count + 1)", paragraphs: slice))
            idx += step
        }
        return chunked
    }

    private static func fastHtmlToParagraphs(_ html: String) -> (String, [String]) {
        // UTF-8 byte scanning avoids allocating Array<Character> (5x-10x faster on huge 900+ chapter EPUBs!)
        let bytes = Array(html.utf8)
        let len = bytes.count
        var outBytes: [UInt8] = []
        outBytes.reserveCapacity(len / 2 + 32)
        var heading = ""
        var inHeading = false
        var headingBytes: [UInt8] = []
        var skipUntil: String? = nil
        var i = 0

        let lt: UInt8 = 60     // '<'
        let gtByte: UInt8 = 62 // '>'
        let slash: UInt8 = 47  // '/'
        let bang: UInt8 = 33   // '!'
        let dash: UInt8 = 45   // '-'
        let nl: UInt8 = 10     // '\n'
        let cr: UInt8 = 13     // '\r'
        let tab: UInt8 = 9     // '\t'
        let space: UInt8 = 32  // ' '

        while i < len {
            let b = bytes[i]
            if b == lt {
                if i + 3 < len && bytes[i + 1] == bang && bytes[i + 2] == dash && bytes[i + 3] == dash {
                    i += 4
                    while i + 2 < len && !(bytes[i] == dash && bytes[i + 1] == dash && bytes[i + 2] == gtByte) { i += 1 }
                    i += 3
                    continue
                }
                var gt = i + 1
                while gt < len && bytes[gt] != gtByte { gt += 1 }
                if gt >= len { break }

                var ns = i + 1
                var isClose = false
                if ns < gt && bytes[ns] == slash { isClose = true; ns += 1 }
                var ne = ns
                while ne < gt && bytes[ne] > space && bytes[ne] != slash { ne += 1 }
                let tag = (String(bytes: bytes[ns..<ne], encoding: .ascii) ?? "").lowercased()

                if let skip = skipUntil {
                    if isClose && tag == skip { skipUntil = nil }
                    i = gt + 1
                    continue
                }

                switch tag {
                case "script", "style", "head", "title":
                    if !isClose { skipUntil = tag }
                case "h1", "h2", "h3", "h4":
                    outBytes.append(nl)
                    if !isClose && heading.isEmpty {
                        inHeading = true; headingBytes.removeAll(keepingCapacity: true)
                    } else if isClose && inHeading {
                        inHeading = false
                        let hStr = String(bytes: headingBytes, encoding: .utf8) ?? ""
                        let h = decodeHtmlEntities(hStr).trimmingCharacters(in: .whitespacesAndNewlines)
                        if h.count >= 2 && h.count <= 140 { heading = h }
                    }
                case "p", "div", "br", "li", "h5", "h6", "blockquote", "tr", "section", "article":
                    outBytes.append(nl)
                default: break
                }
                i = gt + 1
            } else {
                if skipUntil == nil {
                    let mapped: UInt8 = (b == cr || b == nl || b == tab) ? space : b
                    outBytes.append(mapped)
                    if inHeading && headingBytes.count < 240 { headingBytes.append(mapped) }
                }
                i += 1
            }
        }

        let out = String(decoding: outBytes, as: UTF8.self)
        let paras = out.components(separatedBy: "\n")
            .map { line -> String in
                let decoded = line.contains("&") ? decodeHtmlEntities(line) : line
                return decoded.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
            }
            .filter { $0.count > 1 }
        return (heading, paras)
    }

    private static func decodeHtmlEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var s = input
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&ldquo;", with: "“")
            .replacingOccurrences(of: "&rdquo;", with: "”")
            .replacingOccurrences(of: "&lsquo;", with: "‘")
            .replacingOccurrences(of: "&rsquo;", with: "’")
        if s.contains("&#"), let re = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
            let ns = s as NSString
            let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed()
            var mutable = s
            for m in matches {
                if let numRange = Range(m.range(at: 1), in: mutable),
                   let fullRange = Range(m.range, in: mutable),
                   let code = UInt32(mutable[numRange]),
                   let scalar = UnicodeScalar(code) {
                    mutable.replaceSubrange(fullRange, with: String(Character(scalar)))
                }
            }
            s = mutable
        }
        return s
    }

    private static func parentDir(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private static func resolvePath(baseDir: String, relative: String) -> String {
        let cleanRel = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let combined = baseDir.isEmpty ? cleanRel : "\(baseDir)/\(cleanRel)"
        var parts: [String] = []
        for p in combined.split(separator: "/") {
            if p == "." { continue }
            else if p == ".." { if !parts.isEmpty { parts.removeLast() } }
            else { parts.append(String(p)) }
        }
        return parts.joined(separator: "/")
    }
}
