import Foundation
import Combine
import UIKit

final class BookStore: ObservableObject {
    @Published var books: [BookItem] = []
    @Published var collections: [BookCollection] = []
    @Published var bookmarks: [BookmarkItem] = []
    @Published var highlights: [HighlightItem] = []
    @Published var vocabCards: [VocabCard] = []
    @Published var settings: ReaderSettings = ReaderSettings()

    /// Gọi sau khi vị trí đọc thay đổi (CloudSync dùng để đẩy tiến độ lên cloud)
    var onPositionSaved: ((BookItem) -> Void)?

    private let booksKey = "libriread_ios_books_v2"
    private let collectionsKey = "libriread_ios_collections_v2"
    private let bookmarksKey = "libriread_ios_bookmarks_v2"
    private let highlightsKey = "libriread_ios_highlights_v2"
    private let vocabKey = "libriread_ios_vocab_v2"
    private let settingsKey = "libriread_ios_settings_v2"
    private let seededKey = "libriread_ios_seeded_v2"

    private let coverCache = NSCache<NSString, UIImage>()

    var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var coversDir: URL {
        let dir = documentsDir.appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    var fontsDir: URL {
        let dir = documentsDir.appendingPathComponent("fonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        load()
        // Re-register previously imported custom TTF/OTF font on launch
        if !settings.customFontFileName.isEmpty {
            let fUrl = fontsDir.appendingPathComponent(settings.customFontFileName)
            if FileManager.default.fileExists(atPath: fUrl.path) {
                if let ps = registerCustomFont(at: fUrl) {
                    settings.customFontPostScriptName = ps
                }
            }
        }
        ensureSeededSample()
    }

    private func ensureSeededSample() {
        guard !UserDefaults.standard.bool(forKey: seededKey) else { return }
        if collections.isEmpty {
            collections = [
                BookCollection(id: UUID(), name: "Học tập", description: "Giáo trình, tài liệu PDF & DOCX", createdAt: Date()),
                BookCollection(id: UUID(), name: "Tiểu thuyết", description: "Sách văn học, EPUB & truyện chữ", createdAt: Date()),
                BookCollection(id: UUID(), name: "Truyện tranh", description: "Manga & Comic CBZ", createdAt: Date())
            ]
        }
        if books.isEmpty {
            let sampleName = "huong_dan_libriread.md"
            let sampleURL = documentsDir.appendingPathComponent(sampleName)
            let sampleText = """
            # Chào mừng đến với LibriRead

            LibriRead cho iPhone & iPad được đồng bộ tính năng với bản Android: hỗ trợ PDF, EPUB, FB2, DOCX, TXT, MD, HTML, CBZ, ZIP và bài viết Web offline.

            ## 1. Đọc mượt & tự lưu vị trí
            - Cuộn dọc liên mạch nối tất cả các chương hoặc vuốt ngang (`TabView`) chuyển chương mượt.
            - Tự động nhận diện tên chương thật trong mục lục EPUB (`toc.ncx` / `nav.xhtml`).
            - Tự lưu chính xác chương & đoạn văn đang đọc.

            ## 2. Đọc thành tiếng khi tắt màn hình (TTS)
            Chạm vào biểu tượng **Loa** trên thanh trên để nghe đọc nền ngay cả khi tắt màn hình, điều khiển trực tiếp từ màn hình khóa, chỉnh tốc độ, giọng tiếng Việt, hẹn giờ ngủ và **Chế độ màn hình đen**.

            ## 3. Dịch nhanh & Học từ vựng (Flashcard)
            Reading books in another language helps expand your vocabulary naturally. Every chapter you finish strengthens both comprehension and fluency.
            Chạm vào bất kỳ đoạn văn nào để **Highlight nhiều màu**, viết **ghi chú**, **dịch nhanh**, và lưu ngay vào **Flashcard**!
            """
            try? sampleText.write(to: sampleURL, atomically: true, encoding: .utf8)
            books.append(
                BookItem(
                    id: UUID(),
                    title: "Hướng dẫn sử dụng LibriRead",
                    author: "LibriRead",
                    format: .md,
                    fileName: sampleName,
                    coverFileName: nil,
                    totalUnits: 4,
                    currentUnit: 0,
                    currentParagraph: 0,
                    isFavorite: true,
                    status: .unread,
                    collectionIds: [],
                    addedAt: Date(),
                    lastReadAt: Date()
                )
            )
        }
        UserDefaults.standard.set(true, forKey: seededKey)
        save()
    }

    func fileURL(for book: BookItem) -> URL {
        documentsDir.appendingPathComponent(book.fileName)
    }

    func coverImage(for book: BookItem) -> UIImage? {
        guard let name = book.coverFileName, !name.isEmpty else { return nil }
        if let cached = coverCache.object(forKey: name as NSString) { return cached }
        let url = coversDir.appendingPathComponent(name)
        guard let img = UIImage(contentsOfFile: url.path) else { return nil }
        coverCache.setObject(img, forKey: name as NSString)
        return img
    }

    func importFile(from url: URL) throws -> BookItem {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            return try importFromZip(url: url)
        }

        guard let format = BookFormat.from(url: url) else {
            throw NSError(domain: "LibriRead", code: 1, userInfo: [NSLocalizedDescriptionKey: "Định dạng chưa hỗ trợ: \(url.lastPathComponent)"])
        }

        let safeName = "\(Int(Date().timeIntervalSince1970))_\(url.lastPathComponent)"
        let dest = documentsDir.appendingPathComponent(safeName)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: url, to: dest)
        return registerLocalFile(destURL: dest, originalName: url.lastPathComponent, format: format)
    }

