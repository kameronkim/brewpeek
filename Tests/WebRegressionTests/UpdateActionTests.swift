import XCTest
@testable import BrewPeek

final class UpdateActionTests: XCTestCase {
  @MainActor func testNativeEventDeliveryOnlyForTheRunningRequest() throws {
    let page = try WebTestPage()
    let app = DesktopApp()
    app.web = page.web
    app.pageReady = true
    try page.run("window.receiveUpdate = event => postUpdate(event); return true;")
    _ = app.operation.beginPreparation(requestID: "active")
    app.handleUpdate(["action": "cancel", "requestID": "old"])
    XCTAssertTrue(app.beginPackageExecution(record: [:], requestID: "active"))
    app.deliverPackageEvent(["kind":"progress"], requestID: "old")
    app.deliverPackageEvent(["kind":"progress"], requestID: "active")
    try page.wait { page.messages.values.contains { $0["kind"] as? String == "progress" } }
    XCTAssertTrue(app.finishPackageOperation(["kind":"result","packages":[]], requestID:"active"))
    try page.wait { page.messages.values.contains { $0["kind"] as? String == "result" } }
    XCTAssertEqual(page.messages.values.compactMap { $0["kind"] as? String }, ["checking","started","progress","result"])
    XCTAssertTrue(page.messages.values.allSatisfy { $0["requestID"] as? String == "active" })
  }

  func testDelayedCancellationCannotDismissTheNextConfirmation() throws {
    let page = try WebTestPage()
    try page.run("""
      inventoryRefreshState='idle';
      const plan = token => ({token,selectedCount:1,packages:[{id:'formula:'+token,name:token,reason:'Selected',version:'1',availableVersion:'2'}]});
      activeRequest='first';
      showPlan(plan('a'),false);
      $('cancel').click();
      checkChanges(['formula:b']);
      const next=activeRequest;
      receiveUpdate({kind:'cancelled',requestID:'first'});
      receiveUpdate({kind:'cancelled'});
      receiveUpdate({kind:'plan',requestID:next,plan:plan('b')});
      assert(next && activeRequest===next && updateMode==='confirming' && updatePlan.token==='b','New approval still belongs to B');
      return true;
      """)
    try page.wait { page.messages.values.count == 2 }
    XCTAssertEqual(page.messages.values.first as? [String:String], ["action":"cancel","requestID":"first"])
  }

  @MainActor func testDiscardConfirmationBlocksRefreshAndOnlyClearsTheReviewedTask() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = DesktopApp(output: directory.appendingPathComponent("inventory.json"))
    let page = try WebTestPage()
    try page.run("setInventory({formulae:[],casks:[],taps:[],environment:{}}); setRefreshState('idle'); return true;")
    app.web = page.web
    app.pageReady = true
    let pkg = UpgradePackage(name: "demo", fullName: "demo", type: "formula", current: ["1"],
      next: "", receipt: "fixture", apps: [], reason: "Selected")
    let task = RemovalTask(PackageRemovalPlan(package: pkg))
    try RemovalTaskStore.save(task, at: app.output)
    app.sendUpdate(["kind": "result", "operation": "uninstall", "verified": true,
      "recoveryID": task.id, "pendingCleanup": true, "packages": []])
    let refresh = NSMenuItem(title: "Refresh", action: #selector(DesktopApp.refresh), keyEquivalent: "r")
    try page.run("$('discard-cleanup').click(); return true;")
    try page.wait { page.messages.values.count == 1 }
    let preview = page.messages.values[0]
    app.auxiliaryBusy = true
    app.handleUpdate(preview)
    app.auxiliaryBusy = false
    try page.run("assert(!updateBusy() && !$('confirm').open, 'Refresh won the race'); $('discard-cleanup').click(); return true;")
    try page.wait { page.messages.values.count == 2 }
    app.handleUpdate(page.messages.values[1])
    XCTAssertFalse(app.validateMenuItem(refresh))
    try page.run("""
      assert($('confirm').open && updateMode==='confirming' && operationKind==='cleanup-discard','Native confirmation');
      $('start').click(); return true;
      """)
    try page.wait { page.messages.values.count == 3 }
    var stale = page.messages.values[2]
    stale["token"] = "obsolete"
    app.handleUpdate(stale)
    XCTAssertTrue(app.operation.hasPlan)
    XCTAssertEqual(try RemovalTaskStore.load(at: app.output)?.id, task.id)
    try page.run("""
      assert(updateMode==='confirming' && $('confirm').open,'Rejected approval restores the plan');
      $('start').click(); return true;
      """)
    try page.wait { page.messages.values.count == 4 }
    let retry = page.messages.values[3]
    XCTAssertNotEqual(retry["requestID"] as? String, stale["requestID"] as? String)
    app.handleUpdate(stale)
    app.handleUpdate(retry)
    try page.wait { !app.operation.hasRequest }
    XCTAssertNil(try RemovalTaskStore.load(at: app.output))
    XCTAssertTrue(app.validateMenuItem(refresh))
    try page.run("assert(!$('confirm').open && !updateBusy() && !$('discard-cleanup'),'Review ended'); return true;")
  }

