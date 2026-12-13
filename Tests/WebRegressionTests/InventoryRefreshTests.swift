import XCTest
@testable import BrewPeek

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
      assert(buttons().length===3 && buttons().every(b=>b.disabled), 'New actions respect active operation');
      refreshNoteEditor(pkg.id);
      assert(buttons().length===3 && buttons().every(b=>b.disabled), 'Edited details stay disabled');
      setUpdateMode('ready');
      assert(buttons().every(b=>!b.disabled), 'Reenable after completion');
      return true;
      """)
  }

  func testAdditionalTapsVisibilityTracksInventory() throws {
    let page = try WebTestPage()
    try page.run("""
      const data = {formulae:[], casks:[], taps:[], environment:{}};
      const section = $('environment-taps');
      for (const taps of [[], ['vendor/tools'], []]) {
        setInventory({...data, taps});
        assert((section.getClientRects().length > 0) === (taps.length > 0), 'Show the section only when populated');
        assert($('taps-list').textContent === taps.join(''), 'Replace the displayed taps');
      }
      return true;
      """)
  }

  @MainActor func testCompletedVersionCheckIsDeliveredWhenPageLoadsAgain() throws {
    let suite = "BrewPeek.AppUpdateWebTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = DesktopApp(output: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
      preferences: defaults)
    app.appUpdates = AppUpdateCheck(preferences: defaults, installedBuild: "11", cacheKey: { "appVersionCheck.fixture" }) { $0(.available(AppRelease(version: "0.6.1", build: "12", downloadable: true))) }
    app.appUpdates.check(manual: false) { _, _ in }
    for _ in 0..<2 {
      let page = try WebTestPage()
      app.web = page.web
      XCTAssertEqual(try page.run("return $('app-update-version').hidden") as? Bool, true)
      app.webView(page.web, didFinish: nil)
      XCTAssertEqual(try page.run("return $('app-update-version').textContent") as? String, "0.6.1 available")
    }
  }

  func testAppVersionBadgeIsIndependentOfPackageUpdatesAndRefresh() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      const label = $('app-update-version'), brand = document.querySelector('.brand');
      assert(label.hidden, 'No release on first render');
      const pkg = {id:'formula:demo',type:'formula',name:'demo',version:'1',category:'Tools'};
      const data = {formulae:[pkg],casks:[],taps:[],environment:{}};
      setInventory(data);
      $('search').focus();
      const current = $('app-current-version');
      setAppUpdateVersion(null, null, false, false, '0.6.0');
      assert(!current.hidden && current.textContent === '0.6.0' && label.hidden, 'Show installed version alone');
      setAppUpdateVersion('0.6.1', null, false, false, '0.6.0');
      assert(current.href === 'https://github.com/kameronkim/brewpeek/releases/tag/v0.6.0',
        'Installed version has its own release notes');
      assert(!label.hidden && label.textContent === '0.6.1 available', 'New app release');
      const notes = label.querySelector('a');
      assert(notes.href === 'https://github.com/kameronkim/brewpeek/releases/tag/v0.6.1',
        'Open the exact release, not the latest one');
      assert(notes.getAttribute('aria-label').includes('release notes'), 'Identify release notes');
      setAppUpdateVersion('../other');
      assert(!notes.hasAttribute('href'), 'Unexpected version stays plain text');
      setAppUpdateVersion('0.6.2');
      assert(notes.href.endsWith('/tag/v0.6.2'), 'Refresh the link when the offer changes');
      assert(label.getBoundingClientRect().left >= brand.getBoundingClientRect().right &&
        label.getBoundingClientRect().top < brand.getBoundingClientRect().bottom, 'Beside BREWPEEK');
      assert($('updates-filter').hidden && document.activeElement === $('search'), 'Independent of package filters and focus');
      setInventory({...data,formulae:[{...pkg,availableVersion:'2'}]});
      assert(!label.hidden && $('updates-filter').textContent === 'Updates 1', 'Survives inventory replacement');
      setAppUpdateVersion('0.6.1', '13', true);
      const install = $('app-update-install');
      assert(!install.hidden && install.textContent === 'Update' && install.getAttribute('aria-label') === 'Update BrewPeek',
        'Name the app update separately from package updates');
      setAppUpdateVersion(null, null, false, false, '0.6.0');
      assert(!current.hidden && current.textContent === '0.6.0', 'Keep current version after offer clears');
      assert(!notes.hasAttribute('href') && !notes.hasAttribute('aria-label'), 'Remove the old release link');
      assert(label.hidden && label.textContent === '' && !$('updates-filter').hidden, 'Clears only the app version');
      return true;
      """)
  }

  func testAppUpdateStatesKeepTheHeaderInPlace() throws {
    for width in [480, 768, 1100] {
      let page = try WebTestPage(width: CGFloat(width))
      let positions = try XCTUnwrap(try page.run("""
        const tops = () => ['.brand', 'h1', '#overview', '.toolbar'].map(
          selector => document.querySelector(selector).getBoundingClientRect().top);
        const states = [
          [null], ['0.6.1'], ['0.6.1', '13', true],
          ['0.6.1', '13', false], ['0.6.1', '13', false, true], [null]
        ];
        return states.map(([version, id, enabled, installing]) => {
          setAppUpdateVersion(version, id, enabled, installing, '0.6.0');
          const mast = document.querySelector('.mast');
          assert(mast.scrollWidth <= mast.clientWidth, 'Versions fit the header');
          return tops();
        });
        """) as? [[Double]])
      for position in positions.dropFirst() {
        XCTAssertEqual(position, positions[0], "Header layout at width \(width)")
      }
    }
  }

  @MainActor func testAppInstallActionTracksNativeWorkAndRejectsStaleClicks() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let contents = directory.appendingPathComponent("Fixture.app/Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let id = "com.brewpeek.tests." + UUID().uuidString
    let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
      "SUPublicEDKey": Data(repeating: 7, count: 32).base64EncodedString(),
      "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    let app = DesktopApp(output: directory.appendingPathComponent("inventory.json"), preferences: defaults)
    app.sparkle = SparkleAppUpdater(bundle: try XCTUnwrap(Bundle(url: contents.deletingLastPathComponent())))
    var feed = "production"
    app.appUpdates = AppUpdateCheck(preferences: defaults, installedBuild: "11", cacheKey: { feed }) {
      $0(.available(AppRelease(version: "0.6.1", build: "12", downloadable: true)))
    }
    app.appUpdates.check(manual: false) { _, _ in }
    let page = try WebTestPage(width: 480)
    app.web = page.web
    app.pageReady = true
    let nativeButton = NSButton()
    let originalID = try XCTUnwrap(app.appUpdateControls.offerID)
    nativeButton.identifier = NSUserInterfaceItemIdentifier(originalID)
    app.appInstallButton = nativeButton
    func verifyBlocked(_ blocked: Bool, line: UInt = #line) throws {
      XCTAssertEqual(app.appUpdateControls.canInstall, !blocked, line: line)
      XCTAssertEqual(nativeButton.isEnabled, !blocked, line: line)
      XCTAssertEqual(try page.run("return $('app-update-install').disabled") as? Bool, blocked, line: line)
    }
    app.syncAppUpdateControls()
    try verifyBlocked(false)
    app.auxiliaryBusy = true
    try verifyBlocked(true)
    app.installAppUpdate(offerID: originalID)
    XCTAssertFalse(app.installingAppUpdate)
    app.auxiliaryBusy = false
    _ = app.operation.beginPreparation(requestID: "preview")
    try verifyBlocked(true)
    app.operation.publishPlan(.update(UpgradePlan(selected: [], packages: [], excluded: [])), requestID: "preview")
    try verifyBlocked(true)
    _ = app.operation.beginPreparation(requestID: "confirmed", rechecking: true)
    XCTAssertTrue(app.operation.beginExecution("confirmed"))
    try verifyBlocked(true)
    XCTAssertTrue(app.operation.complete("confirmed"))
    app.security.inventory = Inventory(brew: "/usr/bin/false")
    try verifyBlocked(false)
    app.security.inventory = nil
    app.openingApps.insert("cask:demo")
    try verifyBlocked(true)
    app.openingApps.removeAll()
    app.webRecovery.beginRecovery()
    try verifyBlocked(true)
    app.webRecovery.finishRecovery()
    try verifyBlocked(false)
    app.installAppUpdate(offerID: "stale")
    XCTAssertFalse(app.installingAppUpdate)
    try page.run("$('app-update-install').click(); return true;")
    try page.wait { !page.messages.values.isEmpty }
    XCTAssertEqual(page.messages.values.first as? [String: String], ["action": "installAppUpdate", "offerID": originalID])

    app.installingAppUpdate = true
    try verifyBlocked(true)
    app.refresh()
    app.handleUpdate(["action": "prepare", "keys": ["formula:demo"], "requestID": "duplicate"])
    XCTAssertFalse(app.auxiliaryBusy)
    XCTAssertNil(app.operation.requestID)
    XCTAssertEqual(try page.run("return $('refresh').disabled && $('app-update-install').textContent === 'Updating…'") as? Bool, true)
    try page.run("$('app-update-install').click(); return true;")
    XCTAssertEqual(page.messages.values.count, 1)
    app.recoveryChecked = true
    let loadID = UUID()
    app.reportLoadID = loadID
    app.finishAppUpdate(offerAction: .keep)
    XCTAssertEqual(app.reportLoadID, loadID, "Cancellation must not reload the inventory")
    try verifyBlocked(false)

    // Both feeds offer the same release. Only the newly displayed offer can be approved.
    feed = "testing"
    app.appUpdates.check(manual: false) { _, _ in }
    app.syncAppUpdateControls()
    let replacementID = try XCTUnwrap(app.appUpdateControls.offerID)
    XCTAssertNotEqual(originalID, replacementID)
    XCTAssertFalse(nativeButton.isEnabled)
    XCTAssertTrue(app.appUpdateControls.canInstall)
    try app.handleUpdate(XCTUnwrap(page.messages.values.first))
    XCTAssertFalse(app.installingAppUpdate)
    try page.run("$('app-update-install').click(); return true;")
    try page.wait { page.messages.values.count == 2 }
    XCTAssertEqual(page.messages.values.last as? [String: String], ["action": "installAppUpdate", "offerID": replacementID])
  }

  @MainActor func testRelaunchRestoresBrowsingOnlyOnceForTheTargetBuild() throws {
    let suite = UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let page = try WebTestPage()
    let app = DesktopApp(preferences: prefs)
    app.web = page.web
    app.pageReady = true
    app.hasDisplayedData = true
    app.installingAppUpdate = true
    let data = try page.run("""
      const formulae = Array.from({length: 50}, (_, i) => ({
        id:'formula:tool'+i, name:'tool'+i, type:'formula', version:String(i), category:'Tools', direct:false
      }));
      const data = {formulae,casks:[],taps:[],environment:{}};
      setInventory(data);
      document.querySelector('[data-filter="formula"]').click();
      document.querySelector('[data-scope="all"]').click();
      $('category').value = 'Tools';
      $('category').dispatchEvent(new Event('change'));
      $('search').value = 'tool';
      $('search').dispatchEvent(new Event('input'));
      document.querySelector('[data-sort="version"]').click();
      document.querySelector('[data-sort="version"]').click();
      document.querySelector('.package-button').click();
      const rows = [...document.querySelectorAll('.package-row')];
      rows.at(-1).querySelector('.package-button').focus();
      scrollTo(0, document.body.scrollHeight);
      const limited = (await captureRelaunchView()).anchors;
      assert(limited.length === 3 && limited.every((a,i) => a.key === rows.at(-1-i).dataset.key),
        'At the last row, fall back to preceding rows');
      assert(captureInventoryView().anchors.length === rows.length, 'Refresh keeps all fallback rows');
      document.activeElement.blur();
      scrollTo(0, 900);
      return data;
      """)
    func capture() throws {
      var done = false
      app.captureViewForRelaunch(build: "14") { done = true }
      try page.wait { done }
    }
    try capture()
    XCTAssertNil(app.takeRelaunchView(build: "13"))
    XCTAssertNil(app.takeRelaunchView(build: "14"))
    try capture()
    let saved = try XCTUnwrap(app.takeRelaunchView(build: "14"))
    XCTAssertNil(app.takeRelaunchView(build: "14"))
    let next = try WebTestPage()
    try next.run("""
      setInventory(data, {relaunchView:saved});
      assert($('search').value === 'tool' && state.query === 'tool', 'Search');
      assert(state.filter === 'formula' && state.scope === 'all' && $('category').value === 'Tools', 'Filters');
      assert(state.sort === 'version' && state.direction === 'desc', 'Sort');
      assert(document.querySelector('.package-button').getAttribute('aria-expanded') === 'true', 'Details');
      assert(saved.y > 0 && Math.abs(scrollY - saved.y) <= 1, 'Reading position');
      $('search').value = '';
      $('search').dispatchEvent(new Event('input'));
      setInventory(data, {relaunchView:saved});
      assert(state.query === '', 'Refresh cannot reapply a consumed view');
      return true;
      """, arguments: ["data":data, "saved":saved])
  }

  func testRelaunchPositionWaitsForFilteredRowsUnlessUserNavigates() throws {
    for scenario in ["notes", "security", "both", "scroll", "modifier", "page"] {
      let page = try WebTestPage()
      try page.run("""
        const formulae = Array.from({length:100}, (_,i) => ({
          id:'formula:tool'+i,name:'tool'+i,type:'formula',direct:true,version:'1'
        }));
        const security = scenario==='security' || scenario==='both';
        const data = {formulae,casks:[],environment:{},taps:[],snapshotID:'test',
          securityCheck:security ? {status:'checking'} : null};
        const saved = {query:scenario==='security'?'':'topic',filter:security?'security':'all',
          y:3500,anchors:[{key:'formula:tool50',top:250}]};
        setInventory(data,{relaunchView:saved});
        if (scenario==='modifier' || scenario==='page') {
          const key = scenario==='page' ? 'PageDown' : 'Shift';
          document.body.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true}));
        }
        if (scenario==='scroll') {
          scrollTo(0,0);
          await new Promise(resolve=>setTimeout(resolve,80));
        }
        if (security) {
          const findings = formulae.map(p=>({formula:p.name,vulnerabilities:[{id:'test'}]}));
          setSecurityCheck({status:'succeeded',report:{findings}},'test',1);
        }
        if (scenario!=='security') {
          for (const pkg of formulae) packageNotes.set(pkg.id,'topic');
          notesReady=true;
          refreshPackageNotes();
        }
        const target = document.querySelector('[data-key="formula:tool50"]');
        assert(target && (scenario==='scroll' ? scrollY===0 : scenario==='page' ? scrollY<1000 :
          Math.abs(target.getBoundingClientRect().top-250)<2), scenario);
        return true;
        """, arguments: ["scenario":scenario])
    }
  }

  func testRefreshSearchSortAndSecurityPatchPreserveInventoryState() throws {
    let page = try WebTestPage()
    try page.fixture("InventoryRefresh")
    XCTAssertTrue(page.messages.values.isEmpty)
  }

  func testPackageScopeAcrossTabs() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = (type, name, direct, leaf = false) => ({id:type+':'+name,type,name,direct,leaf,apps:[],version:'1'});
      const library = {...pkg('formula','library',false), availableVersion:'2'};
      setInventory({snapshotID:'scope',formulae:[pkg('formula','tool',true,true), library],
        casks:[pkg('cask','app',true),pkg('cask','legacy',null)], taps:[],environment:{}});
      const rows = () => [...document.querySelectorAll('.package-row')].map(r => r.dataset.key).join(',');
      const tab = value => document.querySelector('[data-filter="' + value + '"]').click();
      const options = () => [...document.querySelectorAll('#scope-menu button:not([hidden])')].map(o=>o.dataset.scope).join(',');
      const choose = value => {
        $('scope-toggle').click();
        document.querySelector('[data-scope="' + value + '"]').click();
      };
      assert(document.querySelector('.segments [aria-pressed=true]').dataset.filter === 'all' &&
        $('scope-toggle').textContent === 'Direct' && rows() === 'formula:tool,cask:app','Initial tab and scope');
      assert(options() === 'all,direct,leaf,dependency','All browsing scopes available');
      const report = findings => ({status:'succeeded',report:{findings}});
      setSecurityCheck(report([{formula:'library',vulnerabilities:[{id:'fixture'}]}]),'scope',1);
      tab('security');
      assert($('scope-picker').hidden && rows()==='formula:library','Security includes findings outside Direct');
      setSecurityCheck(report([]),'scope',2);
      assert(state.filter==='all' && !$('scope-picker').hidden && $('scope-toggle').textContent==='Direct',
        'Last finding removed restores browsing scope');
      tab('updates');
      assert($('scope-picker').hidden && rows()==='formula:library','Review includes dependency updates');
      tab('cask');
      assert(!$('scope-picker').hidden && options()==='all,direct' && rows()==='cask:app','Direct casks only');
      choose('all');
      assert(rows()==='cask:app,cask:legacy','All casks include unknown install origins');
      tab('all');
      choose('leaf');
      assert(rows()==='formula:tool' && !document.getElementById('cask'),'Leaf is formula-only');
      choose('dependency');
      assert(rows()==='formula:library','Dependency excludes leaves and casks');
      tab('cask');
      assert($('scope-toggle').textContent==='All' && rows()==='cask:app,cask:legacy','Formula-only scope suspended for Cask');
      tab('formula');
      assert($('scope-toggle').textContent==='Dependency' && rows()==='formula:library','Previous scope restored');
      return true;
      """)
  }

  func testScopeMenuKeyboardAndNarrowLayout() throws {
    let page = try WebTestPage(width: 480)
    try page.run("""
      setInventory({formulae:[],casks:[],taps:[],environment:{}});
      const trigger=$('scope-toggle'), menu=$('scope-menu');
      const keydown=(target,key)=>target.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true}));
      trigger.focus(); keydown(trigger,'ArrowDown');
      assert(!menu.hidden && document.activeElement.dataset.scope==='direct','Menu opens on selected item');
      keydown(document.activeElement,'ArrowDown');
      assert(document.activeElement.dataset.scope==='leaf','Arrow moves to next option');
      keydown(document.activeElement,'Escape');
      assert(menu.hidden && document.activeElement===trigger && trigger.textContent==='Direct','Escape preserves selection and focus');
      const category=$('category').getBoundingClientRect(), scope=trigger.getBoundingClientRect();
      assert(Math.abs(category.top-scope.top)<1 && category.right<=scope.left && scope.right<=innerWidth,'Both filters fit side by side');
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
      document.querySelector('[data-filter="formula"]').click();
      offer().focus();
      setInventory({...snapshot,formulae:[tool,library,pkg('formula','lib-two','CLI',false)]});
      assert(offer()?.textContent === 'Show 2 matches in all installs' && document.activeElement === offer(), 'Refresh updates count and preserves focus');
      offer().click();
      assert(document.querySelector('[data-filter="formula"]').getAttribute('aria-pressed') === 'true' &&
        $('scope-toggle').textContent === 'All' && document.activeElement === $('scope-toggle'), 'Broadens scope within the same tab and focuses the control');
      assert($('search').value === ' LiB ' && $('category').value === 'CLI', 'Preserves original search and category');
      assert([...document.querySelectorAll('.package-row')].map(row => row.dataset.key).join(',') === 'formula:lib-one,formula:lib-two', 'Shown rows match the offer');
      assert(!offer(), 'No further offer in All');
      return true;
      """)
  }
}
