import Flutter
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var liveChannel: FlutterMethodChannel?
  private var linkChannel: FlutterMethodChannel?
  private var pendingLink: String?
  private var activity: Any?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let controller = window?.rootViewController as? FlutterViewController {
      liveChannel = FlutterMethodChannel(
        name: "igdl/live_activity",
        binaryMessenger: controller.binaryMessenger)
      liveChannel?.setMethodCallHandler { [weak self] call, result in
        self?.handleLive(call, result: result)
      }
      linkChannel = FlutterMethodChannel(
        name: "igdl/deeplink",
        binaryMessenger: controller.binaryMessenger)
      linkChannel?.setMethodCallHandler { [weak self] call, result in
        if call.method == "initialLink" {
          result(self?.pendingLink)
          self?.pendingLink = nil
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// igdl://download?url=<instagram link> - forwarded to Dart.
  func handle(url: URL) {
    guard url.scheme == "igdl" else { return }
    let text = url.absoluteString
    if let channel = linkChannel {
      channel.invokeMethod("link", arguments: text)
    } else {
      pendingLink = text
    }
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    handle(url: url)
    return true
  }

  // MARK: - Live Activity (download progress, lock screen / Dynamic Island)

  private func handleLive(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let title = args["title"] as? String ?? "IGDL"
    let progress = (args["progress"] as? NSNumber)?.doubleValue ?? -1
    let active = (args["activeCount"] as? NSNumber)?.intValue ?? 1
    let finished = args["finished"] as? Bool ?? false

    // ActivityContent / update / request(content:) / end are iOS 16.2+;
    // deployment target stays 16.1, Live Activity simply no-ops on 16.1.
    guard #available(iOS 16.2, *) else { result(nil); return }
    let state = DownloadAttributes.ContentState(
      title: title, progress: progress, activeCount: active, finished: finished)

    switch call.method {
    case "start", "update":
      if let current = activity as? Activity<DownloadAttributes> {
        Task { await current.update(ActivityContent(state: state, staleDate: nil)) }
      } else if ActivityAuthorizationInfo().areActivitiesEnabled {
        do {
          activity = try Activity<DownloadAttributes>.request(
            attributes: DownloadAttributes(name: "IGDL"),
            content: ActivityContent(state: state, staleDate: nil))
        } catch {
          // Live Activities off: downloads continue silently.
        }
      }
      result(nil)
    case "end":
      if let current = activity as? Activity<DownloadAttributes> {
        Task {
          await current.end(
            ActivityContent(state: state, staleDate: nil),
            dismissalPolicy: .after(Date().addingTimeInterval(4)))
        }
        activity = nil
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
