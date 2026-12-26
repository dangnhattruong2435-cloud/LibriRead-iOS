import Foundation
import Combine
import AVFoundation
import MediaPlayer

/// Background-capable TTS engine for iOS with lock screen / control center playback controls,
/// sleep timer, multi-language Vietnamese/English auto-detection, and instant vocabulary speech.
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
    @Published var speechRate: Float = AVSpeechUtteranceDefaultSpeechRate
    @Published var speechPitch: Float = 1.0
    @Published var sleepRemainingSec = 0
    @Published var stopAtEndOfChapter = false
    @Published var availableVoices: [AVSpeechSynthesisVoice] = []

    private let synthesizer = AVSpeechSynthesizer()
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
        self.speechRate = rate
        self.speechPitch = pitch
        self.selectedVoiceId = voiceId
        self.multiLang = multiLang
        self.isActive = true
        self.isPlaying = true

        configureAudioSession()
        speakCurrent()
    }

    func speakOnce(_ word: String) {
        let clean = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        configureAudioSession()
        let utt = AVSpeechUtterance(string: String(clean.prefix(240)))
        utt.rate = AVSpeechUtteranceDefaultSpeechRate
        if clean.rangeOfCharacter(from: Self.vietnameseChars) != nil {
            utt.voice = AVSpeechSynthesisVoice(language: "vi-VN")
        } else {
            utt.voice = AVSpeechSynthesisVoice(language: "en-US")
        }
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utt)
    }

    func updateParams(rate: Float? = nil, pitch: Float? = nil, voiceId: String? = nil, multiLang: Bool? = nil) {
        if let r = rate { speechRate = r }
        if let p = pitch { speechPitch = p }
        if let v = voiceId { selectedVoiceId = v }
        if let m = multiLang { self.multiLang = m }
        if isActive && isPlaying { speakCurrent() }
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
        if synthesizer.isSpeaking { synthesizer.pauseSpeaking(at: .word) }
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
            isPlaying = true
        } else if isActive {
            speakCurrent()
        }
        updateNowPlaying()
    }

    func seek(to index: Int) {
        guard !paragraphs.isEmpty else { return }
        paragraphIndex = min(max(0, index), paragraphs.count - 1)
        if isPlaying { speakCurrent() } else { currentText = paragraphs[paragraphIndex] }
    }

    func move(delta: Int) {
        guard !paragraphs.isEmpty else { return }
        synthesizer.stopSpeaking(at: .immediate)
        paragraphIndex = min(max(0, paragraphIndex + delta), paragraphs.count - 1)
        isPlaying = true
        speakCurrent()
    }

    func stop() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepRemainingSec = 0
        synthesizer.stopSpeaking(at: .immediate)
        isActive = false
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func speakCurrent() {
        guard !paragraphs.isEmpty else { return }
        let idx = min(max(0, paragraphIndex), paragraphs.count - 1)
        let text = paragraphs[idx]
        currentText = text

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

        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utterance)
        isPlaying = true
        updateNowPlaying()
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
            guard let self = self, self.isActive, self.isPlaying else { return }
            if self.paragraphIndex + 1 < self.paragraphs.count {
                self.paragraphIndex += 1
                self.speakCurrent()
            } else if self.stopAtEndOfChapter {
                self.stop()
            } else {
                self.onChapterFinished?()
            }
        }
    }
}
