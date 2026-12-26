import AppKit
import MenuBarKit
import XCTest
@testable import BrewPeek

final class MenuBarTests: XCTestCase {
  func testLoginRequiresApprovalAndFailedUnregisterKeepsTheMenuEnabled() throws {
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

  func testDeadlinesAndSingleUseForegroundRequests() throws {
    let now = Date()
    var check = PackageCheck(checkedAt: now, count: 1)
    XCTAssertEqual(check.nextCheck(now: now), now.addingTimeInterval(6 * 3600))
    let wake = now.addingTimeInterval(20 * 3600)
    XCTAssertEqual(check.nextCheck(now: wake), wake)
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
  }

  @MainActor func testMenuBarIsOptInAndWindowCloseIsDistinctFromQuit() throws {
    let workspace = try CoreWorkspace()
    let app = DesktopApp(output: workspace.url("inventory.json"))
    let settings = MenuBar(directory: workspace.root)
    XCTAssertFalse(app.menuBar.enabled)
    try settings.setEnabled(true)
    XCTAssertTrue(app.menuBar.enabled)
    XCTAssertFalse(app.closingLastWindow)
    XCTAssertTrue(app.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    XCTAssertTrue(app.closingLastWindow)
    try settings.setEnabled(false)
    XCTAssertFalse(app.menuBar.enabled)
  }
}
