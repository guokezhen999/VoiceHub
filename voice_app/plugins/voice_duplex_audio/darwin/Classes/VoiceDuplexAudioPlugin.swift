import AVFoundation
#if os(iOS)
import Flutter
#else
import CoreAudio
import FlutterMacOS
#endif

public final class VoiceDuplexAudioPlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private var owner: Int?
  private var graph: DuplexGraph?
  private var playback: DuplexPlayback?
  private var observers: [NSObjectProtocol] = []
  private let wavQueue = DispatchQueue(label: "voicehub.duplex.wav", qos: .userInitiated)
  #if os(iOS)
  private var managesSession = false
  #endif

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
    let messenger = registrar.messenger()
    #else
    let messenger = registrar.messenger
    #endif
    let channel = FlutterMethodChannel(name: "voicehub/duplex_audio", binaryMessenger: messenger)
    let plugin = VoiceDuplexAudioPlugin(channel: channel)
    registrar.addMethodCallDelegate(plugin, channel: channel)
  }

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let arguments = call.arguments as? [String: Any],
          let session = arguments["session"] as? Int else {
      result(platformError("Invalid audio session."))
      return
    }

    do {
      switch call.method {
      case "requestPermission":
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: result(true)
        case .notDetermined:
          AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { result(granted) }
          }
        default: result(false)
        }
      case "startCapture":
        guard let id = arguments["capture"] as? Int, graph?.capture == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
          throw DuplexAudioError("Microphone permission or capture state is invalid.")
        }
        try claim(session)
        do {
          try rebuild(capture: id)
          result(nil)
        } catch {
          shutDown(error.localizedDescription)
          throw error
        }
      case "stopCapture":
        if owner == session, graph?.capture?.id == arguments["capture"] as? Int {
          do {
            try rebuild(capture: nil)
          } catch {
            shutDown(error.localizedDescription)
          }
        }
        result(nil)
      case "playWav":
        guard let path = arguments["path"] as? String, playback == nil else {
          throw DuplexAudioError("Invalid WAV path or audio is already playing.")
        }
        try claim(session)
        loadPlayback(path: path, result: result)
      case "stopPlayback":
        if owner == session { finishPlayback() }
        result(nil)
      case "close":
        if owner == session { shutDown() }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      result(platformError(error.localizedDescription))
    }
  }

  private func claim(_ session: Int) throws {
    guard owner == nil || owner == session else {
      throw DuplexAudioError("Another translation session is using audio.")
    }
    owner = session
  }

  private func rebuild(capture id: Int?) throws {
    if let graph, let playback, playback.buffer != nil,
       let renderTime = graph.player.lastRenderTime,
       let time = graph.player.playerTime(forNodeTime: renderTime) {
      let framesInOutput = AVAudioFramePosition(graph.player.outputPresentationLatency * time.sampleRate)
      playback.offset += max(0, time.sampleTime - framesInOutput)
    }
    tearDownGraph()
    guard id != nil || playback?.buffer != nil else {
      releaseIfIdle()
      return
    }

    try configureSession(capturing: id != nil)
    let newGraph = DuplexGraph()
    if let id, let owner {
      let input = newGraph.engine.inputNode
      try input.setVoiceProcessingEnabled(true)
      input.isVoiceProcessingAGCEnabled = false
      let format = input.outputFormat(forBus: 0)
      let pipe = try DuplexCapturePipe(id: id, format: format) { [weak self, weak newGraph] event in
        guard let self else { return }
        switch event {
        case .pcm(let data):
          #if DEBUG && os(macOS)
          if let newGraph, !newGraph.loggedFirstPCM {
            newGraph.loggedFirstPCM = true
            NSLog("VoiceHub duplex: microphone PCM flowing, AEC=\(newGraph.engine.inputNode.isVoiceProcessingEnabled)")
          }
          #endif
          self.send("pcm", owner: owner, id: id, values: ["data": FlutterStandardTypedData(bytes: data)])
        case .ended(let message): self.send("captureEnded", owner: owner, id: id, values: ["error": message as Any? ?? NSNull()])
        case .failed(let message):
          if self.graph === newGraph { self.shutDown(message) }
        }
      }
      newGraph.capture = pipe
      input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
        pipe.append(buffer)
      }
    }

    graph = newGraph
    newGraph.engine.attach(newGraph.player)
    newGraph.engine.connect(newGraph.player, to: newGraph.engine.mainMixerNode, format: DuplexPlayback.format)
    #if os(macOS)
    observe(newGraph)
    #endif
    newGraph.engine.prepare()
    try newGraph.engine.start()
    #if os(iOS)
    observe(newGraph)
    #endif
    try schedulePlayback()
  }

  private func loadPlayback(path: String, result: @escaping FlutterResult) {
    let job = DuplexPlayback(result: result)
    playback = job
    wavQueue.async { [weak self, weak job] in
      guard job != nil else { return }
      let buffer = Result { try DuplexPlayback.readWav(path) }
      DispatchQueue.main.async { [weak self, weak job] in
        guard let self, let job, self.playback === job else { return }
        do {
          job.buffer = try buffer.get()
          if self.graph == nil {
            try self.rebuild(capture: nil)
          } else {
            try self.schedulePlayback()
          }
        } catch {
          self.finishPlayback(error.localizedDescription)
        }
      }
    }
  }

  private func schedulePlayback() throws {
    guard let graph, let job = playback, let buffer = job.buffer else { return }
    let remaining = Int64(buffer.frameLength) - job.offset
    guard remaining > 0 else {
      finishPlayback()
      return
    }
    let segment: AVAudioPCMBuffer
    if job.offset == 0 {
      segment = buffer
    } else {
      guard let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(remaining)),
            let source = buffer.floatChannelData?[0], let destination = slice.floatChannelData?[0] else {
        throw DuplexAudioError("Cannot resume the WAV playback.")
      }
      slice.frameLength = AVAudioFrameCount(remaining)
      destination.update(from: source.advanced(by: Int(job.offset)), count: Int(remaining))
      segment = slice
    }
    graph.player.scheduleBuffer(segment, completionCallbackType: .dataPlayedBack) { [weak self, weak graph, weak job] _ in
      DispatchQueue.main.async {
        guard let self, let graph, let job, self.graph === graph, self.playback === job else { return }
        self.finishPlayback()
      }
    }
    graph.player.play()
  }

  private func finishPlayback(_ error: String? = nil, interrupted: Bool = false) {
    let job = playback
    playback = nil
    graph?.player.stop()
    releaseIfIdle()
    job?.result(error.map {
      FlutterError(code: interrupted ? "duplex_audio_interrupted" : "duplex_audio", message: $0, details: nil)
    })
  }

  private func tearDownGraph(_ error: String? = nil) {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    guard let old = graph else { return }
    graph = nil
    if let capture = old.capture {
      old.engine.inputNode.removeTap(onBus: 0)
      capture.finish(error)
    }
    old.player.stop()
    old.engine.stop()
  }

  private func shutDown(_ error: String? = nil, interrupted: Bool = false) {
    tearDownGraph(error)
    finishPlayback(error, interrupted: interrupted)
  }

  private func releaseIfIdle() {
    guard graph?.capture == nil, playback?.buffer == nil else { return }
    tearDownGraph()
    #if os(iOS)
    if managesSession {
      let session = AVAudioSession.sharedInstance()
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      try? session.setCategory(.playback, options: .mixWithOthers)
      managesSession = false
    }
    #endif
    if playback == nil { owner = nil }
  }

  private func configureSession(capturing: Bool) throws {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    managesSession = true
    if capturing {
      try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
    } else {
      try session.setCategory(.playback, options: .mixWithOthers)
    }
    try session.setActive(true)
    #endif
  }

  private func observe(_ graph: DuplexGraph) {
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: graph.engine, queue: nil) { [weak self, weak graph] _ in
      DispatchQueue.main.async {
        guard let self, let graph, self.graph === graph else { return }
        #if os(macOS)
        do {
          if try self.keepCaptureAfterConfigurationChange(graph) { return }
        } catch {
          self.shutDown("Could not restart microphone audio: \(error.localizedDescription)", interrupted: true)
          return
        }
        #endif
        self.interruptAudio()
      }
    })
    #if os(iOS)
    let interrupted = { [weak self, weak graph] in
      DispatchQueue.main.async {
        guard let self, let graph, self.graph === graph else { return }
        self.interruptAudio()
      }
    }
    let session = AVAudioSession.sharedInstance()
    observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { note in
      if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
        interrupted()
      }
    })
    observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { note in
      let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      if reason == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue ||
         reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
         reason == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue {
        interrupted()
      }
    })
    observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { _ in
      interrupted()
    })
    #endif
  }

  #if os(macOS)
  private func keepCaptureAfterConfigurationChange(_ graph: DuplexGraph) throws -> Bool {
    guard let capture = graph.capture else { return false }
    let currentRoute = DuplexDeviceRoute.current
    #if DEBUG
    NSLog("VoiceHub duplex: configuration changed; running=\(graph.engine.isRunning), matching route=\(currentRoute != nil && graph.route == currentRoute)")
    #endif
    if let route = graph.route, let currentRoute, route != currentRoute { return false }
    if graph.engine.isRunning { return true }
    guard let currentRoute, graph.route == currentRoute,
          !graph.didRestartCapture, playback?.buffer == nil else { return false }
    let input = graph.engine.inputNode
    guard input.isVoiceProcessingEnabled,
          input.outputFormat(forBus: 0) == capture.inputFormat else { return false }
    graph.didRestartCapture = true
    try graph.engine.start()
    #if DEBUG
    NSLog("VoiceHub duplex: restart after configuration change; running=\(graph.engine.isRunning)")
    #endif
    return graph.engine.isRunning
  }
  #endif

  private func interruptAudio() {
    shutDown("Audio route changed or audio was interrupted. Please try again.", interrupted: true)
  }

  private func send(_ method: String, owner: Int, id: Int, values: [String: Any]) {
    channel.invokeMethod(method, arguments: values.merging(["session": owner, "capture": id]) { value, _ in value })
  }

  private func platformError(_ message: String) -> FlutterError {
    FlutterError(code: "duplex_audio", message: message, details: nil)
  }
}

