import AppKit
import MenuBarKit
import XCTest
@testable import BrewPeek

final class MenuBarTests: XCTestCase {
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
