import Foundation
import XCTest
@testable import BrewPeek

/// Migrated from SecurityBackgroundChecks, with fresh native state for each scenario.
final class SecurityBackgroundTests: XCTestCase {
  func testUpdateResultCanBeDeliveredBeforeSecurityAndReopenedWithCompletedReport() throws {
    let f = try BackgroundSecurityFixture()
    var result: Record = ["kind": "result"]
    OperationInventory.append(to: &result, inventory: Inventory(brew: f.brew),
      destination: f.workspace.inventory, invalidatingSizes: [], deferSecurity: true)
    let snapshot = try XCTUnwrap(result["snapshot"] as? Record)
    XCTAssertEqual(f.scans, 0)
    XCTAssertEqual((snapshot["updateCheck"] as? Record)?["status"] as? String, "succeeded")
    let reopened = InventoryStore.displaySnapshot(try f.saved())
    XCTAssertEqual((reopened["securityCheck"] as? Record)?["status"] as? String, "checking")
    try f.workspace.write("delayed", "")
    defer { try? f.workspace.write("release", "") }
    f.app.observeSecuritySnapshot(reopened)
    f.app.startSecurityRefresh(reopened, using: Inventory(brew: f.brew))
    try f.wait { f.scans == 1 }
    XCTAssertFalse(f.app.busy)
    XCTAssertNil(f.app.security.latest)
    try f.workspace.write("release", "")
    try f.wait { f.app.security.latest != nil }
    let completed = try f.saved()
    XCTAssertEqual(completed["snapshotID"] as? String, snapshot["snapshotID"] as? String)
    XCTAssertEqual((completed["securityCheck"] as? Record)?["status"] as? String, "succeeded")
    XCTAssertNil(completed["securityRevision"])
  }

  func testIndependentTrustRescanRemainsNonblocking() throws {
    let f = try BackgroundSecurityFixture()
    XCTAssertFalse(f.commands.contains("help vulns")); XCTAssertEqual(f.scans,0)
    XCTAssertEqual((f.snapshot["securityCheck"] as? Record)?["status"] as? String,"checking")
    try f.workspace.write("delayed","")
    // A generous watchdog releases the fixture if start accidentally waits for the scan.
    // This checks ordering rather than imposing a subsecond performance requirement.
    let release = f.workspace.root.appendingPathComponent("release")
    let watchdog = DispatchWorkItem { try? Data().write(to: release) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: watchdog)
    defer { watchdog.cancel() }
    f.start()
    XCTAssertFalse(FileManager.default.fileExists(atPath: release.path), "Start waited for the blocked scan")
    XCTAssertFalse(f.app.busy); XCTAssertEqual(f.app.operation.phase,.idle)
    try f.wait { f.scans == 1 }
    XCTAssertNotNil(f.app.security.inventory)
    try f.workspace.write("release","")
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    XCTAssertEqual(f.app.security.latest?.report["status"] as? String,"succeeded")
    XCTAssertNil(try f.saved()["securityCheck"])
  }

  func testOrdinaryUpdatesRemainAvailableWhenBackgroundSecurityIsUnavailable() throws {
    for (marker, status) in [("unsupported", "unsupported"), ("broken", "failed")] {
      let f = try BackgroundSecurityFixture()
      try f.workspace.write(marker, "")
      try Inventory(brew:f.brew).generate(output:f.workspace.inventory)
      let inventory = try f.saved()
      XCTAssertEqual((inventory["securityCheck"] as? Record)?["status"] as? String, status)
      XCTAssertNil((inventory["securityCheck"] as? Record)?["report"])
      XCTAssertEqual((inventory["updateCheck"] as? Record)?["status"] as? String, "succeeded")
      XCTAssertEqual((inventory["formulae"] as? [Record])?.first?["availableVersion"] as? String, "2")
    }
  }

  func testCancelledScanCannotPublishIntoCurrentSession() throws {
    let f = try BackgroundSecurityFixture()
    f.snapshot["snapshotID"] = UUID().uuidString
    try SecurityFixture.saveSnapshot(f.snapshot,to:f.workspace.inventory)
    try f.workspace.write("cancellable","")
    f.start(); try f.wait { f.scans == 1 }
    let owner = try XCTUnwrap(f.app.security.generation)
    f.app.cancelSecurityRefresh()
    try NativeTestWait.remains { f.app.security.inventory == nil && f.app.security.latest == nil }
    XCTAssertNotEqual(f.app.security.generation,owner)
    XCTAssertNil(f.app.security.inventory); XCTAssertNil(f.app.security.latest)
    XCTAssertNil(try f.saved()["securityCheck"])
  }