private final class DuplexGraph {
  let engine = AVAudioEngine()
  let player = AVAudioPlayerNode()
  var capture: DuplexCapturePipe?
  #if os(macOS)
  let route = DuplexDeviceRoute.current
  var didRestartCapture = false
  #if DEBUG
  var loggedFirstPCM = false
  #endif
  #endif
}

#if os(macOS)
private struct DuplexDeviceRoute: Equatable {
  let input: AudioDeviceID
  let output: AudioDeviceID

  static var current: Self? {
    guard let input = defaultDevice(kAudioHardwarePropertyDefaultInputDevice),
          let output = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
    return Self(input: input, output: output)
  }

  private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0
    )
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    return status == noErr && device != kAudioObjectUnknown ? device : nil
  }
}
#endif

private struct DuplexAudioError: LocalizedError {
  let errorDescription: String?

  init(_ message: String) {
    errorDescription = message
  }
}

private final class DuplexPlayback {
  static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
  let result: FlutterResult
  var buffer: AVAudioPCMBuffer?
  var offset: AVAudioFramePosition = 0

  init(result: @escaping FlutterResult) {
    self.result = result
  }

  static func readWav(_ path: String) throws -> AVAudioPCMBuffer {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let source = file.processingFormat
    let length = file.length
    let capacity = ceil(Double(length) * format.sampleRate / source.sampleRate) + 1024
    guard source.sampleRate > 0, length > 0, capacity < Double(UInt32.max),
          let converter = AVAudioConverter(from: source, to: format),
          let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)),
          let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4096) else {
      throw DuplexAudioError("Cannot read the synthesized WAV format.")
    }
    var readError: Error?
    var conversionError: NSError?
    let status = converter.convert(to: output, error: &conversionError) { packets, state in
      let remaining = length - file.framePosition
      guard remaining > 0 else {
        state.pointee = .endOfStream
        return nil
      }
      do {
        let requested = min(AVAudioFramePosition(packets), AVAudioFramePosition(input.frameCapacity), remaining)
        try file.read(into: input, frameCount: AVAudioFrameCount(requested))
        state.pointee = input.frameLength == 0 ? .endOfStream : .haveData
        return input.frameLength == 0 ? nil : input
      } catch {
        readError = error
        state.pointee = .endOfStream
        return nil
      }
    }
    if let readError { throw readError }
    if let conversionError { throw conversionError }
    guard status != .error, output.frameLength > 0 else {
      throw DuplexAudioError("The synthesized WAV contains no playable audio.")
    }
    return output
  }
}

