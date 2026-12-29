import Foundation
import XCTest
@testable import BrewPeek

final class SecurityBackgroundTests: XCTestCase {
  @MainActor func testLatePageDeliveryWaitsForTheMenuCheckBeforeScanning() throws {
    let f = try BackgroundSecurityFixture()
    let check = Inventory(brew: f.brew)
    XCTAssertTrue(f.app.menuChecks.begin(check))
    f.start()
    XCTAssertNil(f.app.security.inventory)
    XCTAssertEqual(f.app.availability.refreshState, .refreshing)
    XCTAssertFalse(f.app.menuChecks.finish(Inventory(brew: f.brew), outcome: .reload))
    XCTAssertTrue(f.app.menuChecks.finish(check, outcome: .unchanged(nil)))
    f.app.finishMenuCheck(.unchanged(nil))
    XCTAssertEqual(f.app.availability.refreshState, .idle)
    try f.wait { f.app.security.latest != nil }
    XCTAssertEqual(f.scans, 1)
  }

  func testPackageResultsAreDeliveredBeforeSecurityAndReopenWithCompletedReport() throws {
    let f = try BackgroundSecurityFixture()
    var result: Record = ["kind": "result", "operation": "uninstall"]
    f.app.refreshInventoryAfterOperation(requestID: "fixture", to: &result,
      inventory: Inventory(brew: f.brew), destination: f.workspace.inventory,
      invalidatingSizes: [], installedInfo: nil)
    let snapshot = try XCTUnwrap(result["snapshot"] as? Record)
    XCTAssertEqual(f.scans, 0)
    XCTAssertEqual((snapshot["updateCheck"] as? Record)?["status"] as? String, "succeeded")
    let reopened = InventorySnapshot.display(try f.saved())
    XCTAssertEqual((reopened["securityCheck"] as? Record)?["status"] as? String, "checking")
    f.snapshot = reopened
    f.start()
    try f.wait { f.app.security.latest != nil }
    XCTAssertEqual(f.scans, 1)
    let completed = try f.saved()
    XCTAssertEqual(completed["snapshotID"] as? String, snapshot["snapshotID"] as? String)
    XCTAssertEqual((completed["securityCheck"] as? Record)?["status"] as? String, "succeeded")
    XCTAssertNil(completed["securityRevision"])
  }

  func testOrdinaryUpdatesRemainAvailableWhenBackgroundSecurityIsUnavailable() throws {
    for (marker, status) in [("unsupported", "unsupported"), ("broken", "failed")] {
      let f = try BackgroundSecurityFixture()
      try f.workspace.write(marker, "")
      try Inventory(brew:f.brew).generate(output:f.workspace.inventory)
      f.snapshot = InventorySnapshot.display(try f.saved())
      f.start()
      try f.wait { f.app.security.latest != nil }
      let inventory = try f.saved()
      XCTAssertEqual((inventory["securityCheck"] as? Record)?["status"] as? String, status)
      XCTAssertNil((inventory["securityCheck"] as? Record)?["report"])
      XCTAssertEqual((inventory["updateCheck"] as? Record)?["status"] as? String, "succeeded")
      XCTAssertEqual((inventory["formulae"] as? [Record])?.first?["availableVersion"] as? String, "2")
    }
  }

  func testTerminationCancelsScanAndKeepsPendingSnapshotForNextLaunch() throws {
    let f = try BackgroundSecurityFixture()
    f.snapshot["securityRevision"] = f.snapshot["snapshotID"]
    try SecurityFixture.saveSnapshot(f.snapshot, to: f.workspace.inventory)
    let original = try Data(contentsOf: f.workspace.inventory)
    try f.workspace.write("cancellable", "")
    f.start()
    try f.wait { f.scans == 1 }
    let scan = try XCTUnwrap(f.app.security.inventory)
    f.app.applicationWillTerminate(Notification(name: Notification.Name("fixture")))
    XCTAssertTrue(scan.isCancelled)
    f.start()
    try NativeTestWait.remains { f.app.security.inventory == nil && f.app.security.latest == nil }
    XCTAssertEqual(f.scans, 1)
    XCTAssertEqual(try Data(contentsOf: f.workspace.inventory), original)
  }

