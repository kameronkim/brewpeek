import XCTest

final class InventoryRefreshTests: XCTestCase {
  func testDirectIncludesRequestedFormulaeAndCasksWhileUpdatesUsesTheWholeInventory() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = (type, name, direct) => ({id:type+':'+name,type,name,direct,apps:[],version:'1'});
      const dependency = {...pkg('formula','library',false), availableVersion:'2'};
      setInventory({formulae:[pkg('formula','tool',true), dependency],
        casks:[pkg('cask','app',true),pkg('cask','helper',false),pkg('cask','legacy',null)], taps:[],environment:{}});
      const rows = () => [...document.querySelectorAll('.package-row')].map(r=>r.dataset.key).join(',');
      assert(rows()==='formula:tool,cask:app','Default includes only explicit installs of either kind');
      $('updates-filter').click();
      assert(rows()==='formula:library','Dependency updates remain accessible');
      document.querySelector('[data-filter="all"]').click();
      assert(rows().includes('cask:helper') && rows().includes('cask:legacy'),'All includes dependency and unknown installs');
      return true;
      """)
  }

  func testRefreshSearchSortAndSecurityPatchPreserveInventoryState() throws {
    let page = try WebTestPage()
    try page.fixture("InventoryRefresh")
    XCTAssertTrue(page.messages.values.isEmpty)
  }
}
