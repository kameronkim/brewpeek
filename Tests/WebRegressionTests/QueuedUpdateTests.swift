import XCTest
@testable import BrewPeek

final class QueuedUpdateTests: XCTestCase {
  @MainActor func testQueueIsOwnedByTheRunningUpdateAndNeedsSeparateApproval() throws {
    let page = try WebTestPage(width: 480, height: 490)
    let app = DesktopApp(output: try makeWebTestDirectory().appendingPathComponent("inventory.json"))
    app.web = page.web
    app.pageReady = true
    let ids = ["formula:alpha/tools/demo", "formula:beta/tools/demo", "cask:demo"]
    let packages = ids.map { id -> Record in
      ["id": id, "name": "demo", "direct": true, "type": id.hasPrefix("cask:") ? "cask" : "formula",
       "version": "1", "availableVersion": "2", "reason": "Selected"]
    }
    let inventory: Record = [
      "formulae": Array(packages.prefix(2)), "casks": [packages[2]], "environment": Record(),
      "taps": [String](), "updateCheck": ["status": "succeeded"]
    ]
    app.updateQueue.observe(inventory)
    try page.run("""
      setInventory(inventory);
      setRefreshState('idle');
      currentRequest = {id:'active',kind:'update',keys:[ids[0]]};
      return true;
      """, arguments: ["inventory": inventory, "ids": ids])

    _ = app.operation.beginPreparation(requestID: "active")
    XCTAssertTrue(app.beginPackageExecution(record: ["packages": [packages[0]]],
      requestID: "active", update: UpdateQuit(closedApps: [])))
    app.handleUpdate(["action": "enqueueUpdate", "owner": "old", "key": ids[2]])
    XCTAssertTrue(app.updateQueue.pending.isEmpty)
    try page.run("""
      await waitFor(()=>updateMode==='running' && !!document.querySelector('[data-enqueue]'));
      const row = id => [...document.querySelectorAll('.package-row')].find(r=>r.dataset.key===id);
      assert(row(ids[0]).querySelector('.working') && $('update-all').disabled,'Only active ID is running');
      row(ids[1]).querySelector('[data-enqueue]').click();
      openPackage(ids[2]);
      inspector.querySelector('[data-enqueue]').click();
      inspector.close();
      return true;
      """, arguments: ["ids": ids])
    for id in ids.dropFirst() {
      let message = try page.nextMessage("enqueueUpdate")
      XCTAssertEqual(message["key"] as? String, id)
      XCTAssertEqual(message["owner"] as? String, "active")
      app.handleUpdate(message)
    }
    XCTAssertEqual(app.updateQueue.pending, Array(ids.dropFirst()))
    app.handleUpdate(["action": "scheduleQuit", "requestID": "active", "reopen": false])
    XCTAssertNil(app.operation.updateQuit?.reopenBeforeQuit)
    try page.run("""
      await waitFor(()=>queuedUpdates.size===2);
      receiveUpdate({kind:'queueChanged',queue:{revision:0,keys:[]}});
      assert(queuedUpdates.size===2 && $('queue-review').disabled,'Stale reply cannot reset or start queue');
      $('operation-view').click();
      assert($('operation-panel').open && $('queue-list').children.length===3,'Queue inside progress');
      $('queue-list').querySelector('[data-dequeue]').click();
      $('operation-panel').close();
      return true;
      """)
    app.handleUpdate(try page.nextMessage("dequeueUpdate"))
    XCTAssertEqual(app.updateQueue.pending, [ids[2]])

    // No command is executed. The real bridge delivers the failed refresh and the new inventory.
    XCTAssertTrue(app.finishPackageOperation(["kind": "error", "message": "Refresh failed"], requestID: "active"))
    XCTAssertTrue(app.homebrewBlocksAppUpdate)
    try page.run("""
      await waitFor(()=>updateMode==='result');
      assert(queuedUpdates.size===1 && queueNeedsRefresh,'Keep unverified queued IDs after a failure');
      assert(!$('confirm').open,'No automatic review or execution');
      return true;
      """)
    app.updateQueue.observe(inventory)
    try page.run("""
      setInventory(inventory,{queue});
      assert(!$('queue-review').disabled && !$('confirm').open,'Fresh snapshot enables manual review');
      document.querySelector('[data-enqueue]').click();
      return true;
      """, arguments: ["inventory": inventory, "queue": app.updateQueue.record])
    let extra = try page.nextMessage("enqueueUpdate")
    XCTAssertNil(extra["owner"])
    app.handleUpdate(extra)
    XCTAssertEqual(app.updateQueue.pending, [ids[2], ids[0]])
    try page.run("""
      await waitFor(()=>queuedUpdates.size===2);
      $('queue-review').click();
      assert($('confirm').open && updateMode==='checking','Separate preview');
      receiveUpdate({kind:'error',requestID:currentRequest.id,message:'Try again'});
      assert(!$('retry-plan').disabled && !$('retry-plan').hidden,'Queued preparation permits retry');
      $('cancel').click();
      assert(queuedUpdates.size===2 && !$('queue-review').disabled,'Cancel retains the pending selection');
      await waitFor(()=>!popupScroll);
      document.querySelectorAll('.package-row [data-dequeue]').forEach(button=>button.click());
      return true;
      """)
    XCTAssertEqual(try page.nextMessage("prepare")["keys"] as? [String], [ids[2], ids[0]])
    try page.nextMessage("cancel")
    for _ in 0..<2 { app.handleUpdate(try page.nextMessage("dequeueUpdate")) }
    XCTAssertTrue(app.updateQueue.pending.isEmpty)
    XCTAssertFalse(app.homebrewBlocksAppUpdate)
    try page.run("""
      await waitFor(()=>queuedUpdates.size===0);
      assert(!$('update-all').disabled && !$('dismiss').hidden,'Normal actions are available again');
      return true;
      """)
    XCTAssertFalse(page.messages.values.contains { $0["action"] as? String == "start" })
  }
}
