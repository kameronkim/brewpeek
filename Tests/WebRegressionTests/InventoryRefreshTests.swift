import XCTest

final class InventoryRefreshTests: XCTestCase {
  func testNewPackageActionsRespectBusyStateDuringSearchAndEditing() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = {id:'formula:demo',name:'demo',type:'formula',direct:true,version:'2',
        installedVersions:['1','2'],availableVersion:'3'};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      setRefreshState('idle');
      notesReady=true;
      setUpdateMode('running');
      for (const value of ['none','demo']) {
        $('search').value=value;
        $('search').dispatchEvent(new Event('input'));
      }
      document.querySelector('.package-button').click();
      const checkActions = disabled => {
        for (const selector of ['.package-row [data-update]', '#package-detail [data-update]',
          '[data-uninstall]', '[data-version-cleanup]']) {
          assert(document.querySelector(selector)?.disabled===disabled, selector+' availability');
        }
      };
      checkActions(true);
      inspector.querySelector('[data-note-action="edit"]').click();
      assert(inspector.querySelector('.note-editor'), 'Note editor opened during the update');
      checkActions(true);
      setUpdateMode('ready');
      checkActions(false);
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
