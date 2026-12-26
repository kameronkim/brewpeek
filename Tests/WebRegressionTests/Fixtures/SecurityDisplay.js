return (() => {
  const pkg = (name, type='formula') => ({id:type+':'+name, name, type, direct:true, version:'1', availableVersion:'2', description:'fixture', category:'Other', paths:[], dependencies:[], usedBy:[], apps:[], installedVersions:['1']});
  const vuln = {id:'<img src=x onerror=alert(1)>', severity:'HIGH', summary:'<script>bad</script>', aliases:[], fixed_versions:['2']};
  const data = {formulae:[pkg('alpha'), pkg('vendor/tools/alpha'), pkg('patched')], casks:[pkg('alpha','cask')], taps:[], environment:{updated:'fixture',cellarSize:0}, updateCheck:{status:'succeeded'}, securityCheck:{scope:'formulae',status:'incomplete',complete:false,report:{checked:2,complete:false,skipped_formulae:[],outdated_without_sbom:['alpha'],unscanned_formulae:{'other':'resolution_error'},findings:[{formula:'homebrew/core/alpha',version:'1',vulnerabilities:[vuln],patched:[{...vuln,id:"PATCHED-ONLY"}]},{formula:'patched',version:'1',vulnerabilities:[],patched:[vuln]}]}}};
  setInventory(data);
  inventoryRefreshState = 'idle'; syncActionAvailability();
  assert(document.querySelectorAll('.security-label').length === 1, 'Only the matched Formula gets a review label');
  assert(!securityFor(data.formulae[1]) && !securityFor(data.casks[0]), 'Tap and Cask identities stay separate');
  assert(detail(data.formulae[0]).includes('Installed source unknown'), 'SBOM warning visible');
  assert(securityDetail(data.formulae[2]) === '', 'Patched-only Formula has no security field');
  const entry = document.createElement('div');
  entry.innerHTML = securityDetail(data.formulae[0]);
  assert(entry.querySelector('a').href === 'https://osv.dev/vulnerability/' + encodeURIComponent(vuln.id), 'Unresolved ID links to its OSV advisory');
  assert(!entry.textContent.includes('PATCHED-ONLY') && entry.textContent.includes('HIGH'), 'Mixed findings show only unresolved entries and severity');
  assert(detail(data.formulae[0]).includes('&lt;img') && !detail(data.formulae[0]).includes('<script>bad'), 'OSV text escaped');
  assert(document.querySelectorAll('.package-row [data-update]').length === 4, 'Normal update actions unchanged');
  showPlan({token:'fixture',selectedCount:1,packages:[{name:'alpha',version:'1',availableVersion:'2'}],excluded:[]});
  assert(document.getElementById('confirm').open && updateMode === 'confirming', 'Original confirmation flow intact');
  document.getElementById('confirm').close();
  for (const status of ['failed','unsupported']) {
    data.securityCheck = {scope:'formulae',status}; setInventory(data);
    assert(document.querySelectorAll('.package-row [data-update]').length === 4, 'Security failure/unsupported must not remove ordinary updates');
    assert(!document.querySelector('.security-label'), 'Old findings cleared on refresh');
  }
  data.snapshotID = 'new-inventory';
  data.securityCheck = {scope:'formulae',status:'checking'}; setInventory(data);
  const completed = {scope:'formulae',status:'succeeded',complete:true,report:{checked:3,findings:[{formula:'alpha',version:'1',vulnerabilities:[vuln],patched:[]}]}};
  setSecurityCheck(completed, 'old-inventory', 1);
  assert(brewData.securityCheck.status === 'checking' && !document.querySelector('.security-label'), 'Stale result must not replace a new inventory');
  openPackage('formula:alpha');
  const focus = document.activeElement;
  setSecurityCheck(completed, 'new-inventory', 2);
  assert(document.querySelector('.security-label') && inspector.open && inspector.querySelector('.security-entry'), 'Current result patches labels while preserving the detail dialog');
  assert(document.activeElement === focus, 'Security refresh preserves user focus');
  inspector.close();
  assert(document.querySelectorAll('.package-row [data-update]').length === 4, 'Security-only update leaves action availability unchanged');
  setSecurityCheck({scope:'formulae',status:'failed',error:'<script>error</script>'},'new-inventory',3);
  assert(brewData.securityCheck.error==='<script>error</script>','Keep the original diagnostic data');
  openPackage('formula:alpha');
  setSecurityCheck({scope:'formulae',status:'incomplete',complete:false,report:{findings:[],skipped_formulae:['alpha'],unscanned_formulae:{'patched':'resolution_error'}}},'new-inventory',4);
  assert(securityDetail(data.formulae[0])==='','A skipped Formula without findings has no security-only warning');
  assert(securityDetail(data.formulae[2])==='','Resolution failure alone does not add a security field');
  assert(brewData.securityCheck.report.unscanned_formulae.patched==='resolution_error','Underlying scan metadata retained');
  setSecurityCheck(completed,'new-inventory',5);
  assert(inspector.querySelector('.security-entry'),'Finding appears before resolution');
  setSecurityCheck({scope:'formulae',status:'succeeded',complete:true,report:{findings:[]}},'new-inventory',6);
  assert(!inspector.querySelector('[data-field="security"]'),'Resolved finding removes the field from the open detail');
  return true;
})()
