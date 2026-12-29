import XCTest

final class InventoryRefreshTests: XCTestCase {
  func testHeaderFitsPackageCheckTimeAndAppUpdateStates() throws {
    for width in [480, 768, 1100] {
      let page = try WebTestPage(width: CGFloat(width))
      let positions = try XCTUnwrap(try page.run("""
        const now = new Date();
        now.setHours(10,24,0,0);
        setInventory({formulae:[],casks:[],taps:[],environment:{updated:'2000.01.01 01:01 KST'},
          updateCheck:{status:'succeeded',lastSuccessAt:now.toISOString()}},{refreshState:'idle'});
        const time = $('footer-updated');
        assert(time.textContent===(innerWidth<=640?'10:24 AM':(innerWidth<=800?'':'Last checked · ')+'Today, 10:24 AM'),
          'Adapt the timestamp to available space');
        assert(Boolean($('switch-view').offsetWidth)===(innerWidth>640),'Only hide the Tab hint at narrow widths');
        brewData.updateCheck.lastSuccessAt=new Date(2020,0,2,22,24).toISOString();
        refreshInventoryStatus();
        assert(time.textContent.includes('2020.01.02') && time.title===new Date(2020,0,2,22,24).toLocaleString(),'Keep the date for older reports');
        const tops = () => ['.brand', '#overview', '#search'].map(
          selector => document.querySelector(selector).getBoundingClientRect().top);
        const states = [
          [null], ['0.6.1'], ['0.6.1', '13', true],
          ['0.6.1', '13', false], ['0.6.1', '13', false, true], [null]
        ];
        return states.map(([version, id, enabled, installing]) => {
          setAppUpdateVersion(version, id, enabled, installing, '0.6.0');
          const mast = document.querySelector('.mast');
          assert(mast.scrollWidth <= mast.clientWidth && time.offsetWidth && time.scrollWidth<=time.clientWidth,
            'Versions and timestamp fit the header');
          return tops();
        });
        """) as? [[Double]])
      for position in positions.dropFirst() {
        XCTAssertEqual(position, positions[0], "Header layout at width \(width)")
      }
    }
  }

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