    private func importFromZip(url: URL) throws -> BookItem {
        guard let zip = SimpleZipReader(url: url) else {
            throw NSError(domain: "LibriRead", code: 2, userInfo: [NSLocalizedDescriptionKey: "Không mở được file ZIP."])
        }
        for entry in zip.entries {
            let entryURL = URL(fileURLWithPath: entry.name)
            guard let format = BookFormat.from(url: entryURL),
                  let data = zip.readData(for: entry) else { continue }
            let baseName = entryURL.lastPathComponent
            let safeName = "\(Int(Date().timeIntervalSince1970))_\(baseName)"
            let dest = documentsDir.appendingPathComponent(safeName)
            try data.write(to: dest)
            return registerLocalFile(destURL: dest, originalName: baseName, format: format)
        }
        throw NSError(domain: "LibriRead", code: 3, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy sách hợp lệ trong ZIP."])
    }

    func importWebArticle(urlString: String) async throws -> BookItem {
        var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "https://\(trimmed)"
        }
        guard let url = URL(string: trimmed) else {
            throw NSError(domain: "LibriRead", code: 4, userInfo: [NSLocalizedDescriptionKey: "URL không hợp lệ."])
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        let safeName = "web_\(Int(Date().timeIntervalSince1970)).html"
        let dest = documentsDir.appendingPathComponent(safeName)
        try data.write(to: dest)
        let fallbackName = url.host ?? "web_article"
        return await MainActor.run {
            registerLocalFile(destURL: dest, originalName: "\(fallbackName).html", format: .html)
        }
    }

    func importCustomFont(from url: URL) throws -> String {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard ext == "ttf" || ext == "otf" else {
            throw NSError(domain: "LibriRead", code: 5, userInfo: [NSLocalizedDescriptionKey: "Chỉ hỗ trợ file font .ttf hoặc .otf"])
        }
        let dest = fontsDir.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: url, to: dest)
        guard let psName = registerCustomFont(at: dest) else {
            throw NSError(domain: "LibriRead", code: 6, userInfo: [NSLocalizedDescriptionKey: "Không nạp được font này."])
        }
        let display = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        settings.customFontFileName = url.lastPathComponent
        settings.customFontDisplayName = display
        settings.customFontPostScriptName = psName
        settings.readerFont = .custom
        save()
        return display
    }

