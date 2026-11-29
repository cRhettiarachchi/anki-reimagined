import AVFoundation

@MainActor final class CardAudio: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private var player: AVAudioPlayer?
    private let speech = AVSpeechSynthesizer()
    private var speaking: AVSpeechUtterance?
    private var completion: ((Any?, String?) -> Void)?

    func stop() {
        player?.stop()
        player = nil
        speaking = nil
        speech.stopSpeaking(at: .immediate)
        finish(nil)
    }

    func play(_ clip: CardClip, resources: CardResources, completion: @escaping (Any?, String?) -> Void) {
        stop()
        self.completion = completion
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if let filename = clip.filename {
                guard let file = resources.mediaFile(filename) else { throw URLError(.badURL) }
                let audio = try AVAudioPlayer(contentsOf: file)
                audio.delegate = self
                player = audio
                guard audio.play() else { throw URLError(.cannotDecodeContentData) }
            } else if let text = clip.text {
                let utterance = AVSpeechUtterance(string: text)
                let voices = AVSpeechSynthesisVoice.speechVoices()
                let requested = (clip.voices ?? []).map { $0.replacingOccurrences(of: "_", with: " ") }
                utterance.voice = requested.lazy.compactMap { name in
                    voices.first { $0.name == name || $0.identifier == name || "Apple " + $0.name == name }
                }.first ?? AVSpeechSynthesisVoice(language: clip.lang?.replacingOccurrences(of: "_", with: "-"))
                utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate,
                                      AVSpeechUtteranceDefaultSpeechRate * Float(clip.speed ?? 1)))
                speech.delegate = self
                speaking = utterance
                speech.speak(utterance)
            } else { throw URLError(.cannotDecodeContentData) }
        } catch { finish(error.localizedDescription) }
    }

    private func finish(_ error: String?) {
        let done = completion
        completion = nil
        done?(error == nil, error)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if player === self.player { finish(flag ? nil : "Audio playback failed.") }
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        if player === self.player { finish(error?.localizedDescription ?? "Audio decoding failed.") }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if speaking === utterance { finish(nil) } }
    }
}
