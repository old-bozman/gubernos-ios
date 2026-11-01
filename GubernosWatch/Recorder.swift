import AVFoundation
import Foundation

// A voice note on the watch: AAC, mono, 16 kHz (what Whisper on the Mac wants; ~15 KB for 10 s), kept in Documents/notes
// until the phone has it (Link.sendNote → removed on delivery).
@MainActor
final class Recorder: ObservableObject {
  @Published private(set) var started: Date?
  @Published private(set) var level: Float = 0    // 0…1, for the bars
  private var rec: AVAudioRecorder?
  private var meter: Timer?
  static let maxSeconds: TimeInterval = 300

  static let dir: URL = {
    let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("notes", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }()

  enum Failure: LocalizedError {
    case noMic, failed(String)
    var errorDescription: String? {
      switch self {
      case .noMic: return "Allow the microphone for \(Brand.name): Watch app on the iPhone → Privacy, or Settings → Privacy → Microphone"
      case .failed(let s): return s
      }
    }
  }

  func start() async throws {
    guard await AVAudioApplication.requestRecordPermission() else { throw Failure.noMic }
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .default)
    try session.setActive(true)
    let url = Self.dir.appendingPathComponent("\(Store.newId("v")).m4a")
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000]
    let r = try AVAudioRecorder(url: url, settings: settings)
    r.isMeteringEnabled = true
    guard r.record(forDuration: Self.maxSeconds) else { throw Failure.failed("Couldn't start recording") }
    rec = r
    started = Date()
    meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, let r = self.rec else { return }
        r.updateMeters()
        self.level = max(0, min(1, (r.averagePower(forChannel: 0) + 50) / 50)) // -50…0 dB → 0…1
      }
    }
  }

  // the file and how long it is; nil if there was nothing
  func stop() -> (url: URL, seconds: TimeInterval)? {
    guard let r = rec else { return nil }
    let seconds = min(Self.maxSeconds, started.map { Date().timeIntervalSince($0) } ?? 0) // currentTime is 0 once it hit the limit
    r.stop()
    finish()
    return seconds > 0.5 ? (r.url, seconds) : nil
  }

  func cancel() {
    guard let r = rec else { return }
    r.stop()
    r.deleteRecording()
    finish()
  }

  private func finish() {
    meter?.invalidate(); meter = nil
    rec = nil; started = nil; level = 0
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