    private func registerLocalFile(destURL: URL, originalName: String, format: BookFormat) -> BookItem {
        let meta = IosDocumentParser.extractMetadata(url: destURL, format: format)
        var coverFileName: String? = nil
        if let coverData = meta.coverData {
            let cname = "cover_\(UUID().uuidString).jpg"
            let curl = coversDir.appendingPathComponent(cname)
            if (try? coverData.write(to: curl)) != nil {
                coverFileName = cname
            }
        }

        let fallbackTitle = URL(fileURLWithPath: originalName).deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let title = meta.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackTitle : meta.title
        let book = BookItem(
            id: UUID(),
            title: title.isEmpty ? "Sách mới" : title,
            author: meta.author.isEmpty ? "Không rõ tác giả" : meta.author,
            format: format,
            fileName: destURL.lastPathComponent,
            coverFileName: coverFileName,
            totalUnits: max(1, meta.totalUnits),
            currentUnit: 0,
            currentParagraph: 0,
            isFavorite: false,
            status: .unread,
            collectionIds: [],
            addedAt: Date(),
            lastReadAt: Date()
        )
        books.insert(book, at: 0)
        save()
        return book
    }

    func updatePosition(bookId: UUID, unit: Int, total: Int, paragraph: Int) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let safeTotal = max(1, total)
        let safeUnit = max(0, min(unit, safeTotal - 1))
        books[idx].currentUnit = safeUnit
        books[idx].totalUnits = safeTotal
        books[idx].currentParagraph = max(0, paragraph)
        books[idx].status = (safeUnit + 1 >= safeTotal && safeTotal > 1) ? .finished : .reading
        books[idx].lastReadAt = Date()
        UserDefaults.standard.set(Date().timeIntervalSince1970 * 1000, forKey: "libriread_pos_at_\(bookId.uuidString)")
        save()
        onPositionSaved?(books[idx])
    }

    func positionTimestamp(for bookId: UUID) -> Double {
        UserDefaults.standard.double(forKey: "libriread_pos_at_\(bookId.uuidString)")
    }

    /// Áp dụng vị trí đọc đồng bộ từ máy khác (không đẩy ngược lại cloud)
    func applyRemotePosition(bookId: UUID, unit: Int, paragraph: Int, updatedAt: Date) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let safeTotal = max(1, books[idx].totalUnits)
        let safeUnit = max(0, min(unit, safeTotal - 1))
        books[idx].currentUnit = safeUnit
        books[idx].currentParagraph = max(0, paragraph)
        books[idx].status = (safeUnit + 1 >= safeTotal && safeTotal > 1) ? .finished : .reading
        books[idx].lastReadAt = updatedAt
        UserDefaults.standard.set(updatedAt.timeIntervalSince1970 * 1000, forKey: "libriread_pos_at_\(bookId.uuidString)")
        save()
    }

    func toggleFavorite(bookId: UUID) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].isFavorite.toggle()
        save()
    }

    func updateStatus(bookId: UUID, status: ReadingStatus) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].status = status
        if status == .finished {
            books[idx].currentUnit = max(0, books[idx].totalUnits - 1)
        } else if status == .unread {
            books[idx].currentUnit = 0
            books[idx].currentParagraph = 0
        }
        save()
    }

    func delete(book: BookItem) {
        books.removeAll { $0.id == book.id }
        bookmarks.removeAll { $0.bookId == book.id }
        highlights.removeAll { $0.bookId == book.id }
        try? FileManager.default.removeItem(at: fileURL(for: book))
        if let c = book.coverFileName {
            try? FileManager.default.removeItem(at: coversDir.appendingPathComponent(c))
        }
        save()
    }

    // Collections
    func createCollection(name: String, description: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        collections.append(BookCollection(id: UUID(), name: clean, description: description.trimmingCharacters(in: .whitespacesAndNewlines), createdAt: Date()))
        save()
    }

    func deleteCollection(id: UUID) {
        collections.removeAll { $0.id == id }
        for i in books.indices {
            books[i].collectionIds.removeAll { $0 == id }
        }
        save()
    }

    func toggleBook(bookId: UUID, inCollection collectionId: UUID) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        if books[idx].collectionIds.contains(collectionId) {
            books[idx].collectionIds.removeAll { $0 == collectionId }
        } else {
            books[idx].collectionIds.append(collectionId)
        }
        save()
    }

    // Bookmarks
    func addBookmark(book: BookItem, unitIndex: Int, excerpt: String) {
        bookmarks.insert(
            BookmarkItem(
                id: UUID(),
                bookId: book.id,
                bookTitle: book.title,
                unitIndex: unitIndex,
                label: "Mục \(unitIndex + 1) / \(book.totalUnits)",
                excerpt: String(excerpt.prefix(160)),
                createdAt: Date()
            ),
            at: 0
        )
        save()
    }

    func deleteBookmark(id: UUID) {
        bookmarks.removeAll { $0.id == id }
        save()
    }

    // Highlights
    func addHighlight(book: BookItem, unitIndex: Int, text: String, note: String, color: HighlightColor) {
        highlights.insert(
            HighlightItem(
                id: UUID(),
                bookId: book.id,
                bookTitle: book.title,
                unitIndex: unitIndex,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                color: color,
                createdAt: Date()
            ),
            at: 0
        )
        save()
    }

    func deleteHighlight(id: UUID) {
        highlights.removeAll { $0.id == id }
        save()
    }

    // Vocab Cards
    func addVocab(word: String, translation: String, context: String, bookTitle: String, src: String = "auto", tgt: String = "vi") {
        vocabCards.insert(
            VocabCard(
                id: UUID(),
                word: word.trimmingCharacters(in: .whitespacesAndNewlines),
                translation: translation.trimmingCharacters(in: .whitespacesAndNewlines),
                context: String(context.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220)),
                bookTitle: bookTitle,
                sourceLang: src,
                targetLang: tgt,
                mastered: false,
                createdAt: Date()
            ),
            at: 0
        )
        save()
    }

    func toggleVocabMastered(id: UUID) {
        guard let idx = vocabCards.firstIndex(where: { $0.id == id }) else { return }
        vocabCards[idx].mastered.toggle()
        save()
    }

    func deleteVocab(id: UUID) {
        vocabCards.removeAll { $0.id == id }
        save()
    }

    func save() {
        let enc = JSONEncoder()
        if let d = try? enc.encode(books) { UserDefaults.standard.set(d, forKey: booksKey) }
        if let d = try? enc.encode(collections) { UserDefaults.standard.set(d, forKey: collectionsKey) }
        if let d = try? enc.encode(bookmarks) { UserDefaults.standard.set(d, forKey: bookmarksKey) }
        if let d = try? enc.encode(highlights) { UserDefaults.standard.set(d, forKey: highlightsKey) }
        if let d = try? enc.encode(vocabCards) { UserDefaults.standard.set(d, forKey: vocabKey) }
        if let d = try? enc.encode(settings) { UserDefaults.standard.set(d, forKey: settingsKey) }
    }

    private func load() {
        let dec = JSONDecoder()
        if let d = UserDefaults.standard.data(forKey: booksKey), let v = try? dec.decode([BookItem].self, from: d) { books = v }
        if let d = UserDefaults.standard.data(forKey: collectionsKey), let v = try? dec.decode([BookCollection].self, from: d) { collections = v }
        if let d = UserDefaults.standard.data(forKey: bookmarksKey), let v = try? dec.decode([BookmarkItem].self, from: d) { bookmarks = v }
        if let d = UserDefaults.standard.data(forKey: highlightsKey), let v = try? dec.decode([HighlightItem].self, from: d) { highlights = v }
        if let d = UserDefaults.standard.data(forKey: vocabKey), let v = try? dec.decode([VocabCard].self, from: d) { vocabCards = v }
        if let d = UserDefaults.standard.data(forKey: settingsKey), let v = try? dec.decode(ReaderSettings.self, from: d) {
            var loaded = v
            // Auto-migrate legacy AVSpeechUtterance rate (0.30..0.75) to direct speed multiplier (0.5x..2.5x)
            if loaded.ttsRate < 0.76 {
                loaded.ttsRate = max(0.5, min(2.5, loaded.ttsRate * 2.0))
            }
            settings = loaded
        }
    }
}
