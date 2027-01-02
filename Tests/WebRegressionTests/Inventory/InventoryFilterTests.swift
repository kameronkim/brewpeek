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
      const options = () => [...$('scope-menu').querySelectorAll('button:not([hidden])')].map(o => o.value).join(',');
      assert(state.filter === 'updates' && rows() === 'formula:library', 'Open Updates when offers exist');
      const positions = () => ['package-type','category','sort','direction'].map(id => $(id).getBoundingClientRect().left).join(',');
      const initial = positions();
      tab('notes');
      assert($('scope-readout').hidden && positions()===initial,'Manage notes replaces scope without shifting filters');
      tab('all');
      assert(!$('scope-readout').hidden && $('scope-label').textContent==='Direct 2' && positions()===initial,
        'Library shows the active scope without shifting filters');
      assert($('library-filter').querySelector('b').textContent==='4','Library keeps the installed total in Direct scope');
      assert(document.querySelector('.segments [aria-pressed=true]').dataset.filter === 'all' &&
        $('scope-picker').value === 'direct' && rows() === 'cask:app,formula:tool','Library defaults to direct installs');
      assert(options() === 'all,direct,leaf,dependency','All browsing scopes available');
      $('search').focus();
      assert(!pressKey('s') && !pressKey('S',{shiftKey:true}) && state.scope==='direct','Allow typing in search');
      focusPackageList();
      for (const next of ['leaf','dependency','all','direct']) {
        assert(pressKey('s') && state.scope===next && positions()===initial,'Cycle without moving filters: '+next);
      }
      pressKey('s',{repeat:true});
      assert(state.scope==='direct' && !isPickingUpdates(),'Ignore a held S in Library');
      pressKey('S',{shiftKey:true});
      pressKey('S',{shiftKey:true});
      assert(state.scope==='dependency','Reverse wraps from All to Dependency');
      chooseScope('direct');
      const report = findings => ({status:'succeeded',report:{findings}});
      setSecurityCheck(report([{formula:'library',vulnerabilities:[{id:'fixture'}]}]),'scope',1);
      tab('security');
      assert($('scope-menu').hidden && rows()==='formula:library','Security includes findings outside Direct');
      setSecurityCheck(report([]),'scope',2);
      assert(state.filter==='all' && !$('scope-picker').hidden && $('scope-picker').value === 'direct',
        'Last finding removed restores browsing scope');
      tab('updates');
      assert($('scope-menu').hidden && rows()==='formula:library','Review includes dependency updates');
      tab('all');type('cask');
      assert(!$('scope-picker').hidden && options()==='all,direct' && rows()==='cask:app','Direct casks only');
      $('scope-readout').click();
      assert(rows()==='cask:app,cask:legacy' && document.activeElement===$('packages'),'Click cycles to All casks');
      pressKey('s');
      assert(state.scope==='direct','Skip Formula scopes for Casks');
      pressKey('S',{shiftKey:true});
      assert(state.scope==='all','Cycle Cask scopes in reverse');
      type('all');
      chooseScope('leaf');
      assert(rows()==='formula:tool','Leaf is formula-only');
      chooseScope('dependency');
      assert(rows()==='formula:library','Dependency excludes leaves and casks');
      type('cask');
      assert($('scope-picker').value === 'all' && rows()==='cask:app,cask:legacy','Formula-only scope suspended for Cask');
      type('formula');
      assert($('scope-picker').value === 'dependency' && rows()==='formula:library','Previous scope restored');
      setInventory({formulae:[],casks:[],taps:[],environment:{}});
      tab('all');
      const withoutUpdates = positions();
      tab('notes');
      assert($('manage-notes').offsetWidth && positions()===withoutUpdates,'Stable filters without updates');
      return true;
      """)
  }

  func testCompactFiltersAndNotesShortcut() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      const pkg = {id:'formula:tool',name:'tool',type:'formula',direct:true,version:'1',availableVersion:'2'};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      const update = $('update-all').getBoundingClientRect();
      const toggle=$('filters-button'), filters=$('package-filters');
      assert(toggle.offsetWidth && !filters.offsetWidth && $('environment').contains($('overview')),
        'Compact filters start collapsed and the overview is in Environment');
      toggle.click();
      assert(filters.offsetWidth && toggle.getAttribute('aria-expanded')==='true','Show compact filters');
      assert([...filters.querySelectorAll('select')].every(control => control.offsetHeight === $('category').offsetHeight),
        'Uniform filter height');
      $('scope-picker').click();
      assert(document.activeElement.value==='direct' && !$('scope-menu').hidden,'Focus the active Library scope');
      pressKey('ArrowUp'); pressKey('Enter');
      assert($('scope-menu').hidden && document.activeElement===$('packages'),'Choosing a scope returns to list');
      toggle.focus();
      toggle.dispatchEvent(new MouseEvent('click',{detail:1}));
      assert(document.activeElement===$('packages'),'Collapsing filters by mouse returns to list');
      assert(filters.hidden && $('filter-count').textContent==='' && state.scope==='all',
        'Library scope is separate from compact filters');
      $('notes-filter').click();
      const notes = $('manage-notes').getBoundingClientRect();
      const bulkInNotes = bulk.getBoundingClientRect();
      assert(notes.width && bulkInNotes.width && bulkInNotes.left - notes.right >= 16 &&
        update.right===bulkInNotes.right && update.top===bulkInNotes.top &&
        Math.abs(bulkInNotes.top+bulkInNotes.height/2-notes.top-notes.height/2)<1,
        'Manage notes sits left of Update all without moving it on compact screens');
      $('scope-picker').click();
      assert(state.filter==='all' && !$('scope-menu').hidden && bulk.offsetWidth,'Arrow restores Library from Notes');
      assert([...$('scope-menu').querySelectorAll('small')].map(n=>n.textContent).join() === '1,1,0,1',
        'Show counts for All, Direct, Leaf and Dependency');
      pressKey('ArrowDown'); pressKey('Escape');
      assert(state.scope==='all' && $('scope-menu').hidden,'Escape preserves the selected scope');
      $('notes-filter').click();
      $('search').focus();
      assert(!pressKey('m') && !$('notes-library').open,'Typing in search keeps the library closed');
      focusPackageList();
      assert(pressKey('m') && $('notes-library').open,'Manage notes works with collapsed filters and no rows');
      return true;
      """)
  }

  func testLibraryActionsStayOnTheTabRowAboveCompactWidth() throws {
    let page = try WebTestPage(width: 641)
    try page.run("""
      const formulae = Array.from({length:120}, (_,i) => ({
        id:'formula:p'+i, name:'p'+i, type:'formula', version:'1', leaf:false,
        availableVersion:i<12 ? '2' : undefined
      }));
      for (const p of formulae.slice(0,10)) packageNotes.set(p.id,'Note');
      setInventory({formulae,casks:[],taps:[],environment:{}});
      const update = bulk.getBoundingClientRect();
      chooseScope('dependency');
      const actions = $('update-actions').getBoundingClientRect();
      const tabs = document.querySelector('.segments').getBoundingClientRect();
      assert(actions.left - tabs.right >= 16 && bulk.getBoundingClientRect().top === update.top,
        'Dependency count leaves space between tabs and actions without wrapping Update all');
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
      assert(!offer() && $('scope-label').textContent==='Direct 0', 'No matches anywhere');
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
      assert($('scope-label').textContent==='All 2', 'Count follows category, search and scope');
      $('scope-readout').click();
      assert($('scope-label').textContent==='Direct 0','Cycle within the current search');
      pressKey('S',{shiftKey:true});
      assert($('search').value === ' LiB ' && $('category').value === 'CLI', 'Preserves original search and category');
      assert([...document.querySelectorAll('.package-row')].map(row => row.dataset.key).join(',') === 'formula:lib-one,formula:lib-two', 'Shown rows match the offer');
      assert(!offer(), 'No further offer in All');
      return true;
      """)
  }
}
