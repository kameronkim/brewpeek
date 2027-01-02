import XCTest
@testable import BrewPeek

final class UpdateActionTests: XCTestCase {
  @MainActor func testDesktopBridgeAcceptsOnlyTheConfiguredPage() throws {
    let directory = try makeWebTestDirectory()
    for allowed in [true, false] {
      let page = try WebTestPage()
      let app = DesktopApp(output: directory.appendingPathComponent("inventory.json"))
      let url = try XCTUnwrap(page.web.url)
      let controller = page.web.configuration.userContentController
      controller.removeScriptMessageHandler(forName: "packageUpdate")
      controller.removeScriptMessageHandler(forName: "revealPackage")
      let bridge = DesktopWebBridge(app: app, page: allowed ? url : directory.appendingPathComponent("other.html"))
      bridge.register(in: controller)
      app.webRecovery.lastResult = ["resultID": "example"]
      let loaded = try page.run("""
        postUpdate({action:'dismissResults', resultID:'example'});
        try {
          await window.webkit.messageHandlers.packageNotes.postMessage({action:'load'});
          return true;
        } catch { return false; }
        """) as? Bool
      XCTAssertEqual(loaded, allowed)
      XCTAssertEqual(app.webRecovery.lastResult == nil, allowed)
    }
  }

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

  func testResizingVersionSortKeepsSelectionAndSelectAllHandler() throws {
    let page = try WebTestPage(width: 920, height: 720)
    try page.run(WebTestPage.packageListSetup + """
      setInventory({...snapshot, formulae:[packages[0], packages[2]]});
      document.querySelector('[data-sort="availableVersion"]').click();
      $('select-updates').click();
      document.querySelector('.package-row').click();
      return true;
      """)
    page.resize(width: 540, height: 720)
    try page.run("""
      await waitFor(()=>$('sort').selectedOptions[0].textContent==='Version');
      const checked = document.querySelector('.package-button[aria-checked=true]');
      assert(checked?.closest('tr').dataset.key==='formula:app0' && $('pick-all').indeterminate,
        'Resizing preserves both the selected row and partial selection');
      $('pick-all').click();
      $('update-all').click();
      return true;
      """)
    XCTAssertEqual(try page.nextMessage("prepare")["keys"] as? [String], ["formula:app0", "formula:app2"])
  }

  func testUpdateSelectionKeepsFilteredIDsAndOnlyPreparesRemainingUpdates() throws {
    let page = try WebTestPage(width: 480, height: 520)
    try page.run(WebTestPage.packageListSetup + """
      $('search').focus();
      assert(!pressKey('s') && !pressKey('n'), 'Typing does not trigger shortcuts');
      $('packages').focus();
      pressKey('s');
      assert($('pick-all') && bulk.disabled, 'No fallback to all with empty selection');
      pressKey(' ');
      pressKey('ArrowDown');
      pressKey('Enter');
      assert(pickedUpdates.size===2 && !inspector.open, 'Space and Enter toggle in selection mode');
      pressKey('Escape');
      assert(!$('pick-all') && !bulk.disabled, 'Escape restores ordinary actions');
      $('select-updates').click();
      document.querySelector('.package-row').click();
      const search=$('search');
      search.value='app88';
      search.dispatchEvent(new Event('input'));
      search.focus();
      assert(!pressKey('a',{metaKey:true}), 'Keep text selection in search');
      pressKey('Enter');
      assert(!inspector.open && pickedUpdates.has('formula:app88') && document.activeElement===$('packages'),
        'Search Enter toggles the first match instead of opening details during selection');
      search.focus();
      pressKey('Enter');
      assert(!pickedUpdates.has('formula:app88') && pickedUpdates.size===1, 'Keep hidden choices on deselect');
      $('packages').focus();
      pressKey('a',{metaKey:true});
      assert(pickedUpdates.size===2 && $('pick-all').checked, 'Select visible matches and keep hidden choices');
      pressKey('Tab');
      assert(state.filter==='all' && !$('pick-all') && !pressKey('a',{metaKey:true}), 'Library stays independent');
      setInventory({...snapshot, formulae:packages.slice(1)});
      pressKey('Tab',{shiftKey:true});
      assert($('pick-all')?.checked && bulk.textContent.includes('Update 1'), 'Restore filtered selection on return');
      assert(pickedUpdates.size===1 && pickedUpdates.has('formula:app88'), 'Remove obsolete choices');
      $('packages').focus();
      pressKey('Enter',{metaKey:true});
      assert(updateMode==='checking', 'Request a plan before any update');
      return true;
      """)
    XCTAssertEqual(try page.nextMessage("prepare")["keys"] as? [String], ["formula:app88"])
  }

