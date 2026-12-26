import Cocoa
import MenuBarKit
import WebKit

final class DesktopApp: NSObject, NSApplicationDelegate, WKNavigationDelegate,
  NSMenuItemValidation, WKScriptMessageHandler, NSWindowDelegate
{
  var window: NSWindow!
  var web: WKWebView!
  private(set) lazy var refreshButton = NSButton(
    title: NSLocalizedString("Refresh", comment: ""), target: nil, action: nil)
  private(set) lazy var loading = NSStackView()
  private(set) lazy var loadingSpinner = NSProgressIndicator()
  private(set) lazy var loadingTitle = NSTextField(
    labelWithString: NSLocalizedString("Loading Homebrew information…", comment: ""))
  var hasDisplayedData = false
  let inventoryRefresh = InventoryRefreshCoordinator()
  private(set) lazy var security = SecurityScanCoordinator(output: output) { [weak self] report, id, sequence in
    self?.deliverSecurityReport(report, snapshotID: id, sequence: sequence)
  }

  var terminating = false
  var closingLastWindow = false
  var openUpdatesOnLoad = false
  var menuCheck: Inventory? { didSet { syncAppUpdateControls() } }
  lazy var loginItem = LoginItem.system(MenuBundle(app: Bundle.main.bundleURL))
  // Recovery inspection and app removal are independent of inventory collection.
  var auxiliaryBusy = false { didSet { syncAppUpdateControls() } }
  private(set) lazy var operation = PackageOperationCoordinator(
    output: output,
    availabilityChanged: { [weak self] in self?.syncAppUpdateControls() },
    sendUpdate: { [weak self] event in
      if event["kind"] as? String == "checking" { self?.inventoryRefresh.invalidateLoad() }
      self?.sendUpdate(event)
    })
  var openingApps = Set<String>() { didSet { syncAppUpdateControls() } }
  var webRecovery = WebRecoveryState() { didSet { syncAppUpdateControls() } }
  var backgroundWorkInProgress: Bool { auxiliaryBusy || menuCheck != nil || inventoryRefresh.state == .refreshing }
  var busy: Bool { installingAppUpdate || backgroundWorkInProgress || webRecovery.isRestoring || operation.phase != .idle }
  var canStartStandaloneTask: Bool { !busy && !operation.hasRequest }
  var canUseCurrentInventory: Bool { !busy && inventoryRefresh.state == .idle }
  var canRemoveApp: Bool { canStartStandaloneTask && !appUpdates.checking && !operation.hasQueuedUpdates }
  var recoveryChecked = false
  let output: URL
  let preferences: UserDefaults
  lazy var sparkle = SparkleAppUpdater()
  var installingAppUpdate = false {
    didSet {
      if installingAppUpdate != oldValue { notesBridge?.relaunchBackup = installingAppUpdate ? ([], "direct") : nil }
      syncAppUpdateControls()
    }
  }
  weak var appInstallButton: NSButton?
  var lastAppUpdateControls: AppUpdateControls?
  lazy var appUpdates = AppUpdateCheck(
    preferences: preferences,
    installedBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
    cacheKey: { [sparkle] in sparkle.cacheKey }, probe: sparkle.check)
  init(output: URL? = nil, preferences: UserDefaults = .standard) {
    self.preferences = preferences
    self.output = output ?? MenuBar.directory.appendingPathComponent("inventory.json")
    super.init()
  }
  weak var notesBridge: PackageNotesBridge?
  var relaunchView: Record?
  var pageReady = false
  var page: URL { Bundle.main.resourceURL!.appendingPathComponent("Web/index.html") }
  func applicationDidFinishLaunching(_ notification: Notification) {
    relaunchView = takeRelaunchView(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    NSApp.setActivationPolicy(.regular)
    installMenu()
    configureMainWindow()
    showMainWindow()
    NSApp.activate(ignoringOtherApps: true)
    refreshInventory(reusingRecent: true)
    observeMenuBar()
    startMenuBarIfEnabled()
    checkAppVersion(manual: false)
  }
  func installMenu() {
    let menu = NSMenu()
    let appItem = NSMenuItem()
    menu.addItem(appItem)
    let appMenu = NSMenu()
    appItem.submenu = appMenu
    let check = appMenu.addItem(
      withTitle: NSLocalizedString("Check for Updates…", comment: ""),
      action: #selector(checkForAppUpdates), keyEquivalent: "")
    check.target = self
    appMenu.addItem(.separator())
    let keep = appMenu.addItem(withTitle: NSLocalizedString("Keep in Menu Bar", comment: ""),
      action: #selector(toggleMenuBar), keyEquivalent: "")
    keep.target = self
    let login = appMenu.addItem(withTitle: NSLocalizedString("Launch at Login", comment: ""),
      action: #selector(toggleLogin), keyEquivalent: "")
    login.target = self
    appMenu.addItem(.separator())
    let remove = appMenu.addItem(
      withTitle: NSLocalizedString("Remove BrewPeek…", comment: ""), action: #selector(removeApp),
      keyEquivalent: "")
    remove.target = self
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: NSLocalizedString("Quit BrewPeek", comment: ""),
      action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let editItem = NSMenuItem(
      title: NSLocalizedString("Edit", comment: ""), action: nil, keyEquivalent: "")
    menu.addItem(editItem)
    let edit = NSMenu(title: NSLocalizedString("Edit", comment: ""))
    editItem.submenu = edit
    for (name, action, key) in [
      (NSLocalizedString("Undo", comment: ""), "undo:", "z"),
      (NSLocalizedString("Cut", comment: ""), "cut:", "x"),
      (NSLocalizedString("Copy", comment: ""), "copy:", "c"),
      (NSLocalizedString("Paste", comment: ""), "paste:", "v"),
      (NSLocalizedString("Select All", comment: ""), "selectAll:", "a"),
    ] { edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key) }
    let reportItem = NSMenuItem(
      title: NSLocalizedString("Report", comment: ""), action: nil, keyEquivalent: "")
    menu.addItem(reportItem)
    let reportMenu = NSMenu(title: NSLocalizedString("Report", comment: ""))
    reportItem.submenu = reportMenu
    let refresh = reportMenu.addItem(
      withTitle: NSLocalizedString("Refresh Inventory", comment: ""),
      action: #selector(self.refresh), keyEquivalent: "r")
    refresh.target = self
    let search = reportMenu.addItem(
      withTitle: NSLocalizedString("Search Packages", comment: ""), action: #selector(focusSearch),
      keyEquivalent: "f")
    search.target = self
    reportMenu.addItem(.separator())
    let notes = reportMenu.addItem(
      withTitle: NSLocalizedString("Package Notes…", comment: ""), action: #selector(showPackageNotes),
      keyEquivalent: "")
    notes.target = self
    NSApp.mainMenu = menu
  }
  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.frameInfo.isMainFrame,
      message.frameInfo.request.url?.standardizedFileURL == page.standardizedFileURL
    else { return }
    if message.name == "revealPackage" {
      if let request = FinderRequest(message.body) { revealPackage(request) }
    } else if message.name == "packageUpdate" {
      handleUpdate(message.body)
    } else if message.name == "refreshInventory" {
      refresh()
    }
  }
  @objc func focusSearch() {
    guard hasDisplayedData else { return }
    web.evaluateJavaScript("window.focusPackageSearch()", completionHandler: nil)
  }
  private var canShowPackageNotes: Bool {
    hasDisplayedData && !operation.hasRequest
  }
  @objc func showPackageNotes() {
    guard canShowPackageNotes else { return }
    web.evaluateJavaScript("window.showPackageNotes()", completionHandler: nil)
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    pageReady = true
    syncAppUpdateControls(force: true)
    loadReport()
    sendRefreshState()
  }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(toggleMenuBar) {
      menuItem.state = menuBar.enabled ? .on : .off
      return !installingAppUpdate && !auxiliaryBusy
    }
    if menuItem.action == #selector(toggleLogin) {
      let status = loginItem.status()
      status.display(in: menuItem)
      return menuBar.enabled && status != .unavailable && !installingAppUpdate && !auxiliaryBusy
    }
    if menuItem.action == #selector(checkForAppUpdates) { return !installingAppUpdate }
    if menuItem.action == #selector(focusSearch) { return hasDisplayedData }
    if menuItem.action == #selector(showPackageNotes) { return canShowPackageNotes }
    if menuItem.action == #selector(removeApp) { return canRemoveApp }
    if menuItem.action == #selector(refresh) { return canStartStandaloneTask }
    return true
  }
  @objc func removeApp() {
    guard canRemoveApp, let bundleID = Bundle.main.bundleIdentifier else { return }
    auxiliaryBusy = true
    refreshButton.isEnabled = false
    let app = Bundle.main.bundleURL
    let reports = output.deletingLastPathComponent()
    let alert = NSAlert()
    alert.messageText = NSLocalizedString("Remove BrewPeek?", comment: "")
    alert.informativeText = NSLocalizedString(
      "Move the app and its data to the Trash.\n\nYour Homebrew packages will be kept.", comment: ""
    )
    alert.alertStyle = .warning
    alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
    alert.addButton(withTitle: NSLocalizedString("Move to Trash", comment: ""))
    alert.beginSheetModal(for: window) { response in
      guard response == .alertSecondButtonReturn else {
        self.auxiliaryBusy = false
        self.refreshButton.isEnabled = true
        self.loadReport()
        return
      }
      do {
        try DesktopRemoval.remove(app: app, reports: reports, bundleID: bundleID, preferences: self.preferences)
        self.auxiliaryBusy = false
        self.terminating = true // Do not recreate preferences after removal.
        NSApp.terminate(nil)
      } catch {
        self.auxiliaryBusy = false
        self.refreshButton.isEnabled = true
        self.showError(error.localizedDescription)
      }
    }
  }
  func showError(_ message: String) {
    let alert = NSAlert()
    alert.messageText = NSLocalizedString(
      "Could not complete the inventory operation.", comment: "")
    alert.informativeText = message
    alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
    alert.beginSheetModal(for: window)
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = navigationAction.request.url else {
      decisionHandler(.cancel)
      return
    }
    if url.isFileURL && url.standardizedFileURL.path == page.standardizedFileURL.path {
      decisionHandler(.allow)
      return
    }
    if url.absoluteString == "about:blank" {
      decisionHandler(.allow)
      return
    }
    if navigationAction.navigationType == .linkActivated
      && ["https", "http"].contains(url.scheme ?? "")
    {
      NSWorkspace.shared.open(url)
    }
    decisionHandler(.cancel)
  }

  private func handleNavigationFailure(_ error: Error) {
    inventoryRefresh.invalidateLoad()
    pageReady = false
    hasDisplayedData = false
    showLoadingFailure()
    showError(error.localizedDescription)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    handleNavigationFailure(error)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard (error as NSError).code != NSURLErrorCancelled else { return }
    handleNavigationFailure(error)
  }
}
@main
struct DesktopMain {
  static func main() {
    if CommandLine.arguments.dropFirst().first == MenuCommand.flag { exit(MenuWorker.run()) }
    let app = NSApplication.shared
    let delegate = DesktopApp()
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
  }
}
