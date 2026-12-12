import Cocoa
import CryptoKit
import Sparkle
import XCTest
@testable import BrewPeek

private final class SparkleDiscoveryObserver: NSObject {
  @objc func receive(_ notification: Notification) { last = notification }
  private(set) var last: Notification?
}

final class AppUpdateCheckTests: XCTestCase {
  func testDiscoveryRejectsFailedOrMissingRequiredVerification() {
    let release = AppRelease(version: "0.6.1", build: "13", downloadable: true)
    func discover(_ status: SPUAppcastSigningValidationStatus, requiresSignedFeed: Bool) -> AppUpdateResult {
      AppUpdateResult(discovered: release, signingStatus: status, requiresSignedFeed: requiresSignedFeed)
    }
    XCTAssertEqual(discover(.failed, requiresSignedFeed: true), .unavailable)
    XCTAssertEqual(discover(.skipped, requiresSignedFeed: true), .unavailable)
    XCTAssertEqual(discover(.skipped, requiresSignedFeed: false), .available(release))
  }

  @MainActor func testInstallValidationDiscardsUnverifiedOffersAndRechecksReplacements() throws {
    let driver = AppInstallDriver(hostBundle: .main, delegate: nil)
    let approved = AppRelease(version: "0.6.1", build: "13", downloadable: true)
    let replacement = AppRelease(version: "0.6.1", build: "14", downloadable: true)
    driver.requested = (approved, try XCTUnwrap(URL(string: "https://example.com/feed")))
    try driver.validate(approved, signatureVerified: true)
    XCTAssertThrowsError(try driver.validate(replacement, signatureVerified: false))
    XCTAssertEqual(driver.offerAction, .discard)
    XCTAssertThrowsError(try driver.validate(replacement, signatureVerified: true))
    XCTAssertEqual(driver.offerAction, .recheck)
    XCTAssertEqual(driver.requested?.release, approved)
    driver.reset()
    XCTAssertEqual(driver.offerAction, .keep)
    XCTAssertNil(driver.requested)
  }

