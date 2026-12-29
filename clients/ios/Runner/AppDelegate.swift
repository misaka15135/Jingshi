import Flutter
import UIKit
import AVFoundation
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let files = JingshiFiles()
  private var device: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Exclude recordings and user-defined names from automatic device backups.
    if var directory = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true).appendingPathComponent("Jingshi") {
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var flags = URLResourceValues()
      flags.isExcludedFromBackup = true
      try? directory.setResourceValues(flags)
    }
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    let channel = FlutterMethodChannel(name: "app.jingshi/device", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      if self?.files.dispatch(call, result) != true { result(FlutterMethodNotImplemented) }
    }
    self.device = channel
  }
}

// A private, temporary 16 kHz PCM stream for imported audio/video files.
// No waveform-sized allocation is made, even for multi-hour classes.
private final class JingshiFiles {
  private var job: Task<Void, Never>?
  func dispatch(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) -> Bool {
    switch call.method {
    case "ortBase":
      result(NSNumber(value: UInt64(JingshiORTBaseAddress())))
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
