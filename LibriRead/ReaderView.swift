import SwiftUI
import PDFKit

private struct ReaderParagraphID: Hashable {
    let chapter: Int
    let paragraph: Int
}

struct ReaderView: View {
    @EnvironmentObject private var store: BookStore
    @EnvironmentObject private var tts: TtsManager
    let book: BookItem
    var initialUnitOverride: Int? = nil
    let onClose: () -> Void

    @State private var chapters: [DocumentChapter] = []
    @State private var cbzEntries: [String] = []
    @State private var isLoading = true
    @State private var currentUnit = 0
    @State private var jumpNonce = 0
    @State private var jumpTargetChapter = 0
    @State private var showChrome = true
    @State private var showToc = false
    @State private var showStyle = false
    @State private var showAssist = false
    @State private var showTts = false
    @State private var showSearch = false
    @State private var showRsvp = false
    @State private var isBlackout = false
    @State private var selectedPara: (Int, String)? = nil
    @State private var translateText: String? = nil

    private var theme: ReaderTheme { store.settings.theme }
    private var totalUnits: Int {
        if book.format == .pdf { return max(1, IosDocumentParser.pdfPageCount(url: store.fileURL(for: book))) }
        if book.format == .cbz { return max(1, cbzEntries.count) }
        return max(1, chapters.count)
    }

    private func jumpToChapter(_ target: Int) {
        let safe = min(max(0, target), max(0, totalUnits - 1))
        currentUnit = safe
        jumpTargetChapter = safe
        jumpNonce += 1
        store.updatePosition(bookId: book.id, unit: safe, total: totalUnits, paragraph: 0)
    }