  func testActivityLogCatchesUpWithoutReplacingPreviouslyDisplayedText() throws {
    let page = try WebTestPage()
    try page.run("""
      beginProgress({packages:[{id:'formula:sample',name:'sample'}]});
      const details=$('progress-log'), log=$('activity-log');
      details.open=true;
      for(let i=0;i<100;i++) appendActivity('entry '+i);
      paintActivity();
      const first=log.firstChild;
      log.scrollTop=0;
      details.open=false;
      appendActivity('<new output>');paintActivity();
      assert(!log.textContent.includes('<new output>'),'Collapsed log skips painting');
      details.open=true;paintActivity();
      assert(first===log.firstChild && log.scrollTop===0,'Reopen preserves earlier text and reading position');
      assert(log.textContent===activity.join(String.fromCharCode(10)) && !log.querySelector('*'),'Exact literal output');
      for(let i=0;i<1500;i++) appendActivity(String(i));
      paintActivity();
      assert(log.textContent===activity.join(String.fromCharCode(10)) && activity.length===1500 &&
        activity[0]==='0','Trimmed entries disappear from the displayed log');
      return true;
      """)
  }

  func testResultRetryTracksCurrentInventoryAndRequestsOnlyItsRow() throws {
    let page = try WebTestPage()
    try page.run("""
      const a = {id:'formula:a',name:'a',type:'formula',version:'1',availableVersion:'2',direct:true};
      const b = {...a,id:'formula:b',name:'b',availableVersion:null};
      const snapshot = {formulae:[a,b],casks:[],environment:{},taps:[]};
      setInventory(snapshot);
      setRefreshState('idle');
      receiveUpdate({kind:'result',verified:true,retryKeys:[a.id,b.id],
        packages:[a,b].map(p=>({...p,outcome:'failed',message:'Failed',actualVersion:'1'}))});
      const retry = id => document.querySelector('[data-retry="'+id+'"]');
      assert(!retry(a.id).hidden && retry(b.id).hidden,'Only the outdated package offers Retry');
      setInventory({...snapshot,formulae:[{...b,availableVersion:'3'}]});
      assert(retry(a.id).hidden && !retry(b.id).hidden,'Refresh updates existing buttons');
      retry(b.id).click();
      return true;
      """)
    try page.wait { page.messages.values.count == 1 }
    XCTAssertEqual(page.messages.values.first?["keys"] as? [String], ["formula:b"])
    XCTAssertEqual(page.messages.values.first?["action"] as? String, "prepare")
  }

