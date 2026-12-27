import XCTest
@testable import BrewPeek

/// Capture WebKit messages and deliver them in controlled order. No Homebrew commands run.
@MainActor final class OperationLifecycleTests: XCTestCase {
  private func screen(output: URL? = nil) throws -> (DesktopApp, WebTestPage) {
    let app = DesktopApp(output: output)
    let page = try WebTestPage()
    app.web = page.web
    app.pageReady = true
    try page.run("""
      const pkg = {id:'formula:a',type:'formula',name:'a',version:'1',availableVersion:'2',direct:true};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      setRefreshState('idle'); return true;
      """)
    return (app, page)
  }

  private func replay(_ app: DesktopApp, checking check: String) throws -> WebTestPage {
    let (_, restored) = try screen()
    let events = app.webRecovery.replayEvents(plan: nil, requestID: nil)
    try restored.run("restoreUpdateState(events);" + check, arguments: ["events": events])
    return restored
  }

  private let canDiscardTask = """
    $('confirm').open && !$('start').hidden && !$('start').disabled && $('start').textContent === 'Discard task'
    """

  private func cleanupScreen() throws -> (DesktopApp, WebTestPage, RemovalTask) {
    let directory = try makeWebTestDirectory()
    let (app, page) = try screen(output: directory.appendingPathComponent("inventory.json"))
    let pkg = UpgradePackage(name: "demo", fullName: "demo", type: "formula", current: ["1"],
      next: "", receipt: "fixture", apps: [], reason: "Selected")
    let task = RemovalTask(PackageRemovalPlan(package: pkg))
    app.sendUpdate(["kind":"result", "operation":"uninstall", "verified":true,
      "recoveryID":task.id, "pendingCleanup":true, "packages":[]])
    return (app, page, task)
  }

  func testExecutionFailureRemainsAResultAfterWebRecovery() throws {
    let (app, page) = try screen()
    try page.run("document.querySelector('[data-update]').click(); return true;")
    let request = try page.nextMessage("prepare")
    let id = try XCTUnwrap(request["requestID"] as? String)
    app.webRecovery.updateKeys = ["formula:a"]
    _ = app.operation.beginPreparation(requestID: id, operation: "update")
    XCTAssertTrue(app.beginPackageExecution(record: ["packages":[["id":"formula:a","name":"a"]]], requestID: id))
    XCTAssertTrue(app.finishPackageOperation(["kind":"error","message":"Execution failed"], requestID: id))
    let check = """
      assert(!$('confirm').open && !$('refresh').disabled, 'No preparation prompt');
      assert($('operation').textContent.includes('Execution failed') && !$('operation').querySelector('button'),
        'The failure is visible without Retry');
      return true;
      """
    try page.run(check)
    let restored = try replay(app, checking: check)
    XCTAssertTrue(restored.messages.values.isEmpty)
  }

  func testMissingCleanupCannotBeRetriedAfterWebRecovery() throws {
    let (app, page, _) = try cleanupScreen()
    try page.run("$('retry-cleanup').click(); return true;")
    let review = try page.nextMessage("prepareCleanup")
    let id = try XCTUnwrap(review["requestID"] as? String)
    app.sendUpdate(["kind":"checking", "operation":"cleanup", "requestID":id])
    app.sendUpdate(["kind":"error", "requestID":id, "message":"Task changed"])
    app.sendUpdate(["kind":"recoveryEmpty"])
    try page.run("""
      assert($('retry-plan').hidden && !$('retry-cleanup'), 'Missing task retired');
      return true;
      """)
    let restored = try WebTestPage()
    let events = app.webRecovery.replayEvents(plan: nil, requestID: nil)
    try restored.run("""
      restoreUpdateState(events);
      assert($('confirm').open && $('confirm-error').textContent.includes('Task changed'), 'Keep the error');
      assert(!$('retry-cleanup') && $('retry-plan').hidden, 'Missing task stays retired');
      return true;
      """, arguments: ["events": events])
  }

