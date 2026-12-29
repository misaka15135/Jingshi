import Cocoa
import FlutterMacOS
import AVFoundation
import ScreenCaptureKit

class MainFlutterWindow: NSWindow, FlutterStreamHandler {
  private let files = JingshiFiles()
  private var device: FlutterMethodChannel?
  private var audio: FlutterEventChannel?
  private var sink: FlutterEventSink?
  private var capture: AnyObject?
  private var busy = false

  override func performClose(_ sender: Any?) {
    if busy {
      // Closing a listening window keeps the session accessible from the Dock.
      NSApp.hide(nil)
    } else {
      super.performClose(sender)
    }
  }
  private var activity: NSObjectProtocol?

  override func awakeFromNib() {
    let controller = FlutterViewController()
    let original = frame
    contentViewController = controller
    setFrame(original, display: true)
    minSize = NSSize(width: 600, height: 520)
    if let visible = screen?.visibleFrame, frame.width < 950 {
      setContentSize(NSSize(width: min(1080,visible.width-40), height: min(785,visible.height-60)))
      center()
    }
    RegisterGeneratedPlugins(registry: controller)
    let engine = controller.engine.binaryMessenger
    device = FlutterMethodChannel(name: "app.jingshi/device", binaryMessenger: engine)
    audio = FlutterEventChannel(name: "app.jingshi/pcm", binaryMessenger: engine)
    audio?.setStreamHandler(self)
    device?.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      if self.files.dispatch(call, result) { return }
      if call.method == "features" {
        if #available(macOS 13.0, *) { result(true) } else { result(false) }
        return
      }
      guard #available(macOS 13.0, *) else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "working":
        self.busy = call.arguments as? Bool ?? false
        if self.busy && self.activity == nil {
          self.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                reason: "精拾正在处理录音")
        } else if !self.busy, let token = self.activity {
          ProcessInfo.processInfo.endActivity(token)
          self.activity = nil
        }
        result(nil)
      case "start":
        let tap = SystemTap()
        self.capture = tap
        tap.send = { [weak self] value in self?.sink?(value) }
        Task { @MainActor in
          do {
            try await tap.begin()
            guard self.capture === tap else {
              tap.stop()
              result(FlutterError(code: "cancelled", message: "系统声音启动已取消", details: nil))
              return
            }
            // The shared 'working' call owns the only ProcessInfo token.
            result(nil)
          } catch {
            self.capture = nil
            result(FlutterError(code: "audio", message: "系统声音不可用，请检查系统录音或屏幕录制权限。\n\(error.localizedDescription)", details: nil))
          }
        }
      case "pause", "resume":
        (self.capture as? SystemTap)?.setPaused(call.method == "pause")
        result(nil)
      case "stop":
        self.finish()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    super.awakeFromNib()
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.sink = events
    return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.sink = nil
    finish()
    return nil
  }
  private func finish() {
    if #available(macOS 13.0, *) { (capture as? SystemTap)?.stop() }
    capture = nil
    if let token = activity { ProcessInfo.processInfo.endActivity(token); activity = nil }
  }
}

@available(macOS 13.0, *)
private final class SystemTap: NSObject, SCStreamOutput, SCStreamDelegate {
  var send: ((Any) -> Void)?
  private var stream: SCStream?
  private let queue = DispatchQueue(label: "app.jingshi.speaker", qos: .userInitiated)
  private var paused = false
  private var invalidBuffers = 0
  private var rate: Double = 0
  private var converter: AVAudioConverter?
  private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                     channels: 1, interleaved: true)!

  func begin() async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let display = content.displays.first else { throw CocoaError(.featureUnsupported) }
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let settings = SCStreamConfiguration()
    settings.capturesAudio = true
    settings.excludesCurrentProcessAudio = true
    settings.width = 2
    settings.height = 2
    settings.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    settings.sampleRate = 16000
    settings.channelCount = 1
    settings.showsCursor = false
    let sc = SCStream(filter: filter, configuration: settings, delegate: self)
    // Only the audio output is attached. No screen samples are requested.
    try sc.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    try await sc.startCapture()
    stream = sc
  }

  func setPaused(_ state: Bool) {
    queue.sync {
      paused = state
      if state { converter?.reset() }
    }
  }
  func stop() {
    send = nil
    let sc = stream
    stream = nil
    sc?.stopCapture { _ in }
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async { [weak self] in self?.send?("系统声音已中断 · \(error.localizedDescription)") }
  }
  // A transient format change must not end a class. Sustained conversion
  // failures must not leave the user looking at a silent recording.
  private func badFormat() {
    invalidBuffers += 1
    if invalidBuffers == 30 {
      DispatchQueue.main.async { [weak self] in
        self?.send?("系统声音格式转换失败，已保留现有内容。请重新选择输出设备后开始。")
      }
    }
  }
  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    guard !paused, type == .audio, sample.isValid, sample.numSamples > 0 else { return }
    guard let desc = sample.formatDescription,
          let source = AVAudioFormat(cmAudioFormatDescription: desc) as AVAudioFormat?,
          let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(sample.numSamples))
    else { badFormat(); return }
    guard source.sampleRate > 0 else { badFormat(); return }
    input.frameLength = input.frameCapacity
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                        into: input.mutableAudioBufferList) == noErr else { badFormat(); return }
    if rate != source.sampleRate || converter?.inputFormat != source {
      converter = AVAudioConverter(from: source, to: target)
      rate = source.sampleRate
    }
    let capacity = AVAudioFrameCount(ceil(Double(input.frameLength)*16000.0/rate)) + 64
    guard let converter = converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { badFormat(); return }
    var supplied = false
    var problem: NSError?
    let status = converter.convert(to: out, error: &problem) { _, flag in
      if supplied { flag.pointee = .noDataNow; return nil }
      supplied = true
      flag.pointee = .haveData
      return input
    }
    guard status != .error, let ptr = out.int16ChannelData?[0] else { badFormat(); return }
    invalidBuffers = 0
    guard out.frameLength > 0 else { return }
    let bytes = Data(bytes: ptr, count: Int(out.frameLength) * 2)
    DispatchQueue.main.async { [weak self] in self?.send?(FlutterStandardTypedData(bytes: bytes)) }
  }
}

