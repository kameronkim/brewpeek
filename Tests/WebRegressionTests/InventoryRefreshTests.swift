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

  func testEmptyDirectSearchOffersMatchesInAllWithTheSameCategory() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = (type, name, category, direct) => ({id:type+':'+name, type, name, category, direct, version:'1', apps:[]});
      const tool = pkg('formula', 'tool', 'CLI', true);
      const library = pkg('formula', 'lib-one', 'CLI', false);
      const helper = pkg('cask', 'lib-helper', 'Apps', false);
      const snapshot = {formulae:[tool,library],casks:[helper],taps:[],environment:{}};
      setInventory(snapshot);
      const offer = () => $('show-all-matches');
      const search = value => { $('search').value = value; $('search').dispatchEvent(new Event('input')); };
      const category = value => { $('category').value = value; $('category').dispatchEvent(new Event('change')); };
      category('Apps');
      search('  ');
      assert(!offer(), 'No suggestion for a blank search even when Direct is empty');
      category('all');
      search('tool');
      assert(!offer(), 'Existing direct results need no suggestion');
      search('missing');
      assert(!offer(), 'No matches anywhere');
      search(' LiB ');
      assert(offer()?.textContent === 'Show 2 matches in All', 'Counts both package types');
      assert($('packages').querySelectorAll('.empty').length === 1, 'One empty state');
      category('CLI');
      assert(offer()?.textContent === 'Show 1 match in All', 'Counts within category');
      search('helper');
      assert(!offer(), 'A match outside the category is excluded');
      search(' LiB ');
      offer().focus();
      setInventory({...snapshot,formulae:[tool,library,pkg('formula','lib-two','CLI',false)]});
      assert(offer()?.textContent === 'Show 2 matches in All' && document.activeElement === offer(), 'Refresh updates count and preserves focus');
      offer().click();
      const all = document.querySelector('[data-filter="all"]');
      assert(all.getAttribute('aria-pressed') === 'true' && document.activeElement === all, 'Moves selection and focus to All');
      assert($('search').value === ' LiB ' && $('category').value === 'CLI', 'Preserves original search and category');
      assert([...document.querySelectorAll('.package-row')].map(row => row.dataset.key).join(',') === 'formula:lib-one,formula:lib-two', 'Shown rows match the offer');
      assert(!offer(), 'No further offer in All');
      return true;
      """)
  }
}
