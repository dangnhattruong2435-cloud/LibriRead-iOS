import Foundation
import Combine

final class BookStore: ObservableObject {
    @Published var books: [BookItem] = []
    @Published var settings: ReaderSettings = ReaderSettings()

    private let booksKey = "libriread_ios_books_v1"
    private let settingsKey = "libriread_ios_settings_v1"

    var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        load()
    }

    func fileURL(for book: BookItem) -> URL {
        documentsDir.appendingPathComponent(book.fileName)
    }

    func importFile(from url: URL) throws -> BookItem {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        guard let format = BookFormat.from(url: url) else {
            throw NSError(domain: "LibriRead", code: 1, userInfo: [NSLocalizedDescriptionKey: "Định dạng chưa hỗ trợ: \(url.pathExtension)"])
        }
        let safeName = "\(Int(Date().timeIntervalSince1970))_\(url.lastPathComponent)"
        let dest = documentsDir.appendingPathComponent(safeName)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: url, to: dest)

        let title = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let book = BookItem(
            id: UUID(),
            title: title.isEmpty ? "Sách mới" : title,
            author: "Tài liệu \(format.rawValue)",
            format: format,
            fileName: safeName,
            totalUnits: 1,
            currentUnit: 0,
            currentParagraph: 0,
            isFavorite: false,
            lastReadAt: Date()
        )
        books.insert(book, at: 0)
        save()
        return book
    }

    func updatePosition(bookId: UUID, unit: Int, total: Int, paragraph: Int) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].currentUnit = max(0, min(unit, max(0, total - 1)))
        books[idx].totalUnits = max(1, total)
        books[idx].currentParagraph = max(0, paragraph)
        books[idx].lastReadAt = Date()
        save()
    }

    func toggleFavorite(bookId: UUID) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].isFavorite.toggle()
        save()
    }

    func delete(book: BookItem) {
        books.removeAll { $0.id == book.id }
        try? FileManager.default.removeItem(at: fileURL(for: book))
        save()
    }

    func save() {
        if let data = try? JSONEncoder().encode(books) {
            UserDefaults.standard.set(data, forKey: booksKey)
        }
        if let sData = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(sData, forKey: settingsKey)
        }
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: booksKey),
           let decoded = try? JSONDecoder().decode([BookItem].self, from: data) {
            books = decoded
        }
        if let sData = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(ReaderSettings.self, from: sData) {
            settings = decoded
        }
    }
}
