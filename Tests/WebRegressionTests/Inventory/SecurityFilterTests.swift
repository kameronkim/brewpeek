import XCTest

final class SecurityFilterTests: XCTestCase {
  func testFilterIntersectionsAsyncMembershipAndReadingPositionAtBothWidths() throws {
    for width in [1100, 480] {
      let page = try WebTestPage(width: CGFloat(width))
      try page.fixture("SecurityFilter")
      XCTAssertTrue(page.messages.values.isEmpty)
    }
  }

  func testRefreshKeepsTheReadingPositionOnlyForUnchangedFormulae() throws {
    for width in [1100, 480] {
      let page = try WebTestPage(width: CGFloat(width), height: 520)
      try page.run("""
        const rows = Array.from({length:65}, (_, i) => ({
          id:'formula:pkg'+i, type:'formula', name:'pkg'+i, category:'Tools',
          version:'1', installedVersions:['1'], direct:true, tap:'homebrew/core'
        }));
        const check = (formulae, status='succeeded') => ({status, report:{
          outdated_without_sbom:['pkg28'],
          findings:formulae.map(p => ({formula:p.name,version:'1',vulnerabilities:[{id:'CVE-fixture'}]}))
        }});
        const inventory = (snapshotID, formulae, securityCheck={status:'checking'}) =>
          ({snapshotID,formulae,securityCheck,casks:[],taps:[],environment:{}});
        setInventory(inventory('old',rows,check(rows)));
        $('security-filter').click();
        const target = () => document.querySelector('[data-key="formula:pkg28"]');
        selectPackageRow(target());
        target().scrollIntoView({block:'center'});
        await waitFor(()=>packageScroller.scrollTop>0);
        const top = target().getBoundingClientRect().top;
        const changed = rows.slice(0,-1).map(p=>({...p}));
        changed[61].version = '2';
        changed[62].installedVersions = ['1','2'];
        changed[63].id = 'formula:vendor/tools/pkg63';
        setInventory(inventory('pending',changed));
        assert($('security-filter').textContent==='Security review · 61' &&
          document.querySelectorAll('.security-label').length===61,'Drop updated, changed, moved and removed Formulae');
        assert(!brewData.securityCheck.report && securityDetail(rows[28]).includes('Installed source unknown'),
          'Previous findings and their caveats are display only');
        const checkPosition = () => assert(target().classList.contains('selected') &&
          document.activeElement===$('packages') && Math.abs(target().getBoundingClientRect().top-top)<2,
          'Keep focus, cursor and visible row');
        checkPosition();
        setInventory(inventory('new',rows));
        setSecurityCheck(check(rows),'pending',1);
        assert(document.querySelectorAll('.security-label').length===61,'A second refresh cannot revive discarded findings');
        const row = target();
        const next = check(rows.slice(0,61),'incomplete');
        next.report.outdated_without_sbom = [];
        setSecurityCheck(next,'new',2);
        assert(target()===row && !securityDetail(rows[28]).includes('Installed source unknown'),
          'New findings replace the previous details without rebuilding the same rows');
        checkPosition();
        setSecurityCheck({status:'checking'},'new',3);
        assert(!target() && $('package-list').textContent.includes('Checking formulae'),
          'A trust change immediately invalidates findings on the same snapshot');
        setSecurityCheck(check(rows),'new',4);
        checkPosition();
        setSecurityCheck({status:'checking'},'new',5);
        $('library-filter').dispatchEvent(new Event('pointerdown',{bubbles:true}));
        $('library-filter').click();
        $('direction').click();
        const libraryID = selectedPackageID;
        setSecurityCheck(check(rows),'new',6);
        assert(state.filter==='all' && selectedPackageID===libraryID && packageScroller.scrollTop===0,
          'Late security results respect Library navigation');
        $('security-filter').click();
        checkPosition();
        packageScroller.scrollTop = 0;
        selectPackageRow(document.querySelector('.package-row'));
        setSecurityCheck({status:'checking'},'new',7);
        $('library-filter').click();
        $('direction').click();
        setSecurityCheck(check(rows),'new',8);
        $('security-filter').click();
        assert(packageScroller.scrollTop===0 && selectedPackageID===rows[0].id,'A reordered security list starts at the top');
        setInventory(inventory('last',rows));
        setSecurityCheck(check(rows,'failed'),'last',9);
        assert($('security-filter').hidden && !document.querySelector('.security-label'),'Failed checks clear previous findings');
        return true;
        """)
    }
  }
}