  func testMutationStartCancelsOwnedReadOnlyScan() throws {
    let f = try BackgroundSecurityFixture()
    try f.workspace.write("stubborn", "")
    f.start()
    try f.wait { f.scanPID != nil }
    let child = try XCTUnwrap(f.scanPID)
    let scan = try XCTUnwrap(f.app.security.inventory)
    _ = f.app.operation.beginPreparation(requestID:"mutation-test")
    let stopped = expectation(description: "Mutation worker can proceed after scanner exit")
    DispatchQueue.global().async {
      let allowed = f.app.authorizeMutation {
        let started = f.app.beginPackageExecution(record: [:], requestID: "mutation-test")
        XCTAssertNil(f.app.security.inventory)
        XCTAssertTrue(f.app.operation.isExecuting)
        XCTAssertTrue(scan.isCancelled)
        XCTAssertEqual(kill(child, 0), 0, "UI must return while the command still ignores TERM")
        return started
      }
      XCTAssertTrue(allowed)
      XCTAssertEqual(kill(child, 0), -1)
      stopped.fulfill()
    }
    wait(for: [stopped], timeout: 3)
    XCTAssertNil(f.app.security.latest)
  }

  func testCompletedResultReplayDoesNotRestartScan() throws {
    let f = try BackgroundSecurityFixture(); f.start()
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    XCTAssertNil(try f.saved()["securityCheck"], "A snapshot without a matching revision only replays the result in memory")
    let completedID = f.app.security.latest?.snapshotID, scans = f.scans
    f.start()
    XCTAssertEqual(f.app.security.latest?.snapshotID,completedID)
    XCTAssertNil(f.app.security.inventory); XCTAssertEqual(f.scans,scans)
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

  func testRefreshPublishesUpdatesWithoutBlockingOnSecurityAndReusesSavedResult() throws {
    let f = try BackgroundSecurityFixture()
    let oldID = f.snapshot["snapshotID"] as? String
    try f.workspace.write("delayed", "")
    // Release a blocked scan even if collection or scan startup regresses to synchronous execution.
    let release = f.workspace.root.appendingPathComponent("release")
    let watchdog = DispatchWorkItem { try? Data().write(to: release) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: watchdog)
    defer { watchdog.cancel(); try? f.workspace.write("release", "") }
    let generated = expectation(description: "Inventory saved before scan")
    let inventory = Inventory(brew: f.brew)
    let file = f.workspace.inventory
    DispatchQueue.global().async {
      defer { generated.fulfill() }
      do { try inventory.generate(output: file) } catch { XCTFail(String(describing: error)) }
    }
    wait(for: [generated], timeout: 10)
    f.snapshot = InventorySnapshot.display(try f.saved())
    XCTAssertNotEqual(f.snapshot["snapshotID"] as? String, oldID)
    XCTAssertEqual((f.snapshot["formulae"] as? [Record])?.first?["availableVersion"] as? String, "2")
    XCTAssertEqual((f.snapshot["securityCheck"] as? Record)?["status"] as? String, "checking")
    XCTAssertNil(f.snapshot["securityRevision"])
    XCTAssertFalse(f.commands.contains("help vulns"))
    XCTAssertEqual(f.scans, 0)
    f.start()
    XCTAssertFalse(FileManager.default.fileExists(atPath: release.path), "Start waited for the blocked scan")
    try f.wait { f.scans == 1 }
    XCTAssertFalse(f.app.availability.busy)
    XCTAssertEqual(f.app.operation.phase, .idle)
    XCTAssertNotNil(f.app.security.inventory)
    try f.workspace.write("release", "")
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    XCTAssertEqual(f.app.security.latest?.report["status"] as? String, "succeeded")
    let saved = try f.saved()
    XCTAssertEqual((saved["securityCheck"] as? Record)?["status"] as? String, "succeeded")
    XCTAssertNil(saved["securityRevision"])
    f.app.security.reset()
    f.snapshot = InventorySnapshot.display(saved)
    f.start()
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
      _ = f.app.operation.beginPreparation(requestID:request)
      XCTAssertTrue(f.app.beginPackageExecution(record:[:],requestID:request))
      XCTAssertTrue(f.app.finishPackageOperation(["kind":kind,"message":"fixture error","refreshError":"fixture refresh failed"],requestID:request))
      try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
      let reopened = InventorySnapshot.display(try f.saved())
      let check = try XCTUnwrap(reopened["securityCheck"] as? Record)
      XCTAssertEqual(check["status"] as? String, "failed")
      XCTAssertNil(check["report"])
      XCTAssertEqual(reopened["snapshotID"] as? String, cached["snapshotID"] as? String)
      XCTAssertNil(f.app.security.inventory); XCTAssertFalse(f.app.availability.busy)
      XCTAssertEqual(f.app.security.latest?.report["error"] as? String,"The inventory could not be refreshed after the package operation. Refresh before checking security again.")
    }
  }

