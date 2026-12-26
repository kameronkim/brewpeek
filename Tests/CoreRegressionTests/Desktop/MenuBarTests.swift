import AppKit
import MenuBarKit
import XCTest
@testable import BrewPeek

final class MenuBarTests: XCTestCase {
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
