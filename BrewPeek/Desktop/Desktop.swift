import Cocoa
import WebKit

final class DesktopApp: NSObject, NSApplicationDelegate, WKNavigationDelegate,
  NSMenuItemValidation, WKScriptMessageHandler, NSWindowDelegate
{
  var window: NSWindow!
  var web: WKWebView!
  let refreshButton = NSButton(
    title: NSLocalizedString("Refresh", comment: ""), target: nil, action: nil)
  let loading = NSStackView()
  let loadingSpinner = NSProgressIndicator()
  let loadingTitle = NSTextField(
    labelWithString: NSLocalizedString("Loading Homebrew information…", comment: ""))
  var hasDisplayedData = false
  var inventoryRefreshState = "idle"
  var collectingInventory: Inventory?
  var security = SecurityScanState()
  // Workers wait for cancelled commands before mutating Homebrew. UI delivery never holds this group.
  let securityCommands = DispatchGroup()
  var securityDeliverySequence = 0
  var terminating = false
  // Inventory refresh, recovery inspection and app removal have separate lifetimes.
  var auxiliaryBusy = false { didSet { syncAppUpdateControls() } }
  var operation = PackageOperationState() { didSet { syncAppUpdateControls() } }
  var openingApps = Set<String>() { didSet { syncAppUpdateControls() } }
  var webRecovery = WebRecoveryState() { didSet { syncAppUpdateControls() } }
  var busy: Bool { installingAppUpdate || auxiliaryBusy || webRecovery.isRestoring || operation.phase != .idle }
  var recoveryChecked = false
  let output: URL
  let preferences: UserDefaults
  lazy var sparkle = SparkleAppUpdater()
  var installingAppUpdate = false {
    didSet {
      if installingAppUpdate != oldValue { notesBridge?.relaunchDrafts = installingAppUpdate ? [] : nil }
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
    self.output = output ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("BrewPeek", isDirectory: true)
      .appendingPathComponent("inventory.json")
    super.init()
  }
  weak var notesBridge: PackageNotesBridge?
  var relaunchView: Record?
  var reportLoadID: UUID?
  var pageReady = false
  var page: URL { Bundle.main.resourceURL!.appendingPathComponent("index.html") }
  func applicationDidFinishLaunching(_ notification: Notification) {
    relaunchView = takeRelaunchView(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    NSApp.setActivationPolicy(.regular)
    installMenu()
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    window.title = "BrewPeek"
    window.delegate = self
    window.minSize = NSSize(width: 480, height: 520)
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    let root = NSView()
    window.contentView = root
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.tabFocusesLinks = true
    config.userContentController.add(self, name: "refreshInventory")
    config.userContentController.add(self, name: "packageUpdate")
    let notes = PackageNotesBridge(page: page, directory: output.deletingLastPathComponent())
    notesBridge = notes
    config.userContentController.addScriptMessageHandler(notes, contentWorld: .page, name: "packageNotes")
    web = WKWebView(frame: .zero, configuration: config)
    web.navigationDelegate = self
    web.allowsBackForwardNavigationGestures = false
    web.isHidden = true
    loadingSpinner.style = .spinning
    loadingSpinner.controlSize = .regular
    loadingSpinner.startAnimation(nil)
    loadingTitle.font = .systemFont(ofSize: 15, weight: .medium)
    loadingTitle.textColor = .secondaryLabelColor
    loading.orientation = .vertical
    loading.alignment = .centerX
    loading.spacing = 18
    loading.addArrangedSubview(loadingSpinner)
    loading.addArrangedSubview(loadingTitle)
    refreshButton.target = self
    refreshButton.action = #selector(refresh)
    refreshButton.isHidden = true
    loading.addArrangedSubview(refreshButton)
    root.addSubview(web)
    root.addSubview(loading)
    loading.translatesAutoresizingMaskIntoConstraints = false
    web.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      loading.centerXAnchor.constraint(equalTo: web.centerXAnchor),
      loading.centerYAnchor.constraint(equalTo: web.centerYAnchor),
      web.topAnchor.constraint(equalTo: root.topAnchor),
      web.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      web.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      web.trailingAnchor.constraint(equalTo: root.trailingAnchor),
    ])
    showMainWindow()
    NSApp.activate(ignoringOtherApps: true)
    do {
      let legacy = output.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Homebrew Report Desktop", isDirectory: true)
      let current = output.deletingLastPathComponent()
      if !FileManager.default.fileExists(atPath: current.path),
        FileManager.default.fileExists(atPath: legacy.path)
      {
        try FileManager.default.moveItem(at: legacy, to: current)
      }
      try InventoryStore.migrateLegacy(to: output)
    } catch {
      // Keep legacy files intact if migration fails; fresh collection can still proceed.
    }
    refresh()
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
    if message.name == "packageUpdate" {
      handleUpdate(message.body)
    } else if message.name == "refreshInventory" {
      refresh()
    }
  }
  @objc func refresh() {
    guard !busy, !operation.hasPlan, operation.requestID == nil
    else { return }
    if appUpdates.retryOnRefresh { checkAppVersion(manual: false) }
    security.pauseForRefresh()
    reportLoadID = nil
    recoveryChecked = false
    auxiliaryBusy = true
    inventoryRefreshState = "refreshing"
    refreshButton.isEnabled = false
    refreshButton.isHidden = true
    web.isHidden = !hasDisplayedData
    loading.isHidden = hasDisplayedData
    loadingTitle.stringValue = NSLocalizedString("Loading Homebrew information…", comment: "")
    loadingSpinner.startAnimation(nil)
    sendRefreshState()
    if !pageReady {
      web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }
    let destination = output
    let inventory: Inventory
    do {
      inventory = Inventory(brew: try Inventory.locateBrew())
      collectingInventory = inventory
    } catch {
      finishRefresh(error: error)
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        self.securityCommands.wait()
        try inventory.generate(output: destination)
        try InventoryStore.migrateLegacy(to: destination)
        DispatchQueue.main.async {
          self.finishRefresh()
        }
      } catch {
        DispatchQueue.main.async {
          self.finishRefresh(error: error)
        }
      }
    }
  }
  func finishRefresh(error: Error? = nil) {
    collectingInventory = nil
    auxiliaryBusy = false
    inventoryRefreshState = error == nil ? "idle" : "failed"
    finishSecurityForRefresh(succeeded: error == nil)
    refreshButton.isEnabled = true
    if webRecovery.isRecovering {
      reloadTerminatedWebContentIfReady()
      if let error { showError(error.localizedDescription) }
      return
    }
    if let error {
      showLoadingFailure(useSavedData: true)
      sendRefreshState()
      showError(error.localizedDescription)
    } else {
      loadReport()
    }
  }
  func sendRefreshState() {
    guard pageReady else { return }
    web.callAsyncJavaScript(
      "window.setRefreshState(state)",
      arguments: ["state": inventoryRefreshState], in: nil, in: .page
    ) { _ in }
  }
  @objc func focusSearch() {
    guard hasDisplayedData else { return }
    web.evaluateJavaScript("window.focusPackageSearch()", completionHandler: nil)
  }
  private var canShowPackageNotes: Bool {
    hasDisplayedData && operation.phase == .idle && !operation.hasPlan && operation.requestID == nil
  }
  @objc func showPackageNotes() {
    guard canShowPackageNotes else { return }
    web.evaluateJavaScript("window.showPackageNotes()", completionHandler: nil)
  }
  func loadReport() {
    guard pageReady else { return }
    let requestID = UUID()
    reportLoadID = requestID
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result<Record?, Error> {
        guard FileManager.default.fileExists(atPath: destination.path) else { return nil }
        return InventoryStore.displaySnapshot(try InventoryStore.load(destination))
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.reportLoadID == requestID, self.pageReady else { return }
        switch result {
        case .success(let snapshot):
          guard let snapshot else {
            if self.inventoryRefreshState != "refreshing" { self.showLoadingFailure() }
            return
          }
          self.observeSecuritySnapshot(snapshot)
          self.web.isHidden = false
          self.web.callAsyncJavaScript(
            """
            window.setInventory(snapshot, { relaunchView });
            window.setRefreshState(refreshState);
            return true;
            """,
            arguments: ["snapshot": snapshot, "refreshState": self.inventoryRefreshState,
              "relaunchView": self.relaunchView as Any? ?? NSNull()], in: nil,
            in: .page
          ) { [weak self] result in
            guard let self, self.reportLoadID == requestID, self.pageReady else { return }
            if case .failure(let error) = result {
              self.showLoadingFailure()
              self.showError(error.localizedDescription)
            } else {
              self.relaunchView = nil
              self.hasDisplayedData = true
              self.loadingSpinner.stopAnimation(nil)
              self.loading.isHidden = true
              self.web.isHidden = false
              self.restoreWebOperationState()
              self.restorePendingRemoval()
              self.startSecurityRefresh(snapshot)
            }
          }
        case .failure(let error):
          // A corrupt saved snapshot must not interrupt the fresh collection.
          if self.inventoryRefreshState == "refreshing" { return }
          self.showLoadingFailure()
          self.showError(error.localizedDescription)
        }
      }
    }
  }
  func showLoadingFailure(useSavedData: Bool = false) {
    if webRecovery.isRecovering {
      // The native worker still owns its request until it finishes.
      guard !auxiliaryBusy, operation.phase == .idle else { return }
      reportLoadID = nil
      webRecovery.finishRecovery()
      operation.plan = nil
      operation.requestID = nil
      pageReady = false
      hasDisplayedData = false
      web.isHidden = true
      loading.isHidden = false
    }
    loadingSpinner.stopAnimation(nil)
    if hasDisplayedData {
      loading.isHidden = true
      web.isHidden = false
      return
    }
    if useSavedData, pageReady, FileManager.default.fileExists(atPath: output.path) {
      loadReport()
      return
    }
    loadingTitle.stringValue = NSLocalizedString(
      "Could not load the inventory. Please refresh to try again.", comment: "")
    refreshButton.isHidden = false
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    pageReady = true
    syncAppUpdateControls(force: true)
    loadReport()
    sendRefreshState()
  }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(checkForAppUpdates) { return !installingAppUpdate }
    if menuItem.action == #selector(focusSearch) { return hasDisplayedData }
    if menuItem.action == #selector(showPackageNotes) { return canShowPackageNotes }
    if menuItem.action == #selector(removeApp), appUpdates.checking { return false }
    if menuItem.action == #selector(removeApp) || menuItem.action == #selector(refresh) {
      return !busy && !operation.hasPlan
        && operation.requestID == nil
    }
    return true
  }
  @objc func removeApp() {
    guard !appUpdates.checking, let bundleID = Bundle.main.bundleIdentifier, !busy, !operation.hasPlan, operation.requestID == nil
    else { return }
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
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    reportLoadID = nil
    pageReady = false
    hasDisplayedData = false
    showLoadingFailure()
    showError(error.localizedDescription)
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    if (error as NSError).code != NSURLErrorCancelled {
      reportLoadID = nil
      pageReady = false
      hasDisplayedData = false
      showLoadingFailure()
      showError(error.localizedDescription)
    }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func showMainWindow() {
    restoreWindowFrame()
    let placement = window.frame
    window.makeKeyAndOrderFront(nil)
    // Ordering front can constrain a spanning frame to a single screen.
    if window.frame != placement,
      Self.frameFitsDisplays(placement, visibleFrames: NSScreen.screens.map(\.visibleFrame)) {
      window.setFrame(placement, display: true)
    }
  }

  private func restoreWindowFrame() {
    window.center()
    guard let saved = preferences.string(forKey: "mainWindowFrame"),
      let screen = window.screen ?? NSScreen.main else { return }
    let frame = NSRectFromString(saved)
    guard frame.width >= window.minSize.width, frame.height >= window.minSize.height,
      frame.width.isFinite, frame.height.isFinite else { return }
    // AppKit can remap autosaved coordinates onto the launch display.
    if Self.frameFitsDisplays(frame, visibleFrames: NSScreen.screens.map(\.visibleFrame)) {
      window.setFrame(frame, display: false)
    } else {
      let bounds = screen.visibleFrame
      let size = NSSize(width: min(frame.width, bounds.width), height: min(frame.height, bounds.height))
      window.setFrame(NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
        width: size.width, height: size.height), display: false)
    }
  }

  static func frameFitsDisplays(_ frame: NSRect, visibleFrames: [NSRect]) -> Bool {
    // A window spanning adjacent displays may fit without belonging to either one alone.
    let area = frame.width * frame.height
    let visible = visibleFrames.reduce(CGFloat.zero) { total, screen in
      let part = screen.intersection(frame)
      return total + part.width * part.height
    }
    return area.isFinite && area > 0 && abs(visible - area) < 0.01
  }

  private func saveWindowFrame() {
    guard !terminating, let window, !window.styleMask.contains(.fullScreen) else { return }
    preferences.set(NSStringFromRect(window.frame), forKey: "mainWindowFrame")
  }

  func windowWillClose(_ notification: Notification) {
    saveWindowFrame()
    pageReady = false
    reportLoadID = nil
  }
  func applicationWillTerminate(_ notification: Notification) {
    saveWindowFrame()
    terminating = true
    security.reset(context: security.context)
    reportLoadID = nil
    collectingInventory?.cancel()
    securityCommands.wait()
    operation.control?.cancelAndWait()
  }
}
@main
struct DesktopMain {
  static func main() {
    let app = NSApplication.shared
    let delegate = DesktopApp()
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
  }
}
