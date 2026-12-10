import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var exportReply: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "dev.nexusssh.nexus_ssh/file_export",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, reply in
      guard call.method == "exportFile" else {
        reply(FlutterMethodNotImplemented)
        return
      }
      guard let self,
        let arguments = call.arguments as? [String: Any],
        let path = arguments["path"] as? String
      else {
        reply(FlutterError(code: "INVALID_ARGS", message: "The export source is missing", details: nil))
        return
      }
      let fileURL = URL(fileURLWithPath: path).resolvingSymlinksInPath()
      var isDirectory: ObjCBool = false
      let allowedRoots = (
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
          + [FileManager.default.temporaryDirectory]
      ).map { $0.resolvingSymlinksInPath().path + "/" }
      guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
        !isDirectory.boolValue,
        allowedRoots.contains(where: { fileURL.path.hasPrefix($0) })
      else {
        reply(
          FlutterError(
            code: "INVALID_ARGS",
            message: "The export source must be a staged file in the app cache",
            details: nil
          )
        )
        return
      }
      guard self.exportReply == nil else {
        reply(FlutterError(code: "EXPORT_BUSY", message: "A document export is already in progress", details: nil))
        return
      }
      guard var presenter = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .filter({ $0.activationState == .foregroundActive })
        .flatMap({ $0.windows })
        .first(where: { $0.isKeyWindow })?.rootViewController
      else {
        reply(FlutterError(code: "EXPORT_ERROR", message: "The window is unavailable", details: nil))
        return
      }
      while let presented = presenter.presentedViewController {
        presenter = presented
      }
      let picker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
      self.exportReply = reply
      picker.delegate = self
      presenter.present(picker, animated: true)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finishExport(!urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishExport(false)
  }

  private func finishExport(_ exported: Bool) {
    let reply = exportReply
    exportReply = nil
    reply?(exported)
  }
}
