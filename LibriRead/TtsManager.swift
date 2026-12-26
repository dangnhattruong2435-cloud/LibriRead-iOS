import Foundation
import Combine
import AVFoundation
import MediaPlayer

/// Background-capable TTS engine for iOS supporting BOTH:
/// 1. Google TTS online (natural Vietnamese voice via translate_tts + AVPlayer)
/// 2. Apple System voices offline (AVSpeechSynthesizer)
/// Includes strict utterance identity guard to prevent runaway skipping when changing speed/pitch/voice.
final class TtsManager: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var isActive = false
    @Published var isPlaying = false
    @Published var bookId: UUID? = nil
    @Published var bookTitle = ""
    @Published var chapterTitle = ""
    @Published var chapterIndex = 0
    @Published var paragraphIndex = 0
    @Published var totalParagraphs = 0
    @Published var currentText = ""
    @Published var speechRate: Float = 0.50 // UI maps rate * 2 => 1.0x
    @Published var speechPitch: Float = 1.0
    @Published var engineMode: String = "GOOGLE" // "GOOGLE" or "SYSTEM"
    @Published var sleepRemainingSec = 0
    @Published var stopAtEndOfChapter = false
    @Published var availableVoices: [AVSpeechSynthesisVoice] = []
    @Published var statusNote: String = ""

    private let synthesizer = AVSpeechSynthesizer()
    private var currentUtterance: AVSpeechUtterance? = nil

    private var audioPlayer: AVPlayer? = nil
    private var playerEndObserver: NSObjectProtocol? = nil
    private var googleChunks: [String] = []
    private var googleChunkIndex = 0
    private var googlePlaybackToken = UUID()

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
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.move(delta: 1); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.move(delta: -1); return .success }
    }

    private func cancelAllPlayback() {
        // Invalidate utterance & Google token FIRST so cancelled callbacks can NEVER advance paragraphIndex!
        currentUtterance = nil
        googlePlaybackToken = UUID()
        synthesizer.stopSpeaking(at: .immediate)
        if let obs = playerEndObserver {
            NotificationCenter.default.removeObserver(obs)
            playerEndObserver = nil
        }
        audioPlayer?.pause()
        audioPlayer?.replaceCurrentItem(with: nil)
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
        if engine == nil && engineMode == "GOOGLE" && isPlaying, let player = audioPlayer, player.currentItem != nil {
            // Adjust Google TTS playback rate smoothly WITHOUT restarting or skipping!
            player.rate = max(0.5, min(2.0, speechRate * 2.0))
            updateNowPlaying()
            return
        }
        if isPlaying {
            // Restart current paragraph cleanly with new params (won't advance because currentUtterance is cleared)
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
        if engineMode == "GOOGLE", let player = audioPlayer, player.currentItem != nil {
            player.pause()
        } else if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
        }
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        if engineMode == "GOOGLE", let player = audioPlayer, player.currentItem != nil {
            player.play()
            player.rate = max(0.5, min(2.0, speechRate * 2.0))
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

    // MARK: - Google TTS (online natural Vietnamese voice via AVPlayer)
    private func splitIntoGoogleChunks(_ text: String, maxLen: Int = 180) -> [String] {
        let sentences = text.components(separatedBy: CharacterSet(charactersIn: ".!?;:\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var chunks: [String] = []
        var buf = ""
        for s in sentences {
            if s.count <= maxLen {
                if buf.isEmpty {
                    buf = s
                } else if buf.count + 2 + s.count <= maxLen {
                    buf += ". \(s)"
                } else {
                    chunks.append(buf)
                    buf = s
                }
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
        return chunks.isEmpty ? [String(text.prefix(maxLen))] : chunks
    }

    private func startGoogleTts(for text: String) {
        googleChunks = splitIntoGoogleChunks(text)
        googleChunkIndex = 0
        statusNote = "Google TTS (Online)"
        let token = UUID()
        googlePlaybackToken = token
        playNextGoogleChunk(token: token)
    }

    private func playNextGoogleChunk(token: UUID) {
        guard token == googlePlaybackToken, isActive, isPlaying else { return }
        guard googleChunkIndex < googleChunks.count else {
            advanceToNextParagraph()
            return
        }
        let chunk = googleChunks[googleChunkIndex]
        let isVi = multiLang ? (chunk.rangeOfCharacter(from: Self.vietnameseChars) != nil) : true
        let lang = isVi ? "vi" : "en"

        guard let encoded = chunk.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://translate.googleapis.com/translate_tts?ie=UTF-8&client=tw-ob&tl=\(lang)&q=\(encoded)") else {
            startSystemTts(for: currentText)
            return
        }

        if let obs = playerEndObserver {
            NotificationCenter.default.removeObserver(obs)
            playerEndObserver = nil
        }

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        self.audioPlayer = player

        playerEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, token == self.googlePlaybackToken, self.isActive, self.isPlaying else { return }
            self.googleChunkIndex += 1
            self.playNextGoogleChunk(token: token)
        }

        // If online stream fails, gracefully fall back to offline iOS voice
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self = self, token == self.googlePlaybackToken, self.isActive, self.isPlaying else { return }
            if item.status == .failed {
                self.statusNote = "Mất mạng → dùng giọng iOS offline"
                self.startSystemTts(for: self.currentText)
            }
        }

        player.play()
        player.rate = max(0.5, min(2.0, speechRate * 2.0))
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
            self.advanceToNextParagraph()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, utterance === self.currentUtterance else { return }
            self.currentUtterance = nil
        }
    }
}
