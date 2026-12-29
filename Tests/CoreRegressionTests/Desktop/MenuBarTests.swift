import AppKit
import MenuBarKit
import ServiceManagement
import XCTest
@testable import BrewPeek

final class MenuBarTests: XCTestCase {
  func testMenuHelperRecognitionAcrossCopies() throws {
    let workspace = try CoreWorkspace()
    func copy(_ name: String, id: String) throws -> MenuBundle {
      let app = workspace.url(name + ".app")
      for (url, executable, identifier) in [
        (app, "BrewPeek", id),
        (app.appendingPathComponent(MenuBar.helperPath), "BrewPeekHelper", id + ".helper")
      ] {
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"),
          withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": executable]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        try Data().write(to: contents.appendingPathComponent("MacOS/" + executable))
      }
      return try XCTUnwrap(MenuBundle(app: app))
    }
    let installed = try copy("Installed", id: "test.brewpeek")
    let development = try copy("Development", id: installed.identifier)
    let unrelated = try copy("Other", id: "test.unrelated")
    XCTAssertTrue(installed.recognizesHelper(at: installed.helper))
    XCTAssertTrue(installed.recognizesHelper(at: development.helper))
    XCTAssertFalse(installed.recognizesHelper(at: unrelated.helper))
    XCTAssertFalse(installed.recognizesHelper(at: development.app))
  }

  func testHelperOwnershipSurvivesOptInReplacementAndReleasesOnExit() throws {
    let workspace = try CoreWorkspace()
    let menu = MenuBar(directory: workspace.root)
    XCTAssertNil(menu.claimHelper())
    try menu.setEnabled(true)
    let owner = try XCTUnwrap(menu.claimHelper())
    XCTAssertNil(menu.claimHelper())
    XCTAssertTrue(menu.canLaunch, "The owner must still be able to run package checks")
    try menu.setEnabled(false)
    try menu.setEnabled(true)
    XCTAssertNil(menu.claimHelper())
    try withExtendedLifetime(MenuPause(files: menu)) {
      try owner.close()
      XCTAssertNil(menu.claimHelper())
    }
    XCTAssertNotNil(menu.claimHelper())
  }

  func testRemovalRestoresOnlyPreviousLoginRegistrationOnFailure() throws {
    var status = LoginStatus.enabled
    var registrations = 0
    let login = LoginItem(status: { status }, register: {
      status = .enabled
      registrations += 1
    }, unregister: { status = .off }, openSettings: { XCTFail("No approval prompts during removal") })
    XCTAssertThrowsError(try login.removingApp {
      XCTAssertEqual(status, .off)
      throw CocoaError(.fileWriteNoPermission)
    })
    XCTAssertEqual(status, .enabled)
    try login.removingApp { XCTAssertEqual(status, .off) }
    XCTAssertEqual(status, .off)
    XCTAssertThrowsError(try login.removingApp { throw CocoaError(.fileWriteNoPermission) })
    XCTAssertEqual(registrations, 1)
  }

