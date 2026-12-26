import XCTest

final class InventoryRefreshTests: XCTestCase {
  func testNewPackageActionsRespectBusyStateDuringSearchAndEditing() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = {id:'formula:demo',name:'demo',type:'formula',direct:true,version:'2',
        installedVersions:['1','2'],availableVersion:'3'};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      inventoryRefreshState='idle';
      setUpdateMode('running');
      for (const value of ['none','demo']) {
        $('search').value=value;
        $('search').dispatchEvent(new Event('input'));
      }
      document.querySelector('.package-button').click();
      const buttons = () => [...$('packages').querySelectorAll('[data-update],[data-uninstall],[data-version-cleanup]')];
      assert(buttons().length===4 && buttons().every(b=>b.disabled), 'New actions respect active operation');
      refreshNoteEditor(pkg.id);
      assert(buttons().length===4 && buttons().every(b=>b.disabled), 'Edited details stay disabled');
      setUpdateMode('ready');
      assert(buttons().every(b=>!b.disabled), 'Reenable after completion');
      return true;
      """)
  }

  func testAdditionalTapsVisibilityTracksInventory() throws {
    let page = try WebTestPage()
    try page.run("""
      const data = {formulae:[], casks:[], taps:[], environment:{}};
      $('show-environment').click();
      const section = $('environment-taps');
      for (const taps of [[], ['vendor/tools'], []]) {
        setInventory({...data, taps});
        assert((section.getClientRects().length > 0) === (taps.length > 0), 'Show the section only when populated');
        assert($('taps-list').textContent === taps.join(''), 'Replace the displayed taps');
      }
      return true;
      """)
  }

  func testRefreshSearchSortAndSecurityPatchPreserveInventoryState() throws {
    let page = try WebTestPage()
    try page.fixture("InventoryRefresh")
    XCTAssertTrue(page.messages.values.isEmpty)
  }
}
