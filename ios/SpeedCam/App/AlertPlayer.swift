import AVFoundation

/// 播放提醒。藍牙連車上音響時會從車上喇叭出來。
/// - 不壓音樂：和音樂混在一起播（mixWithOthers），音樂照放。
/// - 壓音樂：音樂暫時變小聲（duckOthers），講完／響完自動恢復，音樂不會停。
final class AlertPlayer: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private var player: AVAudioPlayer?
    private let synth = AVSpeechSynthesizer()
    private var deactivateWork: DispatchWorkItem?
    private lazy var noticeSound = Tones.wav([(1318.5, 0.0, 0.45, 0.45), (1046.5, 0.25, 0.7, 0.45)], triangle: false)
    private lazy var overSound = Tones.wav((0..<6).map { i in (1480.0, Double(i / 3) * 0.9 + Double(i % 3) * 0.2, 0.14, 0.6) }, triangle: true)

    override init() {
        super.init()
        synth.delegate = self
        synth.usesApplicationAudioSession = true
    }

    func play(_ kind: AlertKind, limit: Int, voice: Bool, volume: Float, duck: Bool) {
        activate(duck: duck)
        if voice {
            let lim = limit > 0 ? "速限\(limit)" : ""
            let u = AVSpeechUtterance(string: kind == .over ? "超速，請減速，\(lim)" : "前方測速，\(lim)")
            u.voice = AVSpeechSynthesisVoice(language: "zh-TW")
            u.volume = volume
            u.rate = 0.52
            u.preUtteranceDelay = 0.3   // 預留藍牙喚醒時間
            synth.stopSpeaking(at: .immediate)
            synth.speak(u)
        } else {
            player?.stop()
            player = try? AVAudioPlayer(data: kind == .over ? overSound : noticeSound)
            player?.volume = volume
            player?.delegate = self
            if player?.play() != true { scheduleDeactivate() }
        }
    }

    private func activate(duck: Bool) {
        deactivateWork?.cancel()
        let s = AVAudioSession.sharedInstance()
        let opts: AVAudioSession.CategoryOptions = duck ? [.duckOthers, .interruptSpokenAudioAndMixWithOthers] : [.mixWithOthers]
        try? s.setCategory(.playback, mode: .voicePrompt, options: opts)
        try? s.setActive(true)
    }

    private func scheduleDeactivate() {
        let w = DispatchWorkItem {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        deactivateWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { scheduleDeactivate() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { scheduleDeactivate() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { scheduleDeactivate() }
}

/// 用程式產生提示音（16-bit WAV），不需要音效檔
enum Tones {
    /// notes：(頻率, 開始秒, 長度秒, 音量 0～1)；前面留 0.3 秒靜音給藍牙喚醒
    static func wav(_ notes: [(Double, Double, Double, Double)], triangle: Bool, lead: Double = 0.3) -> Data {
        let sr = 44100.0
        let total = lead + (notes.map { $0.1 + $0.2 }.max() ?? 0) + 0.05
        let n = Int(total * sr)
        var samples = [Double](repeating: 0, count: n)
        for (freq, start, dur, amp) in notes {
            let s0 = Int((lead + start) * sr), len = Int(dur * sr)
            for i in 0..<len where s0 + i < n {
                let t = Double(i) / sr
                let env = min(1, t / 0.01) * exp(-3 * t / dur)
                let ph = 2 * Double.pi * freq * t
                let v = triangle ? asin(sin(ph)) * 2 / Double.pi : sin(ph)
                samples[s0 + i] += v * env * amp
            }
        }
        var d = Data()
        func put32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put32(UInt32(36 + n * 2)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put32(16); put16(1); put16(1); put32(44100); put32(88200); put16(2); put16(16)
        d.append(contentsOf: Array("data".utf8)); put32(UInt32(n * 2))
        for s in samples { put16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
        return d
    }
}