  func testFailureBeforeScannerStartupAlsoEndsChecking() throws {
    let f = try BackgroundSecurityFixture()
    _ = f.app.operation.beginPreparation(requestID:"before-scan")
    XCTAssertTrue(f.app.beginPackageExecution(record:[:],requestID:"before-scan"))
    XCTAssertTrue(f.app.finishPackageOperation(["kind":"error","message":"fixture failure"],requestID:"before-scan"))
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    XCTAssertEqual((try f.saved()["securityCheck"] as? Record)?["status"] as? String, "failed")
  }

  func testReplacementInventoryAvoidsObsoleteInterruptionError() throws {
    let f = try BackgroundSecurityFixture(); f.start()
    _ = f.app.operation.beginPreparation(requestID:"fresh-result")
    XCTAssertTrue(f.app.beginPackageExecution(record:[:],requestID:"fresh-result"))
    var fresh = f.snapshot
    fresh["snapshotID"] = UUID().uuidString; fresh["securityCheck"] = ["scope":"formulae","status":"unsupported"]
    try SecurityFixture.saveSnapshot(fresh,to:f.workspace.inventory)
    f.app.security.observe(fresh)
    XCTAssertTrue(f.app.finishPackageOperation(["kind":"result","snapshot":fresh],requestID:"fresh-result"))
    try NativeTestWait.remains {
      f.app.security.latest == nil && f.app.security.generation == nil
    }
    let saved = try f.saved()
    XCTAssertEqual(saved["snapshotID"] as? String,fresh["snapshotID"] as? String)
    XCTAssertEqual((saved["securityCheck"] as? Record)?["status"] as? String, "unsupported")
  }

  func testAppUpdateWaitsForScanExitAndResumesOnCancellationOrFailure() throws {
    for action in [AppInstallOfferAction.keep, .discard] {
      let f = try BackgroundSecurityFixture()
      f.snapshot["securityRevision"] = f.snapshot["snapshotID"]
      try SecurityFixture.saveSnapshot(f.snapshot, to: f.workspace.inventory)
      try f.workspace.write("stubborn", "")
      f.start()
      try f.wait { f.scanPID != nil }
      let child = try XCTUnwrap(f.scanPID)
      XCTAssertFalse(f.app.availability.homebrewBlocksAppUpdate)
      let previous = try XCTUnwrap(f.app.security.generation)
      let scan = try XCTUnwrap(f.app.security.inventory)
      var started = false
      f.app.prepareForAppUpdate {
        XCTAssertEqual(kill(child, 0), -1, "The scan process must exit before app installation")
        started = true
      }
      XCTAssertTrue(f.app.availability.busy)
      XCTAssertTrue(scan.isCancelled)
      XCTAssertFalse(started)
      f.start()
      XCTAssertNil(f.app.security.inventory)
      try f.wait { started }
      try f.remove("stubborn")
      f.app.finishAppUpdate(offerAction: action)
      XCTAssertFalse(f.app.security.complete(["status": "failed"], owner: previous))
      try f.wait { f.app.security.latest != nil }
      XCTAssertEqual(f.scans, 2)
      XCTAssertEqual((try f.saved()["securityCheck"] as? Record)?["status"] as? String, "succeeded")
    }
  }

