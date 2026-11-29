import XCTest
@testable import BrewPeek

final class InventoryRefreshTests: XCTestCase {
  @MainActor func testCompletedVersionCheckIsDeliveredWhenPageLoadsAgain() throws {
    let suite = "BrewPeek.AppUpdateWebTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = DesktopApp(output: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
      preferences: defaults)
    app.appUpdates = AppUpdateCheck(preferences: defaults, installedBuild: "11") { $0(.available("0.6.1")) }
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
      setAppUpdateVersion('0.6.1');
      assert(!label.hidden && label.textContent === '0.6.1 available', 'New app release');
      assert(label.getBoundingClientRect().left >= brand.getBoundingClientRect().right &&
        label.getBoundingClientRect().top < brand.getBoundingClientRect().bottom, 'Beside BREWPEEK');
      assert($('updates-filter').hidden && document.activeElement === $('search'), 'Independent of package filters and focus');
      setInventory({...data,formulae:[{...pkg,availableVersion:'2'}]});
      assert(!label.hidden && $('updates-filter').textContent === 'Updates 1', 'Survives inventory replacement');
      setAppUpdateVersion(null);
      assert(label.hidden && label.textContent === '' && !$('updates-filter').hidden, 'Clears only the app version');
      return true;
      """)
  }

  func testRefreshSearchSortAndSecurityPatchPreserveInventoryState() throws {
    let page = try WebTestPage()
    try page.fixture("InventoryRefresh")
    XCTAssertTrue(page.messages.values.isEmpty)
  }
}
