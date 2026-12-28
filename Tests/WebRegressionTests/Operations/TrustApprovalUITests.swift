import XCTest

final class TrustApprovalUITests: XCTestCase {
  func testExplicitTrustConsentAndRecoveryNeverApproveAnUpdate() throws {
    let page = try WebTestPage(width: 900, height: 760)
    try page.run("""
      inventoryRefreshState='idle'; currentRequest.id='trust-preview';
      window.trustPlan={operation:'trust',token:'consent',keys:['cask:vendor/tools/app'],packages:[{id:'cask:vendor/tools/app',name:'vendor/tools/app',type:'cask',source:'<img src=x onerror=alert(1)>',trust:'untrusted'}]};
      showPlan(trustPlan,false);
      assert(document.getElementById('start').textContent==='Trust packages','Explicit trust button');
      assert(document.getElementById('confirm-copy').textContent.includes('no package update will start'),'Separate consent copy');
      assert(!document.querySelector('#confirm-list img'),'Trust source escaped');
      showPlan({...trustPlan,packages:[{...trustPlan.packages[0],trust:'tap'}]},false);
      assert(document.getElementById('confirm-list').textContent.includes('Tap only'),'Distinguish trusted taps from trusted packages');
      document.getElementById('cancel').click(); return true;
      """)
    try page.nextMessage("cancel")
    try page.run("""
      updateMode='ready';
      showPlan(trustPlan,false);
      pressKey('Enter');
      pressKey('Enter',{metaKey:true,repeat:true});
      assert(updateMode==='confirming','Explicit confirmation only');
      pressKey('Enter',{metaKey:true});
      return true;
      """)
    try page.nextMessage("startTrust")
    try page.run("""
      receiveUpdate({kind:'trusting',requestID:currentRequest.id});
      assert(updateMode==='trusting' && document.getElementById('cancel').disabled,'Trust commit cannot be interrupted by UI');
      assert(cancelUpdate()===false,'Escape must not interrupt an approved write');
      receiveUpdate({kind:'checking',operation:'update',requestID:currentRequest.id});
      receiveUpdate({kind:'plan',plan:{token:'update-consent',selectedCount:1,packages:[{id:'cask:vendor/tools/app',name:'app',version:'1',availableVersion:'2',reason:'Selected'}]},requestID:currentRequest.id});
      assert(updateMode==='confirming' && document.getElementById('start').textContent==='Update','Update requires separate confirmation');
      assert(document.querySelector('.confirm-table th').textContent==='Package','Update headers restored');
      restoreUpdateState([{kind:'plan',plan:trustPlan,requestID:'restored'}]);
      assert(currentRequest.kind==='trust' && currentRequest.keys[0]==='cask:vendor/tools/app','Trust plan restored without executing writes');
      return true;
      """)
    XCTAssertEqual(page.messages.values.count, 2, "No automatic update or replayed trust mutation")
  }
}
