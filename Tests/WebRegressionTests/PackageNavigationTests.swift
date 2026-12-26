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
    app.inventoryRefreshState = "refreshing"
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
    const press=(key,options={},target=document.activeElement)=>{
      const event = new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true,...options});
      target.dispatchEvent(event);
      return event.defaultPrevented;
    };
    const selected=()=>document.querySelector('.package-row.selected')?.dataset.key;
    """

  func testTabSwitchesViewsAndRestoresListCursorWithoutTrappingControls() throws {
    let page = try WebTestPage(width: 480, height: 490)
    try page.run(setup + """
      $('updates-filter').click();
      assert(press('Tab') && state.filter==='all','Updates to Library');
      press('PageDown');
      const position=scrollY, id=selected();
      assert(position>0 && id!=='formula:app0','Page down moves both cursor and list');
      press('Tab');
      assert(state.filter==='notes' && selected()==='formula:app3','Notes show annotated packages');
      press('Tab');
      assert(state.filter==='updates','Forward wrap');
      press('Tab',{shiftKey:true});
      assert(state.filter==='notes','Reverse wrap');
      press('Tab',{shiftKey:true});
      assert(state.filter==='all' && selected()===id && Math.abs(scrollY-position)<2,'Return to previous position');
      press('PageUp');
      assert(selected()==='formula:app0' && scrollY===0,'Return to first page');
      press('ArrowDown');
      assert(selected()==='formula:app1','Arrow selects the next visible package');
      press(' ');
      assert(inspector.open && inspector.dataset.key===selected(),'Space inspects the selected package');
      press('Tab');
      assert(inspector.open && state.filter==='all' && inspector.contains(document.activeElement),'Tab stays inside dialog');
      inspector.close();
      await waitFor(()=>!popupScroll);
      for(const el of [$('search'),$('category'),$('refresh')]){
        el.focus();
        assert(!press('Tab',{},el) && state.filter==='all','Controls retain their own Tab behavior');
      }
      $('packages').focus();
      assert(!press('Tab',{isComposing:true}) && !press('Tab',{ctrlKey:true}),'IME and system shortcuts');
      setSecurityCheck({status:'succeeded',report:{findings:[{formula:'app3',vulnerabilities:[{id:'fixture'}]}]}},'a',1);
      $('security-filter').click();
      press('Tab');
      assert(state.filter==='notes','Review is not a fourth tab');
      setInventory({...snapshot,formulae:packages.map(p=>({...p,availableVersion:null}))});
      press('Tab');
      assert(state.filter==='all' && $('updates-filter').hidden,'Skip empty updates');
      press('Tab',{shiftKey:true});
      assert(state.filter==='notes','Only two tabs remain');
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
      assert(press('ArrowDown') && selected()==='formula:app1', 'Same matches still allow movement');
      press('PageDown');
      const id = selected(), top = scrollY;
      $('updates-filter').click();
      setInventory({...snapshot, formulae:packages.map(p=>({...p,availableVersion:null}))});
      assert(state.filter==='all' && selected()===id && Math.abs(scrollY-top)<2,'Last offer returns to saved Library position');
      assert(!press('Enter',{metaKey:true}) && !$('confirm').open,'Bulk shortcut ignores empty updates');
      setInventory(snapshot);
      assert(state.filter==='all','Refresh never pulls the reader away from Library');
      press('Enter',{metaKey:true});
      assert(updateMode==='checking','Bulk shortcut only prepares a preview');
      return true;
      """)
    XCTAssertEqual((try page.nextMessage("prepare")["keys"] as? [String])?.count, 45)
    XCTAssertEqual(page.messages.values.count, 1)
  }

  func testCancellingKeyboardUpdatesReturnsToTheListAndClicksReturnToTheButton() throws {
    let page = try WebTestPage()
    try page.run(setup + """
      $('updates-filter').click();
      press('ArrowDown');
      const preview = () => receiveUpdate({kind:'plan', requestID:currentRequest.id, plan:{
        token:'preview', selectedCount:1, packages:[{...packages[2],reason:'Selected'}]
      }});
      press('Enter');
      preview();
      $('cancel').click();
      await waitFor(()=>!popupScroll);
      assert(document.activeElement===$('packages') && selected()==='formula:app2' && press('ArrowUp') && selected()==='formula:app0',
        'Cancel returns to the selected row and accepts an arrow immediately');

      press('Enter',{metaKey:true});
      const requestID = currentRequest.id;
      const dialog = $('confirm');
      assert(requestID && dialog.open && updateMode==='checking','Bulk preview in progress');
      if (dialog.dispatchEvent(new Event('cancel',{cancelable:true}))) dialog.close();
      await waitFor(()=>!popupScroll);
      receiveUpdate({kind:'cancelled', requestID});
      assert(document.activeElement===$('packages') && press('ArrowDown') && selected()==='formula:app2',
        'Escape during bulk preparation resumes list navigation');

      const button = document.querySelector('.package-row.selected [data-update]');
      button.click();
      preview();
      $('cancel').click();
      await waitFor(()=>!popupScroll);
      assert(document.activeElement===button,'A clicked update returns focus to its button');
      return true;
      """)
  }

  func testPageSizeTracksViewportAndEnterOnlyPreparesTheSelectedIdentity() throws {
    let page = try WebTestPage()
    try page.run(setup + """
      $('updates-filter').click();
      const table = document.querySelector('table');
      const rows = table.tBodies[0].rows;
      const step = Math.floor((innerHeight-table.tHead.getBoundingClientRect().bottom)/rows[0].getBoundingClientRect().height);
      press('PageDown');
      assert(selected()===rows[step].dataset.key,'Visible row count determines the step');
      for(let i=0;i<15;i++) press('PageDown');
      assert(selected()===rows[rows.length-1].dataset.key,'Clamp to last row');
      press('Enter',{repeat:true});
      assert(!$('confirm').open,'Holding Enter does not submit');
      press('Enter');
      assert($('confirm').open && updateMode==='checking','Use existing confirmation flow');
      return true;
      """)
    XCTAssertEqual(try page.nextMessage("prepare")["keys"] as? [String], ["formula:app88"])
    XCTAssertEqual(page.messages.values.count, 1)
  }
}
