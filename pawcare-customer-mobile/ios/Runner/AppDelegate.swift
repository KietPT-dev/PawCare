import Flutter
import PhotosUI
import QuickLook
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var disputePickerCoordinator: DisputeFileChannelCoordinator?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PawCareDisputeFiles") {
      let channel = FlutterMethodChannel(
        name: "pawcare/dispute_files",
        binaryMessenger: registrar.messenger()
      )
      let coordinator = DisputeFileChannelCoordinator()
      disputePickerCoordinator = coordinator
      channel.setMethodCallHandler { [weak coordinator] call, result in
        coordinator?.handle(call: call, result: result)
      }
    }
  }
}

private final class DisputeFileChannelCoordinator: NSObject,
  UIDocumentPickerDelegate,
  PHPickerViewControllerDelegate,
  UIAdaptivePresentationControllerDelegate,
  QLPreviewControllerDataSource,
  QLPreviewControllerDelegate
{
  private var pendingResult: FlutterResult?
  private var previewFileURL: URL?

  func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let maxCount = max(1, min(3, (args?["maxCount"] as? Int) ?? 3))

    switch call.method {
    case "pickPhotos":
      presentPhotoPicker(maxCount: maxCount, result: result)
    case "pickDocuments":
      presentDocumentPicker(maxCount: maxCount, result: result)
    case "openOrShareFile":
      openOrShareFile(args: args, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func activePresenter() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes
      .flatMap { $0.windows }
      .first(where: { $0.isKeyWindow }) ?? scenes.flatMap { $0.windows }.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController, !presented.isBeingDismissed {
      top = presented
    }
    return top
  }

  private func presentPhotoPicker(maxCount: Int, result: @escaping FlutterResult) {
    guard pendingResult == nil, let presenter = activePresenter() else {
      result([])
      return
    }
    pendingResult = result
    var config = PHPickerConfiguration(photoLibrary: .shared())
    config.filter = .images
    config.selectionLimit = maxCount
    let picker = PHPickerViewController(configuration: config)
    picker.delegate = self
    picker.presentationController?.delegate = self
    presenter.present(picker, animated: true)
  }

  private func presentDocumentPicker(maxCount: Int, result: @escaping FlutterResult) {
    guard pendingResult == nil, let presenter = activePresenter() else {
      result([])
      return
    }
    pendingResult = result
    let types: [UTType] = [.png, .jpeg, .pdf]
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.allowsMultipleSelection = maxCount > 1
    picker.delegate = self
    picker.presentationController?.delegate = self
    presenter.present(picker, animated: true)
  }

  private func openOrShareFile(args: [String: Any]?, result: @escaping FlutterResult) {
    guard
      let presenter = activePresenter(),
      let filename = args?["filename"] as? String,
      let typedData = args?["bytes"] as? FlutterStandardTypedData
    else {
      result(false)
      return
    }
    cleanupPreviewFile()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "pawcare_dispute_preview",
      isDirectory: true
    )
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let safeName = (filename as NSString).lastPathComponent
      let fileURL = dir.appendingPathComponent(safeName.isEmpty ? "evidence.pdf" : safeName)
      try typedData.data.write(to: fileURL, options: .atomic)
      previewFileURL = fileURL
      if QLPreviewController.canPreview(fileURL as QLPreviewItem) {
        let ql = QLPreviewController()
        ql.dataSource = self
        ql.delegate = self
        presenter.present(ql, animated: true)
      } else {
        let share = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        share.completionWithItemsHandler = { [weak self] _, _, _, _ in
          self?.cleanupPreviewFile()
        }
        presenter.present(share, animated: true)
      }
      result(true)
    } catch {
      cleanupPreviewFile()
      result(false)
    }
  }

  private func finishPick(_ items: [[String: Any]]) {
    let callback = pendingResult
    pendingResult = nil
    callback?(items)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if pendingResult != nil {
      finishPick([])
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishPick([])
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    var payload: [[String: Any]] = []
    for url in urls.prefix(3) {
      let accessing = url.startAccessingSecurityScopedResource()
      defer {
        if accessing {
          url.stopAccessingSecurityScopedResource()
        }
      }
      if let data = try? Data(contentsOf: url) {
        payload.append([
          "filename": url.lastPathComponent,
          "bytes": FlutterStandardTypedData(bytes: data),
        ])
      }
    }
    finishPick(payload)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard !results.isEmpty else {
      finishPick([])
      return
    }
    let group = DispatchGroup()
    let lock = NSLock()
    var collected: [(Int, [String: Any])] = []

    for (index, item) in results.prefix(3).enumerated() {
      let provider = item.itemProvider
      let baseName = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
      let stem = (baseName?.isEmpty == false) ? baseName! : "anh-\(index + 1)"

      if provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) {
        group.enter()
        provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, _ in
          if let data = data {
            lock.lock()
            collected.append((index, [
              "filename": stem.lowercased().hasSuffix(".png") ? stem : "\(stem).png",
              "bytes": FlutterStandardTypedData(bytes: data),
            ]))
            lock.unlock()
          }
          group.leave()
        }
      } else if provider.canLoadObject(ofClass: UIImage.self) {
        group.enter()
        provider.loadObject(ofClass: UIImage.self) { object, _ in
          if let image = object as? UIImage,
             let jpegData = Self.normalizedJpegData(from: image)
          {
            let hasJpg = stem.lowercased().hasSuffix(".jpg") || stem.lowercased().hasSuffix(".jpeg")
            lock.lock()
            collected.append((index, [
              "filename": hasJpg ? stem : "\(stem).jpg",
              "bytes": FlutterStandardTypedData(bytes: jpegData),
            ]))
            lock.unlock()
          }
          group.leave()
        }
      }
    }

    group.notify(queue: .main) { [weak self] in
      let ordered = collected.sorted { $0.0 < $1.0 }.map { $0.1 }
      self?.finishPick(ordered)
    }
  }

  private static func normalizedJpegData(from image: UIImage) -> Data? {
    let maxPixels: CGFloat = 24_000_000
    let pixelWidth = image.size.width * image.scale
    let pixelHeight = image.size.height * image.scale
    var targetImage = image
    if pixelWidth * pixelHeight > maxPixels, pixelWidth > 0, pixelHeight > 0 {
      let ratio = sqrt(maxPixels / (pixelWidth * pixelHeight))
      let newSize = CGSize(width: floor(pixelWidth * ratio), height: floor(pixelHeight * ratio))
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      targetImage = UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: newSize))
      }
    }
    for quality in [0.86, 0.72, 0.55, 0.4] {
      if let data = targetImage.jpegData(compressionQuality: quality), data.count <= 2 * 1024 * 1024 {
        return data
      }
    }
    return targetImage.jpegData(compressionQuality: 0.35)
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
    return previewFileURL == nil ? 0 : 1
  }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
    return (previewFileURL ?? URL(fileURLWithPath: "/dev/null")) as QLPreviewItem
  }

  func previewControllerDidDismiss(_ controller: QLPreviewController) {
    cleanupPreviewFile()
  }

  private func cleanupPreviewFile() {
    if let url = previewFileURL {
      try? FileManager.default.removeItem(at: url)
      previewFileURL = nil
    }
  }
}
