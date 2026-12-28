import XCTest
@testable import BrewPeek

final class InventoryFilterTests: XCTestCase {
  func testCategoryIconsMatchCatalogAndAppCategories() throws {
    let catalog = try JSONDecoder().decode(PackageCategory.Catalog.self, from: Data(PackageResources.PackageCategories_json))
    var categories = Set(CaskApps.categoriesByKind.values)
    categories.formUnion(catalog.formula.keys)
    categories.formUnion(catalog.cask.keys)
    categories.formUnion(catalog.caskPrefixes.values)
    categories.formUnion(catalog.keywords.map(\.category))
    categories.insert("Other")

    let page = try WebTestPage()
    let icons = try XCTUnwrap(page.run("return [...categoryIcons.keys()]") as? [String])
    XCTAssertEqual(categories.sorted(), icons.sorted())
  }

  func testCategoryIconsFollowFiltersAndKeepPackageType() throws {
    let page = try WebTestPage(width: 540, height: 720)
    try page.run("""
      const pkg = (type, name, category) => ({id:type+':'+name,type,name,category,direct:true,version:'1',apps:[]});
      setInventory({formulae:[pkg('formula','ssl','Security'),pkg('formula','tool','Unknown')],
        casks:[pkg('cask','assistant','AI'),pkg('cask','art','Graphics & Design')],taps:[],environment:{}});
      const labels = () => [...document.querySelectorAll('.package-symbol')].map(icon=>icon.getAttribute('aria-label'));
      assert(labels().join('|')==='Cask · Graphics & Design|Cask · AI|Formula · Security|Formula · Other',
        'Accessible names identify both package kind and category');
      $('category').value='AI';
      $('category').dispatchEvent(new Event('change'));
      const icon=document.querySelector('.package-symbol');
      const bounds=icon.getBoundingClientRect(), cell=icon.closest('td').getBoundingClientRect();
      assert(labels().join()==='Cask · AI' && icon.querySelector('path').getBBox().width>0 &&
        bounds.width>0 && bounds.height>0 && bounds.left>=cell.left && bounds.right<=cell.right &&
        bounds.top>=cell.top && bounds.bottom<=cell.bottom, 'Filtered icon fits the compact row');
      return true;
      """)
  }

