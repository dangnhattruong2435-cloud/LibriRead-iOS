import Foundation
import SwiftUI
import UIKit
import CoreText

enum BookFormat: String, Codable, CaseIterable {
    case pdf = "PDF"
    case epub = "EPUB"
    case fb2 = "FB2"
    case docx = "DOCX"
    case rtf = "RTF"
    case txt = "TXT"
    case md = "MD"
    case html = "HTML"
    case cbz = "CBZ"

    static func from(url: URL) -> BookFormat? {
        switch url.pathExtension.lowercased() {
        case "pdf": return .pdf
        case "epub": return .epub
        case "fb2": return .fb2
        case "docx": return .docx
        case "rtf": return .rtf
        case "txt", "log", "csv", "srt", "json": return .txt
        case "md", "markdown": return .md
        case "html", "htm", "xhtml", "xml": return .html
        case "cbz": return .cbz
        default: return nil
        }
    }

    var badgeColor: Color {
        switch self {
        case .pdf: return Color(hex: 0xD32F2F)
        case .epub: return Color(hex: 0x1565C0)
        case .fb2: return Color(hex: 0x00838F)
        case .docx: return Color(hex: 0x283593)
        case .rtf: return Color(hex: 0x5D4037)
        case .txt: return Color(hex: 0x455A64)
        case .md: return Color(hex: 0x00695C)
        case .html: return Color(hex: 0xE65100)
        case .cbz: return Color(hex: 0x6A1B9A)
        }
    }
}

enum ReadingStatus: String, Codable, CaseIterable {
    case unread = "UNREAD"
    case reading = "READING"
    case finished = "FINISHED"

    var label: String {
        switch self {
        case .unread: return "Chưa đọc"
        case .reading: return "Đang đọc"
        case .finished: return "Đã đọc"
        }
    }
}

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case day = "DAY"
    case sepia = "SEPIA"
    case sepiaContrast = "SEPIA_CONTRAST"
    case dawn = "DAWN"
    case eink = "EINK"
    case night = "NIGHT"
    case nightContrast = "NIGHT_CONTRAST"
    case console = "CONSOLE"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .day: return "Ngày"
        case .sepia: return "Sepia"
        case .sepiaContrast: return "Sepia đậm"
        case .dawn: return "Rạng đông"
        case .eink: return "E-ink"
        case .night: return "Đêm"
        case .nightContrast: return "Đêm đậm"
        case .console: return "Console"
        }
    }

    var isDark: Bool {
        self == .night || self == .nightContrast || self == .console
    }

    var background: Color {
        switch self {
        case .day: return Color(hex: 0xFAF9F6)
        case .sepia: return Color(hex: 0xF4ECD8)
        case .sepiaContrast: return Color(hex: 0xECE0C4)
        case .dawn: return Color(hex: 0xF8EDE3)
        case .eink: return Color(hex: 0xECECE6)
        case .night: return Color(hex: 0x121619)
        case .nightContrast: return Color(hex: 0x0B0E11)
        case .console: return Color(hex: 0x000000)
        }
    }

    var text: Color {
        switch self {
        case .day: return Color(hex: 0x1E1E1E)
        case .sepia: return Color(hex: 0x3E2E1E)
        case .sepiaContrast: return Color(hex: 0x1B130B)
        case .dawn: return Color(hex: 0x2D232E)
        case .eink: return Color(hex: 0x111111)
        case .night: return Color(hex: 0xDADEE2)
        case .nightContrast: return Color(hex: 0xF2F5F7)
        case .console: return Color(hex: 0xC5C8C6)
        }
    }

    var secondaryText: Color {
        switch self {
        case .day: return Color(hex: 0x666666)
        case .sepia: return Color(hex: 0x705D47)
        case .sepiaContrast: return Color(hex: 0x4B3824)
        case .dawn: return Color(hex: 0x6E5A68)
        case .eink: return Color(hex: 0x4D4D4D)
        case .night: return Color(hex: 0x939CA4)
        case .nightContrast: return Color(hex: 0xAAB3BC)
        case .console: return Color(hex: 0x7A8086)
        }
    }

    var accent: Color {
        switch self {
        case .day: return Color(hex: 0x095262)
        case .sepia: return Color(hex: 0x8B5A2B)
        case .sepiaContrast: return Color(hex: 0x7A4519)
        case .dawn: return Color(hex: 0xC06C84)
        case .eink: return Color(hex: 0x222222)
        case .night: return Color(hex: 0x4FB6CA)
        case .nightContrast: return Color(hex: 0xF5B82E)
        case .console: return Color(hex: 0x81A2BE)
        }
    }
}

/// Vietnamese-safe native iOS font families (fixes diacritic rendering issues of default serif design).
enum ReaderFont: String, Codable, CaseIterable, Identifiable {
    case times = "TIMES"
    case georgia = "GEORGIA"
    case palatino = "PALATINO"
    case sans = "SANS"
    case avenir = "AVENIR"
    case mono = "MONO"
    case custom = "CUSTOM"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .times: return "Times Serif"
        case .georgia: return "Georgia"
        case .palatino: return "Palatino"
        case .sans: return "Sans-Serif"
        case .avenir: return "Avenir"
        case .mono: return "Mono"
        case .custom: return "Font tải lên"
        }
    }

    func font(size: CGFloat, weight: Font.Weight = .regular, customPostScriptName: String = "") -> Font {
        switch self {
        case .times:
            return Font.custom(weight == .bold || weight == .semibold ? "TimesNewRomanPS-BoldMT" : "TimesNewRomanPSMT", size: size)
        case .georgia:
            return Font.custom(weight == .bold || weight == .semibold ? "Georgia-Bold" : "Georgia", size: size)
        case .palatino:
            return Font.custom(weight == .bold || weight == .semibold ? "Palatino-Bold" : "Palatino-Roman", size: size)
        case .sans:
            return Font.system(size: size, weight: weight, design: .default)
        case .avenir:
            return Font.custom(weight == .bold || weight == .semibold ? "AvenirNext-DemiBold" : "AvenirNext-Regular", size: size)
        case .mono:
            return Font.custom(weight == .bold || weight == .semibold ? "Menlo-Bold" : "Menlo-Regular", size: size)
        case .custom:
            if !customPostScriptName.isEmpty {
                return Font.custom(customPostScriptName, size: size)
            }
            return Font.custom("TimesNewRomanPSMT", size: size)
        }
    }
}

