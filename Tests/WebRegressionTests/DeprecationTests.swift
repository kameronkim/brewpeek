import XCTest

final class DeprecationTests: XCTestCase {
  func testPackageDetailsShowOnlyReportedReasonsAndReplacements() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = {name:'lib',type:'formula',version:'1',deprecated:true,deprecationReason:'unsupported'};
      const old = {name:'legacy',type:'formula',version:'1',deprecated:true};
      const app = {name:'demo',type:'cask',version:'2',deprecated:true,apps:[],deprecationReason:'Moved to <archive>',
        replacementFormula:'vendor/tools/new',replacementCask:'modern'};
      setInventory({formulae:[pkg,old],casks:[app],environment:{},taps:[]});
      $('scope-toggle').click();
      document.querySelector('[data-scope="all"]').click();
      function fields(id) {
        inspector.close();
        const row = document.querySelector('[data-key="'+id+'"]');
        row.querySelector('.package-button').click();
        return new Map([...inspector.querySelectorAll('dt')].map(dt=>[dt.textContent,dt.nextElementSibling]));
      }
      const lib = fields('formula:lib'), legacy = fields('formula:legacy'), demo = fields('cask:demo');
      assert(lib.get('DEPRECATION').textContent.includes('supported upstream') && !lib.has('REPLACEMENT'),'Reason only');
      assert(!legacy.has('DEPRECATION') && !legacy.has('REPLACEMENT') && document.querySelectorAll('.deprecated-label').length===3,'Legacy flag-only snapshot');
      assert(demo.get('DEPRECATION').textContent==='Moved to <archive>' && !demo.get('DEPRECATION').querySelector('archive'),'Custom reason is plain text');
      assert(demo.get('REPLACEMENT').textContent.includes('vendor/tools/new · Formula') && demo.get('REPLACEMENT').textContent.includes('modern · Cask'),'Homebrew replacement types');
      return true;
      """)
  }
}