  func testFailedRefreshResumesInterruptedTrustScanAndRejectsOldOwner() throws {
    let f = try BackgroundSecurityFixture()
    let revision = UUID().uuidString
    let id = try InventoryStore.beginSecurityRecheck(revision: revision, at: f.workspace.inventory)
    let displayed = f.app.security.invalidateForTrustChange(revision: revision)
    try f.workspace.write("cancellable", "")
    f.app.refreshSecurityAfterTrustChange(displayed, storedID: id, revision: revision, brew: f.brew)
    try f.wait { f.scans == 1 }
    let old = try XCTUnwrap(f.app.security.generation)
    f.app.security.pause()
    var finish: InventoryRefreshCoordinator.Completion?
    f.app.inventoryRefresh.refresh(collect: { finish = $0 }) { _ in f.app.finishSecurityForRefresh(succeeded: false) }
    try f.remove("cancellable")
    try XCTUnwrap(finish)(.failure(InventoryError(message: "Fixture")))
    XCTAssertFalse(f.app.security.complete(["status":"failed"], owner: old))
    try f.wait { f.app.security.latest != nil }
    XCTAssertEqual(f.scans, 2)
    XCTAssertEqual((try f.saved()["securityCheck"] as? Record)?["status"] as? String, "succeeded")
    XCTAssertNil(try f.saved()["securityRevision"])
    f.app.security.pause()
    f.app.finishSecurityForRefresh(succeeded: false)
    XCTAssertNil(f.app.security.inventory, "A completed scan needs no retry")
  }

  func testFailedSecondRefreshResumesBeforeFirstWebCallback() throws {
    let f = try BackgroundSecurityFixture()
    var first = f.snapshot
    first["snapshotID"] = UUID().uuidString
    first["securityRevision"] = first["snapshotID"]
    try SecurityFixture.saveSnapshot(first, to: f.workspace.inventory)
    let displayed = InventorySnapshot.display(first)
    f.app.security.observe(displayed, brew: f.brew)
    f.app.security.pause()
    XCTAssertEqual(f.scans, 0)
    f.app.inventoryRefresh.refresh(collect: { _ in throw InventoryError(message: "Fixture") }) { _ in
      f.app.finishSecurityForRefresh(succeeded: false)
    }
    f.app.startSecurityRefresh(displayed)
    try f.wait { f.app.security.latest != nil }
    XCTAssertEqual(f.scans, 1)
    XCTAssertEqual((try f.saved()["securityCheck"] as? Record)?["status"] as? String, "succeeded")
  }

  func testObsoleteDeliveryCannotCancelNewOwnerOrRestartDuringRefresh() throws {
    let f = try BackgroundSecurityFixture(), obsolete = f.snapshot
    f.snapshot["snapshotID"] = UUID().uuidString
    try SecurityFixture.saveSnapshot(f.snapshot,to:f.workspace.inventory)
    f.start(); let owner = f.app.security.generation
    f.app.startSecurityRefresh(obsolete)
    XCTAssertEqual(f.app.security.generation,owner)
    XCTAssertEqual(f.app.security.context?.id,f.snapshot["snapshotID"] as? String)
    try f.wait { f.app.security.latest != nil && f.app.security.generation == nil }
    f.app.security.reset()
    f.snapshot["securityRevision"] = f.snapshot["snapshotID"]
    try SecurityFixture.saveSnapshot(f.snapshot, to: f.workspace.inventory)
    var finish: InventoryRefreshCoordinator.Completion?
    f.app.inventoryRefresh.refresh(collect: { finish = $0 }) { _ in f.app.finishSecurityForRefresh(succeeded: false) }
    f.start()
    XCTAssertNil(f.app.security.inventory)
    try XCTUnwrap(finish)(.failure(InventoryError(message: "Fixture")))
    try f.wait { f.app.security.latest != nil }
    XCTAssertEqual(f.scans, 2, "Resume a cached pending scan deferred during startup")
    XCTAssertEqual((try f.saved()["securityCheck"] as? Record)?["status"] as? String, "succeeded")
  }
}
