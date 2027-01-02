import Cocoa
import WebKit
import XCTest
@testable import BrewPeek

extension XCTestCase {
  func makeWebTestDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    return directory
  }
}

/// Hidden real WebKit page. Operation messages are captured, never sent to an app or Homebrew.
final class WebTestPage {
  static let packageListSetup = """
    const packages = Array.from({length: 90}, (_, i) => ({
      id:'formula:app'+i, type:'formula', name:'app'+i, direct:true, category:'Tools',
      version:'1', availableVersion:i%2===0?'2':null, description:'Example'
    }));
    const snapshot = {formulae:packages, casks:[], environment:{}, taps:[], snapshotID:'a'};
    notesReady=true;
    packageNotes.set('formula:app3','note');
    setInventory(snapshot);
    setRefreshState('idle');
    const selected=()=>document.querySelector('.package-row.selected')?.dataset.key;
    """

  final class Messages: NSObject, WKScriptMessageHandler {
    var values: [[String: Any]] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let record = message.body as? [String: Any] else { XCTFail("Unexpected bridge message"); return }
      values.append(record)
    }
  }
  let messages = Messages()
  private(set) weak var notesBridge: PackageNotesBridge?
  let web: WKWebView
  private let window: NSWindow

  init(width: CGFloat = 1100, height: CGFloat = 800, notesDirectory: URL? = nil) throws {
    _ = NSApplication.shared
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.add(messages, name: "packageUpdate")
    configuration.userContentController.add(messages, name: "revealPackage")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let base = root.appendingPathComponent("BrewPeek/Web")
    if let notesDirectory {
      let handler = PackageNotesBridge(page: base.appendingPathComponent("index.html"), directory: notesDirectory)
      notesBridge = handler
      configuration.userContentController.addScriptMessageHandler(handler, contentWorld: .page, name: "packageNotes")
    }
    web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
    window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = web
    web.loadFileURL(base.appendingPathComponent("index.html"), allowingReadAccessTo: base)
    try wait { !self.web.isLoading }
    try run("""
      if (typeof setInventory !== 'function') throw Error('Inventory page did not load');
      window.assert = (ok, message) => { if (!ok) throw Error(message); };
      window.checkedScope = () => $('scope-menu').querySelector('[aria-checked=true]:not([hidden])')?.value;
      window.chooseScope = value => {
        $('scope-picker').click();
        $('scope-menu').querySelector('button[value="'+value+'"]:not([hidden])').click();
      };
      window.pressKey = (key, options = {}, target = document.activeElement) => {
        const event = new KeyboardEvent('keydown', {key, bubbles:true, cancelable:true, ...options});
        target.dispatchEvent(event);
        return event.defaultPrevented;
      };
      window.waitFor = async condition => {
        const deadline = performance.now() + 5000;
        while (!condition()) {
          if (performance.now() >= deadline) throw Error('Timed out waiting for ' + condition);
          await new Promise(resolve => setTimeout(resolve, 10));
        }
      };
      return true;
      """)
  }
  deinit {
    web.configuration.userContentController.removeScriptMessageHandler(forName: "packageUpdate")
    web.configuration.userContentController.removeScriptMessageHandler(forName: "revealPackage")
    window.close()
  }
  func resize(width: CGFloat, height: CGFloat = 800) {
    web.frame.size = NSSize(width: width, height: height)
    window.setContentSize(web.frame.size)
  }
  func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 15
    while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    guard condition() else {
      XCTFail("WebKit callback timed out", file: file, line: line)
      throw NSError(domain: "WebTestPage", code: 1)
    }
  }
  private var messageIndex = 0
  @discardableResult func nextMessage(_ action: String, file: StaticString = #filePath, line: UInt = #line) throws -> Record {
    try wait({ messages.values.count > messageIndex }, file: file, line: line)
    let message = messages.values[messageIndex]
    let actual = message["action"] as? String
    guard actual == action else {
      XCTFail("Expected \(action), received \(actual ?? "no action")", file: file, line: line)
      throw NSError(domain: "WebTestPage", code: 2)
    }
    messageIndex += 1
    return message
  }
  @discardableResult func run(_ script: String, arguments: [String: Any] = [:]) throws -> Any {
    var result: Result<Any, Error>?
    web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result = $0 }
    try wait { result != nil }
    return try XCTUnwrap(result).get()
  }
  func fixture(_ name: String) throws {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "js", subdirectory: "Fixtures"))
    try run(String(contentsOf: url, encoding: .utf8))
  }
}