// A private, temporary 16 kHz PCM stream for imported audio/video files.
// No waveform-sized allocation is made, even for multi-hour classes.
private final class JingshiFiles {
  private var job: Task<Void, Never>?
  func dispatch(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) -> Bool {
    switch call.method {
    case "modelDirectory":
      let bundle = Bundle.main
      let folders = [
        bundle.privateFrameworksURL?.appendingPathComponent("App.framework/Resources/flutter_assets/assets/asr"),
        bundle.privateFrameworksURL?.appendingPathComponent("App.framework/flutter_assets/assets/asr"),
        bundle.resourceURL?.appendingPathComponent("flutter_assets/assets/asr"),
        Bundle(identifier: "io.flutter.flutter.app")?.resourceURL?.appendingPathComponent("flutter_assets/assets/asr")
      ]
      let dir = folders.compactMap { $0 }.first {
        FileManager.default.fileExists(atPath: $0.appendingPathComponent("model.int8.onnx").path)
      }
      if let path = dir?.path { result(path) }
      else { result(FlutterError(code: "bundle", message: "应用包缺少语音模型，请重新构建", details: nil)) }
    case "available":
      let data = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
      result((data?[.systemFreeSize] as? NSNumber)?.int64Value)
    case "cancelConvert":
      job?.cancel()
      result(nil)
    case "convert":
      guard let args = call.arguments as? [String: Any], let path = args["source"] as? String else {
        result(FlutterError(code: "media", message: "文件不可用", details: nil))
        return true
      }
      job?.cancel()
      job = Task.detached(priority: .userInitiated) {
        let url = URL(fileURLWithPath: path)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
          let out = try await Self.decode(url)
          await MainActor.run { result(out.path) }
        } catch {
          let message = error.localizedDescription
          await MainActor.run { result(FlutterError(code: "media", message: message, details: nil)) }
        }
      }
    default: return false
    }
    return true
  }

  private static func decode(_ url: URL) async throws -> URL {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw NSError(domain: "Jingshi", code: 10, userInfo: [NSLocalizedDescriptionKey: "未找到可读取的音轨"])
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
    ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw CocoaError(.fileReadUnsupportedScheme) }
    reader.add(output)
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(UUID().uuidString).pcm")
    guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    var success = false
    defer { if !success { try? FileManager.default.removeItem(at: tmp) } }
    let file = try FileHandle(forWritingTo: tmp)
    defer { try? file.close() }
    guard reader.startReading() else {
      if let error = reader.error { throw error }
      throw CocoaError(.fileReadCorruptFile)
    }
    var bytes = 0
    defer { if reader.status == .reading { reader.cancelReading() } }
    while reader.status == .reading {
      try Task.checkCancellation()
      let n = try autoreleasepool { () throws -> Int in
        guard let sample = output.copyNextSampleBuffer() else { return -1 }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { throw CocoaError(.fileReadCorruptFile) }
        let length = CMBlockBufferGetDataLength(block)
        if length == 0 { return 0 }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> OSStatus in
          CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == noErr else { throw CocoaError(.fileReadCorruptFile) }
        try file.write(contentsOf: data)
        return length
      }
      if n < 0 { break }
      bytes += n
    }
    try Task.checkCancellation()
    if let error = reader.error { throw error }
    guard reader.status == .completed && bytes > 0 else { throw CocoaError(.fileReadCorruptFile) }
    success = true
    return tmp
  }
}
