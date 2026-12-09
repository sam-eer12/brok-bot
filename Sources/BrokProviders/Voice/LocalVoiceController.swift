import AVFoundation
import Foundation
import Observation

/// Protocol for local on-device Metal Speech-to-Text (`CTranscribe` / `transcribe.cpp`).
public protocol LocalSTTBackendPort: Sendable {
  var isModelLoaded: Bool { get async }
  func startDictation(onPartial: @escaping @Sendable (String, Double) -> Void) async throws
  func stopDictation() async -> String
}

/// Zero-cost ($0) local macOS voice controller backed by `AVSpeechSynthesizer` (TTS)
/// and a pluggable on-device STT backend (`CTranscribe` ready).
@MainActor
@Observable
public final class LocalVoiceController {
  public private(set) var isSpeaking: Bool = false
  public private(set) var speakingLevel: Double = 0
  public private(set) var isListening: Bool = false
  public private(set) var inputLevel: Double = 0
  public private(set) var liveTranscript: String = ""

  private let synthesizer = AVSpeechSynthesizer()
  private let delegateBridge: SpeechDelegateBridge
  private let sttBackend: (any LocalSTTBackendPort)?

  public init(sttBackend: (any LocalSTTBackendPort)? = AppleOnDeviceSTT()) {
    self.sttBackend = sttBackend
    self.delegateBridge = SpeechDelegateBridge()
    self.synthesizer.delegate = delegateBridge
    self.delegateBridge.onStateChange = { [weak self] speaking, level in
      Task { @MainActor in
        self?.isSpeaking = speaking
        self?.speakingLevel = level
      }
    }
  }

  public func speak(_ text: String, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if synthesizer.isSpeaking {
      synthesizer.stopSpeaking(at: .immediate)
    }
    let utterance = AVSpeechUtterance(string: trimmed)
    utterance.rate = rate
    isSpeaking = true
    speakingLevel = 0.65
    synthesizer.speak(utterance)
  }

  public func stopSpeaking() {
    synthesizer.stopSpeaking(at: .immediate)
    isSpeaking = false
    speakingLevel = 0
  }

  public func toggleListening() async {
    if isListening {
      await stopListening()
    } else {
      await startListening()
    }
  }

  public func startListening() async {
    isListening = true
    liveTranscript = ""
    inputLevel = 0.25
    guard let sttBackend else { return }
    do {
      try await sttBackend.startDictation { [weak self] partial, level in
        Task { @MainActor in
          self?.liveTranscript = partial
          self?.inputLevel = level
        }
      }
    } catch {
      isListening = false
      inputLevel = 0
    }
  }

  @discardableResult
  public func stopListening() async -> String {
    isListening = false
    inputLevel = 0
    if let sttBackend {
      let final = await sttBackend.stopDictation()
      if !final.isEmpty {
        liveTranscript = final
      }
    }
    return liveTranscript
  }
}

private final class SpeechDelegateBridge: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
  var onStateChange: (@Sendable (Bool, Double) -> Void)?

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    onStateChange?(true, 0.7)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
    let pulse = 0.45 + Double((characterRange.location % 5)) * 0.1
    onStateChange?(true, pulse)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    onStateChange?(false, 0)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    onStateChange?(false, 0)
  }
}
