import WebKit
import XCTest
@testable import BrewPeek

final class PackageNavigationTests: XCTestCase {
  @MainActor func testFirstReportGivesTheWebViewKeyboardFocusWithoutAClick() throws {
    let page = try WebTestPage()
    let window = try XCTUnwrap(page.web.window)
    let app = DesktopApp(output: try makeWebTestDirectory().appendingPathComponent("inventory.json"))
    app.web = page.web
    app.web.isHidden = true
    app.pageReady = true
    app.inventoryRefresh.refresh(collect: { _ in }) { _ in XCTFail("Still collecting") }
    XCTAssertTrue(window.makeFirstResponder(nil))

    try InventoryStore.save([
      "formulae": [["name": "node", "type": "formula", "version": "1", "direct": true]],
      "casks": [], "taps": [], "environment": ["updated": "now"],
    ], to: app.output)
    app.loadReport()
    try page.wait { app.hasDisplayedData }

    XCTAssertTrue(window.firstResponder === page.web)
  }

  private let setup = """
    const packages = Array.from({length: 90}, (_, i) => ({
      id:'formula:app'+i, type:'formula', name:'app'+i, direct:true, category:'Tools',
      version:'1', availableVersion:i%2===0?'2':null, description:'Example'
    }));
    const snapshot = {formulae:packages, casks:[], environment:{}, taps:[], snapshotID:'a'};
    notesReady=true;
    packageNotes.set('formula:app3','note');
    setInventory(snapshot);
    setRefreshState('idle');
    const selected=()=>document.querySelector('.package-row.selected')?.dataset.key;
    """