  func testLateCancelReleasesThePageEvenAfterCleanupRecovery() throws {
    for cancelLast in [false, true] {
      let (app, page, task) = try cleanupScreen()
      try page.run("$('retry-cleanup').click(); return true;")
      let id = try XCTUnwrap(try page.nextMessage("prepareCleanup")["requestID"] as? String)
      _ = app.operation.beginPreparation(requestID: id, rechecking: true, operation: "cleanup")
      try page.run("$('cancel').click(); return true;")
      let cancel = try page.nextMessage("cancel")
      XCTAssertTrue(app.finishPackageOperation(["kind":"error", "message":"Check failed"], requestID: id))
      app.handleUpdate(["action":"cancel", "requestID":"older"])
      XCTAssertEqual(app.webRecovery.pendingEvent?["requestID"] as? String, id)
      app.sendUpdate(["kind":"recoveryChecking"])
      if !cancelLast { app.handleUpdate(cancel) }
      app.sendUpdate(["kind":"result", "operation":"uninstall", "recovered":true,
        "recoveryID":task.id, "pendingCleanup":true, "verified":true, "packages":[]])
      if cancelLast { app.handleUpdate(cancel) }
      try page.run("""
        assert(!currentRequest.id && !updateBusy() && !$('refresh').disabled, 'Cancellation acknowledged');
        assert(!$('retry-cleanup').disabled && !$('confirm').open, 'Recovered task available');
        return true;
        """)
    }
  }

  func testUninstallFailureFollowsOnlyTheSavedRemoval() throws {
    let (app, page) = try screen()
    try page.run("checkChanges(['formula:a'], bulk, 'uninstall'); return true;")
    let id = try XCTUnwrap(try page.nextMessage("prepareUninstall")["requestID"] as? String)
    _ = app.operation.beginPreparation(requestID: id, rechecking: true, operation: "uninstall")
    XCTAssertTrue(app.beginPackageExecution(record: [
      "operation":"uninstall", "packages":[["id":"formula:a", "name":"a"]]], requestID: id))
    app.deliverPackageError(InventoryError(message: "Launch failed"), requestID: id,
      recoverRemoval: false, savedTaskID: "saved")
    try page.wait { !app.operation.hasRequest }
    try page.run("assert(!$('retry-cleanup') && !$('discard-cleanup'), 'No unverified actions'); return true;")
    app.sendUpdate(["kind":"recoveryChecking"])
    var recovered: Record = ["kind":"result", "operation":"uninstall", "recovered":true,
      "removalTaskID":"saved", "recoveryID":"saved", "verified":true, "pendingCleanup":false,
      "packages":[["id":"formula:a", "name":"a", "actualVersion":"1",
        "outcome":"attention", "message":"Still installed."]]]
    app.sendUpdate(recovered)
    XCTAssertEqual(app.webRecovery.lastResult?["executionError"] as? String, "Launch failed")
    try page.run("""
      assert($('operation').innerText.includes('Launch failed') && $('operation').innerText.includes('Still installed.'),
        'Recovery shows both the uninstall failure and current registration');
      assert(!$('retry-cleanup') && $('discard-cleanup'), 'Root still installed');
      return true;
      """)
    recovered.removeValue(forKey: "recoveryID")
    recovered["packages"] = [["id":"formula:a", "name":"a", "actualVersion":"Not installed",
      "outcome":"uninstalled", "message":"Uninstalled"]]
    app.sendUpdate(recovered)
    XCTAssertEqual(app.webRecovery.lastResult?["executionError"] as? String, "Launch failed")
    XCTAssertNil(app.webRecovery.cleanupID)
  }

  func testCleanupFailureStaysWithItsSavedTaskAcrossRecovery() throws {
    let (app, page, task) = try cleanupScreen()
    try page.run("$('retry-cleanup').click(); return true;")
    let request = try page.nextMessage("prepareCleanup")
    let id = try XCTUnwrap(request["requestID"] as? String)
    _ = app.operation.beginPreparation(requestID: id, operation: "cleanup")
    XCTAssertTrue(app.beginPackageExecution(record: ["operation":"cleanup","packages":[]], requestID: id))
    XCTAssertTrue(app.finishPackageOperation(["kind":"error","message":"Execution failed"], requestID: id))
    try page.run("""
      receiveUpdate({kind:'recoveryChecking'});
      receiveUpdate({kind:'recoveryError',message:'Store busy'});
      $('notice-ok').click();
      assert(!$('retry-cleanup').disabled, 'Inspection failure keeps the saved task available');
      return true;
      """)
    var recovered: Record = ["kind":"result", "operation":"uninstall", "recovered":true,
      "recoveryID":task.id, "pendingCleanup":true, "verified":true,
      "packages":[["id":"formula:dep", "name":"dep", "actualVersion":"1",
        "outcome":"attention", "message":"Still installed."]]]
    app.sendUpdate(["kind":"recoveryChecking"])
    app.sendUpdate(recovered)
    let check = """
      assert($('operation').innerText.includes('Execution failed'), 'Keep the original error visible');
      assert($('operation').innerText.includes('Still installed.') && $('result-log'), 'Keep the fresh results');
      return true;
      """
    try page.run(check)
    let restored = try replay(app, checking: check)
    try restored.run("$('retry-cleanup').click(); return true;")
    XCTAssertEqual(try restored.nextMessage("prepareCleanup")["recoveryID"] as? String, task.id)
    recovered["recoveryID"] = "other"
    app.sendUpdate(recovered)
    XCTAssertNil(app.webRecovery.lastResult?["executionError"])
    try page.run("assert(!$('operation').textContent.includes('Execution failed'), 'Different task'); return true;")
  }

