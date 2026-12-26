import SwiftUI
import Combine
import UniformTypeIdentifiers

let kTealBar = Color(hex: 0x095262)
let kAmberAccent = Color(hex: 0xF5B82E)
let kCoralAccent = Color(hex: 0xE8A488)
let kSheetDark = Color(hex: 0x191B1C)

private struct OptionalFontDesign: ViewModifier {
    let design: Font.Design
    func body(content: Content) -> some View {
        if #available(iOS 16.1, *) {
            content.fontDesign(design)
        } else {
            content
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var store: BookStore
    @State private var selectedBook: BookItem?
    @State private var overrideUnit: Int? = nil

    var body: some View {
        let accent = AppAccents.color(at: store.settings.accentColorIndex)
        TabView {
            LibraryView(onOpenBook: { book in
                overrideUnit = nil
                selectedBook = book
            })
            .tabItem { Label("Thư viện", systemImage: "books.vertical") }

            CollectionsView(onOpenBook: { book in
                overrideUnit = nil
                selectedBook = book
            })
            .tabItem { Label("Bộ sưu tập", systemImage: "folder") }

            NotesAndVocabView(onOpenBookAt: { bookId, unit in
                if let b = store.books.first(where: { $0.id == bookId }) {
                    overrideUnit = unit
                    selectedBook = b
                }
            })
            .tabItem { Label("Ghi chú", systemImage: "bookmark") }

            SettingsView()
                .tabItem { Label("Cài đặt", systemImage: "gearshape") }
        }
        .tint(accent)
        .modifier(OptionalFontDesign(design: store.settings.uiFont.fontDesign))
        .fullScreenCover(item: $selectedBook) { book in
            let fresh = store.books.first(where: { $0.id == book.id }) ?? book
            ReaderView(book: fresh, initialUnitOverride: overrideUnit, onClose: {
                selectedBook = nil
                overrideUnit = nil
            })
        }
        .onReceive(NotificationCenter.default.publisher(for: .libriReadOpenBook)) { note in
            if let book = note.object as? BookItem {
                let fresh = store.books.first(where: { $0.id == book.id }) ?? book
                overrideUnit = nil
                selectedBook = fresh
            }
        }
    }
}

// MARK: - Cover View
struct BookCoverView: View {
    @EnvironmentObject private var store: BookStore
    let book: BookItem

    var body: some View {
        Group {
            if let img = store.coverImage(for: book) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: [book.format.badgeColor.opacity(0.9), book.format.badgeColor.opacity(0.55)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .overlay(
                    VStack(spacing: 4) {
                        Image(systemName: "book.closed.fill")
                            .foregroundColor(.white.opacity(0.9))
                        Text(book.format.rawValue)
                            .font(.caption2.bold())
                            .foregroundColor(.white)
                    }
                )
            }
        }
        .clipped()
    }
}

// MARK: - Library Screen (Matches Modernized Android APK)
struct LibraryView: View {
    @EnvironmentObject private var store: BookStore
    @State private var showImporter = false
    @State private var showWebSheet = false
    @State private var webUrlInput = ""
    @State private var isImporting = false
    @State private var searchText = ""
    @State private var statusFilter: String = "ALL"
    @State private var formatFilter: String? = nil
    @State private var sortMode: String = "RECENT"
    @State private var collectionBook: BookItem? = nil
    @State private var errorMessage: String? = nil
    let onOpenBook: (BookItem) -> Void

    private var accent: Color { AppAccents.color(at: store.settings.accentColorIndex) }

    private var recentBook: BookItem? {
        store.books.filter { $0.status == .reading || $0.progress > 0 }
            .max(by: { $0.lastReadAt < $1.lastReadAt })
            ?? store.books.max(by: { $0.lastReadAt < $1.lastReadAt })
    }

