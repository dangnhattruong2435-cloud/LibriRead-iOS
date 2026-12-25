import SwiftUI
import UniformTypeIdentifiers
import PDFKit

struct ContentView: View {
    @EnvironmentObject private var store: BookStore
    @State private var selectedBook: BookItem?

    var body: some View {
        TabView {
            LibraryView(onOpenBook: { selectedBook = $0 })
                .tabItem { Label("Thư viện", systemImage: "books.vertical") }
            SettingsView()
                .tabItem { Label("Cài đặt", systemImage: "gearshape") }
        }
        .accentColor(Color(red: 0.035, green: 0.32, blue: 0.384))
        .fullScreenCover(item: $selectedBook) { book in
            ReaderView(book: book, onClose: { selectedBook = nil })
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var store: BookStore
    @State private var showImporter = false
    @State private var searchText = ""
    @State private var errorMessage: String?
    let onOpenBook: (BookItem) -> Void

    private var filtered: [BookItem] {
        store.books.filter {
            searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { book in
                    Button { onOpenBook(book) } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(book.format.badgeColor.opacity(0.85))
                                .frame(width: 48, height: 68)
                                .overlay(
                                    Text(book.format.rawValue)
                                        .font(.caption2.bold())
                                        .foregroundColor(.white)
                                )
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.title)
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                Text("\(book.format.rawValue) • \(Int(book.progress * 100))%")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                ProgressView(value: book.progress)
                            }
                            Spacer()
                            Button {
                                store.toggleFavorite(bookId: book.id)
                            } label: {
                                Image(systemName: book.isFavorite ? "heart.fill" : "heart")
                                    .foregroundColor(book.isFavorite ? .red : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .onDelete { offsets in
                    offsets.forEach { store.delete(book: filtered[$0]) }
                }
            }
            .searchable(text: $searchText, prompt: "Tìm sách...")
            .navigationTitle("LibriRead")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showImporter = true } label: {
                        Label("Thêm sách", systemImage: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.pdf, .epub, .plainText, .html, .data],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    for url in urls {
                        do { _ = try store.importFile(from: url) }
                        catch { errorMessage = error.localizedDescription }
                    }
                }
            }
            .alert("Lỗi nhập file", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }
}

struct ReaderView: View {
    @EnvironmentObject private var store: BookStore
    @EnvironmentObject private var tts: TtsManager
    let book: BookItem
    let onClose: () -> Void

    @State private var chapters: [DocumentChapter] = []
    @State private var currentUnit = 0
    @State private var showToc = false
    @State private var showTts = false
    @State private var isBlackout = false

    private var theme: ReaderTheme { store.settings.theme }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                // Deep teal ReadEra top bar
                HStack {
                    Button(action: {
                        store.updatePosition(bookId: book.id, unit: currentUnit, total: max(1, chapters.count), paragraph: 0)
                        onClose()
                    }) {
                        Image(systemName: "chevron.left").font(.title3.weight(.semibold))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(book.title).font(.subheadline.bold()).lineLimit(1)
                        Text(chapters.indices.contains(currentUnit) ? chapters[currentUnit].title : "Trang \(currentUnit + 1)")
                            .font(.caption2).opacity(0.8).lineLimit(1)
                    }
                    Spacer()
                    if book.format != .pdf {
                        Button {
                            if chapters.indices.contains(currentUnit) {
                                let ch = chapters[currentUnit]
                                tts.start(
                                    bookTitle: book.title,
                                    chapterTitle: ch.title,
                                    paragraphs: ch.paragraphs,
                                    rate: store.settings.ttsRate,
                                    pitch: store.settings.ttsPitch,
                                    voiceId: store.settings.ttsVoiceId
                                )
                                showTts = true
                            }
                        } label: {
                            Image(systemName: tts.isPlaying ? "waveform" : "speaker.wave.2")
                        }
                    }
                    Button { showToc = true } label: {
                        Image(systemName: "list.bullet")
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(red: 0.035, green: 0.32, blue: 0.384))

                if book.format == .pdf {
                    PdfKitContainer(url: store.fileURL(for: book))
                } else if chapters.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.settings.horizontalPaging {
                    TabView(selection: $currentUnit) {
                        ForEach(chapters) { ch in
                            chapterScrollView(chapter: ch)
                                .tag(ch.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                ForEach(chapters) { ch in
                                    VStack(alignment: .leading, spacing: 12) {
                                        Text(ch.title)
                                            .font(fontFor(size: store.settings.fontSize + 4).bold())
                                            .foregroundColor(theme.accent)
                                            .padding(.top, ch.id == 0 ? 0 : 18)
                                            .id(ch.id)
                                            .onAppear {
                                                currentUnit = ch.id
                                                store.updatePosition(bookId: book.id, unit: ch.id, total: chapters.count, paragraph: 0)
                                            }
                                        ForEach(Array(ch.paragraphs.enumerated()), id: \.offset) { _, p in
                                            Text(p)
                                                .font(fontFor(size: store.settings.fontSize))
                                                .lineSpacing(store.settings.lineSpacing)
                                                .foregroundColor(theme.text)
                                        }
                                        Divider().padding(.vertical, 12)
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                        }
                        .onAppear {
                            if currentUnit > 0 {
                                proxy.scrollTo(currentUnit, anchor: .top)
                            }
                        }
                    }
                }

                // Bottom progress bar
                VStack(spacing: 4) {
                    Text("\(currentUnit + 1) trên \(max(1, chapters.count))")
                        .font(.caption2.bold())
                        .foregroundColor(.white)
                    Slider(
                        value: Binding(
                            get: { Double(currentUnit) },
                            set: { currentUnit = Int($0) }
                        ),
                        in: 0...Double(max(1, chapters.count - 1)),
                        step: 1
                    )
                    .tint(Color(red: 0.31, green: 0.82, blue: 0.91))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(red: 0.035, green: 0.32, blue: 0.384))
            }

            if isBlackout {
                Color.black.ignoresSafeArea()
                    .overlay(
                        VStack(spacing: 20) {
                            Image(systemName: "moon.zzz.fill").font(.largeTitle).foregroundColor(.gray)
                            Text(tts.isPlaying ? "Đang đọc nền..." : "Đang tạm dừng").foregroundColor(.gray)
                            HStack(spacing: 28) {
                                Button { tts.move(delta: -1) } label: { Image(systemName: "backward.end.fill").font(.title2) }
                                Button { tts.togglePlayPause() } label: {
                                    Image(systemName: tts.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 52))
                                }
                                Button { tts.move(delta: 1) } label: { Image(systemName: "forward.end.fill").font(.title2) }
                            }
                            .foregroundColor(.white.opacity(0.65))
                            Button("Mở sáng màn hình") { isBlackout = false }
                                .buttonStyle(.bordered)
                                .tint(.gray)
                        }
                    )
            }
        }
        .onAppear {
            currentUnit = book.currentUnit
            if book.format != .pdf {
                let url = store.fileURL(for: book)
                DispatchQueue.global(qos: .userInitiated).async {
                    let parsed = IosDocumentParser.parseTextBook(url: url, format: book.format)
                    DispatchQueue.main.async {
                        chapters = parsed
                        currentUnit = min(book.currentUnit, max(0, parsed.count - 1))
                    }
                }
            }
        }
        .sheet(isPresented: $showToc) {
            NavigationStack {
                List(chapters) { ch in
                    Button {
                        currentUnit = ch.id
                        showToc = false
                    } label: {
                        HStack {
                            Text("\(ch.id + 1)").foregroundColor(.secondary).font(.caption)
                            Text(ch.title).foregroundColor(ch.id == currentUnit ? theme.accent : .primary)
                        }
                    }
                }
                .navigationTitle("Mục lục")
            }
        }
        .sheet(isPresented: $showTts) {
            VStack(spacing: 16) {
                Text("Nghe TTS").font(.title3.bold())
                Text(tts.currentText).lineLimit(4).padding().background(Color.secondary.opacity(0.12)).cornerRadius(12)
                HStack(spacing: 28) {
                    Button { tts.move(delta: -1) } label: { Image(systemName: "backward.end.fill").font(.title2) }
                    Button { tts.togglePlayPause() } label: {
                        Image(systemName: tts.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 56))
                    }
                    Button { tts.move(delta: 1) } label: { Image(systemName: "forward.end.fill").font(.title2) }
                }
                Button("Chế độ màn hình đen (tiết kiệm pin)") {
                    showTts = false
                    isBlackout = true
                }
                .buttonStyle(.borderedProminent)
                Button("Dừng nghe", role: .destructive) {
                    tts.stop()
                    showTts = false
                }
            }
            .padding()
            .presentationDetents([.medium])
        }
    }

    private func chapterScrollView(chapter: DocumentChapter) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(chapter.title)
                    .font(fontFor(size: store.settings.fontSize + 4).bold())
                    .foregroundColor(theme.accent)
                ForEach(Array(chapter.paragraphs.enumerated()), id: \.offset) { _, p in
                    Text(p)
                        .font(fontFor(size: store.settings.fontSize))
                        .lineSpacing(store.settings.lineSpacing)
                        .foregroundColor(theme.text)
                }
            }
            .padding(20)
        }
    }

    private func fontFor(size: Double) -> Font {
        store.settings.useSerifFont
            ? .system(size: size, design: .serif)
            : .system(size: size, design: .default)
    }
}

