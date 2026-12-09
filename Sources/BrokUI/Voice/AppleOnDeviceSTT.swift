import AVFoundation
import BrokCore
import Foundation
import Speech

/// Locates an optional local Metal `transcribe.cpp` model on disk under
/// `~/Library/Application Support/Brok/Library/models/transcribe/`.
public enum CTranscribeModelLocator {
  public static func findModelURL(
    in directory: URL = BrokPaths.defaultPaths.transcribeModelsDirectory
  ) -> URL? {
    guard let items = try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.fileSizeKey],
      options: [.skipsHiddenFiles]
    ) else { return nil }
    return items.first { url in
      let ext = url.pathExtension.lowercased()
      return ext == "bin" || ext == "gguf" || ext == "safetensors"
    }
  }
}

/// $0 on-device macOS Speech-to-Text (`SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`)
/// and live `AVAudioEngine` microphone RMS metering driving `BrokStageView` and `VoicePillPanel`.
public actor AppleOnDeviceSTT: LocalSTTBackendPort {
  private var audioEngine: AVAudioEngine?
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?
  private var latestTranscript: String = ""
  private var isRecording = false

  public init() {}

  public var isModelLoaded: Bool {
    if CTranscribeModelLocator.findModelURL() != nil {
      return true
    }
    return SFSpeechRecognizer()?.supportsOnDeviceRecognition ?? false
  }

  public func startDictation(onPartial: @escaping @Sendable (String, Double) -> Void) async throws {
    guard !isRecording else { return }
    let authorized = await requestSpeechAuthorization()
    guard authorized else {
      throw NSError(
        domain: "com.brokbot.voice",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Enable Speech Recognition and Microphone permissions in System Settings."]
      )
    }

    let recognizer = SFSpeechRecognizer()
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    if recognizer?.supportsOnDeviceRecognition == true {
      request.requiresOnDeviceRecognition = true
    }

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    let format = inputNode.outputFormat(forBus: 0)
    inputNode.removeTap(onBus: 0)
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      request.append(buffer)
      let rms = Self.computeRMSLevel(buffer)
      Task { @Sendable in
        onPartial("", rms)
      }
    }

    engine.prepare()
    try engine.start()

    isRecording = true
    latestTranscript = ""
    audioEngine = engine
    recognitionRequest = request
    recognitionTask = recognizer?.recognitionTask(with: request) { [weak self] result, _ in
      guard let result, let strongSelf = self else { return }
      let text = result.bestTranscription.formattedString
      Task { @Sendable in
        await strongSelf.updateTranscript(text)
        onPartial(text, 0.5)
      }
    }
  }

  public func stopDictation() async -> String {
    isRecording = false
    audioEngine?.inputNode.removeTap(onBus: 0)
    audioEngine?.stop()
    audioEngine = nil
    recognitionRequest?.endAudio()
    recognitionRequest = nil
    recognitionTask?.cancel()
    recognitionTask = nil
    return latestTranscript
  }

  private func updateTranscript(_ text: String) {
    latestTranscript = text
  }

  private func requestSpeechAuthorization() async -> Bool {
    await withCheckedContinuation { cont in
      SFSpeechRecognizer.requestAuthorization { status in
        cont.resume(returning: status == .authorized)
      }
    }
  }

  private static func computeRMSLevel(_ buffer: AVAudioPCMBuffer) -> Double {
    guard let channelData = buffer.floatChannelData?[0] else { return 0 }
    let frameCount = Int(buffer.frameLength)
    guard frameCount > 0 else { return 0 }
    var sum: Float = 0
    for i in 0..<frameCount {
      let s = channelData[i]
      sum += s * s
    }
    let rms = sqrt(sum / Float(frameCount))
    return max(0.05, min(1.0, Double(rms) * 8.0))
  }
}
