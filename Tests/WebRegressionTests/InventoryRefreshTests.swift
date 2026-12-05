import XCTest
@testable import BrewPeek

final class InventoryRefreshTests: XCTestCase {
  @MainActor func testCompletedVersionCheckIsDeliveredWhenPageLoadsAgain() throws {
    let suite = "BrewPeek.AppUpdateWebTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = DesktopApp(output: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
      preferences: defaults)
    app.appUpdates = AppUpdateCheck(preferences: defaults, installedBuild: "11") { $0(.available(AppRelease(version: "0.6.1", build: "12", downloadable: true))) }
    app.appUpdates.check(manual: false) { _, _ in }
    for _ in 0..<2 {
      let page = try WebTestPage()
      app.web = page.web
      XCTAssertEqual(try page.run("return $('app-update-version').hidden") as? Bool, true)
      app.webView(page.web, didFinish: nil)
      XCTAssertEqual(try page.run("return $('app-update-version').textContent") as? String, "0.6.1 available")
    }
  }

  func testAppVersionBadgeIsIndependentOfPackageUpdatesAndRefresh() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      const label = $('app-update-version'), brand = document.querySelector('.brand');
      assert(label.hidden, 'No release on first render');
      const pkg = {id:'formula:demo',type:'formula',name:'demo',version:'1',category:'Tools'};
      const data = {formulae:[pkg],casks:[],taps:[],environment:{}};
      setInventory(data);
      $('search').focus();
      setAppUpdateVersion('0.6.1');
      assert(!label.hidden && label.textContent === '0.6.1 available', 'New app release');
      assert(label.getBoundingClientRect().left >= brand.getBoundingClientRect().right &&
        label.getBoundingClientRect().top < brand.getBoundingClientRect().bottom, 'Beside BREWPEEK');
      assert($('updates-filter').hidden && document.activeElement === $('search'), 'Independent of package filters and focus');
      setInventory({...data,formulae:[{...pkg,availableVersion:'2'}]});
      assert(!label.hidden && $('updates-filter').textContent === 'Updates 1', 'Survives inventory replacement');
      setAppUpdateVersion(null);
      assert(label.hidden && label.textContent === '' && !$('updates-filter').hidden, 'Clears only the app version');
      return true;
      """)
  }

  @MainActor func testAppInstallActionTracksNativeWorkAndRejectsStaleClicks() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let contents = directory.appendingPathComponent("Fixture.app/Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let id = "com.brewpeek.tests." + UUID().uuidString
    let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
      "SUPublicEDKey": Data(repeating: 7, count: 32).base64EncodedString(),
      "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    let app = DesktopApp(output: directory.appendingPathComponent("inventory.json"), preferences: defaults)
    app.sparkle = SparkleAppUpdater(bundle: try XCTUnwrap(Bundle(url: contents.deletingLastPathComponent())))
    app.appUpdates = AppUpdateCheck(preferences: defaults, installedBuild: "11") {
      $0(.available(AppRelease(version: "0.6.1", build: "12", downloadable: true)))
    }
    app.appUpdates.check(manual: false) { _, _ in }
    let page = try WebTestPage(width: 480)
    app.web = page.web
    app.pageReady = true
    let nativeButton = NSButton()
    app.appInstallButton = nativeButton
    func verifyBlocked(_ blocked: Bool, line: UInt = #line) throws {
      XCTAssertEqual(app.appUpdateControls.canInstall, !blocked, line: line)
      XCTAssertEqual(nativeButton.isEnabled, !blocked, line: line)
      XCTAssertEqual(try page.run("return $('app-update-install').disabled") as? Bool, blocked, line: line)
    }
    app.syncAppUpdateControls()
    try verifyBlocked(false)
    app.auxiliaryBusy = true
    try verifyBlocked(true)
    app.installAppUpdate(build: "12")
    XCTAssertFalse(app.installingAppUpdate)
    app.auxiliaryBusy = false
    app.operation.phase = .preparing
    try verifyBlocked(true)
    app.operation.requestID = "awaiting confirmation"
    app.operation.phase = .idle
    try verifyBlocked(true)
    app.operation.phase = .running
    try verifyBlocked(true)
    app.operation = PackageOperationState()
    app.securityInventory = Inventory(brew: "/usr/bin/false")
    try verifyBlocked(true)
    app.securityInventory = nil
    app.openingApps.insert("cask:demo")
    try verifyBlocked(true)
    app.openingApps.removeAll()
    app.webRecovery.beginRecovery()
    try verifyBlocked(true)
    app.webRecovery.finishRecovery()
    try verifyBlocked(false)
    app.installAppUpdate(build: "stale")
    XCTAssertFalse(app.installingAppUpdate)
    try page.run("$('app-update-install').click(); return true;")
    try page.wait { !page.messages.values.isEmpty }
    XCTAssertEqual(page.messages.values.first as? [String: String], ["action": "installAppUpdate", "build": "12"])

    app.installingAppUpdate = true
    try verifyBlocked(true)
    app.refresh()
    app.handleUpdate(["action": "prepare", "keys": ["formula:demo"], "requestID": "duplicate"])
    XCTAssertFalse(app.auxiliaryBusy)
    XCTAssertNil(app.operation.requestID)
    XCTAssertEqual(try page.run("return $('refresh').disabled && $('app-update-install').textContent === 'Updating…'") as? Bool, true)
    try page.run("$('app-update-install').click(); return true;")
    XCTAssertEqual(page.messages.values.count, 1)
    app.installingAppUpdate = false
    try verifyBlocked(false)
  }

  func testRefreshSearchSortAndSecurityPatchPreserveInventoryState() throws {
    let page = try WebTestPage()
    try page.fixture("InventoryRefresh")
    XCTAssertTrue(page.messages.values.isEmpty)
  }
}