struct PdfKitContainer: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}

struct SettingsView: View {
    @EnvironmentObject private var store: BookStore
    @EnvironmentObject private var tts: TtsManager

    var body: some View {
        NavigationStack {
            Form {
                Section("Giao diện đọc") {
                    Picker("Chủ đề màu", selection: $store.settings.theme) {
                        ForEach(ReaderTheme.allCases) { t in Text(t.rawValue).tag(t) }
                    }
                    Toggle("Dùng font Serif", isOn: $store.settings.useSerifFont)
                    Toggle("Lật trang ngang (vuốt trái/phải)", isOn: $store.settings.horizontalPaging)
                    Slider(value: $store.settings.fontSize, in: 13...30, step: 1) {
                        Text("Cỡ chữ: \(Int(store.settings.fontSize))")
                    }
                }
                Section("Đọc thành tiếng (Nền / Tắt màn hình)") {
                    Picker("Giọng đọc", selection: $store.settings.ttsVoiceId) {
                        Text("Mặc định (vi-VN)").tag("")
                        ForEach(tts.availableVoices, id: \.identifier) { v in
                            Text("\(v.name) (\(v.language))").tag(v.identifier)
                        }
                    }
                    Slider(value: $store.settings.ttsRate, in: 0.35...0.75) {
                        Text("Tốc độ đọc")
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .onChange(of: store.settings.theme) { _ in store.save() }
            .onChange(of: store.settings.horizontalPaging) { _ in store.save() }
            .onChange(of: store.settings.useSerifFont) { _ in store.save() }
            .onChange(of: store.settings.fontSize) { _ in store.save() }
            .onChange(of: store.settings.ttsRate) { _ in store.save() }
            .onChange(of: store.settings.ttsVoiceId) { _ in store.save() }
        }
    }
}
