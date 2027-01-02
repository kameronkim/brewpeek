import WebKit

extension WKScriptMessage {
  func isFromMainPage(_ page: URL) -> Bool {
    frameInfo.isMainFrame && frameInfo.request.url?.standardizedFileURL == page.standardizedFileURL
  }
}

/// The content controller retains its handlers for the lifetime of the web view.
@MainActor
final class DesktopWebBridge: NSObject, WKScriptMessageHandler {
  private enum Channel: String, CaseIterable {
    case refreshInventory, packageUpdate, revealPackage
  }

  private weak var app: DesktopApp?
  private let page: URL

  init(app: DesktopApp, page: URL) {
    self.app = app
    self.page = page
  }

  func register(in controller: WKUserContentController) {
    guard let app else { return }
    for channel in Channel.allCases {
      controller.add(self, name: channel.rawValue)
    }
    let notes = PackageNotesBridge(page: page, directory: app.output.deletingLastPathComponent())
    app.notesBridge = notes
    controller.addScriptMessageHandler(notes, contentWorld: .page, name: "packageNotes")
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let app, message.isFromMainPage(page), let channel = Channel(rawValue: message.name) else { return }
    switch channel {
    case .refreshInventory:
      app.refresh()
    case .packageUpdate:
      app.handleUpdate(message.body)
    case .revealPackage:
      if let request = FinderRequest(message.body) { app.revealPackage(request) }
    }
  }
}