  func testChangedCleanupRequiresReviewFromTheNewResult() throws {
    let (_, page) = try screen()
    try page.run("""
      const result = {kind:'result',operation:'uninstall',verified:true,pendingCleanup:true,packages:[]};
      receiveUpdate({...result,recoveryID:'a'});
      $('retry-cleanup').click();
      receiveUpdate({kind:'error',requestID:currentRequest.id,message:'Saved task changed'});
      receiveUpdate({kind:'recoveryChecking'});
      receiveUpdate({...result,recovered:true,recoveryID:'b'});
      assert($('retry-plan').hidden && $('confirm').open,'Old prompt cannot retry the new task');
      $('cancel').click();
      $('retry-cleanup').click();
      return true;
      """)
    try page.wait { page.messages.values.count == 3 }
    let reviews = page.messages.values.filter { $0["action"] as? String == "prepareCleanup" }
    XCTAssertEqual(reviews.compactMap { $0["recoveryID"] as? String }, ["a", "b"])
  }

  func testRefreshWinningBeforePreparationAcknowledgesEvenACancelledRequest() throws {
    let (app, page) = try screen()
    try page.run("checkChanges(['formula:a']); return true;")
    try page.wait { page.messages.values.count == 1 }
    var finish: InventoryRefreshCoordinator.Completion?
    app.inventoryRefresh.refresh(collect: { finish = $0 }) { _ in app.sendRefreshState() }
    app.sendRefreshState()
    try page.run("$('cancel').click(); assert(updateMode==='cancelling','Awaiting response'); return true;")
    try page.wait { page.messages.values.count == 2 }
    for message in page.messages.values { app.handleUpdate(message) }
    try XCTUnwrap(finish)(.failure(InventoryError(message: "Fixture")))
    XCTAssertFalse(app.operation.hasRequest)
    try page.run("""
      assert(!currentRequest.id && !updateBusy() && !$('confirm').open,'Rejected request released');
      assert(!$('refresh').disabled && $('update-all').disabled,'Refresh available after failure');
      return true;
      """)
  }

  func testClosingResultsDoesNotReleaseACancellingRequest() throws {
    let (app, page) = try screen()
    app.sendUpdate(["kind":"result", "verified":true, "packages":[]])
    try page.run("checkChanges(['formula:a']); return true;")
    let request = try page.nextMessage("prepare")
    let id = try XCTUnwrap(request["requestID"] as? String)
    _ = app.operation.beginPreparation(requestID: id)
    try page.run("""
      const id = currentRequest.id;
      $('cancel').click();
      $('dismiss').click();
      $('update-all').click();
      assert(!previousResult && currentRequest.id===id && updateMode==='cancelling','Still waiting for cancellation');
      return true;
      """)
    app.handleUpdate(try page.nextMessage("cancel"))
    app.handleUpdate(try page.nextMessage("dismissResults"))
    XCTAssertEqual(page.messages.values.count, 3, "Cancelling still blocks Update all")
    XCTAssertNil(app.webRecovery.lastResult)
    XCTAssertFalse(app.operation.finishPreparation(id))
    try page.run("assert(!$('update-all').disabled,'Ready after acknowledgement'); return true;")
  }

  func testClosingResultsWhileDiscardIsPendingPreservesTheConfirmation() throws {
    let (app, page, _) = try cleanupScreen()
    try page.run("$('discard-cleanup').click(); $('dismiss').click(); return true;")
    app.handleUpdate(try page.nextMessage("prepareDiscardCleanup"))
    app.handleUpdate(try page.nextMessage("dismissResults"))
    XCTAssertNil(app.webRecovery.lastResult)
    XCTAssertTrue(app.operation.hasPlan)
    try page.run("""
      assert(!$('dismiss') && \(canDiscardTask),'Discard confirmation survived');
      $('cancel').click(); return true;
      """)
    app.handleUpdate(try page.nextMessage("cancel"))
    XCTAssertFalse(app.operation.hasRequest)
  }