  func testQuitOfferPreferenceCancellationAndUpdateEndingWithOpenDialog() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      activeRequest='current';
      beginProgress({packages:[{id:'cask:sample',name:'Sample'}]});
      const offer=(apps,reopen)=>receiveUpdate({kind:'offerUpdateQuit',requestID:'current',apps,reopen});
      offer(['Sample'],true);
      assert($('notice').open && $('notice-reopen').checked, 'Default checked');
      assert($('notice-reopen-label').textContent==='Reopen Sample before quitting', 'One named app');
      assert(document.activeElement===$('notice-ok'), 'Keep open receives focus');
      $('notice-reopen').click();
      offer(['Sample'],true);
      assert(!$('notice-reopen').checked, 'Repeated close preserves draft');
      $('schedule-quit').click();
      receiveUpdate({kind:'quitScheduled',requestID:'current',scheduled:true});
      assert(!$('notice').open && !$('quit-status').hidden,'Reservation is visible');
      $('quit-status').querySelector('button').click();
      receiveUpdate({kind:'quitScheduled',requestID:'current',scheduled:false});
      assert($('quit-status').hidden && updateMode==='running','Only the reservation was cancelled');
      offer(['Photo','Video'],false);
      assert(!$('notice-reopen').checked && $('notice-reopen-label').textContent==='Reopen 2 apps before quitting','Saved opt-out and plural');
      $('notice-reopen').click();
      $('notice').dispatchEvent(new Event('cancel',{cancelable:true}));
      assert(!$('notice').open,'Escape dismisses the draft');
      offer([],false);
      assert(!$('notice-reopen-option').getClientRects().length,'No empty reopen option');
      receiveUpdate({kind:'result',requestID:'current',packages:[],verified:true});
      assert(!$('notice').open && !$('quit-status'),'Finishing expires the offer');
      receiveUpdate({kind:'offerUpdateQuit',requestID:'current',apps:[],reopen:false});
      assert(!$('notice').open,'Late offer ignored');
      receiveUpdate({kind:'closeBlocked',message:'Finishing another operation'});
      assert($('notice-ok').textContent==='OK' && $('schedule-quit').hidden,'Ordinary close notice is restored');
      return true;
      """)
    try page.wait { page.messages.values.count == 3 }
    XCTAssertEqual(page.messages.values.compactMap { $0["action"] as? String },
      ["scheduleQuit", "cancelScheduledQuit", "cancelScheduledQuit"])
    XCTAssertEqual(page.messages.values.first?["reopen"] as? Bool, false)
    XCTAssertTrue(page.messages.values.allSatisfy { $0["requestID"] as? String == "current" })
  }

  func testReopenUsesTheVerifiedAppInTheRetainedResult() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      inventoryRefreshState='idle';
      const row = (id, outcome) => ({id, name:id.split(':')[1], outcome, message:outcome, actualVersion:'2'});
      restoreUpdateState([{kind:'result', requestID:'done', verified:true,
        packages:[row('cask:studio','updated'),row('formula:studio','updated'),row('cask:other','failed')],
        reopenApps:{photo:{packageID:'cask:studio',name:'Photo'},video:{packageID:'cask:studio',name:'Video'}}}]);
      $('operation-view').click();
      const rows=document.querySelectorAll('.result-list li');
      assert(rows[0].querySelectorAll('[data-reopen]').length===2,'Both closed apps available');
      assert(!rows[1].querySelector('button')&&!rows[2].querySelector('button'),'Only the matching Cask has buttons');
      const video=rows[0].querySelector('[data-reopen="video"]');
      assert(video.textContent==='Reopen Video','Distinguishable apps');
      video.click(); return true;
      """)
    try page.wait { page.messages.values.count == 1 }
    XCTAssertEqual(page.messages.values.first as? [String: String],
      ["action": "reopenUpdatedApp", "resultID": "done", "token": "video"])
    try page.run("""
      receiveUpdate({kind:'reopenFinished',resultID:'old',token:'video'});
      assert(document.querySelector('[data-reopen="video"]'),'Old callback ignored');
      receiveUpdate({kind:'reopenFinished',resultID:'done',token:'video',message:'Fixture error'});
      assert($('notice').open&&document.querySelector('[data-reopen="video"]'),'Can retry a launch failure');
      $('notice-ok').click();
      receiveUpdate({kind:'reopenFinished',resultID:'done',token:'video'});
      assert(!document.querySelector('[data-reopen="video"]')&&document.querySelector('[data-reopen="photo"]'),'Only the opened app is consumed');
      paintResult(previousResult);
      assert(document.querySelector('[data-reopen="photo"]').textContent==='Reopen','Single remaining app has a short label');
      return true;
      """)
    XCTAssertEqual(page.messages.values.count, 1)
  }

  func testQuitRequestApprovedRetryAndOrdinaryRetryKeepSeparateActions() throws {
    let page = try WebTestPage(width: 900, height: 760)
    try page.run("""
      inventoryRefreshState='idle'; operationKind='update'; activeRequest='blocked'; requestedKeys=['cask:example'];
      receiveUpdate({kind:'checking'});
      receiveUpdate({kind:'error',requestID:activeRequest,runningApps:['Example'],retryUpdateToken:'approved',quitToken:'first'});
      assert(!$('quit-update-apps').hidden && $('quit-update-apps').textContent==='Quit app','Single app quit request visible');
      $('quit-update-apps').dispatchEvent(new MouseEvent('click',{detail:1})); return true;
      """)
    try page.wait { page.messages.values.count == 1 }
    XCTAssertEqual(page.messages.values[0]["action"] as? String, "quitUpdateApps")
    XCTAssertEqual(page.messages.values[0]["token"] as? String, "approved")
    XCTAssertEqual(page.messages.values[0]["quitToken"] as? String, "first")
    try page.run("""
      const changed={kind:'error',requestID:activeRequest,runningApps:['Example (2)'],runningAppCount:2,
        runningAppsChanged:true,retryUpdateToken:'approved',quitToken:'second'};
      receiveUpdate(changed);
      const quit=$('quit-update-apps');
      quit.dispatchEvent(new MouseEvent('click',{detail:2}));
      assert(!quit.disabled && quit.textContent==='Quit apps','Second click cannot approve the two new targets');
      restoreUpdateState([{kind:'checking',operation:'update'},changed]);
      assert($('confirm-title').textContent==='Running apps changed' && $('confirm-error').textContent.includes('Example (2)'),
        'Recovery keeps the changed-app notice and instance count');
      quit.click(); return true;
      """)
    try page.wait { page.messages.values.count == 2 }
    XCTAssertEqual(page.messages.values[1]["quitToken"] as? String, "second")
    try page.run("""
      const response={kind:'appQuitRequested',requestID:activeRequest,retryUpdateToken:'approved',quitStatus:'requested'};
      receiveUpdate(response);
      assert($('confirm-title').textContent==='Quit requested' && !$('confirm-error').textContent,'Request is not a confirmed exit');
      restoreUpdateState([{kind:'checking',operation:'update'},response]);
      assert($('quit-update-apps').disabled && $('quit-update-apps').hidden,'No duplicate quit request');
      assert(updateMode==='check-failed','Quit request does not start update');
      $('retry-plan').click(); return true;
      """)
    try page.wait { page.messages.values.count == 3 }
    XCTAssertEqual(page.messages.values[2]["action"] as? String, "start")
    XCTAssertEqual(page.messages.values[2]["token"] as? String, "approved")
    try page.run("receiveUpdate({kind:'error',message:'Cannot check'}); $('retry-plan').click(); return true;")
    try page.wait { page.messages.values.count == 4 }
    XCTAssertEqual(page.messages.values[3]["action"] as? String, "prepare")
    XCTAssertEqual(page.messages.values[3]["keys"] as? [String], ["cask:example"])
  }
  func testAlreadyClosedAppsClearRunningRowsAndRestoreApprovedRetry() throws {
    let page = try WebTestPage()
    try page.run("""
      inventoryRefreshState='idle'; activeRequest='blocked';
      receiveUpdate({kind:'checking',operation:'update'});
      receiveUpdate({kind:'error',requestID:activeRequest,runningApps:['Example'],retryUpdateToken:'approved',quitToken:'quit'});
      const response={kind:'appQuitRequested',requestID:activeRequest,retryUpdateToken:'approved',quitStatus:'closed'};
      receiveUpdate({...response,quitStatus:'manual',runningApps:['Example']});
      assert($('confirm-copy').textContent.includes('manually') && $('confirm-error').textContent.includes('Example'),'Manual close');
      receiveUpdate(response);
      assert($('confirm-title').textContent==='Apps closed' && !$('confirm-error').textContent,'Clear stale Running rows');
      restoreUpdateState([{kind:'checking',operation:'update'},response]);
      assert($('confirm-title').textContent==='Apps closed' && $('confirm-error').hidden,'Restore closed status');
      assert($('quit-update-apps').hidden && !$('quit-update-apps').dataset.quitToken,'Retire quit permission');
      $('retry-plan').click(); return true;
      """)
    try page.wait { page.messages.values.count == 1 }
    XCTAssertEqual(page.messages.values[0]["action"] as? String, "start")
    XCTAssertEqual(page.messages.values[0]["token"] as? String, "approved")
  }

  func testVersionSelectionColumnsAndProgressCopyAcrossOperations() throws {
    let page = try WebTestPage()
    try page.run("""
      inventoryRefreshState='idle';
      const versions={operation:'version-cleanup',token:'versions',key:'formula:demo',packages:[
        {id:'formula:demo@1',name:'demo',version:'1',removable:true,reason:'Old installed version'},
        {id:'formula:demo@2',name:'demo',version:'2',removable:false,reason:'Kept by Homebrew'}]};
      showPlan(versions,false);
      const heads=()=>[...document.querySelectorAll('.confirm-table th')].filter(h=>!h.hidden);
      assert(heads().length===2 && heads()[1].textContent==='Version','Version selection has two visible columns');
      assert([...document.querySelectorAll('#confirm-list tr')].every(r=>r.cells.length===2),'Rows match visible columns');
      assert(!$('confirm-list').textContent.includes('Old installed version'),'No repeated removable-version explanation');
      assert($('confirm-list').textContent.includes('Kept by Homebrew'),'Protected version keeps context');
      assert($('start').disabled,'Selection still required');
      const checkbox=document.querySelector('[data-remove-version]');
      checkbox.checked=true;checkbox.dispatchEvent(new Event('change',{bubbles:true}));
      assert(!$('start').disabled,'Selection enables removal');
      showPlan({operation:'trust',keys:['formula:vendor/tools/demo'],packages:[{name:'demo',type:'formula',source:'vendor/tools'}]},false);
      assert(heads().length===3 && heads()[2].textContent==='Trust','Trust restores third column');
      showPlan(versions,false);
      const update={operation:'update',selectedCount:1,token:'update',packages:[{id:'formula:demo',name:'demo',version:'1',availableVersion:'2',reason:'Selected'}]};
      showPlan(update,false);
      assert(heads().length===3 && heads()[2].textContent==='New','Update restores third column');
      assert([...document.querySelectorAll('.confirm-table col')].every(c=>!c.hidden),'Update columns restored');
      $('confirm').close();
      beginProgress(update);
      assert($('operation-copy').hidden && !$('operation-copy').textContent,'No implementation explanation during updates');
      receiveUpdate({kind:'verifying'});
      assert(!$('operation-copy').hidden && $('operation-copy').textContent.includes('Confirming actual versions'),'Verification stage remains visible');
      receiveUpdate({kind:'refreshingInventory'});
      assert($('operation-title').textContent === 'Refreshing inventory…' && $('progress-items').hidden,
        'Finished commands no longer appear to be running during inventory collection');
      $('operation-view').click();
      assert($('progress-log').open && updateBusy(), 'Activity remains available and duplicate operations are blocked');
      return true;
      """)
    XCTAssertTrue(page.messages.values.isEmpty)
  }

}