    private func readerFont(size: CGFloat, bold: Bool = false) -> Font {
        store.settings.readerFont.font(
            size: size,
            weight: (bold || store.settings.isBoldText) ? .bold : .regular,
            customPostScriptName: store.settings.customFontPostScriptName
        )
    }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                // Deep teal ReadEra top bar (collapsible for focus mode)
                if showChrome {
                    topBar
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Content area
                ZStack {
                    if isLoading {
                        ProgressView().tint(theme.accent)
                    } else if book.format == .pdf {
                        PdfKitContainer(url: store.fileURL(for: book))
                    } else if book.format == .cbz {
                        TabView(selection: $currentUnit) {
                            ForEach(Array(cbzEntries.enumerated()), id: \.offset) { idx, name in
                                CbzPageView(url: store.fileURL(for: book), entryName: name)
                                    .tag(idx)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .background(Color.black)
                    } else if chapters.isEmpty {
                        Text("Không có nội dung.").foregroundColor(theme.secondaryText)
                    } else if store.settings.horizontalPaging {
                        horizontalReader
                    } else {
                        verticalContinuousReader
                    }

                    // Reading Ruler Overlay
                    if store.settings.readingRuler && !isLoading && book.format != .pdf && book.format != .cbz {
                        VStack(spacing: 0) {
                            Color.black.opacity(0.45).allowsHitTesting(false)
                            Color.clear
                                .frame(height: 180)
                                .border(kAmberAccent.opacity(0.4), width: 1)
                                .allowsHitTesting(false)
                            Color.black.opacity(0.45).allowsHitTesting(false)
                        }
                        .ignoresSafeArea(edges: .horizontal)
                    }

                    // Floating restore button when bars are hidden
                    if !showChrome {
                        VStack {
                            HStack {
                                Spacer()
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) { showChrome = true }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("\(Int(Double(currentUnit + 1) / Double(totalUnits) * 100))%")
                                            .font(.caption2.bold())
                                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                                            .font(.caption2)
                                    }
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(kTealBar.opacity(0.82))
                                    .clipShape(Capsule())
                                }
                                .padding(.trailing, 12)
                                .padding(.top, 8)
                            }
                            Spacer()
                            ProgressView(value: Double(currentUnit + 1), total: Double(totalUnits))
                                .tint(theme.accent.opacity(0.7))
                                .scaleEffect(y: 0.6)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // TTS Mini Bar
                if showChrome && tts.isActive && tts.bookId == book.id {
                    ttsMiniBar
                }

                // Deep teal bottom bar
                if showChrome {
                    bottomBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            // Pure Black AMOLED Blackout Overlay
            if isBlackout {
                blackoutOverlay
            }

            // RSVP Speed Reading Overlay
            if showRsvp {
                RsvpOverlayView(
                    words: chapters.indices.contains(currentUnit)
                        ? chapters[currentUnit].paragraphs.joined(separator: " ").split(separator: " ").map(String.init)
                        : [],
                    wpm: $store.settings.rsvpWpm,
                    onClose: { showRsvp = false; store.save() }
                )
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenOn
            currentUnit = initialUnitOverride ?? book.currentUnit
            let url = store.fileURL(for: book)
            DispatchQueue.global(qos: .userInitiated).async {
                if book.format == .cbz {
                    let entries = IosDocumentParser.listCbzImages(url: url)
                    DispatchQueue.main.async {
                        cbzEntries = entries
                        isLoading = false
                    }
                } else if book.format == .pdf {
                    DispatchQueue.main.async { isLoading = false }
                } else {
                    let parsed = IosDocumentParser.parseDocument(url: url, format: book.format)
                    DispatchQueue.main.async {
                        chapters = parsed.chapters
                        let target = min(max(0, initialUnitOverride ?? book.currentUnit), max(0, parsed.chapters.count - 1))
                        currentUnit = target
                        jumpTargetChapter = target
                        isLoading = false
                    }
                }
            }

            tts.onChapterFinished = {
                if currentUnit + 1 < chapters.count {
                    let next = currentUnit + 1
                    currentUnit = next
                    let ch = chapters[next]
                    store.updatePosition(bookId: book.id, unit: next, total: chapters.count, paragraph: 0)
                    tts.start(
                        bookId: book.id,
                        bookTitle: book.title,
                        chapterTitle: ch.title,
                        chapterIndex: next,
                        paragraphs: ch.paragraphs,
                        startIndex: 0,
                        rate: store.settings.ttsRate,
                        pitch: store.settings.ttsPitch,
                        voiceId: store.settings.ttsVoiceId,
                        engine: store.settings.ttsEngine,
                        multiLang: store.settings.ttsMultiLang
                    )
                } else {
                    tts.stop()
                }
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            store.updatePosition(bookId: book.id, unit: currentUnit, total: totalUnits, paragraph: 0)
        }
        .sheet(isPresented: $showToc) { tocSheet }
        .sheet(isPresented: $showStyle) { styleSheet }
        .sheet(isPresented: $showAssist) { assistSheet }
        .sheet(isPresented: $showTts) { ttsPlayerSheet }
        .sheet(isPresented: $showSearch) { searchSheet }
        .sheet(isPresented: Binding(get: { selectedPara != nil }, set: { if !$0 { selectedPara = nil } })) {
            if let sel = selectedPara {
                ParagraphActionSheet(
                    chapterIndex: sel.0,
                    text: sel.1,
                    onSpeakFromHere: {
                        if chapters.indices.contains(sel.0) {
                            let ch = chapters[sel.0]
                            let startIdx = ch.paragraphs.firstIndex(of: sel.1) ?? 0
                            tts.start(
                                bookId: book.id,
                                bookTitle: book.title,
                                chapterTitle: ch.title,
                                chapterIndex: sel.0,
                                paragraphs: ch.paragraphs,
                                startIndex: startIdx,
                                rate: store.settings.ttsRate,
                                pitch: store.settings.ttsPitch,
                                voiceId: store.settings.ttsVoiceId,
                                engine: store.settings.ttsEngine,
                                multiLang: store.settings.ttsMultiLang
                            )
                            selectedPara = nil
                            showTts = true
                        }
                    },
                    onTranslate: {
                        translateText = sel.1
                        selectedPara = nil
                    },
                    onHighlight: { note, color in
                        store.addHighlight(book: book, unitIndex: sel.0, text: sel.1, note: note, color: color)
                        selectedPara = nil
                    }
                )
            }
        }
        .sheet(isPresented: Binding(get: { translateText != nil }, set: { if !$0 { translateText = nil } })) {
            if let raw = translateText {
                TranslateSheet(
                    initialText: raw,
                    defaultTargetLang: store.settings.translateTargetLang,
                    onSpeak: { tts.speakOnce($0) },
                    onSaveVocab: { word, meaning, ctx, src, tgt in
                        store.addVocab(word: word, translation: meaning, context: ctx, bookTitle: book.title, src: src, tgt: tgt)
                        translateText = nil
                    }
                )
            }
        }
    }

    // MARK: - Top Bar
    private var topBar: some View {
        HStack(spacing: 4) {
            Button {
                store.updatePosition(bookId: book.id, unit: currentUnit, total: totalUnits, paragraph: 0)
                onClose()
            } label: {
                Image(systemName: "chevron.left").font(.title3.weight(.semibold)).padding(8)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(book.title).font(.subheadline.bold()).lineLimit(1)
                Text(chapters.indices.contains(currentUnit) ? chapters[currentUnit].title : "Trang \(currentUnit + 1)/\(totalUnits)")
                    .font(.caption2).opacity(0.8).lineLimit(1)
            }
            Spacer()
            if !chapters.isEmpty {
                Button { showSearch = true } label: { Image(systemName: "magnifyingglass").padding(6) }
                Button { showAssist = true } label: {
                    Image(systemName: "ruler")
                        .foregroundColor((store.settings.bionicReading || store.settings.readingRuler) ? kAmberAccent : .white)
                        .padding(6)
                }
                Button {
                    if tts.isActive && tts.bookId == book.id {
                        showTts = true
                    } else if chapters.indices.contains(currentUnit) {
                        let ch = chapters[currentUnit]
                        tts.start(
                            bookId: book.id,
                            bookTitle: book.title,
                            chapterTitle: ch.title,
                            chapterIndex: currentUnit,
                            paragraphs: ch.paragraphs,
                            startIndex: 0,
                            rate: store.settings.ttsRate,
                            pitch: store.settings.ttsPitch,
                            voiceId: store.settings.ttsVoiceId,
                            engine: store.settings.ttsEngine,
                            multiLang: store.settings.ttsMultiLang
                        )
                        showTts = true
                    }
                } label: {
                    Image(systemName: tts.isPlaying && tts.bookId == book.id ? "waveform" : "speaker.wave.2")
                        .foregroundColor(tts.isPlaying && tts.bookId == book.id ? kAmberAccent : .white)
                        .padding(6)
                }
            }
            Button { showToc = true } label: { Image(systemName: "list.bullet").padding(6) }
            Button { showStyle = true } label: { Image(systemName: "gearshape").padding(6) }
            Button { withAnimation(.easeInOut(duration: 0.2)) { showChrome = false } } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right").padding(6)
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(kTealBar)
    }

    // MARK: - Vertical Continuous Reader (Fast Windowed Scroll + 100% Reliable TOC Jump!)
    private var verticalContinuousReader: some View {
        let startCh = max(0, jumpTargetChapter)
        let endCh = min(chapters.count - 1, startCh + 2)
        let windowChapters = chapters.isEmpty ? [] : Array(chapters[startCh...endCh])

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if startCh > 0 {
                        Button {
                            jumpToChapter(startCh - 1)
                        } label: {
                            HStack {
                                Image(systemName: "chevron.up")
                                Text("Chương trước: \(chapters[startCh - 1].title)")
                                    .lineLimit(1)
                            }
                            .font(.caption.weight(.medium))
                            .foregroundColor(theme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(theme.accent.opacity(0.1))
                            .cornerRadius(10)
                        }
                        .padding(.bottom, 4)
                    }

                    ForEach(windowChapters) { ch in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(ch.title)
                                .font(readerFont(size: store.settings.fontSize + 4, bold: true))
                                .foregroundColor(theme.accent)
                                .padding(.top, ch.id == startCh ? 4 : 20)
                                .id("ch_\(ch.id)")
                                .onAppear {
                                    currentUnit = ch.id
                                    store.updatePosition(bookId: book.id, unit: ch.id, total: chapters.count, paragraph: 0)
                                }

                            ForEach(Array(ch.paragraphs.enumerated()), id: \.offset) { pIdx, p in
                                paragraphRow(chIdx: ch.id, pIdx: pIdx, text: p)
                                    .id(ReaderParagraphID(chapter: ch.id, paragraph: pIdx))
                            }

                            if ch.id + 1 < chapters.count {
                                VStack(spacing: 6) {
                                    Divider().background(theme.text.opacity(0.2))
                                    Text("Tiếp theo • \(chapters[ch.id + 1].title)")
                                        .font(.caption2)
                                        .foregroundColor(theme.accent.opacity(0.8))
                                        .lineLimit(1)
                                }
                                .padding(.vertical, 14)
                            }
                        }
                    }

                    if endCh + 1 < chapters.count {
                        Button {
                            jumpToChapter(endCh + 1)
                        } label: {
                            HStack {
                                Text("Đọc tiếp: \(chapters[endCh + 1].title)")
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(kTealBar)
                            .cornerRadius(12)
                        }
                        .padding(.vertical, 12)
                    }
                }
                .padding(.horizontal, store.settings.showPageMargins ? store.settings.marginHorizontal : 8)
                .padding(.vertical, 16)
            }
            .id("window_\(jumpNonce)_\(startCh)")
            .onChange(of: tts.chapterIndex) { newCh in
                if tts.isActive && tts.bookId == book.id && (newCh < startCh || newCh > endCh) {
                    jumpToChapter(newCh)
                }
            }
            .onChange(of: tts.paragraphIndex) { _ in
                if tts.isActive && tts.bookId == book.id {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(ReaderParagraphID(chapter: tts.chapterIndex, paragraph: tts.paragraphIndex), anchor: .center)
                    }
                }
            }
        }
    }

    // MARK: - Horizontal Pager Reader (Centered TTS Scroll)
    private var horizontalReader: some View {
        TabView(selection: $currentUnit) {
            ForEach(chapters) { ch in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            Text(ch.title)
                                .font(readerFont(size: store.settings.fontSize + 4, bold: true))
                                .foregroundColor(theme.accent)
                            ForEach(Array(ch.paragraphs.enumerated()), id: \.offset) { pIdx, p in
                                paragraphRow(chIdx: ch.id, pIdx: pIdx, text: p)
                                    .id(ReaderParagraphID(chapter: ch.id, paragraph: pIdx))
                            }
                        }
                        .padding(.horizontal, store.settings.showPageMargins ? store.settings.marginHorizontal : 8)
                        .padding(.vertical, 18)
                    }
                    .onChange(of: tts.paragraphIndex) { _ in
                        if tts.isActive && tts.bookId == book.id && tts.chapterIndex == ch.id {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                proxy.scrollTo(ReaderParagraphID(chapter: ch.id, paragraph: tts.paragraphIndex), anchor: .center)
                            }
                        }
                    }
                }
                .tag(ch.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .onChange(of: currentUnit) { val in
            store.updatePosition(bookId: book.id, unit: val, total: chapters.count, paragraph: 0)
        }
        .onChange(of: tts.chapterIndex) { newCh in
            if tts.isActive && tts.bookId == book.id {
                withAnimation { currentUnit = newCh }
            }
        }
    }

    private func paragraphRow(chIdx: Int, pIdx: Int, text: String) -> some View {
        let isActiveTts = tts.isActive && tts.bookId == book.id && tts.chapterIndex == chIdx && tts.paragraphIndex == pIdx
        let matchHl = store.highlights.first { $0.bookId == book.id && $0.unitIndex == chIdx && $0.text == text }
        let bg: Color = isActiveTts ? kAmberAccent.opacity(0.28) : (matchHl?.color.color ?? .clear)

        return VStack(alignment: .leading, spacing: 4) {
            if store.settings.bionicReading {
                Text(bionicAttributed(text))
                    .font(readerFont(size: store.settings.fontSize))
                    .lineSpacing(store.settings.lineSpacing)
                    .foregroundColor(theme.text)
            } else {
                Text(text)
                    .font(readerFont(size: store.settings.fontSize))
                    .lineSpacing(store.settings.lineSpacing)
                    .foregroundColor(theme.text)
            }
            if let note = matchHl?.note, !note.isEmpty {
                Text("Ghi chú: \(note)").font(.caption).foregroundColor(theme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, bg == .clear ? 0 : 8)
        .padding(.vertical, bg == .clear ? 0 : 6)
        .background(bg)
        .cornerRadius(8)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedPara = (chIdx, text)
        }
    }

    private func bionicAttributed(_ text: String) -> AttributedString {
        var result = AttributedString()
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        for (idx, word) in parts.enumerated() {
            let s = String(word)
            if s.count <= 1 {
                result += AttributedString(s)
            } else {
                let splitIdx = s.index(s.startIndex, offsetBy: max(1, s.count / 2))
                var head = AttributedString(String(s[..<splitIdx]))
                head.font = readerFont(size: store.settings.fontSize, bold: true)
                result += head
                result += AttributedString(String(s[splitIdx...]))
            }
            if idx < parts.count - 1 { result += AttributedString(" ") }
        }
        return result
    }

    // MARK: - Mini TTS & Bottom Bar
    private var ttsMiniBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform").foregroundColor(kCoralAccent)
            VStack(alignment: .leading, spacing: 1) {
                Text("TTS \(String(format: "%.2f", tts.speechRate))x • Đoạn \(tts.paragraphIndex + 1)/\(max(1, tts.totalParagraphs))")
                    .font(.caption.bold()).foregroundColor(.white)
                Text(tts.sleepRemainingSec > 0 ? "Hẹn giờ: \(tts.sleepRemainingSec / 60)p \(tts.sleepRemainingSec % 60)s" : "Vẫn đọc khi tắt màn hình")
                    .font(.caption2).foregroundColor(.white.opacity(0.7))
            }
            Spacer()
            Button { tts.move(delta: -1) } label: { Image(systemName: "backward.end.fill").foregroundColor(.white) }
            Button { tts.togglePlayPause() } label: {
                Image(systemName: tts.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2).foregroundColor(kCoralAccent)
            }
            Button { tts.move(delta: 1) } label: { Image(systemName: "forward.end.fill").foregroundColor(.white) }
            Button { tts.stop() } label: { Image(systemName: "xmark").foregroundColor(.white) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(hex: 0x152930))
        .onTapGesture { showTts = true }
    }

    private var bottomBar: some View {
        let pct = Int(Double(currentUnit + 1) / Double(totalUnits) * 100)
        return VStack(spacing: 2) {
            HStack {
                Button { if currentUnit > 0 { jumpToChapter(currentUnit - 1) } } label: {
                    Image(systemName: "chevron.left").padding(4)
                }
                Text("\(currentUnit + 1) / \(totalUnits)  •  \(pct)%")
                    .font(.caption.bold())
                Button { if currentUnit + 1 < totalUnits { jumpToChapter(currentUnit + 1) } } label: {
                    Image(systemName: "chevron.right").padding(4)
                }
                Spacer()
                Button {
                    let excerpt = chapters.indices.contains(currentUnit) ? (chapters[currentUnit].paragraphs.first ?? "") : ""
                    store.addBookmark(book: book, unitIndex: currentUnit, excerpt: excerpt)
                } label: {
                    Image(systemName: "pin.fill").font(.caption).padding(6)
                }
            }
            Slider(
                value: Binding(get: { Double(currentUnit) }, set: { currentUnit = Int($0) }),
                in: 0...Double(max(1, totalUnits - 1)),
                step: 1,
                onEditingChanged: { editing in
                    if !editing { jumpToChapter(currentUnit) }
                }
            )
            .tint(Color(hex: 0x4FD1E8))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(kTealBar)
    }

    // MARK: - Sheets
    private var tocSheet: some View {
        NavigationStack {
            List {
                if !chapters.isEmpty {
                    ForEach(chapters) { ch in
                        Button {
                            showToc = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                jumpToChapter(ch.id)
                            }
                        } label: {
                            HStack {
                                Text("\(ch.id + 1)").font(.caption).foregroundColor(.secondary).frame(width: 34, alignment: .leading)
                                Text(ch.title)
                                    .foregroundColor(ch.id == currentUnit ? AppAccents.color(at: store.settings.accentColorIndex) : .primary)
                                    .fontWeight(ch.id == currentUnit ? .bold : .regular)
                            }
                        }
                    }
                } else {
                    ForEach(0..<totalUnits, id: \.self) { idx in
                        Button("Trang \(idx + 1)") {
                            showToc = false
                            jumpToChapter(idx)
                        }
                    }
                }
            }
            .navigationTitle("Mục lục")
        }
    }

    private var assistSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Hỗ trợ đọc").font(.title3.bold())
                Spacer()
                Button { showAssist = false } label: { Image(systemName: "xmark") }
            }
            Toggle("Thước đọc (làm mờ trên/dưới)", isOn: $store.settings.readingRuler)
            Toggle("Bionic Reading (đậm nửa đầu từ)", isOn: $store.settings.bionicReading)
            Button {
                showAssist = false
                showRsvp = true
            } label: {
                HStack {
                    Image(systemName: "speedometer")
                    Text("Đọc nhanh RSVP (\(store.settings.rsvpWpm) từ/phút)")
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding(.vertical, 6)
            }
            Button("Xong") { store.save(); showAssist = false }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(kCoralAccent)
                .foregroundColor(.black)
                .cornerRadius(12)
        }
        .padding(20)
        .presentationDetents([.medium])
    }

    private var styleSheet: some View {
        NavigationStack {
            Form {
                Section("Chế độ màu") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ReaderTheme.allCases) { t in
                                Button {
                                    store.settings.theme = t; store.save()
                                } label: {
                                    VStack {
                                        Text("Aa").bold().foregroundColor(t.text)
                                        Text(t.displayName).font(.caption2).foregroundColor(t.secondaryText)
                                    }
                                    .frame(width: 72, height: 52)
                                    .background(t.background)
                                    .cornerRadius(10)
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(store.settings.theme == t ? kAmberAccent : Color.gray.opacity(0.3), lineWidth: store.settings.theme == t ? 2 : 1))
                                }
                            }
                        }
                    }
                }
                Section("Lật trang & Phông chữ (Chuẩn Tiếng Việt)") {
                    Toggle("Lật trang ngang (vuốt trái/phải)", isOn: $store.settings.horizontalPaging)
                    Picker("Kiểu chữ", selection: $store.settings.readerFont) {
                        ForEach(ReaderFont.allCases) { f in
                            Text(f == .custom && !store.settings.customFontDisplayName.isEmpty ? store.settings.customFontDisplayName : f.displayName).tag(f)
                        }
                    }
                    Stepper("Cỡ chữ: \(Int(store.settings.fontSize)) pt", value: $store.settings.fontSize, in: 13...34, step: 1)
                    Toggle("In đậm chữ", isOn: $store.settings.isBoldText)
                    Stepper("Giãn dòng: \(Int(store.settings.lineSpacing)) pt", value: $store.settings.lineSpacing, in: 2...20, step: 2)
                    Toggle("Lề trang", isOn: $store.settings.showPageMargins)
                }
            }
            .navigationTitle("Cài đặt đọc")
            .onChange(of: store.settings.horizontalPaging) { _ in store.save() }
            .onChange(of: store.settings.readerFont) { _ in store.save() }
            .onChange(of: store.settings.fontSize) { _ in store.save() }
            .onChange(of: store.settings.isBoldText) { _ in store.save() }
            .onChange(of: store.settings.lineSpacing) { _ in store.save() }
            .onChange(of: store.settings.showPageMargins) { _ in store.save() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { showStyle = false } }
            }
        }
    }

    private var ttsPlayerSheet: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Nghe").font(.title3.bold())
                Spacer()
                Button("Dừng nghe", role: .destructive) { tts.stop(); showTts = false }
                Button { showTts = false } label: { Image(systemName: "xmark") }.padding(.leading, 8)
            }
            HStack(spacing: 12) {
                BookCoverView(book: book).frame(width: 44, height: 62).cornerRadius(6)
                VStack(alignment: .leading) {
                    Text(book.title).font(.subheadline.bold()).lineLimit(1)
                    Text(tts.chapterTitle).font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("❞ ĐANG ĐỌC").font(.caption.bold()).foregroundColor(kCoralAccent)
                    Spacer()
                    Text("Đoạn \(tts.paragraphIndex + 1) / \(max(1, tts.totalParagraphs))").font(.caption2).foregroundColor(.secondary)
                }
                Text(tts.currentText).font(.subheadline).lineLimit(4)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.25))
            .cornerRadius(12)

            Slider(
                value: Binding(get: { Double(tts.paragraphIndex) }, set: { tts.seek(to: Int($0)) }),
                in: 0...Double(max(1, tts.totalParagraphs - 1)),
                step: 1
            )
            .tint(kCoralAccent)

            HStack(spacing: 32) {
                Button { tts.move(delta: -1) } label: { Image(systemName: "backward.end.fill").font(.title2) }
                Button { tts.togglePlayPause() } label: {
                    Image(systemName: tts.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 58)).foregroundColor(kCoralAccent)
                }
                Button { tts.move(delta: 1) } label: { Image(systemName: "forward.end.fill").font(.title2) }
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach([0.8, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5], id: \.self) { r in
                        Button("\(String(format: "%.2f", r))x") {
                            store.settings.ttsRate = Float(r)
                            tts.updateParams(rate: Float(r))
                            store.save()
                        }
                    }
                } label: {
                    quickTile(icon: "speedometer", label: "\(String(format: "%.2f", tts.speechRate))x")
                }

                Menu {
                    Button {
                        store.settings.ttsEngine = "GOOGLE"
                        tts.updateParams(engine: "GOOGLE")
                        store.save()
                    } label: {
                        Label("Google TTS (Online, tự nhiên)", systemImage: store.settings.ttsEngine == "GOOGLE" ? "checkmark" : "globe")
                    }
                    Button {
                        store.settings.ttsEngine = "SYSTEM"
                        tts.updateParams(engine: "SYSTEM")
                        store.save()
                    } label: {
                        Label("Giọng iOS (Offline)", systemImage: store.settings.ttsEngine == "SYSTEM" ? "checkmark" : "iphone")
                    }
                    Divider()
                    ForEach(tts.availableVoices.prefix(15), id: \.identifier) { v in
                        Button("\(v.name) (\(v.language))") {
                            store.settings.ttsEngine = "SYSTEM"
                            store.settings.ttsVoiceId = v.identifier
                            tts.updateParams(voiceId: v.identifier, engine: "SYSTEM")
                            store.save()
                        }
                    }
                } label: {
                    quickTile(icon: "waveform", label: store.settings.ttsEngine == "GOOGLE" ? "Google TTS" : "Giọng iOS")
                }

                Menu {
                    Button("Tắt hẹn giờ") { tts.setSleepTimer(minutes: 0) }
                    Button("5 phút") { tts.setSleepTimer(minutes: 5) }
                    Button("15 phút") { tts.setSleepTimer(minutes: 15) }
                    Button("30 phút") { tts.setSleepTimer(minutes: 30) }
                    Button("60 phút") { tts.setSleepTimer(minutes: 60) }
                    Button("Hết chương này") { tts.setSleepTimer(minutes: 0, endOfChapter: true) }
                } label: {
                    quickTile(icon: "timer", label: tts.sleepRemainingSec > 0 ? "\(tts.sleepRemainingSec / 60)p" : "Hẹn giờ")
                }

                Button {
                    showTts = false
                    isBlackout = true
                } label: {
                    quickTile(icon: "moon.zzz.fill", label: "Tắt màn")
                }
            }

            if store.settings.ttsEngine == "GOOGLE" {
                Button {
                    if chapters.indices.contains(currentUnit) {
                        tts.cacheChapterOffline(paragraphs: chapters[currentUnit].paragraphs)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if tts.isCachingChapter {
                            ProgressView().scaleEffect(0.8)
                            Text("Đang tải offline: \(Int(tts.cacheProgress * 100))%")
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                            Text(tts.statusNote.contains("✓") ? tts.statusNote : "Tải Google TTS chương này để nghe offline")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(kTealBar.opacity(0.22))
                    .cornerRadius(10)
                }
                .disabled(tts.isCachingChapter)
            }
        }
        .padding(20)
        .presentationDetents([.large, .medium])
    }

    private func quickTile(icon: String, label: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.body)
            Text(label).font(.caption2).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(Color(.tertiarySystemFill))
        .foregroundColor(.primary)
        .cornerRadius(12)
    }

    private var searchSheet: some View {
        SearchInBookSheet(chapters: chapters) { targetCh in
            currentUnit = targetCh
            showSearch = false
        }
    }

    private var blackoutOverlay: some View {
        Color.black.ignoresSafeArea()
            .overlay(
                VStack(spacing: 18) {
                    Image(systemName: "moon.zzz.fill").font(.largeTitle).foregroundColor(.gray)
                    Text(tts.isPlaying ? "Đang đọc nền..." : "Đang tạm dừng").foregroundColor(.gray)
                    Text("\(tts.chapterTitle) • Đoạn \(tts.paragraphIndex + 1)/\(max(1, tts.totalParagraphs))")
                        .font(.caption).foregroundColor(.gray.opacity(0.7))
                    HStack(spacing: 28) {
                        Button { tts.move(delta: -1) } label: { Image(systemName: "backward.end.fill").font(.title2) }
                        Button { tts.togglePlayPause() } label: {
                            Image(systemName: tts.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 52))
                        }
                        Button { tts.move(delta: 1) } label: { Image(systemName: "forward.end.fill").font(.title2) }
                    }
                    .foregroundColor(.white.opacity(0.65))
                    Button("Mở sáng màn hình") { isBlackout = false }
                        .buttonStyle(.bordered).tint(.gray)
                }
            )
    }
}

