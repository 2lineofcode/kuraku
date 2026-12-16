import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

@main
class AppDelegate: FlutterAppDelegate {
  private var videoChannel: FlutterMethodChannel?
  private var pendingVideoPaths: [String] = []
  private var videoListenerReady = false

  private func registerVideoFiles(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "kuraku/video_files", binaryMessenger: messenger)
    videoChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "listen":
        self.videoListenerReady = true
        result(self.pendingVideoPaths)
        self.pendingVideoPaths.removeAll()
      case "defaultFormats":
        result(self.videoTypes.keys.sorted().filter { ext in
          guard let type = self.videoTypes[ext],
                let app = NSWorkspace.shared.urlForApplication(toOpen: type) else { return false }
          return Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
        })
      case "setDefaultFormat":
        guard let ext = call.arguments as? String, let type = self.videoTypes[ext] else {
          result(FlutterError(code: "invalid_format", message: "Unsupported video format", details: nil))
          return
        }
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) { error in
          DispatchQueue.main.async {
            if let error = error {
              result(FlutterError(code: "default_video_app", message: error.localizedDescription, details: nil))
            } else {
              result(nil)
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private let videoTypes: [String: UTType] = [
    "mp4": .mpeg4Movie,
    "mkv": UTType(importedAs: "org.matroska.mkv", conformingTo: .movie),
    "mov": .quickTimeMovie,
  ]

  override func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(\.path)
    if !paths.isEmpty {
      if videoListenerReady {
        videoChannel?.invokeMethod("open", arguments: paths)
      } else {
        pendingVideoPaths.append(contentsOf: paths)
      }
    }
    let otherURLs = urls.filter { !$0.isFileURL }
    if !otherURLs.isEmpty { super.application(application, open: otherURLs) }
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    if let controller = mainFlutterWindow?.contentViewController as? FlutterViewController {
      registerVideoFiles(messenger: controller.registrar(forPlugin: "VideoFiles").messenger)
    }
    NSApplication.shared.dockTile.badgeLabel = nil
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
