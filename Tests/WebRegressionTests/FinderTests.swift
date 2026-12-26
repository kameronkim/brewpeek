import XCTest
@testable import BrewPeek

final class FinderTests: XCTestCase {
  func testFinderLinksSendOnlyPackageIdentityAndSelection() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = {id:'formula:a/tools/demo',name:'demo',type:'formula',direct:true,version:'2',
        paths:['/Cellar/demo/1','/Cellar/demo/2']};
      const app = {id:'cask:demo',name:'demo',type:'cask',direct:true,version:'1',
        paths:['/Caskroom/demo'],apps:[{path:'/Applications/A & <B>.app'}]};
      setInventory({snapshotID:'snap',formulae:[pkg],casks:[app],taps:[],environment:{}});
      openPackage(pkg.id);
      const paths = inspector.querySelectorAll('[data-reveal]');
      assert(paths.length===2, 'Each installed path has a Finder button');
      paths[1].click();
      inspector.close();
      openPackage(app.id);
      const links = inspector.querySelectorAll('[data-reveal]');
      assert(links.length===2 && links[1].textContent==='/Applications/A & <B>.app','Escaped app path');
      links[0].click(); links[1].click();
      return true;
      """)
    try page.wait { page.messages.values.count == 3 }
    let messages = page.messages.values
    XCTAssertEqual(messages.compactMap { $0["id"] as? String }, ["formula:a/tools/demo","cask:demo","cask:demo"])
    XCTAssertEqual(messages.compactMap { $0["kind"] as? String }, ["paths","paths","apps"])
    XCTAssertEqual(messages.compactMap { $0["index"] as? Int }, [1,0,0])
    XCTAssertTrue(messages.allSatisfy { $0["snapshotID"] as? String == "snap" && $0["path"] == nil })
  }

  func testRefreshKeepsFinderFocusOnlyOnTheSameKindAndPath() throws {
    let page = try WebTestPage()
    try page.run("""
      const path = '/Applications/A & <B>.app', other = '/Applications/Other.app';
      const load = paths => setInventory({snapshotID:'snap', formulae:[], taps:[], environment:{},
        casks:[{id:'cask:demo',name:'demo',type:'cask',direct:true,version:'1',
          paths:[path],apps:paths.map(path => ({path}))}]});
      load([path,other]);
      document.querySelector('.package-button').click();
      document.querySelector('[data-reveal="apps"]').focus();
      load([other,path]);
      assert(document.activeElement === document.querySelector('[data-reveal="apps"][data-index="1"]'),
        'Focus follows the app path across a reorder');
      load([other]);
      assert(document.activeElement === document.body, 'Do not transfer focus to another path, kind or package title');
      return true;
      """)
  }

  func testOnlyExistingDirectoriesFromMatchingSnapshotAreRevealed() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let app = root.appendingPathComponent("Example.app", isDirectory: true)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let snapshot: Record = ["snapshotID":"snap", "casks":[
      ["id":"cask:example","paths":[root.path],"apps":[["path":app.path]]]
    ]]
    var body: Record = ["id":"cask:example","kind":"apps","snapshotID":"snap","index":0,"path":"/tmp"]
    func target() -> URL? { FinderRequest(body)?.target(in: snapshot) }
    XCTAssertEqual(target()?.path, app.path)
    try FileManager.default.removeItem(at: app)
    XCTAssertNil(target())
    body["kind"] = "paths"
    XCTAssertEqual(target()?.path, root.path)
    for (key, value) in [("index",-1 as Any),("index",1),("kind","url"),("id","cask:other"),("snapshotID","old")] {
      let original = body[key]
      body[key] = value
      XCTAssertNil(target())
      body[key] = original
    }
  }
}