    private var filtered: [BookItem] {
        store.books.filter { b in
            let matchSearch = searchText.isEmpty ||
                b.title.localizedCaseInsensitiveContains(searchText) ||
                b.author.localizedCaseInsensitiveContains(searchText) ||
                b.format.rawValue.localizedCaseInsensitiveContains(searchText)
            let matchStatus: Bool = {
                switch statusFilter {
                case "READING": return b.status == .reading
                case "FAVORITE": return b.isFavorite
                case "FINISHED": return b.status == .finished
                default: return true
                }
            }()
            let matchFormat = formatFilter == nil || b.format.rawValue == formatFilter
            return matchSearch && matchStatus && matchFormat
        }.sorted { a, b in
            switch sortMode {
            case "TITLE": return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case "PROGRESS": return a.progress > b.progress
            case "NEWEST": return a.addedAt > b.addedAt
            default: return a.lastReadAt > b.lastReadAt
            }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    VStack(spacing: 12) {
                    // Continue Reading Hero Card
                    if searchText.isEmpty, statusFilter == "ALL", let hero = recentBook {
                        Button { onOpenBook(hero) } label: {
                            HStack(spacing: 12) {
                                BookCoverView(book: hero)
                                    .frame(width: 54, height: 80)
                                    .cornerRadius(10)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("TIẾP TỤC ĐỌC")
                                        .font(.caption2.bold())
                                        .foregroundColor(accent)
                                    Text(hero.title)
                                        .font(.headline)
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text("\(hero.format.rawValue) • Mục \(hero.currentUnit + 1)/\(max(1, hero.totalUnits)) • \(Int(hero.progress * 100))%")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    ProgressView(value: hero.progress)
                                        .tint(accent)
                                }
                                Spacer()
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 38))
                                    .foregroundColor(accent)
                            }
                            .padding(12)
                            .background(accent.opacity(0.12))
                            .cornerRadius(16)
                        }
                        .buttonStyle(.plain)
                    }

                    // 4 Stat Filter Pills
                    HStack(spacing: 8) {
                        statPill("Tất cả", count: store.books.count, selected: statusFilter == "ALL") { statusFilter = "ALL" }
                        statPill("Đang đọc", count: store.books.filter { $0.status == .reading }.count, selected: statusFilter == "READING") { statusFilter = "READING" }
                        statPill("Yêu thích", count: store.books.filter { $0.isFavorite }.count, selected: statusFilter == "FAVORITE") { statusFilter = "FAVORITE" }
                        statPill("Đã đọc", count: store.books.filter { $0.status == .finished }.count, selected: statusFilter == "FINISHED") { statusFilter = "FINISHED" }
                    }

