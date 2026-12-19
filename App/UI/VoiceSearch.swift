import AVFoundation
import Speech
import SwiftUI

/// Listens until you stop talking, then searches for what you said. Thai or English: iOS hears one
/// language at a time, so there is a switch.
struct VoiceSearchSheet: View {
    let found: (String) -> Void
    @StateObject private var listener = VoiceListener()
    @AppStorage("voiceLanguage") private var language = I18n.shared.thai ? "th-TH" : "en-US"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 22) {
            Picker(tr("Language"), selection: $language) {
                Text("ไทย").tag("th-TH")
                Text("English").tag("en-US")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 40)

            Text(listener.text.isEmpty ? (listener.problem ?? tr("Speak now")) : listener.text)
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(listener.text.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, minHeight: 80)
                .padding(.horizontal, 20)

            Button {
                if listener.listening { finish() } else { listener.start(language) }
            } label: {
                Image(systemName: listener.listening ? "stop.fill" : "mic.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(Color.jengRed, in: Circle())
                    .scaleEffect(listener.listening ? 1 + min(0.25, listener.level) : 1)
                    .animation(.easeOut(duration: 0.1), value: listener.level)
            }
            .accessibilityLabel(listener.listening ? tr("Stop") : tr("Voice search"))
        }
        .padding(.vertical, 24)
        .sheetHeight(320)
        .onAppear { listener.start(language) }
        .onDisappear { listener.stop() }
        .onChange(of: language) { new in listener.start(new) }
        .onChange(of: listener.done) { done in if done { finish() } }
    }

    private func finish() {
        listener.stop()
        let text = listener.text.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        if !text.isEmpty { found(text) }
    }
}

@MainActor
final class VoiceListener: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var listening = false
    @Published private(set) var problem: String?
    @Published private(set) var level = 0.0
    /// Set when you've stopped talking for a moment.
    @Published private(set) var done = false

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: Task<Void, Never>?
    private var tapped = false

    func start(_ language: String) {
        stop()
        text = ""
        problem = nil
        done = false
        Task {
            guard await Self.allowed() else {
                problem = tr("Allow the microphone and speech recognition for JengTube in Settings")
                return
            }
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)), recognizer.isAvailable else {
                problem = tr("Voice search isn't available right now")
                return
            }
            do { try begin(recognizer) } catch {
                stop()
                problem = tr("Voice search isn't available right now")
            }
        }
    }

    private func begin(_ recognizer: SFSpeechRecognizer) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        if tapped { input.removeTap(onBus: 0) }
        tapped = true
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            let level = Self.loudness(buffer)
            Task { @MainActor in self?.level = level }
        }
        engine.prepare()
        try engine.start()
        listening = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let heard = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            Task { @MainActor in
                guard let self, self.listening else { return }
                if let heard, !heard.isEmpty {
                    self.text = heard
                    self.waitForSilence()
                }
                if final || (error != nil && !self.text.isEmpty) {
                    self.done = true
                } else if error != nil {
                    self.stop()
                    self.problem = tr("Didn't catch that. Tap the microphone to try again.")
                }
            }
        }
        waitForSilence(first: true)
    }

    /// Stop after a pause: longer before the first word.
    private func waitForSilence(first: Bool = false) {
        silence?.cancel()
        silence = Task { [weak self] in
            try? await Task.sleep(seconds: first ? 6 : 1.6)
            guard !Task.isCancelled, let self, self.listening else { return }
            if self.text.isEmpty {
                self.stop()
                self.problem = tr("Didn't catch that. Tap the microphone to try again.")
            } else {
                self.done = true
            }
        }
    }

    func stop() {
        silence?.cancel()
        silence = nil
        if engine.isRunning { engine.stop() }
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        level = 0
        if listening {
            listening = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            // Back to playback, for the player.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        }
    }

    private static func allowed() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        if #available(iOS 17, *) { return await AVAudioApplication.requestRecordPermission() }
        return await withCheckedContinuation { c in
            AVAudioSession.sharedInstance().requestRecordPermission { c.resume(returning: $0) }
        }
    }

    private nonisolated static func loudness(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        return Double(sqrt(sum / Float(buffer.frameLength))) * 4
    }
}