  func testPackageScopeAcrossTabs() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = (type, name, direct, leaf = false) => ({id:type+':'+name,type,name,direct,leaf,apps:[],version:'1'});
      const library = {...pkg('formula','library',false), availableVersion:'2'};
      setInventory({snapshotID:'scope',formulae:[pkg('formula','tool',true,true), library],
        casks:[pkg('cask','app',true),pkg('cask','legacy',null)], taps:[],environment:{}});
      const rows = () => [...document.querySelectorAll('.package-row')].map(r => r.dataset.key).join(',');
      const type = value => {
        $('package-type').value=value;
        $('package-type').dispatchEvent(new Event('change'));
      };
      const tab = value => document.querySelector('[data-filter="' + value + '"]').click();
      const options = () => [...$('scope-picker').options].map(o => o.value).join(',');
      assert(state.filter === 'updates' && rows() === 'formula:library', 'Open Updates when offers exist');
      tab('all');
      assert(document.querySelector('.segments [aria-pressed=true]').dataset.filter === 'all' &&
        $('scope-picker').value === 'direct' && rows() === 'cask:app,formula:tool','Library defaults to direct installs');
      assert(options() === 'all,direct,leaf,dependency','All browsing scopes available');
      const report = findings => ({status:'succeeded',report:{findings}});
      setSecurityCheck(report([{formula:'library',vulnerabilities:[{id:'fixture'}]}]),'scope',1);
      tab('security');
      assert($('scope-picker').hidden && rows()==='formula:library','Security includes findings outside Direct');
      setSecurityCheck(report([]),'scope',2);
      assert(state.filter==='all' && !$('scope-picker').hidden && $('scope-picker').value === 'direct',
        'Last finding removed restores browsing scope');
      tab('updates');
      assert($('scope-picker').hidden && rows()==='formula:library','Review includes dependency updates');
      tab('all');type('cask');
      assert(!$('scope-picker').hidden && options()==='all,direct' && rows()==='cask:app','Direct casks only');
      chooseScope('all');
      assert(rows()==='cask:app,cask:legacy','All casks include unknown install origins');
      type('all');
      chooseScope('leaf');
      assert(rows()==='formula:tool','Leaf is formula-only');
      chooseScope('dependency');
      assert(rows()==='formula:library','Dependency excludes leaves and casks');
      type('cask');
      assert($('scope-picker').value === 'all' && rows()==='cask:app,cask:legacy','Formula-only scope suspended for Cask');
      type('formula');
      assert($('scope-picker').value === 'dependency' && rows()==='formula:library','Previous scope restored');
      return true;
      """)
  }

  func testFilterFocusAndNarrowLayout() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      const formulae = ['alpha', 'beta'].map(name => ({id:'formula:'+name,type:'formula',name,direct:true,version:'1'}));
      setInventory({formulae,casks:[],taps:[],environment:{}});
      const toggle=$('filters-button'), filters=$('package-filters');
      assert(toggle.offsetWidth && !filters.offsetWidth && $('environment').contains($('overview')),
        'Compact filters start collapsed and the overview is in Environment');
      toggle.click();
      assert(filters.offsetWidth && toggle.getAttribute('aria-expanded')==='true','Show compact filters');
      const trigger=$('scope-picker');
      for (const control of filters.querySelectorAll('select')) {
        control.focus();
        if (control === $('sort')) control.value = 'version';
        control.dispatchEvent(new Event('change'));
        assert(document.activeElement===control && control.offsetHeight===trigger.offsetHeight,'Uniform keyboard focus and height');
        pressKey('Escape');
        assert(document.activeElement===$('packages'),'Escape returns to list');
        control.focus();
        control.dispatchEvent(new Event('pointerdown'));
        assert(getComputedStyle(control).outlineStyle === 'none','No mouse focus ring');
        assert(pressKey('ArrowDown'),'Next arrow navigates the list');
        assert(document.activeElement===$('packages'),'Closing an unchanged filter returns to list');
      }
      const category=$('category').getBoundingClientRect(), scope=trigger.getBoundingClientRect();
      assert(Math.abs(category.top-scope.top)<1 && category.right<=scope.left && scope.right<=innerWidth,'Both filters fit side by side');
      $('sort').value = 'name';
      $('sort').dispatchEvent(new Event('change'));
      chooseScope('all');
      toggle.focus();
      toggle.dispatchEvent(new MouseEvent('click',{detail:1}));
      assert(document.activeElement===$('packages'),'Collapsing filters by mouse returns to list');
      assert(filters.hidden && $('filter-count').textContent==='1' && state.scope==='all',
        'Collapsing filters keeps the chosen scope and indicates an active filter');
      $('notes-filter').click();
      $('search').focus();
      assert(!pressKey('m') && !$('notes-library').open,'Typing in search keeps the library closed');
      focusPackageList();
      assert(pressKey('m') && $('notes-library').open,'Manage notes works with collapsed filters and no rows');
      return true;
      """)
  }

  func testVersionSortUsesTheVisibleColumnAcrossWindowSizes() throws {
    let page = try WebTestPage(width: 510)
    try page.run("""
      const pkg = (name,version,availableVersion) => ({
        id:'formula:'+name, name, version, availableVersion, type:'formula', direct:true
      });
      setInventory({formulae:[pkg('a','10.0'),pkg('b','2.0'),pkg('c','1.0','4.0')],casks:[],taps:[],environment:{}});
      $('library-filter').click();
      window.versionHeader = () => document.querySelector('[data-sort="availableVersion"]');
      window.shown = () => [...document.querySelectorAll('.available')].map(cell=>cell.innerText.trim()).join(',');
      const firstRow = document.querySelector('.package-row');
      versionHeader().click();
      assert(firstRow.isConnected && firstRow.nextElementSibling === null, 'Move the existing row with its icon');
      assert(shown()==='2.0,4.0,10.0','Sort the mixed Version column numerically, got '+shown());
      $('direction').click();
      assert(shown()==='10.0,4.0,2.0','Descending mixed versions');
      versionHeader().click();
      return true;
      """)
    // WebKit can reserve a scrollbar gutter inside the window width.
    page.resize(width: 720)
    try page.run("""
      await waitFor(()=>document.querySelector('.installed').offsetWidth>0 && shown()==='—,—,4.0');
      await waitFor(()=>!$('package-filters').hidden && document.querySelector('.overview').contains($('overview')));
      assert(!$('filters-button').offsetWidth && $('sort').selectedOptions[0].textContent==='Available' &&
        document.activeElement===versionHeader(), 'Wide Available keeps its own sort and focus');
      return true;
      """)
    page.resize(width: 640)
    try page.run("""
      await waitFor(()=>document.querySelector('.installed').offsetWidth===0 && shown()==='2.0,4.0,10.0');
      await waitFor(()=>$('package-filters').hidden);
      $('filters-button').click();
      assert($('sort').selectedOptions[0].textContent==='Version','The menu matches the narrow column');
      $('sort').value='version';
      $('sort').dispatchEvent(new Event('change'));
      assert(shown()==='4.0,2.0,10.0','The Installed option still sorts by installed values');
      return true;
      """)
  }

  func testSortAppliesQueuedSearchBeforeReusingRows() throws {
    let page = try WebTestPage()
    try page.run("""
      const formulae = Array.from({length:300}, (_,i) => ({
        id:'formula:p'+i, type:'formula', name:'p'+i, direct:true, version:String(i)
      }));
      setInventory({formulae,casks:[],taps:[],environment:{}});
      $('library-filter').click();
      $('search').value = 'p29';
      $('search').dispatchEvent(new Event('input'));
      document.querySelector('[data-sort="name"]').click();
      const rows = document.querySelectorAll('.package-row');
      assert(rows.length === 11 && rows[0].dataset.key === 'formula:p299' &&
        rows[0].querySelector('.package-name mark'), 'Apply the latest search and sort together');
      return true;
      """)
  }

  func testCompactVersionOrderKeepsTheFirstPage() throws {
    let page = try WebTestPage(width: 800, height: 490)
    try page.run("""
      const formulae = Array.from({length:90}, (_,i) => ({
        id:'formula:p'+i, type:'formula', name:'p'+i, direct:true, version:String(90-i)
      }));
      setInventory({formulae,casks:[],taps:[],environment:{}});
      document.querySelector('[data-sort="availableVersion"]').click();
      assert(packageScroller.scrollTop===0 && selectedPackageID==='formula:p0','Wide order starts at p0');
      return true;
      """)
    page.resize(width: 480, height: 490)
    try page.run("""
      await waitFor(()=>document.querySelector('.package-row').dataset.key==='formula:p89');
      assert(packageScroller.scrollTop===0 && selectedPackageID==='formula:p89','Compact order starts at p89');
      return true;
      """)
  }

  func testLargeSearchCoalescesInputAndKeepsRowsWhenMatchesStayTheSame() throws {
    let page = try WebTestPage()
    try page.run("""
      const formulae = Array.from({length:300}, (_, i) => ({
        id:'formula:bench-'+i, type:'formula', name:'bench-'+i, version:'1', direct:true,
        category:'Tools', description:'Bench <sample>', apps:[]
      }));
      setInventory({formulae,casks:[],taps:[],environment:{}});
      const row = document.querySelector('.package-row');
      const input = q => { $('search').value=q; $('search').dispatchEvent(new Event('input')); };
      let renders=0;
      const original=renderPackageList;
      renderPackageList=(...args)=>{renders++;return original(...args)};
      const queuedSearchHandled = () => new Promise(resolve =>
        searchQueue.port1.addEventListener('message', resolve, {once:true}));
      input('be'); input('benc');
      await queuedSearchHandled();
      assert(renders===1 && row.isConnected, 'One search keeps the existing rows');
      assert(row.querySelector('.package-name mark').textContent==='benc' &&
        row.querySelector('.description mark').textContent==='Benc', 'Latest query updates both highlights');
      input('bench-299');
      setInventory({formulae:formulae.slice(0,10),casks:[],taps:[],environment:{}});
      await queuedSearchHandled();
      assert(renders===2 && !document.querySelector('.package-row'), 'Snapshot consumes pending search');
      return true;
      """)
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
      assert(offer()?.textContent === 'Show 2 matches in all installs', 'Counts both package types');
      assert($('packages').querySelectorAll('.empty').length === 1, 'One empty state');
      category('CLI');
      assert(offer()?.textContent === 'Show 1 match in all installs', 'Counts within category');
      search('helper');
      assert(!offer(), 'A match outside the category is excluded');
      search(' LiB ');
      $('package-type').value = 'formula';
      $('package-type').dispatchEvent(new Event('change'));
      offer().focus();
      setInventory({...snapshot,formulae:[tool,library,pkg('formula','lib-two','CLI',false)]});
      assert(offer()?.textContent === 'Show 2 matches in all installs' && document.activeElement === offer(), 'Refresh updates count and preserves focus');
      offer().click();
      assert($('package-type').value === 'formula' &&
        $('scope-picker').value === 'all' && document.activeElement === $('scope-picker'), 'Broadens scope within the same tab and focuses the control');
      assert($('search').value === ' LiB ' && $('category').value === 'CLI', 'Preserves original search and category');
      assert([...document.querySelectorAll('.package-row')].map(row => row.dataset.key).join(',') === 'formula:lib-one,formula:lib-two', 'Shown rows match the offer');
      assert(!offer(), 'No further offer in All');
      return true;
      """)
  }
}