// MARK: - Helper Subviews
struct SearchInBookSheet: View {
    let chapters: [DocumentChapter]
    let onSelect: (Int) -> Void
    @State private var query = ""

    private var hits: [(Int, String, String)] {
        guard query.count >= 2 else { return [] }
        return chapters.compactMap { ch in
            if let p = ch.paragraphs.first(where: { $0.localizedCaseInsensitiveContains(query) }) {
                return (ch.id, ch.title, String(p.prefix(120)))
            }
            return nil
        }
    }

    var body: some View {
        NavigationStack {
            List(hits, id: \.0) { hit in
                Button { onSelect(hit.0) } label: {
                    VStack(alignment: .leading) {
                        Text(hit.1).font(.headline).foregroundColor(.primary)
                        Text(hit.2).font(.caption).foregroundColor(.secondary).lineLimit(2)
                    }
                }
            }
            .searchable(text: $query, prompt: "Nhập từ khóa...")
            .navigationTitle("Tìm trong sách")
        }
    }
}

struct ParagraphActionSheet: View {
    let chapterIndex: Int
    let text: String
    let onSpeakFromHere: () -> Void
    let onTranslate: () -> Void
    let onHighlight: (String, HighlightColor) -> Void

    @State private var note = ""
    @State private var color: HighlightColor = .yellow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(text.prefix(180)) + (text.count > 180 ? "…" : ""))
                .font(.caption).foregroundColor(.secondary)
            HStack(spacing: 10) {
                Button(action: onSpeakFromHere) {
                    Label("Đọc từ đây", systemImage: "speaker.wave.2").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent)
                Button(action: onTranslate) {
                    Label("Dịch nhanh", systemImage: "globe").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
            Divider()
            Text("Highlight & Ghi chú").font(.subheadline.bold())
            HStack(spacing: 12) {
                ForEach(HighlightColor.allCases) { hc in
                    Circle()
                        .fill(hc.color)
                        .frame(width: 32, height: 32)
                        .overlay(Circle().stroke(color == hc ? Color.primary : Color.gray, lineWidth: color == hc ? 2.5 : 1))
                        .onTapGesture { color = hc }
                }
            }
            TextField("Ghi chú cá nhân (tùy chọn)", text: $note)
                .textFieldStyle(.roundedBorder)
            Button("Lưu Highlight & Ghi chú") {
                onHighlight(note, color)
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(.borderedProminent)
        }
        .padding(20)
        .presentationDetents([.medium])
    }
}

