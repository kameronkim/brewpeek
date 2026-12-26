import Foundation
import MenuBarKit
import XCTest
@testable import BrewPeek

final class MenuCheckTests: XCTestCase {
  func testOnlyLightweightQueriesRunAndLaunchKeepsNormalSecurityAndManualRefresh() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    XCTAssertNil(try f.inventory.checkForMenu(at: output))
    try menu.setEnabled(true)
    let check = try XCTUnwrap(f.inventory.checkForMenu(at: output))
    XCTAssertEqual(check.count, 3)
    XCTAssertEqual(f.workspace.commands, ["update --quiet", "outdated --json=v2"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))

    let launch = try f.inventory.generate(output: output, reusingRecent: true)
    let rows = try XCTUnwrap(launch["formulae"] as? [Record])
    XCTAssertEqual(rows.first { $0["id"] as? String == "formula:alpha" }?["availableVersion"] as? String, "1.0_1")
    XCTAssertEqual(rows.first { $0["id"] as? String == "formula:vendor/tools/alpha" }?["availableVersion"] as? String, "3.0")
    XCTAssertEqual((launch["securityCheck"] as? Record)?["status"] as? String, "checking")
    XCTAssertEqual(f.workspace.commands.filter { $0 == "outdated --json=v2" }.count, 1)
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[]}"#)
    try f.inventory.generate(output: output)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 2)
    XCTAssertEqual(menu.read().count, 0)
  }

  func testDeferredCancelledAndFailedChecksPreserveLastKnownCount() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    try menu.setEnabled(true)
    let first = try XCTUnwrap(f.inventory.checkForMenu(at: output))
    try HomebrewOperationLock.withLock(at: output) {
      XCTAssertThrowsError(try f.inventory.checkForMenu(at: output)) { XCTAssertTrue($0 is HomebrewOperationLock.Failure) }
    }
    XCTAssertNil(try f.inventory.checkForMenu(at: output, canStart: { false }))
    let cancelled = Inventory(brew: f.inventory.brew)
    cancelled.cancel()
    XCTAssertThrowsError(try cancelled.checkForMenu(at: output))
    XCTAssertEqual(f.workspace.commands.count, 2)
    XCTAssertEqual(menu.read(), first)
    try f.workspace.write("fail-outdated", "")
    let failed = try XCTUnwrap(f.inventory.checkForMenu(at: output))
    XCTAssertEqual(failed.checkedAt, first.checkedAt)
    XCTAssertEqual(failed.count, first.count)
    XCTAssertNotNil(failed.failedAt)
    XCTAssertNil(f.inventory.reusableUpdates(failed))
    try menu.setEnabled(false)
    try menu.setEnabled(true)
    XCTAssertNil(menu.read().count)
  }

  func testExternalChangeAndClockSkewDisableReuse() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    try menu.setEnabled(true)
    let check = try XCTUnwrap(f.inventory.checkForMenu(at: output))
    let date = try XCTUnwrap(check.checkedAt)
    XCTAssertNotNil(f.inventory.reusableUpdates(check, now: date))
    XCTAssertNil(f.inventory.reusableUpdates(check, now: date.addingTimeInterval(-1)))
    XCTAssertNil(f.inventory.reusableUpdates(check, now: date.addingTimeInterval(PackageCheck.interval)))
    try FileManager.default.createDirectory(at: f.workspace.url("Cellar/alpha/2"), withIntermediateDirectories: true)
    XCTAssertNil(f.inventory.reusableUpdates(check))
    try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 2)
  }

  func testApplyingAvailabilityPreservesTrustRevisionAndSnapshot() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    try menu.setEnabled(true)
    let first = try f.inventory.generate(output: output)
    _ = try InventoryStore.beginSecurityRecheck(revision: "trust", at: output)
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[]}"#)
    let check = try XCTUnwrap(f.inventory.checkForMenu(at: output))
    let updates = try XCTUnwrap(f.inventory.reusableUpdates(check))
    XCTAssertTrue(try InventoryStore.applyMenuUpdates(updates, to: output))
    let saved = try InventoryStore.load(output)
    XCTAssertEqual(saved["snapshotID"] as? String, first["snapshotID"] as? String)
    XCTAssertEqual(saved["securityRevision"] as? String, "trust")
    XCTAssertNil(saved["securityCheck"])
    XCTAssertEqual((saved["updateCheck"] as? Record)?["lastSuccessAt"] as? String,
      (first["updateCheck"] as? Record)?["lastSuccessAt"] as? String)
    for key in ["formulae", "casks"] {
      XCTAssertTrue(try XCTUnwrap(saved[key] as? [Record]).allSatisfy { $0["availableVersion"] == nil })
    }
  }
}
