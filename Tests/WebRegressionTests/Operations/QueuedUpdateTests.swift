import XCTest
@testable import BrewPeek

final class QueuedUpdateTests: XCTestCase {
  private let ids = ["formula:alpha/tools/demo", "formula:beta/tools/demo", "cask:demo"]

  @MainActor private func runningUpdate() throws -> (WebTestPage, DesktopApp, [Record], Record) {
    let page = try WebTestPage(width: 480, height: 490)
    let app = DesktopApp(output: try makeWebTestDirectory().appendingPathComponent("inventory.json"))
    app.web = page.web
    app.pageReady = true
    let packages = ids.map { id -> Record in
      ["id": id, "name": "demo", "direct": true, "type": id.hasPrefix("cask:") ? "cask" : "formula",
       "version": "1", "availableVersion": "2", "reason": "Selected"]
    }
    let inventory: Record = [
      "formulae": Array(packages.prefix(2)), "casks": [packages[2]], "environment": Record(),
      "taps": [String](), "updateCheck": ["status": "succeeded"]
    ]
    app.operation.reconcileQueue(with: inventory)
    try page.run("""
      setInventory(inventory);
      setRefreshState('idle');
      currentRequest = {id:'active',kind:'update',keys:[ids[0]]};
      return true;
      """, arguments: ["inventory": inventory, "ids": ids])

    _ = app.operation.beginPreparation(requestID: "active")
    XCTAssertTrue(app.beginPackageExecution(record: ["packages": [packages[0]]],
      requestID: "active", update: UpdateQuit(closedApps: [])))
    return (page, app, packages, inventory)
  }

  @MainActor func testBatchSelectionQueuesOnlyIdleIdentitiesForCurrentOperation() throws {
    let (page, app, _, _) = try runningUpdate()
    try page.run("""
      await waitFor(()=>document.querySelector('[data-enqueue]'));
      $('select-updates').click();
      $('pick-all').click();
      assert(bulk.textContent.includes('Queue 2'), 'Running package excluded');
      bulk.click();
      assert($('pick-all') && !pickedUpdates.size && bulk.disabled, 'Keep selection empty after queueing');
      document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',metaKey:true,bubbles:true}));
      return true;
      """)
    let request = try page.nextMessage("enqueueUpdate")
    XCTAssertEqual(request["owner"] as? String, "active")
    XCTAssertEqual(Set(request["keys"] as? [String] ?? []), Set(ids.dropFirst()))
    app.handleUpdate(request)
    XCTAssertEqual(Set(app.operation.queue.pending), Set(ids.dropFirst()))
    try page.run("""
      await waitFor(()=>document.querySelectorAll('.action span.queued').length===2);
      const row=document.querySelector('.action span.queued').closest('tr');
      row.click();
      assert(row.classList.contains('selected') && !pickedUpdates.size && bulk.disabled,
        'Queued rows remain navigable but cannot be picked');
      $('select-updates').click();
      assert(row.dataset.key && document.querySelectorAll('.action [data-dequeue]').length===2,
        'Restore removal buttons outside selection');
      return true;
      """)
    XCTAssertEqual(page.messages.values.filter { $0["action"] as? String == "enqueueUpdate" }.count, 1)
  }