enum UiFont: String, Codable, CaseIterable, Identifiable {
    case `default` = "DEFAULT"
    case sans = "SANS"
    case serif = "SERIF"
    case mono = "MONO"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .default: return "Mặc định"
        case .sans: return "Avenir / Sans"
        case .serif: return "Georgia / Serif"
        case .mono: return "Menlo / Mono"
        }
    }

    var fontDesign: Font.Design {
        switch self {
        case .default, .sans: return .default
        case .serif: return .serif
        case .mono: return .monospaced
        }
    }
}

enum AppAccents {
    static let palette: [(String, UInt32)] = [
        ("Cam đào", 0xE8A488),
        ("Đỏ san hô", 0xE55C5C),
        ("Vàng hổ phách", 0xF5B82E),
        ("Xanh ngọc", 0x10A37F),
        ("Xanh Teal", 0x095262),
        ("Xanh dương", 0x2B7CE9),
        ("Tím", 0x8B5CF6),
        ("Hồng", 0xEC4899)
    ]

    static func color(at index: Int) -> Color {
        guard palette.indices.contains(index) else { return Color(hex: 0x095262) }
        return Color(hex: palette[index].1)
    }
}

enum HighlightColor: String, Codable, CaseIterable, Identifiable {
    case yellow = "YELLOW"
    case green = "GREEN"
    case blue = "BLUE"
    case pink = "PINK"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .yellow: return "Vàng"
        case .green: return "Xanh lá"
        case .blue: return "Xanh dương"
        case .pink: return "Hồng"
        }
    }

    var color: Color {
        switch self {
        case .yellow: return Color(hex: 0xFFD54F).opacity(0.40)
        case .green: return Color(hex: 0x81C784).opacity(0.40)
        case .blue: return Color(hex: 0x64B5F6).opacity(0.40)
        case .pink: return Color(hex: 0xF48FB1).opacity(0.40)
        }
    }
}

struct BookItem: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var author: String
    var format: BookFormat
    var fileName: String
    var coverFileName: String?
    var totalUnits: Int
    var currentUnit: Int
    var currentParagraph: Int
    var isFavorite: Bool
    var status: ReadingStatus
    var collectionIds: [UUID]
    var addedAt: Date
    var lastReadAt: Date

    var progress: Double {
        guard totalUnits > 0 else { return 0 }
        return min(1.0, max(0.0, Double(currentUnit + 1) / Double(totalUnits)))
    }
}

struct BookCollection: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var description: String
    var createdAt: Date
}

struct BookmarkItem: Identifiable, Codable, Hashable {
    let id: UUID
    let bookId: UUID
    var bookTitle: String
    var unitIndex: Int
    var label: String
    var excerpt: String
    var createdAt: Date
}

struct HighlightItem: Identifiable, Codable, Hashable {
    let id: UUID
    let bookId: UUID
    var bookTitle: String
    var unitIndex: Int
    var text: String
    var note: String
    var color: HighlightColor
    var createdAt: Date
}

struct VocabCard: Identifiable, Codable, Hashable {
    let id: UUID
    var word: String
    var translation: String
    var context: String
    var bookTitle: String
    var sourceLang: String
    var targetLang: String
    var mastered: Bool
    var createdAt: Date
}

struct DocumentChapter: Identifiable, Hashable {
    let id: Int
    let title: String
    let paragraphs: [String]
}

struct ReaderSettings: Codable {
    var theme: ReaderTheme = .sepia
    var readerFont: ReaderFont = .georgia
    var fontSize: Double = 18
    var isBoldText: Bool = false
    var lineSpacing: Double = 8
    var marginHorizontal: Double = 20
    var showPageMargins: Bool = true
    var bionicReading: Bool = false
    var readingRuler: Bool = false
    var horizontalPaging: Bool = false
    var rsvpWpm: Int = 260
    var ttsRate: Float = 1.0 // Direct multiplier: 0.5x – 2.5x
    var ttsPitch: Float = 1.0
    var ttsVoiceId: String = ""
    var ttsEngine: String = "GOOGLE" // "GOOGLE" or "SYSTEM"
    var ttsMultiLang: Bool = true
    var translateTargetLang: String = "vi"
    var gridViewEnabled: Bool = false
    var shelfColumns: Int = 3
    var cardCornerRadius: Double = 12
    var showShelfBadges: Bool = true
    var accentColorIndex: Int = 4
    var amoledBlack: Bool = false
    var uiFont: UiFont = .default
    var customFontFileName: String = ""
    var customFontDisplayName: String = ""
    var customFontPostScriptName: String = ""
    var keepScreenOn: Bool = false
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: opacity
        )
    }
}

/// Registers a user-imported `.ttf`/`.otf` file with CoreText and returns its PostScript name.
func registerCustomFont(at url: URL) -> String? {
    var error: Unmanaged<CFError>?
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
    guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
          let first = descriptors.first,
          let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String else {
        return nil
    }
    return name
}
