import Cocoa
import CryptoKit
import Sparkle
import XCTest
@testable import BrewPeek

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
    driver.requested = approved
    try driver.validate(approved, signatureVerified: true)
    XCTAssertThrowsError(try driver.validate(replacement, signatureVerified: false))
    XCTAssertEqual(driver.offerAction, .discard)
    XCTAssertThrowsError(try driver.validate(replacement, signatureVerified: true))
    XCTAssertEqual(driver.offerAction, .recheck)
    XCTAssertEqual(driver.requested, approved)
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
    app.appUpdates = AppUpdateCheck(preferences: defaults, installedBuild: "12") { probes += 1; reply = $0 }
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
    XCTAssertNil(defaults.object(forKey: "appVersionCheck"))
    XCTAssertFalse(app.appUpdateControls.canInstall)
    reply?(.available(new))
    XCTAssertEqual(app.appUpdates.release, new)
    XCTAssertFalse(app.installingAppUpdate)
    app.appUpdates.check(manual: false) { result, notify in
      XCTAssertEqual(result, .available(new))
      XCTAssertFalse(notify)
    }
    XCTAssertEqual(probes, 2)

    app.installingAppUpdate = true
    app.finishAppUpdate(offerAction: .discard)
    XCTAssertEqual(probes, 2)
    XCTAssertNil(app.appUpdates.release)
    XCTAssertNil(defaults.object(forKey: "appVersionCheck"))
    XCTAssertFalse(app.appUpdateControls.canInstall)
  }

  @MainActor func testLaunchCacheManualOverrideAndSingleInFlightProbe() throws {
    let suite = "BrewPeek.AppUpdateTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var requests = 0
    var reply: ((AppUpdateResult) -> Void)?
    let probe: AppUpdateCheck.Probe = { requests += 1; reply = $0 }
    var results: [AppUpdateResult] = []
    var notifications: [Bool] = []
    let finished: (AppUpdateResult, Bool) -> Void = { results.append($0); notifications.append($1) }
    let first = AppUpdateCheck(preferences: defaults, installedBuild: "11", probe: probe)
    first.check(manual: false, completed: finished)
    first.check(manual: true, completed: finished)
    XCTAssertEqual(requests, 1)
    reply?(.available(AppRelease(version: "0.6.1", build: "12", downloadable: true)))
    XCTAssertEqual(notifications, [true])
    XCTAssertEqual(first.release?.version, "0.6.1")

    let reopened = AppUpdateCheck(preferences: defaults, installedBuild: "11", probe: probe)
    reopened.check(manual: false, completed: finished)
    XCTAssertEqual(reopened.release, AppRelease(version: "0.6.1", build: "12", downloadable: true))
    XCTAssertEqual(notifications.last, false)
    XCTAssertEqual(requests, 1)
    reopened.check(manual: true, completed: finished)
    XCTAssertEqual(requests, 2)
    reply?(.current)
    XCTAssertNil(reopened.release?.version)
    reopened.check(manual: false, completed: finished)
    XCTAssertEqual(results.last, .current)
    XCTAssertEqual(requests, 2)

    let upgraded = AppUpdateCheck(preferences: defaults, installedBuild: "12", probe: probe)
    upgraded.check(manual: false, completed: finished)
    XCTAssertEqual(requests, 3)
    reply?(.unavailable)
    upgraded.check(manual: false, completed: finished)
    XCTAssertEqual(requests, 4)
    reply?(.available(AppRelease(version: "0.6.2", build: "13", downloadable: true)))

    var cached = try XCTUnwrap(defaults.dictionary(forKey: "appVersionCheck"))
    cached["checked"] = Date().addingTimeInterval(-86401)
    defaults.set(cached, forKey: "appVersionCheck")
    upgraded.check(manual: false, completed: finished)
    XCTAssertEqual(requests, 5)
    reply?(.unavailable)
    XCTAssertNil(upgraded.release?.version)
    XCTAssertEqual(results.last, .unavailable)
    XCTAssertEqual(notifications.last, false)
  }

  @MainActor func testLegacyOffersAreRecheckedBeforeReuse() throws {
    let id = "BrewPeek.CacheMigration." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    var probes = 0
    let info = AppRelease(version: "0.6.1", build: "12", downloadable: false)
    let check = AppUpdateCheck(preferences: defaults, installedBuild: "11") { completed in
      probes += 1
      completed(.available(info))
    }
    let oldRelease = AppRelease(version: "0.6.1", build: "12", downloadable: true)
    let oldData = try PropertyListEncoder().encode(oldRelease)
    let oldEntries: [[String: Any]] = [["availableVersion": "0.6.1"], ["release": oldData]]
    for var entry in oldEntries {
      entry["checked"] = Date()
      entry["installedBuild"] = "11"
      defaults.set(entry, forKey: "appVersionCheck")
      for _ in 0..<2 {
        check.check(manual: false) { result, _ in XCTAssertEqual(result, .available(info)) }
      }
    }
    XCTAssertEqual(probes, 2)
    XCTAssertEqual(check.release?.downloadable, false)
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
              if self.path != '/appcast.xml': return self.send_error(404)
              body = Path('appcast.xml').read_bytes()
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
    app.sparkle = SparkleAppUpdater(bundle: try XCTUnwrap(Bundle(url: appURL)))
    app.appUpdates = AppUpdateCheck(preferences: preferences, installedBuild: "11", probe: app.sparkle.check)
    func assertProbe(_ expected: AppUpdateResult, line: UInt = #line) {
      let done = expectation(description: "Sparkle finished reading the feed")
      app.appUpdates.check(manual: true) { result, notify in
        XCTAssertEqual(result, expected, line: line)
        XCTAssertTrue(notify, line: line)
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
    func writeSigned(_ xml: String) throws {
      let data = Data(xml.utf8)
      let signature = try key.signature(for: data).base64EncodedString()
      try workspace.write("appcast.xml", xml + "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(data.count)\n-->")
    }
    let update = feed("12", "0.6.1")
    try writeSigned(update)
    assertProbe(.available(AppRelease(version: "0.6.1", build: "12", downloadable: true)))
    XCTAssertTrue(app.appUpdateControls.canInstall)
    XCTAssertNotNil(preferences.object(forKey: "appVersionCheck"))
    try workspace.write("appcast.xml", update)
    assertProbe(.unavailable)
    XCTAssertNil(app.appUpdateControls.offeredBuild)
    XCTAssertFalse(app.appUpdateControls.canInstall)
    XCTAssertNil(preferences.object(forKey: "appVersionCheck"))
    try writeSigned(feed("11", "0.5.4"))
    assertProbe(.current)
    try writeSigned(feed("9", "0.5.2"))
    assertProbe(.current)
    try writeSigned("invalid XML")
    assertProbe(.unavailable)
    let requests = try String(contentsOf: workspace.url("requests"), encoding: .utf8)
    XCTAssertEqual(requests.split(separator: "\n"), Array(repeating: "/appcast.xml", count: 5))
  }
}
