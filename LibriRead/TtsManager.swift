import Foundation
import Combine
import AVFoundation
import MediaPlayer

/// Background-capable TTS engine for iOS with lock screen / control center playback controls.
/// Requires Background Modes -> Audio, AirPlay, and Picture in Picture in Xcode.
final class TtsManager: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var isActive = false
    @Published var isPlaying = false
    @Published var bookTitle = ""
    @Published var chapterTitle = ""
    @Published var paragraphIndex = 0
    @Published var totalParagraphs = 0
    @Published var currentText = ""
    @Published var availableVoices: [AVSpeechSynthesisVoice] = []

    private let synthesizer = AVSpeechSynthesizer()
    private var paragraphs: [String] = []
    private var speechRate: Float = AVSpeechUtteranceDefaultSpeechRate
    private var speechPitch: Float = 1.0
    private var selectedVoiceId: String = ""
    var onChapterFinished: (() -> Void)?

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
        center.playCommand.addTarget { [weak self] _ in
            self?.resume()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.move(delta: 1)
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.move(delta: -1)
            return .success
        }
    }

    func start(
        bookTitle: String,
        chapterTitle: String,
        paragraphs: [String],
        startIndex: Int = 0,
        rate: Float,
        pitch: Float,
        voiceId: String
    ) {
        self.paragraphs = paragraphs.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !self.paragraphs.isEmpty else { return }

        self.bookTitle = bookTitle
        self.chapterTitle = chapterTitle
        self.totalParagraphs = self.paragraphs.count
        self.paragraphIndex = min(max(0, startIndex), self.paragraphs.count - 1)
        self.speechRate = rate
        self.speechPitch = pitch
        self.selectedVoiceId = voiceId
        self.isActive = true
        self.isPlaying = true

        configureAudioSession()
        speakCurrent()
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
        }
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

    func move(delta: Int) {
        guard !paragraphs.isEmpty else { return }
        synthesizer.stopSpeaking(at: .immediate)
        paragraphIndex = min(max(0, paragraphIndex + delta), paragraphs.count - 1)
        isPlaying = true
        speakCurrent()
    }

    func stop() {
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

        if !selectedVoiceId.isEmpty, let v = AVSpeechSynthesisVoice(identifier: selectedVoiceId) {
            utterance.voice = v
        } else if let vi = AVSpeechSynthesisVoice(language: "vi-VN") {
            utterance.voice = vi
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
            } else {
                self.onChapterFinished?()
            }
        }
    }
}