  func testDelayedCancellationCannotDismissTheNextConfirmation() throws {
    let page = try WebTestPage()
    try page.run("""
      inventoryRefreshState='idle';
      const plan = token => ({token,selectedCount:1,packages:[{id:'formula:'+token,name:token,reason:'Selected',version:'1',availableVersion:'2'}]});
      currentRequest.id='first';
      showPlan(plan('a'),false);
      $('cancel').click();
      checkChanges(['formula:b']);
      const next=currentRequest.id;
      receiveUpdate({kind:'cancelled',requestID:'first'});
      receiveUpdate({kind:'cancelled'});
      receiveUpdate({kind:'plan',requestID:next,plan:plan('b')});
      assert(next && currentRequest.id===next && updateMode==='confirming' && currentRequest.plan.token==='b','New approval still belongs to B');
      return true;
      """)
    try page.wait { page.messages.values.count == 2 }
    XCTAssertEqual(page.messages.values.first as? [String:String], ["action":"cancel","requestID":"first"])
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

  func testFailedPackagesUseInventoryActionsInsteadOfResultButtons() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = {id:'formula:vendor/tools/demo',name:'demo',type:'formula',direct:true,
        version:'3',availableVersion:'4',installedVersions:['1','2','3']};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      setRefreshState('idle');
      for (const operation of ['update','uninstall','version-cleanup']) {
        const versions = operation === 'version-cleanup';
        const row = {...pkg, id:versions ? pkg.id+'@1' : pkg.id, outcome:'attention',
          actualVersion:versions ? 'Removed' : '3', message:'Review activity'};
        receiveUpdate({kind:'result',operation,verified:true,packages:[row],refreshError:'Refresh failed'});
        assert($('operation').textContent.includes(row.message) && !$('operation').querySelector('.issues button'),
          operation+' keeps the error without a row action');
        document.querySelector('.package-button').click();
        if (versions) pressKey('v');
        else if (operation==='uninstall') pressKey('Backspace',{metaKey:true});
        else pressKey('Enter');
        assert(updateMode==='checking', 'Start again from inventory');
        receiveUpdate({kind:'error',requestID:currentRequest.id,message:'Check failed'});
        assert($('retry-plan').hidden === (operation !== 'update'), 'Only update preparation can retry here');
        $('cancel').click();
        await waitFor(()=>!document.querySelector('dialog[open]'));
      }
      return true;
      """)
    for action in ["prepare", "prepareUninstall", "prepareVersions"] {
      XCTAssertEqual(try page.nextMessage(action)["keys"] as? [String], ["formula:vendor/tools/demo"])
      try page.nextMessage("cancel")
    }
  }

  func testQuitOfferPreferenceCancellationAndUpdateEndingWithOpenDialog() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      currentRequest.id='current';
      beginProgress({packages:[{id:'cask:sample',name:'Sample'}]});
      const offer=(apps,reopen)=>receiveUpdate({kind:'offerUpdateQuit',requestID:'current',apps,reopen});
      offer(['Sample'],true);
      assert($('notice').open && $('notice-reopen').checked, 'Default checked');
      assert($('notice-reopen-label').textContent==='Reopen Sample before quitting', 'One named app');
      assert(document.activeElement===$('notice-title'), 'The quit notice opens without selecting an action');
      pressKey(' ');
      offer(['Sample'],true);
      assert(!$('notice-reopen').checked, 'Repeated close preserves draft');
      pressKey('Enter',{metaKey:true});
      receiveUpdate({kind:'quitScheduled',requestID:'current',scheduled:true});
      assert(!$('notice').open && !$('quit-status').hidden,'Reservation is visible');
      $('operation-view').click();
      pressKey('ArrowDown');
      assert(document.activeElement===$('operation-heading') && document.querySelector('#quit-status .keyboard-row'),
        'Progress selects the action without moving focus');
      pressKey('Enter');
      $('operation-panel').close();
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
      const pkg = {id:'cask:example',type:'cask',name:'example',version:'1',availableVersion:'2',apps:[]};
      setInventory({formulae:[],casks:[pkg],environment:{},taps:[]});
      inventoryRefreshState='idle'; currentRequest.kind='update'; currentRequest.id='blocked'; currentRequest.keys=[pkg.id];
      receiveUpdate({kind:'checking'});
      receiveUpdate({kind:'error',requestID:currentRequest.id,runningApps:['Example'],retryUpdateToken:'approved',quitToken:'first'});
      assert(!$('quit-update-apps').hidden && $('quit-update-apps').textContent==='Quit app','Single app quit request visible');
      assert(!pressKey('q',{metaKey:true}) && !pressKey('r',{metaKey:true}), 'App shortcuts pass through');
      pressKey('q',{repeat:true});
      pressKey('q'); return true;
      """)
    let quit = try page.nextMessage("quitUpdateApps")
    XCTAssertEqual(quit["token"] as? String, "approved")
    XCTAssertEqual(quit["quitToken"] as? String, "first")
    try page.run("""
      const changed={kind:'error',requestID:currentRequest.id,runningApps:['Example (2)'],runningAppCount:2,
        runningAppsChanged:true,retryUpdateToken:'approved',quitToken:'second'};
      receiveUpdate(changed);
      const quit=$('quit-update-apps');
      quit.dispatchEvent(new MouseEvent('click',{detail:2}));
      assert(!quit.disabled && quit.textContent==='Quit apps','Second click cannot approve the two new targets');
      restoreUpdateState([{kind:'checking',operation:'update'},{...changed,retryKeys:['cask:example']}]);
      assert($('confirm-title').textContent==='Running apps changed' && $('confirm-error').textContent.includes('Example (2)'),
        'Recovery keeps the changed-app notice and instance count');
      quit.click(); return true;
      """)
    XCTAssertEqual(try page.nextMessage("quitUpdateApps")["quitToken"] as? String, "second")
    try page.run("""
      const response={kind:'appQuitRequested',requestID:currentRequest.id,retryUpdateToken:'approved',quitStatus:'requested'};
      receiveUpdate(response);
      assert($('confirm-title').textContent==='Quit requested' && !$('confirm-error').textContent,'Request is not a confirmed exit');
      restoreUpdateState([{kind:'checking',operation:'update'},{...response,retryKeys:['cask:example']}]);
      assert($('quit-update-apps').disabled && $('quit-update-apps').hidden,'No duplicate quit request');
      assert(updateMode==='check-failed','Quit request does not start update');
      pressKey('r'); return true;
      """)
    XCTAssertEqual(try page.nextMessage("start")["token"] as? String, "approved")
    try page.run("receiveUpdate({kind:'error',message:'Cannot check'}); $('retry-plan').click(); return true;")
    XCTAssertEqual(try page.nextMessage("prepare")["keys"] as? [String], ["cask:example"])
  }
  func testAlreadyClosedAppsClearRunningRowsAndRestoreApprovedRetry() throws {
    let page = try WebTestPage()
    try page.run("""
      inventoryRefreshState='idle'; currentRequest.id='blocked';
      receiveUpdate({kind:'checking',operation:'update'});
      receiveUpdate({kind:'error',requestID:currentRequest.id,runningApps:['Example'],retryUpdateToken:'approved',quitToken:'quit'});
      const response={kind:'appQuitRequested',requestID:currentRequest.id,retryUpdateToken:'approved',quitStatus:'closed'};
      receiveUpdate({...response,quitStatus:'manual',runningApps:['Example']});
      assert($('confirm-copy').textContent.includes('manually') && $('confirm-error').textContent.includes('Example'),'Manual close');
      receiveUpdate(response);
      assert($('confirm-title').textContent==='Apps closed' && !$('confirm-error').textContent,'Clear stale Running rows');
      restoreUpdateState([{kind:'checking',operation:'update'},{...response,retryKeys:['cask:example']}]);
      assert($('confirm-title').textContent==='Apps closed' && $('confirm-error').hidden,'Restore closed status');
      assert($('quit-update-apps').hidden && !$('quit-update-apps').dataset.quitToken,'Retire quit permission');
      $('retry-plan').click(); return true;
      """)
    XCTAssertEqual(try page.nextMessage("start")["token"] as? String, "approved")
  }

  func testVersionSelectionColumnsAndProgressCopyAcrossOperations() throws {
    let page = try WebTestPage()
    try page.run("""
      inventoryRefreshState='idle';
      const versions={operation:'version-cleanup',token:'versions',packages:[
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
      const selected = ['1','2'].map(version => ({...versions.packages[0],id:'formula:demo@'+version,version}));
      beginProgress({...versions,packages:selected});
      $('progress-items').open=true;
      paintProgress();
      const rows=[...$('progress-rows').children];
      assert(rows.length===2 && rows.every((row,i)=>row.dataset.package===selected[i].id &&
        row.textContent.includes('demo '+selected[i].version) &&
        row.querySelector('.dependency-note').textContent==='Old installed version'), 'Version labels preserve the original IDs');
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