  func testMutationStartCancelsOwnedReadOnlyScan() throws {
    let f = try BackgroundSecurityFixture()
    try f.workspace.write("cancellable",""); f.start()
    try f.wait { f.scans == 1 }
    _ = f.app.beginPackagePreparation(requestID:"mutation-test")
    XCTAssertTrue(f.app.beginPackageExecution(record:[:],requestID:"mutation-test"))
    XCTAssertNil(f.app.security.inventory)
    XCTAssertTrue(f.app.operation.isExecuting)
    XCTAssertFalse(f.commands.contains { ["upgrade","install","uninstall"].contains(String($0.split(separator:" ").first ?? "")) })
  }

  func testCompletedResultReplayAndTerminationGateDoNotRestartScan() throws {
    let f = try BackgroundSecurityFixture(); f.start()
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    let completedID = f.app.security.latest?.snapshotID, scans = f.scans
    f.start()
    XCTAssertEqual(f.app.security.latest?.snapshotID,completedID)
    XCTAssertNil(f.app.security.inventory); XCTAssertEqual(f.scans,scans)
    f.app.terminating = true; f.start()
    XCTAssertNil(f.app.security.inventory)
  }

  func testSupportCacheKeysByVersionButNeverReusesFindingsOrTransientFailures() throws {
    let f = try BackgroundSecurityFixture(), cache = FormulaSecurity.SupportCache()
    func check(_ version:String)->Record { FormulaSecurity.check(inventory:Inventory(brew:f.brew),supportCache:cache,brewVersion:version) }
    let help = f.commands.filter { $0 == "help vulns" }.count, scans = f.scans
    for _ in 0..<2 { XCTAssertEqual(check("A")["status"] as? String,"succeeded") }
    XCTAssertEqual(f.commands.filter { $0 == "help vulns" }.count,help+1); XCTAssertEqual(f.scans,scans+2)
    _ = check("B"); XCTAssertEqual(f.commands.filter { $0 == "help vulns" }.count,help+2)
    try f.workspace.write("broken",""); XCTAssertEqual(check("C")["status"] as? String,"failed")
    try f.remove("broken"); XCTAssertEqual(check("C")["status"] as? String,"succeeded")
    try f.workspace.write("unsupported","")
    let unsupportedHelp = f.commands.filter { $0 == "help vulns" }.count
    for _ in 0..<2 { XCTAssertEqual(check("D")["status"] as? String,"unsupported") }
    XCTAssertEqual(f.commands.filter { $0 == "help vulns" }.count,unsupportedHelp+1)
    try f.remove("unsupported"); XCTAssertEqual(check("E")["status"] as? String,"succeeded")
  }

  func testRefreshPublishesUpdatesAndSecurityTogetherAndReloadReusesThem() throws {
    let f = try BackgroundSecurityFixture()
    let previous = try SecurityFixture.check("complete-open", status: 1)
    var saved = f.snapshot
    saved["securityCheck"] = previous
    try SecurityFixture.saveSnapshot(saved, to: f.workspace.inventory)
    let oldID = saved["snapshotID"] as? String
    let file = f.workspace.inventory, inventory = Inventory(brew:f.brew)
    try f.workspace.write("delayed", "")
    let finished = expectation(description: "refresh saved")
    DispatchQueue.global().async {
      defer { finished.fulfill() }
      do { try inventory.generate(output:file) } catch { XCTFail(String(describing:error)) }
    }
    defer { try? f.workspace.write("release", "") }
    try f.wait { f.scans == 1 }
    let during = InventoryStore.displaySnapshot(try f.saved())
    XCTAssertEqual(during["snapshotID"] as? String, oldID)
    XCTAssertEqual(try SecurityFixture.canonical(during["securityCheck"] as! Record), try SecurityFixture.canonical(previous))
    try f.workspace.write("release", "")
    wait(for:[finished], timeout:10)
    let next = InventoryStore.displaySnapshot(try f.saved())
    XCTAssertNotEqual(next["snapshotID"] as? String, oldID)
    XCTAssertEqual((next["formulae"] as? [Record])?.first?["availableVersion"] as? String, "2")
    XCTAssertEqual(((next["securityCheck"] as? Record)?["report"] as? Record)?["findings"] as? [String], [])
    f.app.observeSecuritySnapshot(next)
    f.app.startSecurityRefresh(next, using:Inventory(brew:f.brew))
    XCTAssertNil(f.app.security.generation)
    XCTAssertEqual(f.scans, 1)
  }