struct TranslateSheet: View {
    let initialText: String
    let defaultTargetLang: String
    let onSpeak: (String) -> Void
    let onSaveVocab: (String, String, String, String, String) -> Void

    @State private var sourceText = ""
    @State private var targetLang = "vi"
    @State private var translated = "Đang dịch..."
    @State private var detectedSrc = "auto"
    @State private var meaning = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Văn bản gốc") {
                    TextEditor(text: $sourceText).frame(minHeight: 70)
                    Button { onSpeak(sourceText) } label: {
                        Label("Nghe phát âm", systemImage: "speaker.wave.2")
                    }
                }
                Section("Bản dịch") {
                    Picker("Ngôn ngữ đích", selection: $targetLang) {
                        ForEach(IosTranslator.supportedLanguages, id: \.0) { code, name in
                            Text(name).tag(code)
                        }
                    }
                    Text(translated)
                }
                Section("Nghĩa lưu vào Flashcard") {
                    TextField("Nhập nghĩa...", text: $meaning)
                }
            }
            .navigationTitle("Dịch & Flashcard")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        if !sourceText.isEmpty && !meaning.isEmpty {
                            onSaveVocab(sourceText, meaning, initialText, detectedSrc, targetLang)
                        }
                    }
                }
            }
            .onAppear {
                sourceText = String(initialText.prefix(300))
                targetLang = defaultTargetLang
                runTranslate()
            }
            .onChange(of: targetLang) { _ in runTranslate() }
        }
    }

    private func runTranslate() {
        translated = "Đang dịch..."
        Task {
            let res = await IosTranslator.translate(sourceText, targetLang: targetLang)
            await MainActor.run {
                translated = res.translated
                detectedSrc = res.src
                if !res.offline { meaning = res.translated }
            }
        }
    }
}