private final class DuplexCapturePipe {
  enum Event {
    case pcm(Data)
    case ended(String?)
    case failed(String)
  }

  let id: Int
  #if os(macOS)
  let inputFormat: AVAudioFormat
  #endif
  private let converter: AVAudioConverter
  private let output: AVAudioPCMBuffer
  private let emit: (Event) -> Void
  private let lock = NSLock()
  private var ended = false
  private var failure: String?

  init(id: Int, format: AVAudioFormat, emit: @escaping (Event) -> Void) throws {
    guard format.sampleRate > 0, format.channelCount > 0,
          let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
          let converter = AVAudioConverter(from: format, to: pcm),
          let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 2048) else {
      throw DuplexAudioError("No compatible microphone PCM format.")
    }
    self.id = id
    #if os(macOS)
    self.inputFormat = format
    if format.channelCount > 1 {
      converter.channelMap = [NSNumber(value: 0)]
    }
    #endif
    self.converter = converter
    self.output = output
    self.emit = emit
  }

  func append(_ input: AVAudioPCMBuffer) {
    lock.lock()
    defer { lock.unlock() }
    guard !ended, failure == nil else { return }
    convert(input)
    if let failure { post(.failed(failure)) }
  }

  func finish(_ error: String?) {
    lock.lock()
    defer { lock.unlock() }
    guard !ended else { return }
    ended = true
    if failure == nil { convert(nil) }
    post(.ended(error ?? failure))
  }

  private func convert(_ input: AVAudioPCMBuffer?) {
    var nextInput = input
    var status: AVAudioConverterOutputStatus
    repeat {
      var error: NSError?
      status = converter.convert(to: output, error: &error) { _, state in
        let buffer = nextInput
        nextInput = nil
        state.pointee = buffer != nil ? .haveData : (input == nil ? .endOfStream : .noDataNow)
        return buffer
      }
      if let error {
        failure = error.localizedDescription
        return
      }
      if status == .error {
        failure = "Could not convert microphone audio. Please try again."
        return
      }
      if output.frameLength > 0, let samples = output.int16ChannelData?[0] {
        post(.pcm(Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size)))
      }
    } while status == .haveData
  }

  private func post(_ event: Event) {
    DispatchQueue.main.async { [emit] in emit(event) }
  }
}
