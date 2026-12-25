import Foundation
import SwiftUI

enum BookFormat: String, Codable, CaseIterable {
    case pdf = "PDF"
    case epub = "EPUB"
    case txt = "TXT"
    case md = "MD"
    case html = "HTML"

    static func from(url: URL) -> BookFormat? {
        switch url.pathExtension.lowercased() {
        case "pdf": return .pdf
        case "epub": return .epub
        case "txt": return .txt
        case "md", "markdown": return .md
        case "html", "htm": return .html
        default: return nil
        }
    }

    var badgeColor: Color {
        switch self {
        case .pdf: return Color(red: 0.83, green: 0.18, blue: 0.18)
        case .epub: return Color(red: 0.08, green: 0.40, blue: 0.75)
        case .txt: return Color(red: 0.27, green: 0.35, blue: 0.39)
        case .md: return Color(red: 0.0, green: 0.41, blue: 0.36)
        case .html: return Color(red: 0.90, green: 0.32, blue: 0.0)
        }
    }
}

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case day = "Ngày"
    case sepia = "Sepia"
    case eink = "E-ink"
    case night = "Đêm"
    case console = "Console"

    var id: String { rawValue }

    var isDark: Bool { self == .night || self == .console }

    var background: Color {
        switch self {
        case .day: return Color(red: 0.98, green: 0.976, blue: 0.965)
        case .sepia: return Color(red: 0.957, green: 0.925, blue: 0.847)
        case .eink: return Color(red: 0.925, green: 0.925, blue: 0.902)
        case .night: return Color(red: 0.07, green: 0.086, blue: 0.098)
        case .console: return .black
        }
    }

    var text: Color {
        switch self {
        case .day: return Color(red: 0.12, green: 0.12, blue: 0.12)
        case .sepia: return Color(red: 0.24, green: 0.18, blue: 0.12)
        case .eink: return Color(red: 0.07, green: 0.07, blue: 0.07)
        case .night: return Color(red: 0.86, green: 0.87, blue: 0.89)
        case .console: return Color(red: 0.77, green: 0.78, blue: 0.78)
        }
    }

    var accent: Color {
        switch self {
        case .day: return Color(red: 0.035, green: 0.32, blue: 0.384)
        case .sepia: return Color(red: 0.545, green: 0.353, blue: 0.169)
        case .eink: return Color(red: 0.13, green: 0.13, blue: 0.13)
        case .night: return Color(red: 0.31, green: 0.71, blue: 0.79)
        case .console: return Color(red: 0.51, green: 0.64, blue: 0.75)
        }
    }
}

struct BookItem: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var author: String
    var format: BookFormat
    var fileName: String
    var totalUnits: Int
    var currentUnit: Int
    var currentParagraph: Int
    var isFavorite: Bool
    var lastReadAt: Date

    var progress: Double {
        guard totalUnits > 0 else { return 0 }
        return min(1.0, max(0.0, Double(currentUnit + 1) / Double(totalUnits)))
    }
}

struct DocumentChapter: Identifiable, Hashable {
    let id: Int
    let title: String
    let paragraphs: [String]
}

struct ReaderSettings: Codable {
    var theme: ReaderTheme = .sepia
    var fontSize: Double = 18
    var lineSpacing: Double = 8
    var useSerifFont: Bool = true
    var horizontalPaging: Bool = false
    var ttsRate: Float = 0.50 // AVSpeechUtteranceDefaultSpeechRate ~0.5
    var ttsPitch: Float = 1.0
    var ttsVoiceId: String = ""
}
