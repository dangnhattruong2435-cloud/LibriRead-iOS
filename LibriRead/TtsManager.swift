import Foundation
import Combine
import AVFoundation
import MediaPlayer

/// High-reliability, background-capable TTS engine for iOS:
/// 1. Google TTS online using URLSession prefetch + AVAudioPlayer (instant transitions, true speed control 0.5x–2.0x, zero stalls!)
/// 2. Automatic seamless fallback to Apple AVSpeechSynthesizer offline voice if network fails.
/// 3. Strict token & utterance identity guards so changing speed never causes runaway skipping.
final class TtsManager: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    @Published var isActive = false
    @Published var isPlaying = false
    @Published var bookId: UUID? = nil
    @Published var bookTitle = ""
    @Published var chapterTitle = ""
    @Published var chapterIndex = 0
    @Published var paragraphIndex = 0
    @Published var totalParagraphs = 0
    @Published var currentText = ""
    @Published var speechRate: Float = 0.50 // UI displays speechRate * 2 => 1.0x
    @Published var speechPitch: Float = 1.0
    @Published var engineMode: String = "GOOGLE" // "GOOGLE" or "SYSTEM"
    @Published var sleepRemainingSec = 0
    @Published var stopAtEndOfChapter = false
    @Published var availableVoices: [AVSpeechSynthesisVoice] = []
    @Published var statusNote: String = ""

    private let synthesizer = AVSpeechSynthesizer()
    private var currentUtterance: AVSpeechUtterance? = nil

    private var audioPlayer: AVAudioPlayer? = nil
    private var googleChunks: [String] = []
    private var googleChunkIndex = 0
    private var googleToken = UUID()
    private var prefetchedData: [String: Data] = [:]
    private let prefetchLock = NSLock()
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration: cfg)
    }()

    private var paragraphs: [String] = []
    private var selectedVoiceId: String = ""
    private var multiLang = true
    private var sleepTimer: Timer?
    var onChapterFinished: (() -> Void)?

    private static let vietnameseChars = CharacterSet(charactersIn: "ăâđêôơưĂÂĐÊÔƠƯáàảãạấầẩẫậắằẳẵặéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ")

    override init() {
        super.init()
        synthesizer.delegate = self
        loadVoices()
        configureAudioSession()
        configureRemoteCommands()
    }

    private func loadVoices() {
        availableVoices = AVSpeechSynthesisVoice.speechVoices()
            .sorted { a, b in
                let aVi = a.language.hasPrefix("vi") ? 0 : 1
                let bVi = b.language.hasPrefix("vi") ? 0 : 1
                if aVi != bVi { return aVi < bVi }
                return a.name < b.name
            }
    }

    private func configureAudioSession() {
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? audioSession.setActive(true)
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.move(delta: 1); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.move(delta: -1); return .success }
    }

    private func cancelAllPlayback() {
        currentUtterance = nil
        googleToken = UUID()
        synthesizer.stopSpeaking(at: .immediate)
        audioPlayer?.delegate = nil
        audioPlayer?.stop()
        audioPlayer = nil
    }

    func start(
        bookId: UUID,
        bookTitle: String,
        chapterTitle: String,
        chapterIndex: Int,
        paragraphs: [String],
        startIndex: Int = 0,
        rate: Float,
        pitch: Float,
        voiceId: String,
        engine: String = "GOOGLE",
        multiLang: Bool = true
    ) {
        self.paragraphs = paragraphs.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !self.paragraphs.isEmpty else { return }

        self.bookId = bookId
        self.bookTitle = bookTitle
        self.chapterTitle = chapterTitle
        self.chapterIndex = chapterIndex
        self.totalParagraphs = self.paragraphs.count
        self.paragraphIndex = min(max(0, startIndex), self.paragraphs.count - 1)
        self.speechRate = min(max(0.30, rate), 0.75)
        self.speechPitch = min(max(0.7, pitch), 1.4)
        self.selectedVoiceId = voiceId
        self.engineMode = engine
        self.multiLang = multiLang
        self.isActive = true
        self.isPlaying = true
        self.statusNote = ""

        prefetchLock.lock()
        prefetchedData.removeAll()
        prefetchLock.unlock()

        configureAudioSession()
        speakCurrent()
    }

    func speakOnce(_ word: String) {
        let clean = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        configureAudioSession()
        let isVi = clean.rangeOfCharacter(from: Self.vietnameseChars) != nil
        let utt = AVSpeechUtterance(string: String(clean.prefix(240)))
        utt.rate = AVSpeechUtteranceDefaultSpeechRate
        utt.voice = AVSpeechSynthesisVoice(language: isVi ? "vi-VN" : "en-US")
        currentUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utt)
    }

    func updateParams(rate: Float? = nil, pitch: Float? = nil, voiceId: String? = nil, engine: String? = nil, multiLang: Bool? = nil) {
        if let r = rate { speechRate = min(max(0.30, r), 0.75) }
        if let p = pitch { speechPitch = min(max(0.7, p), 1.4) }
        if let v = voiceId { selectedVoiceId = v }
        if let e = engine { engineMode = e }
        if let m = multiLang { self.multiLang = m }

        guard isActive else { return }
        if engine == nil && engineMode == "GOOGLE", let player = audioPlayer, player.isPlaying {
            // Instant live speed change with zero stutter or skipping!
            player.rate = max(0.5, min(2.0, speechRate * 2.0))
            updateNowPlaying()
            return
        }
        if isPlaying {
            speakCurrent()
        }
    }

    func setSleepTimer(minutes: Int, endOfChapter: Bool = false) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        stopAtEndOfChapter = endOfChapter
        sleepRemainingSec = max(0, minutes * 60)
        guard sleepRemainingSec > 0 else { return }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            if !self.isActive || self.sleepRemainingSec <= 0 {
                t.invalidate(); self.sleepTimer = nil; return
            }
            self.sleepRemainingSec -= 1
            if self.sleepRemainingSec <= 0 {
                t.invalidate(); self.sleepTimer = nil
                self.stop()
            }
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        if engineMode == "GOOGLE", let player = audioPlayer {
            player.pause()
        } else if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
        }
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        configureAudioSession()
        if engineMode == "GOOGLE", let player = audioPlayer {
            player.rate = max(0.5, min(2.0, speechRate * 2.0))
            player.play()
            isPlaying = true
            updateNowPlaying()
        } else if synthesizer.isPaused {
            synthesizer.continueSpeaking()
            isPlaying = true
            updateNowPlaying()
        } else if isActive {
            speakCurrent()
        }
    }

    func seek(to index: Int) {
        guard !paragraphs.isEmpty else { return }
        paragraphIndex = min(max(0, index), paragraphs.count - 1)
        currentText = paragraphs[paragraphIndex]
        if isPlaying { speakCurrent() }
        updateNowPlaying()
    }

    func move(delta: Int) {
        guard !paragraphs.isEmpty else { return }
        paragraphIndex = min(max(0, paragraphIndex + delta), paragraphs.count - 1)
        isPlaying = true
        speakCurrent()
    }

    func stop() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepRemainingSec = 0
        cancelAllPlayback()
        isActive = false
        isPlaying = false
        statusNote = ""
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func speakCurrent() {
        cancelAllPlayback()
        guard !paragraphs.isEmpty else { return }
        let idx = min(max(0, paragraphIndex), paragraphs.count - 1)
        let text = paragraphs[idx]
        currentText = text
        isPlaying = true
        updateNowPlaying()

        if engineMode == "GOOGLE" {
            startGoogleTts(for: text)
        } else {
            startSystemTts(for: text)
        }
    }

    // MARK: - Google TTS (URLSession prefetch + AVAudioPlayer for instant seamless playback)
    private func splitIntoGoogleChunks(_ text: String, maxLen: Int = 150) -> [String] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let parts = cleaned.components(separatedBy: CharacterSet(charactersIn: ".!?;:\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var chunks: [String] = []
        var buf = ""
        for s in parts {
            if s.count <= maxLen {
                if buf.isEmpty { buf = s }
                else if buf.count + 2 + s.count <= maxLen { buf += ". \(s)" }
                else { chunks.append(buf); buf = s }
            } else {
                if !buf.isEmpty { chunks.append(buf); buf = "" }
                let words = s.split(separator: " ")
                var wBuf = ""
                for w in words {
                    if wBuf.isEmpty { wBuf = String(w) }
                    else if wBuf.count + 1 + w.count <= maxLen { wBuf += " \(w)" }
                    else { chunks.append(wBuf); wBuf = String(w) }
                }
                if !wBuf.isEmpty { chunks.append(wBuf) }
            }
        }
        if !buf.isEmpty { chunks.append(buf) }
        return chunks.isEmpty ? [String(cleaned.prefix(maxLen))] : chunks
    }

    private func googleTtsURL(for chunk: String) -> URL? {
        let isVi = multiLang ? (chunk.rangeOfCharacter(from: Self.vietnameseChars) != nil) : true
        let lang = isVi ? "vi" : "en"
        guard let encoded = chunk.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return URL(string: "https://translate.googleapis.com/translate_tts?ie=UTF-8&client=tw-ob&tl=\(lang)&q=\(encoded)")
    }

    private func fetchGoogleAudio(chunk: String, completion: @escaping (Data?) -> Void) {
        prefetchLock.lock()
        if let cached = prefetchedData[chunk] {
            prefetchLock.unlock()
            completion(cached)
            return
        }
        prefetchLock.unlock()

        guard let url = googleTtsURL(for: chunk) else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: req) { [weak self] data, resp, _ in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200, let d = data, d.count > 200 {
                if let self = self {
                    self.prefetchLock.lock()
                    if self.prefetchedData.count > 24 { self.prefetchedData.removeAll() }
                    self.prefetchedData[chunk] = d
                    self.prefetchLock.unlock()
                }
                completion(d)
            } else {
                completion(nil)
            }
        }.resume()
    }

    private func prefetchAhead() {
        // Prefetch next chunk in current paragraph
        if googleChunkIndex + 1 < googleChunks.count {
            let nextChunk = googleChunks[googleChunkIndex + 1]
            fetchGoogleAudio(chunk: nextChunk) { _ in }
        } else if paragraphIndex + 1 < paragraphs.count {
            // Prefetch first chunk of NEXT paragraph so transitions are instant!
            let nextParaChunks = splitIntoGoogleChunks(paragraphs[paragraphIndex + 1])
            if let first = nextParaChunks.first {
                fetchGoogleAudio(chunk: first) { _ in }
            }
        }
    }

    private func startGoogleTts(for text: String) {
        googleChunks = splitIntoGoogleChunks(text)
        googleChunkIndex = 0
        statusNote = "Google TTS (Online)"
        let token = UUID()
        googleToken = token
        playCurrentGoogleChunk(token: token)
    }

    private func playCurrentGoogleChunk(token: UUID) {
        guard token == googleToken, isActive, isPlaying else { return }
        guard googleChunkIndex < googleChunks.count else {
            advanceToNextParagraph()
            return
        }
        let chunk = googleChunks[googleChunkIndex]
        fetchGoogleAudio(chunk: chunk) { [weak self] data in
            DispatchQueue.main.async {
                guard let self = self, token == self.googleToken, self.isActive, self.isPlaying else { return }
                if let audioData = data, let player = try? AVAudioPlayer(data: audioData) {
                    self.configureAudioSession()
                    player.delegate = self
                    player.enableRate = true
                    player.rate = max(0.5, min(2.0, self.speechRate * 2.0))
                    player.prepareToPlay()
                    self.audioPlayer = player
                    if player.play() {
                        self.prefetchAhead()
                        return
                    }
                }
                // Fallback to offline iOS voice for this single chunk so narration NEVER stops!
                self.statusNote = "Dự phòng giọng iOS"
                self.playSystemChunkFallback(chunk, token: token)
            }
        }
    }

    private func playSystemChunkFallback(_ chunk: String, token: UUID) {
        guard token == googleToken, isActive, isPlaying else { return }
        let utt = AVSpeechUtterance(string: chunk)
        utt.rate = speechRate
        utt.pitchMultiplier = speechPitch
        let isVi = chunk.rangeOfCharacter(from: Self.vietnameseChars) != nil
        utt.voice = AVSpeechSynthesisVoice(language: isVi ? "vi-VN" : "en-US")
        currentUtterance = utt
        synthesizer.speak(utt)
    }

    // MARK: - AVAudioPlayerDelegate (Google TTS chunk finished -> ALWAYS play next chunk/paragraph!)
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, player === self.audioPlayer, self.isActive, self.isPlaying else { return }
            self.audioPlayer = nil
            self.googleChunkIndex += 1
            if self.googleChunkIndex < self.googleChunks.count {
                self.playCurrentGoogleChunk(token: self.googleToken)
            } else {
                self.advanceToNextParagraph()
            }
        }
    }

    // MARK: - Apple System TTS (offline)
    private func startSystemTts(for text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = speechRate
        utterance.pitchMultiplier = speechPitch

        if multiLang {
            let isVi = text.rangeOfCharacter(from: Self.vietnameseChars) != nil
            if isVi {
                if !selectedVoiceId.isEmpty, let v = AVSpeechSynthesisVoice(identifier: selectedVoiceId), v.language.hasPrefix("vi") {
                    utterance.voice = v
                } else {
                    utterance.voice = AVSpeechSynthesisVoice(language: "vi-VN")
                }
            } else {
                utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            }
        } else if !selectedVoiceId.isEmpty, let v = AVSpeechSynthesisVoice(identifier: selectedVoiceId) {
            utterance.voice = v
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: "vi-VN")
        }

        currentUtterance = utterance
        synthesizer.speak(utterance)
    }

    private func advanceToNextParagraph() {
        guard isActive, isPlaying else { return }
        if paragraphIndex + 1 < paragraphs.count {
            paragraphIndex += 1
            speakCurrent()
        } else if stopAtEndOfChapter {
            stop()
        } else {
            onChapterFinished?()
        }
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: bookTitle,
            MPMediaItemPropertyArtist: "\(chapterTitle) • Đoạn \(paragraphIndex + 1)/\(max(1, totalParagraphs))",
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, utterance === self.currentUtterance else { return }
            self.currentUtterance = nil
            if self.engineMode == "GOOGLE" {
                self.googleChunkIndex += 1
                if self.googleChunkIndex < self.googleChunks.count {
                    self.playCurrentGoogleChunk(token: self.googleToken)
                } else {
                    self.advanceToNextParagraph()
                }
            } else {
                self.advanceToNextParagraph()
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, utterance === self.currentUtterance else { return }
            self.currentUtterance = nil
        }
    }
}
