import Foundation
import MenuBarKit
import XCTest
@testable import BrewPeek

final class MenuCheckTests: XCTestCase {
  func testDisplayTimeRejectsOlderOrUnrelatedMenuChecks() {
    let original = "2026-01-01T12:00:00Z"
    let snapshot: Record = ["snapshotID": "current", "updateCheck": ["lastSuccessAt": original]]
    for (id, offset) in [("current", -60.0), ("other", 60.0)] {
      let date = ISO8601DateFormatter().date(from: original)!.addingTimeInterval(offset)
      let stamp = PackageCheck(checkedAt: date, snapshotID: id).displayTime
      let display = InventorySnapshot.display(snapshot, checkTime: stamp)
      XCTAssertEqual((display["updateCheck"] as? Record)?["lastSuccessAt"] as? String, original)
    }
  }

  func testReopenAcrossInventoryAndMetadataDeadlinesDoesNotSlideEitherLifetime() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    try menu.setEnabled(true)
    let first = try XCTUnwrap(f.inventory.checkForMenu(at: output))
    let earlier = Date().addingTimeInterval(-8 * 3600)
    try menu.save(PackageCheck(checkedAt: earlier, count: first.count, versions: first.versions))
    let initial = try f.inventory.generate(output: output, reusingRecent: true)
    let commands = f.workspace.commands
    let again = try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertEqual(again["snapshotID"] as? String, initial["snapshotID"] as? String)
    XCTAssertEqual(f.workspace.commands, commands)
    XCTAssertFalse(InventoryFreshness.canReuse(again, brew: f.inventory.brew), "Opting out keeps the original policy")

    var expired = again
    var state = try XCTUnwrap(again["updateCheck"] as? Record)
    state["collectedAt"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-1000))
    expired["updateCheck"] = state
    try InventoryStore.save(expired, to: output)
    let refreshed = try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertNotEqual(refreshed["snapshotID"] as? String, initial["snapshotID"] as? String)
    XCTAssertEqual((refreshed["securityCheck"] as? Record)?["status"] as? String, "checking")
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 1)
    let retained = menu.read()
    XCTAssertEqual(try XCTUnwrap(retained.checkedAt).timeIntervalSince1970, earlier.timeIntervalSince1970, accuracy: 1)
    XCTAssertEqual(retained.versions?.casks["homebrew/cask/sample"], "2.0,42")
    try menu.save(PackageCheck(checkedAt: earlier.addingTimeInterval(-PackageCheck.interval), count: retained.count,
      versions: retained.versions, snapshotID: retained.snapshotID))
    try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 2)
  }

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
    let now = Date()
    try menu.save(PackageCheck(checkedAt: now.addingTimeInterval(-3600), count: check.count))
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[]}"#)
    try f.inventory.generate(output: output)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 2)
    XCTAssertEqual(menu.read().count, 0)
    XCTAssertGreaterThanOrEqual(menu.read().nextCheck(now: Date()), now.addingTimeInterval(PackageCheck.interval - 1))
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
    try JSONEncoder().encode(first).write(to: f.workspace.url("menu-updates.json"))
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
    let first = try f.inventory.generate(output: output)
    let commands = f.workspace.commands
    try InventoryStore.markSecurityFailed(snapshotID: try XCTUnwrap(first["snapshotID"] as? String), at: output)
    try menu.setEnabled(true)
    XCTAssertNil(try f.inventory.checkForMenu(at: output, windowIsActive: { true }))
    XCTAssertEqual(menu.read().count, 3)
    XCTAssertEqual(f.workspace.commands, commands)
    _ = try InventoryStore.beginSecurityRecheck(revision: "trust", at: output)
    let before = try Data(contentsOf: output)
    XCTAssertNil(try f.inventory.checkForMenu(at: output, windowIsActive: { true }), "Identical availability needs no UI reload")
    XCTAssertEqual(try Data(contentsOf: output), before)
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[]}"#)
    let check = try XCTUnwrap(f.inventory.checkForMenu(at: output, windowIsActive: { true }))
    XCTAssertEqual(check.count, 0)
    XCTAssertEqual(check.snapshotID, first["snapshotID"] as? String)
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

  func testOperationChangesTheCountWithoutMovingTheMenuCheckOrRetryDeadline() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    try menu.setEnabled(true)
    let first = try f.inventory.generate(output: output)
    var saved = first
    saved["updateCheck"] = ["status": "succeeded",
      "lastSuccessAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-7 * 3600))]
    try InventoryStore.save(saved, to: output)
    _ = try f.inventory.checkForMenu(at: output)
    let checked = try XCTUnwrap(menu.read().checkedAt)
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[]}"#)
    var result: Record = [:]
    OperationInventory.append(to: &result, inventory: f.inventory, destination: output, invalidatingSizes: [])
    XCTAssertEqual(menu.read().count, 0)
    XCTAssertEqual(menu.read().checkedAt, checked)
    let display = try XCTUnwrap(result["snapshot"] as? Record)
    XCTAssertEqual((display["updateCheck"] as? Record)?["lastSuccessAt"] as? String,
      ISO8601DateFormatter().string(from: checked))

    menu.markFailed()
    let retry = try XCTUnwrap(menu.read().failedAt)
    OperationInventory.append(to: &result, inventory: f.inventory, destination: output, invalidatingSizes: [])
    XCTAssertEqual(menu.read().failedAt, retry)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 2)
  }

  func testVisibleCheckUsesUnverifiableResultsOnlyWithinTheCurrentOperation() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    try menu.setEnabled(true)
    let fm = FileManager.default
    try fm.createDirectory(at: f.workspace.url("Cellar"), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: f.workspace.url("Cellar/alias"), withDestinationURL: f.workspace.url("missing"))
    XCTAssertNil(InventoryFreshness.fingerprint(brew: f.inventory.brew))

    let check = try XCTUnwrap(f.inventory.checkForMenu(at: output, windowIsActive: {
      XCTAssertEqual(f.workspace.commands.last, "outdated --json=v2")
      return true
    }))
    let snapshot = try InventoryStore.load(output)
    XCTAssertNotNil(check.snapshotID)
    XCTAssertEqual(snapshot["snapshotID"] as? String, check.snapshotID)
    XCTAssertEqual(check.count, 3)
    XCTAssertNil(snapshot["installationFingerprint"])
    XCTAssertNil(f.inventory.reusableUpdates(menu.read()))
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" || $0 == "outdated --json=v2" },
      ["update --quiet", "outdated --json=v2"])

    try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 2)
  }

  func testChangedInstallationWaitsForTheWindowToReconcilePackageIdentities() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let menu = MenuBar(directory: f.workspace.root)
    try menu.setEnabled(true)
    let initial = try f.inventory.generate(output: output)
    let before = f.workspace.commands.count
    try FileManager.default.createDirectory(at: f.workspace.url("Cellar/alpha/2"), withIntermediateDirectories: true)
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[]}"#)
    let check = try XCTUnwrap(f.inventory.checkForMenu(at: output, windowIsActive: { false }))
    XCTAssertNil(check.snapshotID)
    XCTAssertEqual(check.count, 0)
    XCTAssertEqual(f.workspace.commands.dropFirst(before), ["update --quiet", "outdated --json=v2"])
    XCTAssertEqual(try InventoryStore.load(output)["snapshotID"] as? String, initial["snapshotID"] as? String)

    let fresh = try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertNotEqual(fresh["snapshotID"] as? String, initial["snapshotID"] as? String)
    XCTAssertEqual(menu.read().snapshotID, fresh["snapshotID"] as? String)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "outdated --json=v2" }.count, 2)
  }
}