struct RsvpOverlayView: View {
    let words: [String]
    @Binding var wpm: Int
    let onClose: () -> Void
    @State private var idx = 0
    @State private var playing = true
    @State private var timer: Timer?

    var body: some View {
        ZStack {
            Color(hex: 0x0E1012).ignoresSafeArea()
                .onTapGesture { playing.toggle() }
            VStack(spacing: 20) {
                Text(words.indices.contains(idx) ? words[idx] : "Trống")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundColor(.white)
                Text("\(idx + 1) / \(max(1, words.count)) • \(playing ? "Chạm để dừng" : "Chạm để tiếp")")
                    .font(.caption).foregroundColor(.gray)
                HStack(spacing: 16) {
                    Button("-30 WPM") { wpm = max(120, wpm - 30) }.foregroundColor(kCoralAccent)
                    Text("\(wpm) từ/phút").foregroundColor(.white)
                    Button("+30 WPM") { wpm = min(600, wpm + 30) }.foregroundColor(kCoralAccent)
                }
            }
            VStack {
                HStack {
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark").font(.title2).foregroundColor(.white).padding() }
                }
                Spacer()
            }
        }
        .onAppear { startTimer() }
        .onDisappear { timer?.invalidate() }
    }

    private func startTimer() {
        timer?.invalidate()
        let interval = 60.0 / Double(max(100, wpm))
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            guard playing && !words.isEmpty else { return }
            if idx + 1 < words.count { idx += 1 } else { playing = false }
        }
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

struct CbzPageView: View {
    let url: URL
    let entryName: String
    @State private var image: UIImage? = nil

    var body: some View {
        Group {
            if let img = image {
                Image(uiImage: img).resizable().scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let loaded = IosDocumentParser.readCbzImage(url: url, entryName: entryName)
                DispatchQueue.main.async { image = loaded }
            }
        }
    }
}
