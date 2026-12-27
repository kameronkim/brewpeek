import XCTest
@testable import BrewPeek

final class AppUpdateUITests: XCTestCase {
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
      assert(label.hidden && !install.hidden && install.firstChild.textContent === 'Update 0.6.1' && install.getAttribute('aria-label') === 'Update BrewPeek',
        'Name the app update separately from package updates');
      assert($('available-release').href.endsWith('/tag/v0.6.1') && install.querySelector('kbd').textContent==='⇧⌘U',
        'Keep the release notes separate from the install shortcut');
      setAppUpdateVersion(null, null, false, false, '0.6.0');
      assert($('available-release').hidden && !$('available-release').hasAttribute('href'), 'Clear the release link');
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
        const now = new Date();
        const day = [now.getFullYear(),now.getMonth()+1,now.getDate()].map(n=>String(n).padStart(2,'0')).join('.');
        setInventory({formulae:[],casks:[],taps:[],environment:{updated:day+' 10:24 KST'}});
        const time = $('footer-updated');
        assert(time.textContent===(innerWidth<=640?'10:24 AM':(innerWidth<=800?'':'Last updated · ')+'Today, 10:24 AM'),
          'Adapt the timestamp to available space');
        assert(Boolean($('switch-view').offsetWidth)===(innerWidth>640),'Only hide the Tab hint at narrow widths');
        brewData.environment.updated='2020.01.02 22:24 KST';
        refreshInventoryStatus();
        assert(time.textContent.includes('2020.01.02') && time.title.includes('KST'),'Keep the date for older reports');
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
    XCTAssertTrue(app.availability.canUseCurrentInventory)
    XCTAssertFalse(app.availability.canStartStandaloneTask)
    _ = app.operation.beginPreparation(requestID: "confirmed", rechecking: true)
    XCTAssertTrue(app.operation.beginExecution("confirmed", plan: [:]))
    try verifyBlocked(true)
    XCTAssertNotNil(app.operation.complete(["kind": "result"], requestID: "confirmed"))
    try verifyBlocked(false)
    app.openingApps.insert("cask:demo")
    try verifyBlocked(true)
    app.openingApps.removeAll()
    app.webRecovery.beginRecovery()
    try verifyBlocked(true)
    app.webRecovery.finishRecovery()
    try verifyBlocked(false)
    app.installAppUpdate(offerID: "stale")
    XCTAssertFalse(app.installingAppUpdate)
    try page.run("""
      const shortcut = {metaKey:true,shiftKey:true,code:'KeyU'};
      showNotice('Notice','Preview');
      assert(!pressKey('U',shortcut),'Ignore the install shortcut inside dialogs');
      $('notice-ok').click();
      pressKey('U',{...shortcut,repeat:true});
      pressKey('U',{...shortcut,isComposing:true});
      pressKey('U',shortcut);
      return true;
      """)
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
    let loadID = app.inventoryRefresh.beginLoad()
    app.finishAppUpdate(offerAction: .keep)
    XCTAssertEqual(app.inventoryRefresh.loadID, loadID, "Cancellation must not reload the inventory")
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
      $('package-type').value = 'formula';
      $('package-type').dispatchEvent(new Event('change'));
      document.querySelector('[data-scope="all"]').click();
      $('category').value = 'Tools';
      $('category').dispatchEvent(new Event('change'));
      $('search').value = 'tool';
      $('search').dispatchEvent(new Event('input'));
      document.querySelector('[data-sort="version"]').click();
      document.querySelector('[data-sort="version"]').click();
      const rows = [...document.querySelectorAll('.package-row')];
      rows.at(-1).querySelector('.package-button').focus();
      packageScroller.scrollTop = packageScroller.scrollHeight;
      const limited = (await captureRelaunchView()).anchors;
      assert(limited.length === 3 && limited.every((a,i) => a.key === rows.at(-1-i).dataset.key),
        'At the last row, fall back to preceding rows');
      document.activeElement.blur();
      packageScroller.scrollTop = 900;
      rows[16].querySelector('.package-button').click();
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
      assert(state.type === 'formula' && state.filter === 'all' && state.scope === 'all' && $('category').value === 'Tools', 'Filters');
      assert(state.sort === 'version' && state.direction === 'desc', 'Sort');
      assert(inspector.open && inspector.dataset.key === saved.expanded[0], 'Details reopen on the same package');
      inspector.close();
      await waitFor(() => !document.querySelector('dialog[open]'));
      assert(saved.y > 0 && Math.abs(packageScroller.scrollTop - saved.y) <= 1, 'Reading position');
      $('search').value = '';
      $('search').dispatchEvent(new Event('input'));
      setInventory(data, {relaunchView:saved});
      assert(state.query === '', 'Refresh cannot reapply a consumed view');
      return true;
      """, arguments: ["data":data, "saved":saved])
  }

  func testRelaunchPositionWaitsForFilteredRowsUnlessUserNavigates() throws {
    for scenario in ["notes", "security", "both", "scroll", "modifier", "page", "searchArrow"] {
      let page = try WebTestPage()
      try page.run("""
        const formulae = Array.from({length:100}, (_,i) => ({
          id:'formula:tool'+i,name:'tool'+i,type:'formula',direct:true,version:'1'
        }));
        const security = scenario==='security' || scenario==='both';
        const data = {formulae,casks:[],environment:{},taps:[],snapshotID:'test',
          securityCheck:security ? {status:'checking'} : null};
        const saved = {query:scenario==='security'?'':'topic',filter:security?'security':'all',
          selectedPackageID:'formula:tool50',y:3500,anchors:[{key:'formula:tool50',top:250}]};
        if (scenario==='searchArrow') {
          for (const p of formulae.slice(0,3)) p.description='topic';
        }
        setInventory(data,{relaunchView:saved});
        if (scenario==='searchArrow') {
          $('search').focus({preventScroll:true});
          $('search').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowDown',bubbles:true,cancelable:true}));
          assert(selectedPackageID==='formula:tool0','Enter the partial results at the first package');
          $('packages').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowDown',bubbles:true,cancelable:true}));
          assert(selectedPackageID==='formula:tool1','Navigate the partial search results');
        }
        if (scenario==='modifier' || scenario==='page') {
          const key = scenario==='page' ? 'PageDown' : 'Shift';
          document.body.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true}));
        }
        if (scenario==='scroll') {
          // An empty filtered list fits in the new compact view, so signal the scroll intent.
          document.dispatchEvent(new WheelEvent('wheel', { deltaY: -80 }));
          packageScroller.scrollTop = 0;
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
        if (scenario==='searchArrow') {
          assert(selectedPackageID==='formula:tool1' && packageScroller.scrollTop===0,'Late notes respect navigation from search');
          return true;
        }
        assert(target.classList.contains('selected') === !['scroll','page'].includes(scenario),
          'Restore cursor only when navigation has not superseded it: '+scenario);
        assert(target && (scenario==='scroll' ? packageScroller.scrollTop===0 : scenario==='page' ? packageScroller.scrollTop<1000 :
          Math.abs(target.getBoundingClientRect().top-250)<2), scenario);
        return true;
        """, arguments: ["scenario":scenario])
    }
  }
}