  func testInstallErrorsOnlyDiscardTheOfferForFeedVerificationFailure() {
    let validation = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.validationError.rawValue))
    let parse = Int(SUError.appcastParseError.rawValue)
    let signature = NSError(domain: SUSparkleErrorDomain, code: parse, userInfo: [NSUnderlyingErrorKey: validation])
    XCTAssertEqual(AppInstallOfferAction.forCompletion(error: signature, driverAction: .keep), .discard)
    for error in [NSError(domain: SUSparkleErrorDomain, code: parse), validation,
      URLError(.notConnectedToInternet) as NSError, CocoaError(.userCancelled) as NSError] {
      XCTAssertEqual(AppInstallOfferAction.forCompletion(error: error, driverAction: .keep), .keep)
    }
  }

  @MainActor func testChangedInstallOfferTriggersOneFreshCheckWithoutInstalling() throws {
    let suite = "BrewPeek.ReplacedOffer." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = DesktopApp(preferences: defaults)
    let old = AppRelease(version: "0.6.1", build: "13", downloadable: true)
    let new = AppRelease(version: "0.6.2", build: "14", downloadable: true)
    var probes = 0
    var reply: ((AppUpdateResult) -> Void)?
    app.appUpdates = AppUpdateCheck(preferences: defaults, installedBuild: "12", cacheKey: { "appVersionCheck.fixture" }) { probes += 1; reply = $0 }
    app.checkAppVersion(manual: false)
    reply?(.available(old))

    app.installingAppUpdate = true
    app.finishAppUpdate(offerAction: .keep)
    XCTAssertEqual(probes, 1)
    XCTAssertEqual(app.appUpdates.release, old)

    app.installingAppUpdate = true
    app.finishAppUpdate(offerAction: .recheck)
    XCTAssertEqual(probes, 2)
    XCTAssertTrue(app.appUpdates.checking)
    XCTAssertNil(app.appUpdates.release)
    XCTAssertNil(defaults.object(forKey: "appVersionCheck.fixture"))
    XCTAssertFalse(app.appUpdateControls.canInstall)
    reply?(.available(new))
    XCTAssertEqual(app.appUpdates.release, new)
    XCTAssertFalse(app.installingAppUpdate)
    XCTAssertNotNil(defaults.object(forKey: "appVersionCheck.fixture"))

    app.installingAppUpdate = true
    app.finishAppUpdate(offerAction: .discard)
    XCTAssertEqual(probes, 2)
    XCTAssertNil(app.appUpdates.release)
    XCTAssertNil(defaults.object(forKey: "appVersionCheck.fixture"))
    XCTAssertFalse(app.appUpdateControls.canInstall)
  }

  @MainActor func testLaunchAlwaysChecksAndOnlyPreviewsRecentOffersForTheInstalledBuild() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "appVersionCheck.fixture"
    let candidate = AppRelease(version: "0.6.1", build: "13", downloadable: true)
    var requests = 0
    var reply: ((AppUpdateResult) -> Void)?
    var notifications: [Bool] = []
    let finished: (AppUpdateResult, Bool) -> Void = { _, notify in notifications.append(notify) }
    func launch(_ build: String = "12") -> AppUpdateCheck {
      let check = AppUpdateCheck(preferences: defaults, installedBuild: build, cacheKey: { key }) {
        requests += 1
        reply = $0
      }
      check.check(manual: false, completed: finished)
      return check
    }

    // Simulate a launch shortly after a previous version cached "up to date".
    defaults.set(["installedBuild": "12", "checked": Date()], forKey: key)
    let first = launch()
    XCTAssertEqual(requests, 1)
    XCTAssertNil(first.release)
    reply?(.available(candidate))
    XCTAssertEqual(first.release, candidate)
    XCTAssertEqual(notifications, [false])

    let reopened = launch()
    let app = DesktopApp(preferences: defaults)
    app.appUpdates = reopened
    XCTAssertEqual(app.appUpdateControls.release, candidate)
    XCTAssertFalse(app.appUpdateControls.canInstall)
    XCTAssertEqual(requests, 2)
    XCTAssertEqual(reopened.release, candidate)
    XCTAssertTrue(reopened.checking)
    XCTAssertEqual(notifications, [false])
    reopened.check(manual: true, completed: finished)
    XCTAssertEqual(requests, 2)
    reply?(.current)
    XCTAssertEqual(notifications, [false, true])
    XCTAssertNil(reopened.release)
    XCTAssertNil(defaults.object(forKey: key))

    reopened.check(manual: true, completed: finished)
    XCTAssertEqual(requests, 3)
    reply?(.available(candidate))
    let saved = try XCTUnwrap(defaults.dictionary(forKey: key))
    let upgraded = launch("13")
    XCTAssertNil(upgraded.release)
    reply?(.current)

    var expired = saved
    expired["checked"] = Date().addingTimeInterval(-86401)
    defaults.set(expired, forKey: key)
    let stale = launch()
    XCTAssertNil(stale.release)
    XCTAssertEqual(requests, 5)
    reply?(.unavailable)
    XCTAssertFalse(stale.checking)
    XCTAssertEqual(notifications, [false, true, true, false, false])
  }

  @MainActor func testRefreshRetryOnlyAfterFailedVersionCheck() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var reply: ((AppUpdateResult) -> Void)?
    let check = AppUpdateCheck(preferences: defaults, installedBuild: "13", cacheKey: { "feed" }) { reply = $0 }
    for result in [AppUpdateResult.unavailable, .unavailable, .current, .pendingUpdate,
      .available(AppRelease(version: "0.6.2", build: "14", downloadable: true))] {
      check.check(manual: false) { _, notify in XCTAssertFalse(notify) }
      XCTAssertFalse(check.retryOnRefresh)
      try XCTUnwrap(reply)(result)
      XCTAssertEqual(check.retryOnRefresh, result == .unavailable)
    }
  }

  @MainActor func testPendingUpdateClearsOfferAndNextCheckProbesAgain() throws {
    let suite = UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let candidate = AppRelease(version: "0.6.2", build: "14", downloadable: true)
    var result = AppUpdateResult.available(candidate)
    var probes = 0
    let check = AppUpdateCheck(preferences: prefs, installedBuild: "12", cacheKey: { "feed" }) {
      probes += 1
      $0(result)
    }
    check.check(manual: false) { _, _ in }
    result = .pendingUpdate
    check.check(manual: true) { value, notify in
      XCTAssertEqual(value, .pendingUpdate)
      XCTAssertTrue(notify)
    }
    XCTAssertNil(check.offerID)
    XCTAssertNil(prefs.object(forKey: "feed"))
    result = .available(candidate)
    check.check(manual: false) { value, _ in XCTAssertEqual(value, .available(candidate)) }
    XCTAssertEqual(probes, 3)
  }

  @MainActor func testCacheFollowsTheFeedAndSigningConfigurationAcrossLaunches() throws {
    let suite = "BrewPeek.FeedConfiguration." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = try CoreWorkspace()
    let production: [String: Any] = ["CFBundleIdentifier": suite, "SUPublicEDKey": "production-key", "SUFeedURL": "https://example.com/feed",
      "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true]
    let offer = AppUpdateResult.available(AppRelease(version: "0.6.1", build: "13", downloadable: true))
    func launch(_ settings: [String: Any], result: AppUpdateResult) throws -> AppRelease? {
      let path = UUID().uuidString + ".app/Contents"
      try FileManager.default.createDirectory(at: workspace.url(path), withIntermediateDirectories: true)
      let plist = try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
      try plist.write(to: workspace.url(path + "/Info.plist"))
      let bundle = try XCTUnwrap(Bundle(url: workspace.url(path).deletingLastPathComponent()))
      let updater = SparkleAppUpdater(bundle: bundle)
      var reply: ((AppUpdateResult) -> Void)?
      let check = AppUpdateCheck(preferences: defaults, installedBuild: "12", cacheKey: { updater.cacheKey }) { reply = $0 }
      check.check(manual: false) { XCTAssertEqual($0, result); XCTAssertFalse($1) }
      let preview = check.release
      try XCTUnwrap(reply)(result)
      return preview
    }
    let changes: [String: Any] = ["SUPublicEDKey": "test-key", "SUFeedURL": "https://example.com/test",
      "SURequireSignedFeed": false, "SUVerifyUpdateBeforeExtraction": false]
    for (key, value) in changes {
      defaults.removePersistentDomain(forName: suite)
      let testing = production.merging([key: value]) { _, new in new }
      XCTAssertNil(try launch(testing, result: offer))
      XCTAssertNil(try launch(production, result: .current))
      XCTAssertEqual(try launch(testing, result: .current), offer.release)
    }
  }

  @MainActor func testLateFailureCannotEvictAnotherFeedsCache() throws {
    let suite = UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    var late: ((AppUpdateResult) -> Void)?
    var feed = "test"
    let testing = AppUpdateCheck(preferences: prefs, installedBuild: "12", cacheKey: { feed }) { late = $0 }
    testing.check(manual: true) { result, _ in XCTAssertEqual(result, .unavailable) }
    feed = "prod"
    let production = AppUpdateCheck(preferences: prefs, installedBuild: "12", cacheKey: { "prod" }) {
      $0(.available(AppRelease(version: "0.6.1", build: "13", downloadable: true)))
    }
    production.check(manual: false) { _, _ in }
    try XCTUnwrap(late)(.current)
    XCTAssertTrue(testing.retryOnRefresh)
    XCTAssertNotNil(prefs.dictionary(forKey: "prod")?["checkedRelease"])
    testing.check(manual: false) { result, _ in XCTAssertEqual(result, .current) }
    XCTAssertEqual(testing.offerKey, "prod")
    try XCTUnwrap(late)(.current)
    XCTAssertFalse(testing.retryOnRefresh)
  }

  @MainActor func testLegacyOfferIsNotDisplayedBeforeVerification() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let old = AppRelease(version: "0.6.1", build: "13", downloadable: true)
    defaults.set(["installedBuild": "12", "checked": Date(), "availableVersion": old.version,
      "release": try PropertyListEncoder().encode(old)], forKey: "appVersionCheck")
    var reply: ((AppUpdateResult) -> Void)?
    let check = AppUpdateCheck(preferences: defaults, installedBuild: "12", cacheKey: { "appVersionCheck.fixture" }) { reply = $0 }
    check.check(manual: false) { _, _ in }
    XCTAssertNil(check.release)
    try XCTUnwrap(reply)(.available(old))
    XCTAssertEqual(check.release, old)
  }

  @MainActor func testSparkleChecksLocalAppcastAndSelectsNewerBuild() throws {
    _ = NSApplication.shared
    let workspace = try CoreWorkspace()
    let id = "com.brewpeek.probe." + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: id) }
    let appURL = workspace.url("Fixture.app")
    let contents = appURL.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let server = Process(), portPipe = Pipe()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.currentDirectoryURL = workspace.root
    server.arguments = ["-I", "-c", """
      from http.server import BaseHTTPRequestHandler, HTTPServer
      from pathlib import Path
      class Feed(BaseHTTPRequestHandler):
          def do_GET(self):
              with open('requests', 'a') as log: print(self.path, file=log)
              if self.path not in ('/appcast.xml', '/test.xml'): return self.send_error(404)
              body = Path(self.path[1:]).read_bytes()
              self.send_response(200)
              self.send_header('Cache-Control', 'no-store')
              self.send_header('Content-Length', str(len(body)))
              self.end_headers()
              self.wfile.write(body)
      server = HTTPServer(('127.0.0.1', 0), Feed)
      print(server.server_port, flush=True)
      server.serve_forever()
      """]
    server.standardOutput = portPipe
    server.standardError = FileHandle.nullDevice
    try server.run()
    defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
    let portText = String(decoding: portPipe.fileHandleForReading.availableData, as: UTF8.self)
    let port = try XCTUnwrap(UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
    let address = "http://127.0.0.1:\(port)"
    let key = Curve25519.Signing.PrivateKey()
    let info: [String: Any] = [
      "CFBundleIdentifier": id, "CFBundleName": "BrewPeek Fixture", "CFBundlePackageType": "APPL",
      "CFBundleVersion": "11", "CFBundleShortVersionString": "0.5.4", "SUFeedURL": address + "/appcast.xml",
      "SUEnableAutomaticChecks": false, "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true,
      "SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString()
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    let preferences = try XCTUnwrap(UserDefaults(suiteName: id))
    let app = DesktopApp(preferences: preferences)
    let bundle = try XCTUnwrap(Bundle(url: appURL))
    app.sparkle = SparkleAppUpdater(bundle: bundle, preferences: preferences)
    app.appUpdates = AppUpdateCheck(preferences: preferences, installedBuild: "11", cacheKey: { [updater = app.sparkle] in updater.cacheKey }, probe: app.sparkle.check)
    func assertProbe(_ expected: AppUpdateResult, manual: Bool = true, line: UInt = #line) {
      let done = expectation(description: "Sparkle finished reading the feed")
      app.appUpdates.check(manual: manual) { result, notify in
        XCTAssertEqual(result, expected, line: line)
        XCTAssertEqual(notify, manual, line: line)
        done.fulfill()
      }
      wait(for: [done], timeout: 12)
    }
    func feed(_ build: String, _ version: String) -> String {
      """
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel><item><enclosure url="\(address)/BrewPeek.zip" length="42" type="application/zip"/>
        <sparkle:version>\(build)</sparkle:version>
        <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
        </item></channel></rss>
        """
    }
    func writeSigned(_ xml: String, to path: String = "appcast.xml") throws {
      let data = Data(xml.utf8)
      let signature = try key.signature(for: data).base64EncodedString()
      try workspace.write(path, xml + "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(data.count)\n-->")
    }
    let update = feed("12", "0.6.1")
    try writeSigned(update)
    let observer = SparkleDiscoveryObserver()
    NotificationCenter.default.addObserver(observer, selector: #selector(SparkleDiscoveryObserver.receive(_:)),
      name: Notification.Name("SUUpdaterDidFindValidUpdateNotification"), object: nil)
    defer { NotificationCenter.default.removeObserver(observer) }
    assertProbe(.available(AppRelease(version: "0.6.1", build: "12", downloadable: true)))
    let spark = try XCTUnwrap(observer.last?.object as? SPUUpdater)
    let item = try XCTUnwrap(observer.last?.userInfo?["SUUpdaterAppcastItemNotificationKey"] as? SUAppcastItem)
    let resumed = SparkleAppUpdater(bundle: bundle, preferences: preferences)
    let candidate = AppRelease(version: "0.6.1", build: "12", downloadable: true)
    // Replay Sparkle's resume callback without a preceding fresh-feed callback.
    resumed.updater(spark, didFindValidUpdate: item)
    XCTAssertEqual(resumed.discoveryResult, .pendingUpdate)
    app.sparkle.driver.requested = (candidate, try XCTUnwrap(spark.feedURL))
    app.sparkle.updater(spark, didDownloadUpdate: item)
    app.sparkle.driver.reset()
    resumed.updater(spark, didFindValidUpdate: item)
    XCTAssertEqual(resumed.discoveryResult, .available(candidate))
    XCTAssertTrue(app.appUpdateControls.canInstall)
    let productionKey = app.sparkle.cacheKey
    XCTAssertNotNil(preferences.object(forKey: productionKey))
    preferences.set(address + "/test.xml", forKey: "SUFeedURL")
    resumed.updater(spark, didFindValidUpdate: item)
    XCTAssertEqual(resumed.discoveryResult, .pendingUpdate)
    resumed.driver.requested = (candidate, try XCTUnwrap(spark.feedURL))
    resumed.updater(spark, didFindValidUpdate: item)
    XCTAssertEqual(resumed.driver.offerAction, .recheck)
    resumed.driver.reset()
    XCTAssertNotEqual(app.sparkle.cacheKey, productionKey)
    XCTAssertFalse(app.appUpdateControls.canInstall)
    let release = AppRelease(version: "0.6.1", build: "12", downloadable: true)
    var action: AppInstallOfferAction?
    try app.sparkle.install(release, offerKey: productionKey) { action = $0 }
    XCTAssertEqual(action, .recheck)
    XCTAssertNil(app.sparkle.driver.requested)

    // Model an already-approved session. Sparkle must keep resolving its original URL
    // until the driver resets, even though the stored preference now names another feed.
    app.sparkle.driver.requested = (release, try XCTUnwrap(URL(string: address + "/appcast.xml")))
    XCTAssertEqual(app.sparkle.cacheKey, productionKey)
    app.sparkle.driver.reset()
    XCTAssertNotEqual(app.sparkle.cacheKey, productionKey)
    try writeSigned(feed("13", "0.6.2"), to: "test.xml")
    let testingOffer = AppUpdateResult.available(AppRelease(version: "0.6.2", build: "13", downloadable: true))
    assertProbe(testingOffer)
    let testingEngine = try XCTUnwrap(observer.last?.object as? SPUUpdater)
    XCTAssertFalse(testingEngine === spark)
    assertProbe(testingOffer)
    XCTAssertTrue(observer.last?.object as? SPUUpdater === testingEngine)
    XCTAssertNotNil(preferences.object(forKey: productionKey))
    preferences.removeObject(forKey: "SUFeedURL")
    XCTAssertEqual(app.sparkle.cacheKey, productionKey)
    assertProbe(.available(candidate), manual: false)
    try writeSigned(update.replacingOccurrences(of: "/BrewPeek.zip", with: "/replacement.zip"))
    assertProbe(.available(candidate))
    let other = try XCTUnwrap(observer.last?.userInfo?["SUUpdaterAppcastItemNotificationKey"] as? SUAppcastItem)
    resumed.updater(spark, didFindValidUpdate: other)
    XCTAssertEqual(resumed.discoveryResult, .pendingUpdate)
    try workspace.write("appcast.xml", update)
    assertProbe(.unavailable)
    XCTAssertNil(app.appUpdateControls.offerID)
    XCTAssertFalse(app.appUpdateControls.canInstall)
    XCTAssertNil(preferences.object(forKey: app.sparkle.cacheKey))
    try writeSigned(feed("11", "0.5.4"))
    assertProbe(.current)
    try writeSigned(feed("9", "0.5.2"))
    assertProbe(.current)
    try writeSigned("invalid XML")
    assertProbe(.unavailable)
    let requests = try String(contentsOf: workspace.url("requests"), encoding: .utf8)
    XCTAssertEqual(requests.split(separator: "\n"), ["/appcast.xml", "/test.xml", "/test.xml"] + Array(repeating: "/appcast.xml", count: 6))
  }
}
