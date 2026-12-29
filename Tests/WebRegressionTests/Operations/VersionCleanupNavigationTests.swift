import XCTest

final class VersionCleanupNavigationTests: XCTestCase {
  private let setup = """
    const pkg = {id:'formula:app0', type:'formula', name:'app0', direct:true, version:'1',
      installedVersions:['1','2','3'], paths:['/test/app0']};
    setInventory({formulae:[pkg],casks:[],environment:{},taps:[],snapshotID:'a'});
    setRefreshState('idle');
    """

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
}
