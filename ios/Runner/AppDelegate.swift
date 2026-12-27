import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var cardioRecorder: CardioRecorder?
  private var healthAdapter: HealthAdapter?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    cardioRecorder = CardioRecorder()
    healthAdapter = HealthAdapter()
    if let controller = window?.rootViewController as? FlutterViewController {
      CardioHostApiSetup.setUp(binaryMessenger: controller.binaryMessenger, api: cardioRecorder)
      HealthHostApiSetup.setUp(binaryMessenger: controller.binaryMessenger, api: healthAdapter)
      FlutterMethodChannel(name: "trainy/cardio_preview", binaryMessenger: controller.binaryMessenger)
        .setMethodCallHandler { [weak self] call, reply in
          guard let recorder = self?.cardioRecorder else { reply(false); return }
          switch call.method {
          case "speak":
            guard let arguments = call.arguments as? [String: String], let text = arguments["text"] else {
              reply(false); return
            }
            reply(recorder.preview(text, locale: arguments["locale"] ?? "en"))
          case "stop":
            recorder.stopPreview()
            reply(true)
          default: reply(FlutterMethodNotImplemented)
          }
        }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
