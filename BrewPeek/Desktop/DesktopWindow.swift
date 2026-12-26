import Cocoa
import WebKit

extension DesktopApp {
  func configureMainWindow() {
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
    config.userContentController.add(self, name: "revealPackage")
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
  }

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

  func saveWindowFrame() {
    guard !terminating, let window, !window.styleMask.contains(.fullScreen) else { return }
    preferences.set(NSStringFromRect(window.frame), forKey: "mainWindowFrame")
  }

  func windowWillClose(_ notification: Notification) {
    saveWindowFrame()
    pageReady = false
    inventoryRefresh.invalidateLoad()
  }
}