  func testResizingVersionSortKeepsSelectionAndSelectAllHandler() throws {
    let page = try WebTestPage(width: 920, height: 720)
    try page.run(setup + """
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
    try page.run(setup + """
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

  func testOpenUpdatesFromMenuRespectsDialogsAndEmptyLists() throws {
    let page = try WebTestPage()
    try page.run(setup + """
      switchPackageView('all');
      openPackage('formula:app3');
      showPackageUpdates();
      assert(state.filter==='all' && inspector.open, 'Detail remains open');
      inspector.close();
      showPackageUpdates();
      assert(state.filter==='updates', 'Opens the existing Updates view');
      setInventory({...snapshot,formulae:[]});
      showPackageUpdates();
      assert(state.filter==='all', 'No hidden Updates view');
      return true;
      """)
  }

  func testFocusedRowOwnsKeyboardActionsAfterRefresh() throws {
    let page = try WebTestPage()
    try page.run("""
      const formulae = ['aaa','bbb'].map(name => ({id:'formula:'+name, name, type:'formula', direct:true, version:'1'}));
      const data = {formulae,casks:[],taps:[],environment:{}};
      setInventory(data);
      setRefreshState('idle');
      const row = () => document.querySelector('[data-key="formula:bbb"]');
      row().querySelector('.inspect').focus();
      setInventory(data);
      assert(document.activeElement===row().querySelector('.inspect') && selectedPackageID==='formula:bbb',
        'Details keeps its package and action after refresh');
      row().querySelector('.package-button').focus();
      selectPackageRow(document.querySelector('.package-row'));
      pressKey('Enter');
      assert(inspector.open && inspector.dataset.key==='formula:bbb','Enter follows the focused package');
      inspector.close();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      row().querySelector('.inspect').focus();
      setInventory({...data,formulae:formulae.slice(0,1)});
      assert(!document.activeElement.closest('.package-row'),'Removed action never transfers to another package');
      return true;
      """)
    XCTAssertTrue(page.messages.values.isEmpty)
  }

  func testRemovedCursorAndOffscreenShortcutsStayOnTheVisiblePage() throws {
    let page = try WebTestPage(width: 480, height: 490)
    try page.run(setup + """
      $('updates-filter').click();
      const target=document.querySelector('[data-key="formula:app48"]');
      selectPackageRow(target);
      target.scrollIntoView({block:'center'});
      const top=target.getBoundingClientRect().top;
      setInventory({...snapshot,formulae:packages.filter(p=>p.id!==packages[48].id)});
      const cursor=()=>document.querySelector('.package-row.selected').getBoundingClientRect();
      assert(Math.abs(cursor().top-top)<2,'Removed cursor stays at the same reading position');
      packageScroller.scrollTop = 0;
      pressKey('Enter');
      assert(!$('confirm').open && cursor().top<innerHeight,'First Enter only restores a visible cursor');
      document.querySelector('.selected .package-button').focus({preventScroll:true});
      packageScroller.scrollTop = packageScroller.scrollHeight;
      pressKey(' ');
      assert(!inspector.open && cursor().top>0,'Space never opens a hidden package');
      const visible=selected();
      pressKey(' ');
      assert(inspector.open && inspector.dataset.key===visible,'Second Space opens the visible package');
      inspector.close();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      currentRequest={id:'active',kind:'update',keys:[packages[2].id]};
      beginProgress({packages:[packages[2]]});
      packageScroller.scrollTop = 0;
      pressKey('Enter');
      assert(packageScroller.scrollTop===0 && selected()==='formula:app0','Queue action also requires a visible cursor');
      receiveUpdate({kind:'queueChanged',queue:{revision:1,keys:[selected()]}});
      assert(document.querySelector('.selected [data-dequeue]'),'Selected package is queued');
      packageScroller.scrollTop = packageScroller.scrollHeight;
      pressKey('Enter');
      assert(cursor().top>0,'Dequeue also requires a visible cursor');
      return true;
      """)
    XCTAssertTrue(page.messages.values.isEmpty)
  }

  func testTabSwitchesViewsAndRestoresListCursorWithoutTrappingControls() throws {
    let page = try WebTestPage(width: 480, height: 490)
    try page.run(setup + """
      $('updates-filter').click();
      assert(pressKey('Tab') && state.filter==='all','Updates to Library');
      const description = document.querySelector('.selected .description');
      assert(description.offsetHeight && description.textContent==='Example','Compact rows retain the package description');
      assert(!$('library-filter').querySelector('b').offsetWidth && $('updates-filter').querySelector('b').offsetWidth,
        'Only the update count stays visible at compact width');
      pressKey('PageDown');
      const position=packageScroller.scrollTop, id=selected();
      assert(scrollY===0 && document.querySelector('header').getBoundingClientRect().right===innerWidth,
        'The header spans the narrow window without a page scrollbar');
      assert(document.querySelector('.package-table thead').getBoundingClientRect().top===packageScroller.getBoundingClientRect().top,
        'Column headings stay above scrolling rows');
      assert(position>0 && id!=='formula:app0','Page down moves both cursor and list');
      pressKey('Tab');
      assert(state.filter==='notes' && selected()==='formula:app3','Notes show annotated packages');
      pressKey('Tab');
      assert(state.filter==='updates','Forward wrap');
      pressKey('Tab',{shiftKey:true});
      assert(state.filter==='notes','Reverse wrap');
      pressKey('Tab',{shiftKey:true});
      assert(state.filter==='all' && selected()===id && Math.abs(packageScroller.scrollTop-position)<2,'Return to previous position');
      pressKey('PageUp');
      assert(selected()==='formula:app0' && packageScroller.scrollTop===0,'Return to first page');
      pressKey('ArrowDown');
      assert(selected()==='formula:app1','Arrow selects the next visible package');
      const table = document.querySelector('.package-table');
      const width = table.offsetWidth;
      pressKey(' ');
      assert(table.offsetWidth===width,'Opening a dialog preserves the package column widths');
      assert(inspector.open && inspector.dataset.key===selected(),'Space inspects the selected package');
      const initialFocus = document.activeElement;
      assert(pressKey('Tab') && pressKey('Tab',{shiftKey:true}) && document.activeElement===initialFocus &&
        inspector.open && state.filter==='all','Details suppress forward and reverse focus traversal');
      inspector.close();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      for(const el of [$('search'),$('category'),$('refresh')]){
        el.focus();
        assert(!pressKey('Tab',{},el) && state.filter==='all','Controls retain their own Tab behavior');
      }
      $('packages').focus();
      assert(!pressKey('Tab',{isComposing:true}) && !pressKey('Tab',{ctrlKey:true}),'IME and system shortcuts');
      assert(!pressKey('f',{metaKey:true,isComposing:true}) && document.activeElement===$('packages'),
        'Search does not interrupt composition');
      setSecurityCheck({status:'succeeded',report:{findings:[{formula:'app3',vulnerabilities:[{id:'fixture'}]}]}},'a',1);
      $('security-filter').click();
      pressKey('Tab');
      assert(state.filter==='notes','Review is not a fourth tab');
      setInventory({...snapshot,formulae:packages.map(p=>({...p,availableVersion:null}))});
      pressKey('Tab');
      assert(state.filter==='all' && $('updates-filter').hidden,'Skip empty updates');
      pressKey('Tab',{shiftKey:true});
      assert(state.filter==='notes','Only two tabs remain');
      return true;
      """)
    XCTAssertTrue(page.messages.values.isEmpty)
  }

  func testSortFollowsTheVisibleCursorAcrossViews() throws {
    let page = try WebTestPage(width: 480, height: 490)
    try page.run(setup + """
      $('filters-button').click();
      assert($('direction').offsetWidth>0,'Open the compact toolbar before sorting');
      const center = id => {
        const row = document.querySelector('[data-key="' + id + '"]');
        selectPackageRow(row);
        row.scrollIntoView({block:'center'});
        return row.getBoundingClientRect().top;
      };
      const check = (id, top) => {
        const row = document.querySelector('.package-row.selected');
        assert(selected()===id && Math.abs(row.getBoundingClientRect().top-top)<2,
          'Sort keeps '+id+' at its reading position');
      };
      $('direction').click();
      assert(packageScroller.scrollTop===0 && selected()==='formula:app88','Reversing the first page keeps the new first row');
      $('direction').click();
      $('library-filter').click();
      $('direction').click();
      $('updates-filter').click();
      assert(packageScroller.scrollTop===0 && selected()==='formula:app88','Returning to a reordered tab starts at the top');
      $('direction').click();
      const updatesTop = center('formula:app60');
      $('library-filter').click();
      const libraryTop = center('formula:app30');
      $('direction').click();
      check('formula:app30', libraryTop);
      assert(document.activeElement===$('direction'),'Keep the sort control focused');
      $('updates-filter').click();
      check('formula:app60', updatesTop);
      document.querySelector('[data-sort="name"]').click();
      check('formula:app60', updatesTop);
      return true;
      """)
  }

  func testSearchPreviewAndFilterFocusReturnToList() throws {
    let page = try WebTestPage()
    try page.run(setup + """
      const search=$('search'), list=$('packages'), category=$('category');
      search.focus();
      search.value='app8';
      search.dispatchEvent(new Event('input'));
      pressKey('Enter');
      assert(inspector.dataset.key==='formula:app8' && !$('confirm').open,'Search opens details only');
      inspector.close();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      assert(document.activeElement===list,'Closing details resumes list navigation');
      pressKey('Escape');
      pressKey('Escape');
      assert(document.activeElement===search && !search.value,'Clear search before returning to list');
      pressKey('Escape');
      assert(document.activeElement===list,'Exit empty search');
      pressKey('s');
      category.focus();
      category.dispatchEvent(new Event('change'));
      assert(document.activeElement===category, 'Keyboard adjustment keeps filter focus');
      pressKey('Escape');
      assert(document.activeElement===list && $('pick-all'),'Escape leaves filter first');
      category.focus();
      category.dispatchEvent(new Event('pointerdown'));
      category.dispatchEvent(new Event('change'));
      assert(document.activeElement===list,'Pointer filter returns focus to list');
      $('direction').focus();
      $('direction').dispatchEvent(new MouseEvent('click',{detail:1,bubbles:true}));
      assert(document.activeElement===list,'Pointer sort returns focus to list');
      pressKey('Escape');
      assert(!$('pick-all'),'Escape now exits selection');

      const type = $('package-type');
      for (const value of ['formula', 'cask']) {
        type.value = value;
        type.dispatchEvent(new Event('change'));
        assert(Boolean(selected()) === (value === 'formula'), 'Only Formula has matches');
        type.focus();
        type.dispatchEvent(new Event('pointerdown'));
        assert(getComputedStyle(type).outlineStyle === 'none', 'No mouse focus ring');
        assert(pressKey('ArrowDown') && document.activeElement === list && type.value === value,
          'Closing an unchanged picker keeps the next arrow in the list, even without matches');
      }
      return true;
      """)
    XCTAssertTrue(page.messages.values.isEmpty)
  }

  func testSearchAndRemovingTheLastUpdateKeepAUsableKeyboardCursor() throws {
    let page = try WebTestPage(width: 480, height: 490)
    try page.run(setup + """
      $('library-filter').click();
      const search = $('search');
      search.focus();
      search.value = 'app';
      search.dispatchEvent(new Event('input'));
      assert(pressKey('ArrowDown') && selected()==='formula:app0' && document.activeElement===$('packages'),
        'Enter the list on the first match');
      assert(pressKey('ArrowDown') && selected()==='formula:app1', 'Next arrow moves normally');
      pressKey('PageDown');
      const id = selected(), top = packageScroller.scrollTop;
      $('updates-filter').click();
      openPackage(selected());
      setInventory({...snapshot, formulae:packages.map(p=>({...p,availableVersion:null}))});
      assert(state.filter==='all' && selected()===id && Math.abs(packageScroller.scrollTop-top)<2,'Last offer returns to saved Library position');
      inspector.close();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      assert(selected()===id && Math.abs(packageScroller.scrollTop-top)<2,'Closing details keeps the restored Library position');
      assert(!pressKey('Enter',{metaKey:true}) && !$('confirm').open,'Bulk shortcut ignores empty updates');
      setInventory(snapshot);
      assert(state.filter==='all','Refresh never pulls the reader away from Library');
      pressKey('Enter',{metaKey:true});
      assert(updateMode==='checking','Bulk shortcut only prepares a preview');
      return true;
      """)
    XCTAssertEqual((try page.nextMessage("prepare")["keys"] as? [String])?.count, 45)
    XCTAssertEqual(page.messages.values.count, 1)
  }

  func testVersionPagingUsesVisibleHeightAndSkipsProtectedRows() throws {
    let page = try WebTestPage(width: 540, height: 720)
    try page.run(setup + """
      const versions = Array.from({length:40}, (_, i) => ({
        name:'app0', version:i===3 ? '1234567890.'.repeat(12) : String(i), removable:i%3!==1, reason:'Kept'
      }));
      showPlan({operation:'version-cleanup',packages:versions}, false);
      const cursor = () => $('confirm-list').querySelector('.keyboard-row');
      const panel = document.querySelector('.confirm-scroll');
      const first = cursor();
      pressKey('PageDown');
      const next = cursor();
      assert(next.sectionRowIndex>1 && next.querySelector('input') &&
        next.offsetTop+next.offsetHeight-first.offsetTop <= panel.clientHeight-panel.querySelector('thead').offsetHeight,
        'Move one viewport through eligible versions, including wrapped rows');
      pressKey('PageUp');
      assert(cursor()===first && !$('confirm-list').querySelector(':checked'), 'Page back without selecting');
      return true;
      """)
  }

  func testVersionShortcutsOnlyAffectRemovableRowsInTheFrontDialog() throws {
    let page = try WebTestPage(width: 480, height: 520)
    try page.run(setup + """
      const pkg = {...packages[0], installedVersions:['1','2','3'], paths:['/test/app0']};
      setInventory({...snapshot,formulae:[pkg]});
      setRefreshState('idle');
      openPackage(pkg.id);
      assert(!pressKey('r',{metaKey:true}) && !pressKey('v',{metaKey:true}), 'Refresh and paste are not detail commands');
      pressKey('f');
      pressKey('v');
      const plan = {operation:'version-cleanup', token:'fixture', packages:['1','2','3'].map(version =>
        ({...pkg,version,removable:version!=='2',reason:'Kept'}))};
      receiveUpdate({kind:'plan',requestID:currentRequest.id,plan});
      const chosen = () => [...document.querySelectorAll('[data-remove-version]:checked')].map(i=>i.dataset.removeVersion).join();
      pressKey('ArrowDown'); pressKey(' '); pressKey(' ',{repeat:true});
      assert(chosen()==='3' && !$('start').disabled,'Skip protected versions and ignore held Space');
      pressKey('PageUp'); pressKey(' ');
      assert(chosen()==='1,3','Page up moves the cursor without changing checkbox focus');
      pressKey(' ');
      showNotice('Notice','Testing');
      assert(!selectPackageItems() && chosen()==='3','Another popup blocks the native Select All command');
      $('notice-ok').click();
      assert(selectPackageItems() && chosen()==='1,3','Native Select All keeps protected versions');
      pressKey('Enter');
      assert(updateMode==='confirming','No removal on plain Enter');
      pressKey('Enter',{metaKey:true});
      return true;
      """)
    try page.wait { page.messages.values.count >= 3 }
    XCTAssertEqual(page.messages.values[0]["kind"] as? String, "paths")
    XCTAssertEqual(page.messages.values[1]["action"] as? String, "prepareVersions")
    XCTAssertEqual(page.messages.values[2]["action"] as? String, "startVersions")
    XCTAssertEqual(page.messages.values[2]["versions"] as? [String], ["1","3"])
  }

  func testCancellingUpdatesResumesListNavigation() throws {
    let page = try WebTestPage()
    try page.run(setup + """
      $('updates-filter').click();
      pressKey('ArrowDown');
      const preview = () => receiveUpdate({kind:'plan', requestID:currentRequest.id, plan:{
        token:'preview', selectedCount:1, packages:[{...packages[2],reason:'Selected'}]
      }});
      pressKey('Enter');
      preview();
      $('cancel').click();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      assert(document.activeElement===$('packages') && selected()==='formula:app2' && pressKey('ArrowUp') && selected()==='formula:app0',
        'Cancel returns to the selected row and accepts an arrow immediately');

      pressKey('Enter',{metaKey:true});
      const requestID = currentRequest.id;
      const dialog = $('confirm');
      assert(requestID && dialog.open && updateMode==='checking','Bulk preview in progress');
      if (dialog.dispatchEvent(new Event('cancel',{cancelable:true}))) dialog.close();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      receiveUpdate({kind:'cancelled', requestID});
      assert(document.activeElement===$('packages') && pressKey('ArrowDown') && selected()==='formula:app2',
        'Escape during bulk preparation resumes list navigation');

      const button = document.querySelector('.package-row.selected [data-update]');
      button.focus();
      button.click();
      preview();
      assert(document.activeElement===$('confirm-title') && !$('confirm-copy').textContent,
        'A simple update opens without selecting a button or repeating the count');
      $('start').focus();
      assert(pressKey('Tab') && pressKey('Tab',{shiftKey:true}) && document.activeElement===$('start'),
        'Tab does not cycle confirmation buttons');
      assert(pressKey('Enter') && updateMode==='confirming','Plain Enter cannot approve the update');
      $('cancel').click();
      await waitFor(()=>!document.querySelector('dialog[open]'));
      assert(document.activeElement===packageScroller && pressKey('ArrowUp') && selected()==='formula:app0','Click cancellation resumes navigation');
      return true;
      """)
  }

  func testRefreshBlocksRowActionsButKeepsSpaceForDetails() throws {
    let page = try WebTestPage()
    try page.run(setup + """
      $('updates-filter').click();
      for (const queued of [false, true]) {
        if (queued) receiveUpdate({kind:'result',packages:[],verified:true,queue:{revision:1,keys:[packages[2].id]}});
        setRefreshState('refreshing');
        $('packages').focus({preventScroll:true});
        const action = document.querySelector('.selected .action button');
        assert(queued ? action.matches('[data-enqueue][aria-disabled="true"]') : action.matches('[data-update]:disabled'),
          'Refresh blocks the selected action');
        pressKey('Enter');
        assert(!inspector.open && !$('confirm').open,'Disabled actions do not open a dialog');
        pressKey(' ');
        assert(inspector.open && inspector.dataset.key===selected(),'Space still opens the selected package');
        inspector.close();
        await waitFor(()=>!document.querySelector('dialog[open]'));
        setRefreshState('idle');
      }
      return true;
      """)
    XCTAssertTrue(page.messages.values.isEmpty)
  }

  func testPageSizeTracksViewportAndEnterOnlyPreparesTheSelectedIdentity() throws {
    let page = try WebTestPage()
    try page.run(setup + """
      $('updates-filter').click();
      const table = document.querySelector('table');
      const rows = table.tBodies[0].rows;
      const step = Math.floor((innerHeight-table.tHead.getBoundingClientRect().bottom)/rows[0].getBoundingClientRect().height);
      pressKey('PageDown');
      assert(selected()===rows[step].dataset.key,'Visible row count determines the step');
      for(let i=0;i<15;i++) pressKey('PageDown');
      assert(selected()===rows[rows.length-1].dataset.key,'Clamp to last row');
      pressKey('Enter',{repeat:true});
      assert(!$('confirm').open,'Holding Enter does not submit');
      pressKey('Enter');
      assert($('confirm').open && updateMode==='checking','Use existing confirmation flow');
      return true;
      """)
    XCTAssertEqual(try page.nextMessage("prepare")["keys"] as? [String], ["formula:app88"])
    XCTAssertEqual(page.messages.values.count, 1)
  }
}