  func testDiscardConfirmationBlocksRefreshAndOnlyClearsTheReviewedTask() throws {
    let (app, page, task) = try cleanupScreen()
    try RemovalTaskStore.save(task, at: app.output)
    let refresh = NSMenuItem(title: "Refresh", action: #selector(DesktopApp.refresh), keyEquivalent: "r")
    try page.run("$('discard-cleanup').click(); return true;")
    let preview = try page.nextMessage("prepareDiscardCleanup")
    app.auxiliaryBusy = true
    app.handleUpdate(preview)
    app.auxiliaryBusy = false
    try page.run("assert(!updateBusy() && !$('confirm').open, 'Refresh won the race'); $('discard-cleanup').click(); return true;")
    app.handleUpdate(try page.nextMessage("prepareDiscardCleanup"))
    XCTAssertFalse(app.validateMenuItem(refresh))
    try page.run("""
      assert(\(canDiscardTask),'Native confirmation');
      $('start').click(); return true;
      """)
    var stale = try page.nextMessage("discardCleanup")
    stale["token"] = "obsolete"
    app.handleUpdate(stale)
    XCTAssertTrue(app.operation.hasPlan)
    XCTAssertEqual(try RemovalTaskStore.load(at: app.output)?.id, task.id)
    try page.run("""
      assert(\(canDiscardTask),'Rejected approval restores the plan');
      $('start').click(); return true;
      """)
    let retry = try page.nextMessage("discardCleanup")
    XCTAssertNotEqual(retry["requestID"] as? String, stale["requestID"] as? String)
    app.handleUpdate(stale)
    app.handleUpdate(retry)
    try page.wait { !app.operation.hasRequest }
    XCTAssertNil(try RemovalTaskStore.load(at: app.output))
    XCTAssertTrue(app.validateMenuItem(refresh))
    try page.run("assert(!$('confirm').open && !$('refresh').disabled && !$('discard-cleanup'),'Review ended'); return true;")
  }

  func testDiscardRetrySurvivesClosingTheCardAndRequiresNewConsent() throws {
    let (app, page, task) = try cleanupScreen()
    try page.run("$('discard-cleanup').click(); $('dismiss').click(); return true;")
    app.handleUpdate(try page.nextMessage("prepareDiscardCleanup"))
    app.handleUpdate(try page.nextMessage("dismissResults"))
    try page.run("$('start').click(); return true;")
    // The task is unavailable when the first discard reaches the store.
    let first = try page.nextMessage("discardCleanup")
    app.handleUpdate(first)
    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateCancel)
    try page.wait { app.webRecovery.pendingEvent?["kind"] as? String == "error" }
    try page.run("assert(!$('notice').open && $('confirm').open, 'Discard failure is visible'); return true;")
    XCTAssertNil(app.webRecovery.lastResult)
    XCTAssertEqual(app.webRecovery.pendingEvent?["recoveryID"] as? String, task.id)
    try RemovalTaskStore.save(task, at: app.output)
    try page.run("$('retry-plan').click(); return true;")
    app.handleUpdate(try page.nextMessage("prepareDiscardCleanup"))
    try page.run("assert(\(canDiscardTask),'New confirmation'); $('start').click(); return true;")
    XCTAssertEqual(try RemovalTaskStore.load(at: app.output)?.id, task.id)
    let retry = try page.nextMessage("discardCleanup")
    XCTAssertNotEqual(first["token"] as? String, retry["token"] as? String)
    app.handleUpdate(retry)
    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateCancel)
    try page.wait { !app.operation.hasRequest }
    try page.run("assert(!$('notice').open && !$('confirm').open, 'Discard finished'); return true;")
    XCTAssertNil(try RemovalTaskStore.load(at: app.output))
    XCTAssertNil(app.webRecovery.cleanupID)
  }

  func testClosingResultsDuringRefreshOnlyDismissesTheDisplayedResult() throws {
    let (app, page) = try screen()
    let result: Record = ["kind":"result", "verified":true, "packages":[]]
    app.sendUpdate(result)
    app.inventoryRefresh.refresh(collect: { _ in }) { _ in XCTFail("Still collecting") }
    app.sendRefreshState()
    try page.run("$('dismiss').click(); return true;")
    let dismissal = try page.nextMessage("dismissResults")
    app.handleUpdate(dismissal)
    XCTAssertTrue(app.webRecovery.replayEvents(plan: nil, requestID: nil).isEmpty)
    app.sendUpdate(result)
    app.handleUpdate(dismissal)
    XCTAssertNotNil(app.webRecovery.lastResult)
  }
}