                    // Format Filter Chips
                    let formats = Array(Set(store.books.map { $0.format.rawValue })).sorted()
                    if formats.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                formatChip("Mọi định dạng", selected: formatFilter == nil) { formatFilter = nil }
                                ForEach(formats, id: \.self) { fmt in
                                    formatChip(fmt, selected: formatFilter == fmt) {
                                        formatFilter = (formatFilter == fmt) ? nil : fmt
                                    }
                                }
                            }
                        }
                    }

                    if filtered.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "books.vertical")
                                .font(.system(size: 48))
                                .foregroundColor(.secondary.opacity(0.5))
                            Text(store.books.isEmpty ? "Thư viện đang trống" : "Không tìm thấy sách phù hợp")
                                .foregroundColor(.secondary)
                            Text("Nhấn \"+ Thêm sách\" để chọn PDF, EPUB, FB2, DOCX, RTF, TXT, MD, HTML, CBZ, ZIP, SRT...")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            Button { showImporter = true } label: {
                                Label("Thêm sách từ Tệp (Files)", systemImage: "plus.circle.fill")
                                    .font(.subheadline.bold())
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(accent)
                            .padding(.top, 6)
                        }
                        .padding(.vertical, 60)
                    } else if store.settings.gridViewEnabled {
                        let cols = Array(repeating: GridItem(.flexible(), spacing: 10), count: max(2, min(3, store.settings.shelfColumns)))
                        LazyVGrid(columns: cols, spacing: 14) {
                            ForEach(filtered) { book in
                                gridCard(book: book)
                            }
                        }
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(filtered) { book in
                                listCard(book: book)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 84)
            }
            .background(store.settings.amoledBlack && store.settings.theme.isDark ? Color.black : Color(.systemGroupedBackground))

            // Prominent Floating "+ Thêm sách" button (matches Android APK)
            Button { showImporter = true } label: {
                HStack(spacing: 6) {
                    if isImporting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "plus").font(.headline.bold())
                    }
                    Text(isImporting ? "Đang nhập..." : "Thêm sách")
                        .font(.subheadline.bold())
                }
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(accent)
                .clipShape(Capsule())
                .shadow(color: Color.black.opacity(0.25), radius: 6, x: 0, y: 3)
            }
            .padding(.trailing, 18)
            .padding(.bottom, 16)
            }
            .searchable(text: $searchText, prompt: "Tìm tên sách, tác giả, định dạng...")
            .navigationTitle("LibriRead")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showImporter = true } label: {
                        Label("Thêm", systemImage: "plus.circle.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showImporter = true } label: { Label("Thêm sách từ Tệp (Files)", systemImage: "plus") }
                        Button { showWebSheet = true } label: { Label("Lưu bài viết Web (URL)", systemImage: "globe") }
                        Divider()
                        Button {
                            store.settings.gridViewEnabled.toggle()
                            store.save()
                        } label: {
                            Label(
                                store.settings.gridViewEnabled ? "Xem dạng danh sách" : "Xem dạng kệ sách",
                                systemImage: store.settings.gridViewEnabled ? "list.bullet" : "square.grid.2x2"
                            )
                        }
                        Divider()
                        Menu("Sắp xếp") {
                            Button("Đọc gần đây") { sortMode = "RECENT" }
                            Button("Tên A–Z") { sortMode = "TITLE" }
                            Button("Tiến độ") { sortMode = "PROGRESS" }
                            Button("Mới thêm") { sortMode = "NEWEST" }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.data, .content, .item],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    isImporting = true
                    DispatchQueue.global(qos: .userInitiated).async {
                        var lastErr: String? = nil
                        for url in urls {
                            do { _ = try store.importFile(from: url) }
                            catch { lastErr = error.localizedDescription }
                        }
                        DispatchQueue.main.async {
                            isImporting = false
                            if let e = lastErr { errorMessage = e }
                        }
                    }
                }
            }
            .alert("Lưu bài viết Web (Reader Mode)", isPresented: $showWebSheet) {
                TextField("https://...", text: $webUrlInput)
                Button("Tải & Lưu") {
                    let target = webUrlInput
                    webUrlInput = ""
                    Task {
                        do {
                            let saved = try await store.importWebArticle(urlString: target)
                            await MainActor.run { onOpenBook(saved) }
                        } catch {
                            await MainActor.run { errorMessage = error.localizedDescription }
                        }
                    }
                }
                Button("Hủy", role: .cancel) {}
            }
            .sheet(item: $collectionBook) { book in
                NavigationStack {
                    List(store.collections) { col in
                        let checked = (store.books.first(where: { $0.id == book.id })?.collectionIds.contains(col.id)) ?? false
                        Button {
                            store.toggleBook(bookId: book.id, inCollection: col.id)
                        } label: {
                            HStack {
                                Text(col.name).foregroundColor(.primary)
                                Spacer()
                                if checked { Image(systemName: "checkmark").foregroundColor(accent) }
                            }
                        }
                    }
                    .navigationTitle("Thêm vào bộ sưu tập")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Xong") { collectionBook = nil }
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .alert("Thông báo", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func statPill(_ title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(count)").font(.subheadline.bold())
                Text(title).font(.caption2).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(selected ? accent : Color(.secondarySystemGroupedBackground))
            .foregroundColor(selected ? .white : .primary)
            .cornerRadius(12)
        }
        .buttonStyle(.plain)
    }

    private func formatChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? accent : Color(.secondarySystemGroupedBackground))
                .foregroundColor(selected ? .white : .primary)
                .cornerRadius(10)
        }
        .buttonStyle(.plain)
    }

    private func gridCard(book: BookItem) -> some View {
        Button { onOpenBook(book) } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    BookCoverView(book: book)
                        .aspectRatio(0.67, contentMode: .fit)
                        .cornerRadius(store.settings.cardCornerRadius)
                    if book.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundColor(.red)
                            .padding(6)
                    }
                }
                Text(book.title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if store.settings.showShelfBadges {
                    HStack(spacing: 4) {
                        Text(book.format.rawValue)
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color(.tertiarySystemFill))
                            .cornerRadius(4)
                        Text("\(Int(book.progress * 100))%")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { bookContextMenu(book) }
    }

    private func listCard(book: BookItem) -> some View {
        Button { onOpenBook(book) } label: {
            HStack(spacing: 12) {
                BookCoverView(book: book)
                    .frame(width: 56, height: 82)
                    .cornerRadius(8)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    Text(book.author)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(book.format.rawValue)
                            .font(.caption2.bold())
                            .foregroundColor(book.format.badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(book.format.badgeColor.opacity(0.14))
                            .cornerRadius(6)
                        Text("\(book.status.label) • \(Int(book.progress * 100))%")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    ProgressView(value: book.progress).tint(accent)
                }
                Spacer()
                Button { store.toggleFavorite(bookId: book.id) } label: {
                    Image(systemName: book.isFavorite ? "heart.fill" : "heart")
                        .foregroundColor(book.isFavorite ? .red : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(store.settings.cardCornerRadius)
        }
        .buttonStyle(.plain)
        .contextMenu { bookContextMenu(book) }
    }

    @ViewBuilder
    private func bookContextMenu(_ book: BookItem) -> some View {
        ShareLink(item: store.fileURL(for: book)) {
            Label("Chia sẻ tới Zalo, Telegram…", systemImage: "square.and.arrow.up")
        }
        Button { collectionBook = book } label: { Label("Bộ sưu tập", systemImage: "folder") }
        Button { store.updateStatus(bookId: book.id, status: .finished) } label: { Label("Đánh dấu Đã đọc", systemImage: "checkmark.circle") }
        Button { store.updateStatus(bookId: book.id, status: .unread) } label: { Label("Đặt lại Chưa đọc", systemImage: "arrow.counterclockwise") }
        Button(role: .destructive) { store.delete(book: book) } label: { Label("Xóa sách", systemImage: "trash") }
    }
}

// MARK: - Collections Screen
struct CollectionsView: View {
    @EnvironmentObject private var store: BookStore
    @State private var showCreate = false
    @State private var newName = ""
    @State private var newDesc = ""
    let onOpenBook: (BookItem) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.collections) { col in
                    let members = store.books.filter { $0.collectionIds.contains(col.id) }
                    NavigationLink {
                        List(members) { book in
                            Button { onOpenBook(book) } label: {
                                HStack(spacing: 12) {
                                    BookCoverView(book: book).frame(width: 44, height: 64).cornerRadius(6)
                                    VStack(alignment: .leading) {
                                        Text(book.title).font(.headline).foregroundColor(.primary)
                                        Text("\(book.author) • \(book.format.rawValue)").font(.caption).foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                        .navigationTitle(col.name)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .font(.title2)
                                .foregroundColor(AppAccents.color(at: store.settings.accentColorIndex))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(col.name).font(.headline)
                                if !col.description.isEmpty {
                                    Text(col.description).font(.caption).foregroundColor(.secondary)
                                }
                                Text("\(members.count) cuốn sách").font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    offsets.forEach { store.deleteCollection(id: store.collections[$0].id) }
                }
            }
            .navigationTitle("Bộ sưu tập")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showCreate = true } label: { Image(systemName: "plus") }
                }
            }
            .alert("Tạo bộ sưu tập mới", isPresented: $showCreate) {
                TextField("Tên bộ sưu tập", text: $newName)
                TextField("Mô tả (tùy chọn)", text: $newDesc)
                Button("Tạo") {
                    store.createCollection(name: newName, description: newDesc)
                    newName = ""; newDesc = ""
                }
                Button("Hủy", role: .cancel) {}
            }
        }
    }
}

// MARK: - Notes, Highlights & Flashcards Screen
struct NotesAndVocabView: View {
    @EnvironmentObject private var store: BookStore
    @EnvironmentObject private var tts: TtsManager
    @State private var tab = 0
    @State private var studyMode = false
    @State private var cardIdx = 0
    @State private var flipped = false
    @State private var showAddCard = false
    @State private var newWord = ""
    @State private var newTrans = ""
    @State private var newCtx = ""
    let onOpenBookAt: (UUID, Int) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Picker("Loại", selection: $tab) {
                    Text("Flashcards (\(store.vocabCards.count))").tag(0)
                    Text("Ghi chú (\(store.highlights.count))").tag(1)
                    Text("Đánh dấu (\(store.bookmarks.count))").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if tab == 0 {
                    HStack {
                        Button(studyMode ? "Danh sách" : "Ôn tập Flashcard") {
                            studyMode.toggle()
                            flipped = false
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.vocabCards.isEmpty)
                        Spacer()
                        Button { showAddCard = true } label: {
                            Label("Thêm từ", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal)

                    if store.vocabCards.isEmpty {
                        Spacer()
                        Text("Chưa có từ vựng nào.\nHãy dịch đoạn văn trong sách hoặc bấm \"Thêm từ\".").foregroundColor(.secondary).multilineTextAlignment(.center).padding()
                        Spacer()
                    } else if studyMode {
                        let safe = min(max(0, cardIdx), store.vocabCards.count - 1)
                        let card = store.vocabCards[safe]
                        Spacer()
                        Text("Thẻ \(safe + 1) / \(store.vocabCards.count)").font(.caption).foregroundColor(.secondary)
                        VStack(spacing: 14) {
                            if !flipped {
                                Text(card.word).font(.title.bold()).multilineTextAlignment(.center)
                                Button { tts.speakOnce(card.word) } label: {
                                    Label("Nghe phát âm", systemImage: "speaker.wave.2")
                                }
                                Text("Chạm để xem nghĩa").font(.caption).foregroundColor(.secondary)
                            } else {
                                Text(card.translation).font(.title2.bold()).foregroundColor(AppAccents.color(at: store.settings.accentColorIndex)).multilineTextAlignment(.center)
                                if !card.context.isEmpty {
                                    Text("“\(card.context)”").font(.footnote.italic()).foregroundColor(.secondary).multilineTextAlignment(.center)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(24)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(20)
                        .padding(.horizontal)
                        .onTapGesture { withAnimation { flipped.toggle() } }

                        HStack(spacing: 16) {
                            Button("Trước") {
                                flipped = false
                                cardIdx = safe > 0 ? safe - 1 : store.vocabCards.count - 1
                            }.buttonStyle(.bordered)
                            Button(card.mastered ? "Đã thuộc ✓" : "Đánh dấu thuộc") {
                                store.toggleVocabMastered(id: card.id)
                            }.buttonStyle(.bordered)
                            Button("Tiếp") {
                                flipped = false
                                cardIdx = safe + 1 < store.vocabCards.count ? safe + 1 : 0
                            }.buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 10)
                        Spacer()
                    } else {
                        List {
                            ForEach(store.vocabCards) { card in
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(card.word).font(.headline)
                                        Text(card.translation).font(.subheadline).foregroundColor(AppAccents.color(at: store.settings.accentColorIndex))
                                        if !card.context.isEmpty {
                                            Text("“\(card.context)”").font(.caption.italic()).foregroundColor(.secondary).lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                    Button { tts.speakOnce(card.word) } label: { Image(systemName: "speaker.wave.2") }.buttonStyle(.plain)
                                    Button { store.toggleVocabMastered(id: card.id) } label: {
                                        Image(systemName: card.mastered ? "checkmark.circle.fill" : "circle")
                                            .foregroundColor(card.mastered ? .green : .secondary)
                                    }.buttonStyle(.plain)
                                }
                            }
                            .onDelete { offsets in
                                offsets.forEach { store.deleteVocab(id: store.vocabCards[$0].id) }
                            }
                        }
                    }
                } else if tab == 1 {
                    List {
                        ForEach(store.highlights) { h in
                            Button { onOpenBookAt(h.bookId, h.unitIndex) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("\(h.bookTitle) • Mục \(h.unitIndex + 1)").font(.caption.bold()).foregroundColor(AppAccents.color(at: store.settings.accentColorIndex))
                                    Text(h.text).font(.subheadline).foregroundColor(.primary).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(h.color.color).cornerRadius(8)
                                    if !h.note.isEmpty {
                                        Text("Ghi chú: \(h.note)").font(.caption.italic()).foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            offsets.forEach { store.deleteHighlight(id: store.highlights[$0].id) }
                        }
                    }
                } else {
                    List {
                        ForEach(store.bookmarks) { bm in
                            Button { onOpenBookAt(bm.bookId, bm.unitIndex) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(bm.label).font(.headline).foregroundColor(.primary)
                                    Text(bm.bookTitle).font(.caption).foregroundColor(AppAccents.color(at: store.settings.accentColorIndex))
                                    if !bm.excerpt.isEmpty {
                                        Text(bm.excerpt).font(.caption).foregroundColor(.secondary).lineLimit(2)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            offsets.forEach { store.deleteBookmark(id: store.bookmarks[$0].id) }
                        }
                    }
                }
            }
            .navigationTitle("Ghi chú & Từ vựng")
            .alert("Thêm thẻ từ vựng", isPresented: $showAddCard) {
                TextField("Từ / cụm từ", text: $newWord)
                TextField("Nghĩa / bản dịch", text: $newTrans)
                TextField("Ngữ cảnh (tùy chọn)", text: $newCtx)
                Button("Lưu") {
                    if !newWord.isEmpty && !newTrans.isEmpty {
                        store.addVocab(word: newWord, translation: newTrans, context: newCtx, bookTitle: "Thêm thủ công")
                        newWord = ""; newTrans = ""; newCtx = ""
                    }
                }
                Button("Hủy", role: .cancel) {}
            }
        }
    }
}

// MARK: - Settings Screen (Matches Android 4-Tab Appearance + Font Picker + TTS)
struct SettingsView: View {
    @EnvironmentObject private var store: BookStore
    @EnvironmentObject private var tts: TtsManager
    @EnvironmentObject private var sync: CloudSync
    @State private var showFontPicker = false
    @State private var fontMessage: String? = nil
    @State private var authEmail = ""
    @State private var authPassword = ""
    @State private var authError: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("Đồng bộ Android ↔ iOS (Gmail)") {
                    if !sync.configured {
                        Text("Chưa cấu hình Firebase: thiếu file GoogleService-Info.plist trong app.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else if sync.signedIn {
                        HStack {
                            Image(systemName: "checkmark.icloud.fill").foregroundColor(.green)
                            VStack(alignment: .leading) {
                                Text("Đã đăng nhập").font(.subheadline.bold())
                                Text(sync.email).font(.caption).foregroundColor(.secondary)
                            }
                        }
                        if let last = sync.lastSyncAt {
                            Text("Đồng bộ lần cuối: \(last.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundColor(.secondary)
                        } else {
                            Text("Đang chờ đồng bộ lần đầu…").font(.caption).foregroundColor(.secondary)
                        }
                        if let msg = sync.message {
                            Text(msg).font(.caption).foregroundColor(.secondary)
                        }
                        HStack {
                            Button(sync.busy ? "Đang đồng bộ…" : "Đồng bộ ngay") { sync.syncNow() }
                                .disabled(sync.busy)
                            Spacer()
                            Button("Đăng xuất", role: .destructive) {
                                authError = nil
                                sync.signOut()
                            }
                        }
                    } else {
                        Text("Đăng nhập cùng 1 tài khoản Gmail trên Android và iOS để tiến độ đọc (chương/đoạn) tự đồng bộ giữa 2 máy.")
                            .font(.footnote).foregroundColor(.secondary)
                        TextField("Email (Gmail)", text: $authEmail)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Mật khẩu", text: $authPassword)
                        if let err = authError {
                            Text(err).font(.caption).foregroundColor(.red)
                        }
                        if let msg = sync.message {
                            Text(msg).font(.caption).foregroundColor(.secondary)
                        }
                        HStack {
                            Button(sync.busy ? "Đang đăng nhập…" : "Đăng nhập") {
                                authError = nil
                                sync.signIn(email: authEmail, password: authPassword) { err in
                                    authError = err
                                    if err == nil { authPassword = "" }
                                }
                            }
                            .disabled(sync.busy)
                            Spacer()
                            Button("Tạo tài khoản") {
                                authError = nil
                                sync.register(email: authEmail, password: authPassword) { err in
                                    authError = err
                                    if err == nil { authPassword = "" }
                                }
                            }
                            .disabled(sync.busy)
                        }
                        Text("Lần đầu: bấm “Tạo tài khoản” với Gmail của bạn và đặt mật khẩu (tối thiểu 6 ký tự). Máy còn lại chỉ cần Đăng nhập bằng đúng email + mật khẩu đó.")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }

                Section("Giao diện & Màu sắc") {
                    HStack(spacing: 10) {
                        ForEach(0..<AppAccents.palette.count, id: \.self) { idx in
                            let selected = store.settings.accentColorIndex == idx
                            Circle()
                                .fill(Color(hex: AppAccents.palette[idx].1))
                                .frame(width: 28, height: 28)
                                .overlay(
                                    selected ? Image(systemName: "checkmark").font(.caption2.bold()).foregroundColor(.white) : nil
                                )
                                .onTapGesture {
                                    store.settings.accentColorIndex = idx
                                    store.save()
                                }
                        }
                    }
                    Toggle("Nền đen tuyệt đối (AMOLED)", isOn: $store.settings.amoledBlack)
                    Picker("Khung thư viện", selection: Binding(
                        get: { store.settings.gridViewEnabled ? store.settings.shelfColumns : 1 },
                        set: { val in
                            store.settings.gridViewEnabled = val > 1
                            if val > 1 { store.settings.shelfColumns = val }
                            store.save()
                        }
                    )) {
                        Text("Danh sách").tag(1)
                        Text("Bìa lớn 2 cột").tag(2)
                        Text("Kệ sách 3 cột").tag(3)
                    }
                    Toggle("Hiện nhãn định dạng & % trên kệ", isOn: $store.settings.showShelfBadges)
                }

                Section("Phông chữ & Trang đọc (Chuẩn Tiếng Việt)") {
                    Picker("Phông chữ giao diện", selection: $store.settings.uiFont) {
                        ForEach(UiFont.allCases) { f in Text(f.displayName).tag(f) }
                    }
                    Picker("Chủ đề màu đọc", selection: $store.settings.theme) {
                        ForEach(ReaderTheme.allCases) { t in Text(t.displayName).tag(t) }
                    }
                    Picker("Phông chữ đọc sách", selection: $store.settings.readerFont) {
                        ForEach(ReaderFont.allCases) { f in
                            Text(f == .custom && !store.settings.customFontDisplayName.isEmpty ? store.settings.customFontDisplayName : f.displayName).tag(f)
                        }
                    }
                    Button {
                        showFontPicker = true
                    } label: {
                        Label(
                            store.settings.customFontDisplayName.isEmpty ? "Nạp font từ máy (.ttf / .otf)" : "Font tùy chỉnh: \(store.settings.customFontDisplayName)",
                            systemImage: "doc.badge.plus"
                        )
                    }
                    Stepper("Cỡ chữ: \(Int(store.settings.fontSize)) pt", value: $store.settings.fontSize, in: 13...32, step: 1)
                    Toggle("In đậm chữ đọc", isOn: $store.settings.isBoldText)
                    Toggle("Lật trang ngang (vuốt trái/phải)", isOn: $store.settings.horizontalPaging)
                    Toggle("Bionic Reading", isOn: $store.settings.bionicReading)
                    Toggle("Giữ màn hình luôn sáng khi đọc", isOn: $store.settings.keepScreenOn)
                }

                Section("Văn bản thành giọng nói (TTS)") {
                    Picker("Bộ máy đọc", selection: $store.settings.ttsEngine) {
                        Text("Google TTS (Tiếng Việt online)").tag("GOOGLE")
                        Text("Giọng hệ thống iOS (Offline)").tag("SYSTEM")
                    }
                    Picker("Giọng iOS (khi dùng Offline)", selection: $store.settings.ttsVoiceId) {
                        Text("Mặc định (vi-VN)").tag("")
                        ForEach(tts.availableVoices, id: \.identifier) { v in
                            Text("\(v.name) (\(v.language))").tag(v.identifier)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Tốc độ đọc: \(String(format: "%.2f", store.settings.ttsRate))x")
                        Slider(value: $store.settings.ttsRate, in: 0.5...2.5, step: 0.05)
                    }
                    VStack(alignment: .leading) {
                        Text("Cao độ giọng: \(String(format: "%.2f", store.settings.ttsPitch))x")
                        Slider(value: $store.settings.ttsPitch, in: 0.7...1.4)
                    }
                    Toggle("Chế độ đa ngôn ngữ (Việt/Anh)", isOn: $store.settings.ttsMultiLang)
                }

                Section("Dịch nhanh") {
                    Picker("Ngôn ngữ đích", selection: $store.settings.translateTargetLang) {
                        ForEach(IosTranslator.supportedLanguages, id: \.0) { code, name in
                            Text(name).tag(code)
                        }
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .onChange(of: store.settings.theme) { _ in store.save() }
            .onChange(of: store.settings.readerFont) { _ in store.save() }
            .onChange(of: store.settings.uiFont) { _ in store.save() }
            .onChange(of: store.settings.amoledBlack) { _ in store.save() }
            .onChange(of: store.settings.showShelfBadges) { _ in store.save() }
            .onChange(of: store.settings.fontSize) { _ in store.save() }
            .onChange(of: store.settings.isBoldText) { _ in store.save() }
            .onChange(of: store.settings.horizontalPaging) { _ in store.save() }
            .onChange(of: store.settings.bionicReading) { _ in store.save() }
            .onChange(of: store.settings.keepScreenOn) { _ in store.save() }
            .onChange(of: store.settings.ttsRate) { newVal in
                tts.updateParams(rate: newVal)
                store.save()
            }
            .onChange(of: store.settings.ttsPitch) { _ in store.save() }
            .onChange(of: store.settings.ttsVoiceId) { _ in store.save() }
            .onChange(of: store.settings.ttsEngine) { newVal in
                tts.updateParams(engine: newVal)
                store.save()
            }
            .onChange(of: store.settings.ttsMultiLang) { _ in store.save() }
            .onChange(of: store.settings.translateTargetLang) { _ in store.save() }
            .fileImporter(
                isPresented: $showFontPicker,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    do {
                        let name = try store.importCustomFont(from: url)
                        fontMessage = "Đã nạp font: \(name)"
                    } catch {
                        fontMessage = error.localizedDescription
                    }
                }
            }
            .alert("Font chữ", isPresented: Binding(get: { fontMessage != nil }, set: { if !$0 { fontMessage = nil } })) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(fontMessage ?? "")
            }
        }
    }
}