  @MainActor func testAppUpdateSuspendsLaunchAndFailureReleasesTheGate() throws {
    let workspace = try CoreWorkspace()
    let app = DesktopApp(output: workspace.url("inventory.json"))
    try app.menuBar.setEnabled(true)
    XCTAssertTrue(app.menuBar.canLaunch)
    let ready = expectation(description: "Helper stopped")
    app.prepareForAppUpdate {
      XCTAssertTrue(app.menuBar.enabled)
      XCTAssertFalse(app.menuBar.canLaunch)
      ready.fulfill()
    }
    wait(for: [ready], timeout: 3)
    let window = NSWindow()
    XCTAssertFalse(app.windowShouldClose(window))
    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateNow, "Sparkle must be able to relaunch")
    try app.menuBar.setEnabled(true)
    XCTAssertFalse(app.menuBar.canLaunch, "An idempotent setting must not replace a locked opt-in file")
    app.finishAppUpdate(offerAction: .keep)
    XCTAssertTrue(app.menuBar.canLaunch)
    XCTAssertTrue(app.windowShouldClose(window))
  }

  func testInvalidMenuFilesAreNeverTreatedAsPermissionOrRemovedRecursively() throws {
    let workspace = try CoreWorkspace()
    let menu = MenuBar(directory: workspace.root)
    let fm = FileManager.default
    try fm.createSymbolicLink(at: workspace.url("menu-bar-enabled"), withDestinationURL: workspace.root)
    XCTAssertFalse(menu.enabled)
    XCTAssertFalse(menu.canLaunch)
    try fm.removeItem(at: workspace.url("menu-bar-enabled"))
    try menu.setEnabled(true)
    let unexpected = workspace.url("menu-check-request")
    try fm.createDirectory(at: unexpected, withIntermediateDirectories: false)
    XCTAssertFalse(menu.consumeRequest())
    try menu.setEnabled(false)
    XCTAssertTrue(fm.fileExists(atPath: unexpected.path))
  }

  func testLoginRequiresApprovalAndFailedUnregisterKeepsTheMenuEnabled() throws {
    if #available(macOS 13, *) {
      XCTAssertEqual(LoginItem.mappedStatus(.notFound), .off)
      XCTAssertEqual(LoginItem.mappedStatus(.requiresApproval), .approval)
    }
    let workspace = try CoreWorkspace()
    let menu = MenuBar(directory: workspace.root)
    try menu.setEnabled(true)
    var state = LoginStatus.off
    var requests = 0
    var settings = 0
    var deny = true
    let item = LoginItem(status: { state }, register: {
      requests += 1
      state = .approval
      throw CocoaError(.fileWriteNoPermission)
    }, unregister: {
      if deny { throw CocoaError(.fileWriteNoPermission) }
      state = .off
    }, openSettings: { settings += 1 })
    try item.set(true)
    XCTAssertEqual(state, .approval)
    XCTAssertEqual(settings, 1)
    state = .enabled
    try item.set(true)
    XCTAssertEqual(requests, 1)
    XCTAssertThrowsError(try item.disableMenu(menu))
    XCTAssertTrue(menu.enabled)
    deny = false
    try item.disableMenu(menu)
    XCTAssertEqual(state, .off)
    XCTAssertFalse(menu.enabled)
    XCTAssertThrowsError(try LoginItem.system(nil).set(true))
  }

  @MainActor func testExplicitQuitCancelsPendingLoginRecoveryWithoutOptingOut() throws {
    let workspace = try CoreWorkspace()
    let app = DesktopApp(output: workspace.url("inventory.json"))
    let files = app.menuBar
    try files.setEnabled(true)
    try files.requestLoginRecovery()
    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateNow)
    XCTAssertFalse(files.clearLoginRecovery())
    XCTAssertTrue(files.enabled)

    try files.requestLoginRecovery()
    XCTAssertTrue(files.clearLoginRecovery())
    XCTAssertFalse(files.clearLoginRecovery())
  }

  func testUnwritableCheckKeepsAnInMemoryDeadlineUntilNewDataArrives() throws {
    let workspace = try CoreWorkspace()
    let menu = MenuBar(directory: workspace.root)
    try menu.setEnabled(true)
    let blocked = workspace.url("menu-updates.json")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
    let now = Date()
    var schedule = PackageCheckSchedule()
    schedule.receive(PackageCheck(checkedAt: now.addingTimeInterval(-PackageCheck.interval), count: 3))
    menu.markFailed(now: now)
    schedule.receive(menu.read(), fallback: .failed, now: now)
    schedule.receive(menu.read()) // a late notification must not discard the in-memory failure
    XCTAssertEqual(schedule.result.count, 3)
    XCTAssertEqual(schedule.result.nextCheck(now: now), now.addingTimeInterval(1800))

    try FileManager.default.removeItem(at: blocked)
    let recovered = PackageCheck(checkedAt: now, count: 0)
    try menu.save(recovered)
    schedule.receive(menu.read(), fallback: .failed, now: now)
    XCTAssertEqual(schedule.result, recovered)
    schedule.receive(menu.read(), fallback: .busy, now: now)
    XCTAssertEqual(schedule.deferredUntil, now.addingTimeInterval(300))
  }

  func testDeadlinesAndSingleUseForegroundRequests() throws {
    let now = Date()
    var check = PackageCheck(checkedAt: now, count: 1)
    XCTAssertEqual(check.nextCheck(now: now), now.addingTimeInterval(12 * 3600))
    let deferred = now.addingTimeInterval(5 * 60)
    XCTAssertEqual(check.nextCheck(now: now, deferredUntil: deferred), deferred)
    let wake = now.addingTimeInterval(20 * 3600)
    XCTAssertEqual(check.nextCheck(now: wake), wake)
    XCTAssertEqual(check.nextCheck(now: wake, deferredUntil: deferred), wake)
    check.failedAt = now
    XCTAssertEqual(check.nextCheck(now: now), now.addingTimeInterval(30 * 60))
    let workspace = try CoreWorkspace()
    let menu = MenuBar(directory: workspace.root)
    try menu.setEnabled(true)
    try menu.requestCheck()
    XCTAssertTrue(menu.consumeRequest())
    XCTAssertFalse(menu.consumeRequest())
    try menu.requestCheck()
    XCTAssertFalse(menu.consumeRequest(now: wake))
    try menu.requestCheck()
    try menu.setEnabled(false)
    try menu.setEnabled(true)
    XCTAssertFalse(menu.consumeRequest())
  }

  func testFirstLaunchEnablesMenuOnceWithoutRegisteringLogin() throws {
    let workspace = try CoreWorkspace()
    let menu = MenuBar(directory: workspace.url("new-install"))
    var status = LoginStatus.off
    let login = LoginItem(status: { status }, register: { XCTFail("Consent required") },
      unregister: { XCTFail() }, openSettings: { XCTFail() })
    XCTAssertTrue(try login.prepareFirstLaunch(menu))
    XCTAssertTrue(menu.enabled)
    XCTAssertFalse(try login.prepareFirstLaunch(menu))
    try menu.setEnabled(false)
    XCTAssertFalse(try login.prepareFirstLaunch(menu))
    XCTAssertFalse(menu.enabled)

    for existing in [LoginStatus.unavailable, .enabled, .approval] {
      status = existing
      let fresh = MenuBar(directory: workspace.url("install-\(existing.rawValue)"))
      XCTAssertFalse(try login.prepareFirstLaunch(fresh))
      XCTAssertTrue(fresh.enabled)
    }
  }

  @MainActor func testExistingMenuChoiceAndWindowCloseAreDistinctFromQuit() throws {
    let workspace = try CoreWorkspace()
    let app = DesktopApp(output: workspace.url("inventory.json"))
    let settings = MenuBar(directory: workspace.root)
    XCTAssertFalse(try app.loginItem.prepareFirstLaunch(settings))
    XCTAssertFalse(app.menuBar.enabled)
    try settings.setEnabled(true)
    XCTAssertTrue(app.menuBar.enabled)
    let check = Inventory(brew: workspace.url("brew").path)
    XCTAssertTrue(app.menuChecks.begin(check))
    app.menuBarChanged()
    XCTAssertFalse(check.isCancelled)
    XCTAssertFalse(app.closingLastWindow)
    XCTAssertTrue(app.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    XCTAssertTrue(app.closingLastWindow)
    try settings.setEnabled(false)
    app.menuBarChanged()
    XCTAssertTrue(check.isCancelled)
    XCTAssertFalse(app.menuBar.enabled)
  }
}