  @MainActor func testRunningUpdateOwnsTheQueueAndHidesActiveDependencies() throws {
    let (page, app, packages, _) = try runningUpdate()
    app.handleUpdate(["action": "enqueueUpdate", "owner": "old", "key": ids[2]])
    XCTAssertTrue(app.operation.queue.pending.isEmpty)
    try page.run("""
      await waitFor(()=>document.querySelector('[data-enqueue]') !== null);
      const row = id => [...document.querySelectorAll('.package-row')].find(r=>r.dataset.key===id);
      assert(row(ids[0]).querySelector('.working') && bulk.textContent.includes('Queue all'),'Only active ID is running');
      row(ids[1]).querySelector('[data-enqueue]').click();
      openPackage(ids[2]);
      const enabledQueue = '[data-enqueue]:enabled:not([aria-disabled="true"])';
      assert(row(ids[2]).querySelector(enabledQueue) &&
        inspector.querySelector(enabledQueue) && inspector.querySelector('[data-uninstall]:disabled'),
        'List and detail allow queuing but block removal during an update');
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
    XCTAssertEqual(app.operation.queue.pending, Array(ids.dropFirst()))
    app.handleUpdate(["action": "scheduleQuit", "requestID": "active", "reopen": false])
    XCTAssertNil(app.operation.updateQuit?.reopenBeforeQuit)
    try page.run("""
      await waitFor(()=>$('queue-list').querySelectorAll('[data-dequeue]').length===2);
      receiveUpdate({kind:'queueChanged',queue:{revision:0,keys:[]}});
      assert(!$('queue-review').hidden && $('queue-review').disabled,'Stale reply cannot reset or start queue');
      $('operation-view').click();
      assert($('operation-panel').open && $('queue-list').querySelectorAll('[data-dequeue]').length===2,'Queue inside progress');
      receiveUpdate({kind:'activity',requestID:'active',line:'Installing dependency',
        packages:[packages[0],{...packages[1],reason:'Detected during execution'}]});
      const controls = $('queue-list').querySelectorAll('[data-dequeue]');
      assert($('queue-review').textContent==='1 queued' && controls.length===1 &&
        controls[0].dataset.dequeue===packages[2].id,'Only the unrelated Cask remains in the displayed queue');
      controls[0].click();
      $('operation-panel').close();
      return true;
      """, arguments: ["packages": packages])
    app.handleUpdate(try page.nextMessage("dequeueUpdate"))
    XCTAssertEqual(app.operation.queue.pending, [ids[1]])

    try page.run("""
      await waitFor(()=>$('queue-list').hidden);
      assert($('queue-review').hidden,'Do not offer cancellation of an active dependency');
      return true;
      """)
  }

  @MainActor func testUnverifiedDependencyReturnsUntilTheQueueIsRefreshed() throws {
    let (page, app, packages, inventory) = try runningUpdate()
    app.handleUpdate(["action": "enqueueUpdate", "owner": "active", "key": ids[1]])
    try page.run("""
      await waitFor(()=>$('queue-review')?.hidden===false);
      receiveUpdate({kind:'progress',requestID:'active',packages,states:{},processed:0});
      assert($('queue-review').hidden,'The queued dependency is now running');
      return true;
      """, arguments: ["packages": Array(packages.prefix(2))])

    XCTAssertTrue(app.finishPackageOperation(["kind": "error", "message": "Refresh failed"], requestID: "active"))
    XCTAssertTrue(app.availability.homebrewBlocksAppUpdate)
    try page.run("""
      await waitFor(()=>$('queue-review')?.textContent==='Refresh to review');
      const pending = $('queue-list').querySelectorAll('[data-dequeue]');
      assert(!$('queue-review').hidden && pending.length===1 && pending[0].dataset.dequeue===expected,
        'Return the unverified dependency to the queue');
      assert(!$('confirm').open,'No automatic review or execution');
      return true;
      """, arguments: ["expected": ids[1]])
    app.operation.reconcileQueue(with: inventory)
    try page.run("""
      setInventory(inventory,{queue});
      assert(!$('queue-review').disabled && !$('confirm').open,'Fresh snapshot enables manual review');
      return true;
      """, arguments: ["inventory": inventory, "queue": app.operation.queue.record])
  }

  @MainActor func testQueuedReviewRequiresApprovalAndCancellationPreservesSelection() throws {
    let (page, app, _, inventory) = try runningUpdate()
    app.handleUpdate(["action": "enqueueUpdate", "owner": "active", "key": ids[1]])
    XCTAssertTrue(app.finishPackageOperation(["kind": "result", "snapshot": inventory,
      "packages": [Record](), "verified": true], requestID: "active"))
    try page.run("""
      await waitFor(()=>$('queue-review')?.disabled===false && !$('queue-review').hidden);
      const add = document.querySelector('[data-enqueue]');
      add.focus();
      setRefreshState('refreshing');
      assert(add.isConnected && add.getAttribute('aria-disabled')==='true','Queue stays mounted and unavailable');
      add.click();
      setInventory(inventory);
      setRefreshState('idle');
      const restored = document.activeElement;
      assert(restored.dataset.enqueue===add.dataset.enqueue && restored.matches(':enabled:not([aria-disabled="true"])'),
        'Refresh keeps focus on the same Queue action');
      restored.click();
      return true;
      """, arguments: ["inventory": inventory])
    let extra = try page.nextMessage("enqueueUpdate")
    XCTAssertEqual(page.messages.values.count, 1, "Refresh blocks queue requests")
    XCTAssertNil(extra["owner"])
    app.handleUpdate(extra)
    XCTAssertEqual(app.operation.queue.pending, [ids[1], ids[0]])
    try page.run("""
      await waitFor(()=>document.activeElement.dataset.dequeue===ids[0]);
      setInventory(inventory);
      assert(document.activeElement.dataset.dequeue===ids[0], 'Queued keeps focus after list replacement');
      $('queue-review').click();
      assert($('confirm').open && updateMode==='checking','Separate preview');
      receiveUpdate({kind:'error',requestID:currentRequest.id,message:'Try again'});
      assert(!$('retry-plan').disabled && !$('retry-plan').hidden,'Queued preparation permits retry');
      $('cancel').click();
      assert($('queue-list').querySelectorAll('[data-dequeue]').length===2 && !$('queue-review').disabled,'Cancel retains the pending selection');
      await waitFor(()=>!document.querySelector('dialog[open]'));
      document.querySelectorAll('.package-row [data-dequeue]').forEach(button=>button.click());
      return true;
      """, arguments: ["inventory": inventory, "ids": ids])
    XCTAssertEqual(try page.nextMessage("prepare")["keys"] as? [String], [ids[1], ids[0]])
    try page.nextMessage("cancel")
    for _ in 0..<2 { app.handleUpdate(try page.nextMessage("dequeueUpdate")) }
    XCTAssertTrue(app.operation.queue.pending.isEmpty)
    XCTAssertFalse(app.availability.homebrewBlocksAppUpdate)
    try page.run("""
      await waitFor(()=>!$('dismiss').hidden);
      assert(!$('update-all').disabled && $('queue-review').hidden,'Normal actions are available again');
      return true;
      """)
    XCTAssertFalse(page.messages.values.contains { $0["action"] as? String == "start" })
  }
}