  func testExecutionAndRefreshFailuresEndInterruptedCheckingState() throws {
    for kind in ["error","result"] {
      let f = try BackgroundSecurityFixture()
      var cached = f.snapshot
      cached["securityCheck"] = try SecurityFixture.check("complete-open", status: 1)
      try SecurityFixture.saveSnapshot(cached, to: f.workspace.inventory)
      try f.workspace.write("cancellable",""); f.start(); try f.wait { f.scans == 1 }
      let request = "failed-"+kind
      _ = f.app.beginPackagePreparation(requestID:request)
      XCTAssertTrue(f.app.beginPackageExecution(record:[:],requestID:request))
      XCTAssertTrue(f.app.finishPackageOperation(["kind":kind,"message":"fixture error","refreshError":"fixture refresh failed"],requestID:request))
      try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
      let reopened = InventoryStore.displaySnapshot(try f.saved())
      let check = try XCTUnwrap(reopened["securityCheck"] as? Record)
      XCTAssertEqual(check["status"] as? String, "failed")
      XCTAssertNil(check["report"])
      XCTAssertEqual(reopened["snapshotID"] as? String, cached["snapshotID"] as? String)
      XCTAssertNil(f.app.security.inventory); XCTAssertFalse(f.app.busy)
      XCTAssertEqual(f.app.security.latest?.report["error"] as? String,"The inventory could not be refreshed after the package operation. Refresh before checking security again.")
    }
  }

  func testFailureBeforeScannerStartupAlsoEndsChecking() throws {
    let f = try BackgroundSecurityFixture()
    _ = f.app.beginPackagePreparation(requestID:"before-scan")
    XCTAssertTrue(f.app.beginPackageExecution(record:[:],requestID:"before-scan"))
    XCTAssertTrue(f.app.finishPackageOperation(["kind":"error","message":"fixture failure"],requestID:"before-scan"))
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    XCTAssertEqual((try f.saved()["securityCheck"] as? Record)?["status"] as? String, "failed")
  }

  func testReplacementInventoryAvoidsObsoleteInterruptionError() throws {
    let f = try BackgroundSecurityFixture(); f.start()
    _ = f.app.beginPackagePreparation(requestID:"fresh-result")
    XCTAssertTrue(f.app.beginPackageExecution(record:[:],requestID:"fresh-result"))
    var fresh = f.snapshot
    fresh["snapshotID"] = UUID().uuidString; fresh["securityCheck"] = ["scope":"formulae","status":"unsupported"]
    try SecurityFixture.saveSnapshot(fresh,to:f.workspace.inventory)
    f.app.observeSecuritySnapshot(fresh)
    XCTAssertTrue(f.app.finishPackageOperation(["kind":"result","snapshot":fresh],requestID:"fresh-result"))
    try NativeTestWait.remains {
      f.app.security.latest == nil && f.app.security.generation == nil
    }
    let saved = try f.saved()
    XCTAssertEqual(saved["snapshotID"] as? String,fresh["snapshotID"] as? String)
    XCTAssertEqual((saved["securityCheck"] as? Record)?["status"] as? String, "unsupported")
  }

  func testObsoleteDeliveryCannotCancelNewOwnerOrRestartDuringRefresh() throws {
    let f = try BackgroundSecurityFixture(), obsolete = f.snapshot
    f.snapshot["snapshotID"] = UUID().uuidString
    try SecurityFixture.saveSnapshot(f.snapshot,to:f.workspace.inventory)
    f.start(); let owner = f.app.security.generation
    f.app.startSecurityRefresh(obsolete,using:Inventory(brew:f.brew))
    XCTAssertEqual(f.app.security.generation,owner)
    XCTAssertEqual(f.app.security.context?.id,f.snapshot["snapshotID"] as? String)
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    f.app.cancelSecurityRefresh(); f.app.inventoryRefreshState = "refreshing"; f.start()
    XCTAssertNil(f.app.security.inventory)
    f.app.inventoryRefreshState = "idle"
  }
}
