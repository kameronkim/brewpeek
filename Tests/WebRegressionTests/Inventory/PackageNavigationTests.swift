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

  func testOpenUpdatesFromMenuRespectsDialogsAndEmptyLists() throws {
    let page = try WebTestPage()
    try page.run(WebTestPage.packageListSetup + """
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

  func testRemovedCursorAndOffscreenShortcutsStayOnTheVisiblePage() throws {
    let page = try WebTestPage(width: 480, height: 490)
    try page.run(WebTestPage.packageListSetup + """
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
    try page.run(WebTestPage.packageListSetup + """
      $('updates-filter').click();
      pressKey('PageDown');
      const updatePosition = packageScroller.scrollTop, updateID = selected();
      assert(updatePosition > 0, 'Start with Updates scrolled down');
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
      pressKey('S',{shiftKey:true});
      assert(state.scope==='all' && packageScroller.scrollTop===0, 'Changing scope resets Library');
      pressKey('Tab',{shiftKey:true});
      assert(state.filter==='updates' && selected()===updateID && Math.abs(packageScroller.scrollTop-updatePosition)<2,
        'Library scope changes preserve the Updates cursor and scroll position');
      pressKey('Tab');
      pressKey('PageDown');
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
    try page.run(WebTestPage.packageListSetup + """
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
    try page.run(WebTestPage.packageListSetup + """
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
    try page.run(WebTestPage.packageListSetup + """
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

  func testCancellingUpdatesResumesListNavigation() throws {
    let page = try WebTestPage()
    try page.run(WebTestPage.packageListSetup + """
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

  func testPageSizeTracksViewportAndEnterOnlyPreparesTheSelectedIdentity() throws {
    let page = try WebTestPage()
    try page.run(WebTestPage.packageListSetup + """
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
