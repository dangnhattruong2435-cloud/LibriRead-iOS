import Foundation
import PDFKit

enum IosDocumentParser {
    private static let headingRegex = try! NSRegularExpression(
        pattern: #"^(?:chương|hồi|quyển|tập|phần|tiết|mục|chapter|part|book|volume|prologue|epilogue|mở\s+đầu|ngoại\s+truyện|phiên\s+ngoại|第[0-9一二三四五六七八九十百千万]+[章节回卷集])(?:\s+[0-9ivxlcdm]+|\s*[:.\-–—]|$)"#,
        options: [.caseInsensitive]
    )

    static func parseTextBook(url: URL, format: BookFormat) -> [DocumentChapter] {
        guard let raw = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
            return [DocumentChapter(id: 0, title: "Lỗi", paragraphs: ["Không đọc được nội dung file."])]
        }

        let cleaned: String
        if format == .html {
            cleaned = stripHtmlFast(raw)
        } else {
            cleaned = raw
        }

        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return splitByHeading(lines)
    }

    static func pdfPageCount(url: URL) -> Int {
        PDFDocument(url: url)?.pageCount ?? 1
    }

    private static func isChapterHeading(_ line: String) -> Bool {
        guard line.count >= 3 && line.count <= 140 else { return false }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return headingRegex.firstMatch(in: line, options: [], range: range) != nil
    }

    private static func splitByHeading(_ paragraphs: [String]) -> [DocumentChapter] {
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

        // Fallback chunking when no chapter headings exist
        var chunked: [DocumentChapter] = []
        let step = 28
        var idx = 0
        while idx < paragraphs.count {
            let slice = Array(paragraphs[idx..<min(idx + step, paragraphs.count)])
            chunked.append(DocumentChapter(id: chunked.count, title: "Phần \(chunked.count + 1)", paragraphs: slice))
            idx += step
        }
        return chunked.isEmpty ? [DocumentChapter(id: 0, title: "Nội dung", paragraphs: ["File trống."])] : chunked
    }

    private static func stripHtmlFast(_ html: String) -> String {
        var result = html
        result = result.replacingOccurrences(of: #"(?is)<(script|style|head|title)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?i)</?(p|div|br|li|h[1-6]|blockquote)[^>]*>"#, with: "\n", options: .regularExpression)
        result = result.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return result
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }
}
