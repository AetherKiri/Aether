import UIKit

// The Flutter composer owns the draft. UIKit owns destination selection and
// provides completion only after the export or sharing UI has closed.
final class SiglusPresentation: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private let presenter: () -> UIViewController?
  private var modal: UIViewController?
  private var completion: ((Bool?) -> Void)?
  private var temporaryFile: URL?

  init(presenter: @escaping () -> UIViewController?) {
    self.presenter = presenter
  }

  static func stage(_ png: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let file = directory.appendingPathComponent("capture.png")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    do { try png.write(to: file, options: .atomic) }
    catch { removeStaging(file); throw error }
    return file
  }

  private static func removeStaging(_ file: URL?) {
    if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
  }

  func export(_ file: URL, completion: @escaping (Bool?) -> Void) {
    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    picker.delegate = self
    present(picker, file: file, completion: completion)
  }

  func share(_ text: String, attachment: URL?, completion: @escaping (Bool?) -> Void) {
    var items: [Any] = []
    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.append(text) }
    if let attachment { items.append(attachment) }
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
    sheet.completionWithItemsHandler = { [weak self, weak sheet] _, shared, _, error in
      guard let self, self.modal === sheet else { return }
      self.finish(error == nil ? (shared ? true : nil) : false)
    }
    present(sheet, file: attachment, completion: completion)
  }

  func cancel() { finish(nil) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    if modal === controller { finish(!urls.isEmpty) }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    if modal === controller { finish(nil) }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if modal === presentationController.presentedViewController { finish(nil) }
  }

  private func present(_ controller: UIViewController, file: URL?, completion: @escaping (Bool?) -> Void) {
    guard modal == nil, let presenter = presenter(), let view = presenter.viewIfLoaded,
          view.window != nil, presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
      Self.removeStaging(file)
      completion(false)
      return
    }
    view.endEditing(true)
    if let popover = controller.popoverPresentationController {
      popover.sourceView = view
      popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      popover.permittedArrowDirections = []
    }
    modal = controller
    temporaryFile = file
    self.completion = completion
    controller.presentationController?.delegate = self
    presenter.present(controller, animated: true)
  }

  private func finish(_ result: Bool?) {
    guard let controller = modal, let completion else { return }
    self.completion = nil
    controller.presentationController?.delegate = nil
    let done = {
      Self.removeStaging(self.temporaryFile)
      self.temporaryFile = nil
      self.modal = nil
      completion(result)
    }
    if controller.isBeingDismissed, let transition = controller.transitionCoordinator,
       transition.animate(alongsideTransition: nil, completion: { _ in done() }) { return }
    if controller.presentingViewController != nil {
      controller.dismiss(animated: true, completion: done)
    } else {
      done()
    }
  }
}
