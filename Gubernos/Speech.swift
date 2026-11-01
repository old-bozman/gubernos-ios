import AVFoundation
import Speech

// Voice without the Mac: the offline page (gubernos local/boot.js) asks the shell to listen; iOS recognizes speech on the
// phone (SFSpeechRecognizer, on-device when the language supports it) and the text streams back to the page as it is
// heard: window.gubernosSpeech({text, final, level, error}). Hands-free ends after a pause; hold-to-talk ends on "listenStop".
// The language is a setting (iOS has no auto-detect): Russian if it's one of the phone's languages, else the phone's own.
@MainActor
final class Speech {
  static let shared = Speech()
  static let languages: [(id: String, name: String)] = [("ru-RU", "Russian"), ("en-US", "English"), ("nl-NL", "Dutch"), ("de-DE", "German"), ("uk-UA", "Ukrainian")]
  static var language: String {
    get {
      if let saved = UserDefaults.standard.string(forKey: "speechLanguage") { return saved }
      if Locale.preferredLanguages.contains(where: { $0.hasPrefix("ru") }) { return "ru-RU" }
      return Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
    }
    set { UserDefaults.standard.set(newValue, forKey: "speechLanguage") }
  }

  var send: (([String: Any]) -> Void)?   // → the page (set by the web view's bridge)
  private let engine = AVAudioEngine()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var text = ""
  private var heardAt: Date?
  private var startedAt = Date()
  private var handsFree = true
  private var timer: Timer?
  private var level: Float = 0
  private var finished = true

  // free: hands-free (stops after a pause); otherwise push-to-talk until stop(). Throws a message the page shows.
  func start(free: Bool) async throws {
    cancel()
    guard await Self.authorized() else { throw SpeechError("Allow Speech Recognition and the microphone for \(Brand.name) in iPhone Settings") }
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Self.language)), recognizer.isAvailable else {
      throw SpeechError("Speech recognition for \(Self.language) isn't available on this iPhone")
    }
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement, options: .duckOthers)
    try session.setActive(true, options: .notifyOthersOnDeactivation)
    let req = SFSpeechAudioBufferRecognitionRequest()
    req.shouldReportPartialResults = true
    req.addsPunctuation = true
    if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true } // no network needed
    request = req
    text = ""; heardAt = nil; startedAt = Date(); handsFree = free; finished = false
    let input = engine.inputNode
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
      req.append(buffer)
      guard let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
      var sum: Float = 0
      for i in 0..<Int(buffer.frameLength) { sum += ch[i] * ch[i] }
      let rms = (sum / Float(buffer.frameLength)).squareRoot()
      Task { @MainActor in self?.level = rms }
    }
    engine.prepare()
    try engine.start()
    task = recognizer.recognitionTask(with: req) { [weak self] result, error in
      let heard = result?.bestTranscription.formattedString
      let isFinal = result?.isFinal ?? false
      Task { @MainActor in
        guard let self, !self.finished else { return }
        if let heard, heard != self.text { self.text = heard; self.heardAt = Date() }
        if isFinal || error != nil { self.finish(error: self.text.isEmpty ? error : nil) }
        else { self.send?(["text": self.text, "final": false, "level": self.level]) }
      }
    }
    // hands-free: done after a pause in speech (longer once a long sentence is going), or nothing heard for 8 s;
    // the meter keeps moving between results
    timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, !self.finished else { return }
        let now = Date()
        if now.timeIntervalSince(self.startedAt) > 120 { return self.stop() }
        if self.handsFree {
          if let at = self.heardAt, now.timeIntervalSince(at) > (self.text.count > 60 ? 2.0 : 1.5) { return self.stop() }
          if self.heardAt == nil, now.timeIntervalSince(self.startedAt) > 8 { return self.stop() }
        }
        self.send?(["text": self.text, "final": false, "level": self.level])
      }
    }
  }

  // a short tap on the mic after a hold started: keep listening until a pause instead
  func setHandsFree(_ free: Bool) { handsFree = free; if free && heardAt == nil { startedAt = Date() } } // the 8 s "nothing heard" counts from here

  // stop listening; the final text follows through send
  func stop() {
    guard !finished else { return }
    teardownAudio()
    request?.endAudio()
    // the recognizer may take a moment for the last words; give up waiting after 1.5 s
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in Task { @MainActor in self?.finish(error: nil) } }
  }

  func cancel() {
    finished = true
    teardownAudio()
    task?.cancel(); task = nil; request = nil
  }

  private func finish(error: Error?) {
    guard !finished else { return }
    finished = true
    teardownAudio()
    task?.cancel(); task = nil; request = nil
    var msg: [String: Any] = ["text": text, "final": true]
    if let error, text.isEmpty { msg["error"] = error.localizedDescription }
    send?(msg)
  }

  private func teardownAudio() {
    timer?.invalidate(); timer = nil
    if engine.isRunning { engine.stop() }
    engine.inputNode.removeTap(onBus: 0)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private static func authorized() async -> Bool {
    let speech = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
    }
    guard speech else { return false }
    return await AVAudioApplication.requestRecordPermission()
  }
}

struct SpeechError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
