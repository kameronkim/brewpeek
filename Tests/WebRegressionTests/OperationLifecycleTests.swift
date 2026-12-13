import XCTest
@testable import BrewPeek

/// Capture WebKit messages and deliver them in controlled order. No Homebrew commands run.
@MainActor final class OperationLifecycleTests: XCTestCase {
  private func screen() throws -> (DesktopApp, WebTestPage) {
    let page = try WebTestPage()
    let app = DesktopApp()
    app.web = page.web
    app.pageReady = true
    try page.run("""
      const pkg = {id:'formula:a',type:'formula',name:'a',version:'1',availableVersion:'2',direct:true};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      setRefreshState('idle'); return true;
      """)
    return (app, page)
  }

  func testRefreshWinningBeforePreparationAcknowledgesEvenACancelledRequest() throws {
    let (app, page) = try screen()
    try page.run("checkChanges(['formula:a']); return true;")
    try page.wait { page.messages.values.count == 1 }
    app.auxiliaryBusy = true
    app.inventoryRefreshState = "refreshing"
    app.sendRefreshState()
    try page.run("$('cancel').click(); assert(updateMode==='cancelling','Awaiting response'); return true;")
    try page.wait { page.messages.values.count == 2 }
    for message in page.messages.values { app.handleUpdate(message) }
    app.auxiliaryBusy = false
    app.inventoryRefreshState = "failed"
    app.sendRefreshState()
    XCTAssertFalse(app.operation.hasRequest)
    try page.run("""
      assert(!activeRequest && !updateBusy() && !$('confirm').open,'Rejected request released');
      assert(!$('refresh').disabled && $('update-all').disabled,'Refresh available after failure');
      return true;
      """)
  }

  func testClosingResultsDoesNotReleaseACancellingRequest() throws {
    let (app, page) = try screen()
    app.sendUpdate(["kind":"result", "verified":true, "packages":[]])
    try page.run("checkChanges(['formula:a']); return true;")
    try page.wait { page.messages.values.count == 1 }
    let id = try XCTUnwrap(page.messages.values[0]["requestID"] as? String)
    _ = app.operation.beginPreparation(requestID: id)
    try page.run("""
      const id = activeRequest;
      $('cancel').click();
      $('dismiss').click();
      $('update-all').click();
      assert(!previousResult && activeRequest===id && updateMode==='cancelling','Still waiting for cancellation');
      return true;
      """)
    try page.wait { page.messages.values.count == 3 }
    for message in page.messages.values.dropFirst() { app.handleUpdate(message) }
    XCTAssertNil(app.webRecovery.lastResult)
    XCTAssertFalse(app.operation.finishPreparation(id))
    try page.run("assert(updateMode==='ready' && !$('update-all').disabled,'Ready after acknowledgement'); return true;")
  }

  func testClosingResultsWhileDiscardIsPendingPreservesTheConfirmation() throws {
    let (app, page) = try screen()
    app.sendUpdate(["kind":"result", "verified":true, "packages":[], "operation":"uninstall",
      "recoveryID":"task", "pendingCleanup":true])
    try page.run("$('discard-cleanup').click(); $('dismiss').click(); return true;")
    try page.wait { page.messages.values.count == 2 }
    for message in page.messages.values { app.handleUpdate(message) }
    XCTAssertNil(app.webRecovery.lastResult)
    XCTAssertTrue(app.operation.hasPlan)
    try page.run("""
      assert(!previousResult && $('confirm').open && updateMode==='confirming','Discard confirmation survived');
      $('cancel').click(); return true;
      """)
    try page.wait { page.messages.values.count == 3 }
    app.handleUpdate(page.messages.values[2])
    XCTAssertFalse(app.operation.hasRequest)
  }

  func testClosingResultsDuringRefreshOnlyDismissesTheDisplayedResult() throws {
    let (app, page) = try screen()
    let result: Record = ["kind":"result", "verified":true, "packages":[]]
    app.sendUpdate(result)
    app.auxiliaryBusy = true
    app.inventoryRefreshState = "refreshing"
    app.sendRefreshState()
    try page.run("$('dismiss').click(); return true;")
    try page.wait { page.messages.values.count == 1 }
    let dismissal = page.messages.values[0]
    app.handleUpdate(dismissal)
    XCTAssertTrue(app.webRecovery.replayEvents(plan: nil, requestID: nil).isEmpty)
    app.sendUpdate(result)
    app.handleUpdate(dismissal)
    XCTAssertNotNil(app.webRecovery.lastResult)
  }
}
