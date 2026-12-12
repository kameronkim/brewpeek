import XCTest
@testable import BrewPeek

final class PackageNoteTests: XCTestCase {
  func testUsedByShowsNotesForInstalledFormulaIdentitiesAndRefreshesAfterEdits() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    for (id, text) in [
      ("formula:vendor/tools/jq", "배포 <script>"), ("formula:jq", "Old core note"),
      ("formula:other/tools/jq", "Other tap"), ("cask:php", "Cask only"),
    ] {
      _ = try store.save(id: id, text: text)
    }
    let page = try WebTestPage(notesDirectory: directory)
    try page.run("""
      const formula = (name, fullName = name) => ({id:'formula:'+fullName,name,type:'formula',version:'1'});
      const jq = formula('jq','vendor/tools/jq'), php = formula('php');
      const library = {...formula('oniguruma'),usedBy:['jq','php']};
      const data = {formulae:[library,jq,php],casks:[{id:'cask:php',name:'php',type:'cask',version:'1',apps:[]}],taps:[],environment:{}};
      const row = id => document.querySelector('.package-row[data-key="' + id + '"]');
      const detail = id => row(id).nextElementSibling;
      const entries = () => [...detail(library.id).querySelectorAll('.used-by-list li')];
      const waitFor = async predicate => {
        for (let i=0; i<150; i++) {
          if (predicate()) return;
          await new Promise(resolve => setTimeout(resolve, 15));
        }
        throw Error('Used by notes did not update');
      };
      setInventory(data);
      $('scope-toggle').click();
      document.querySelector('[data-scope="all"]').click();
      row(library.id).querySelector('button').click();
      await waitFor(() => notesReady);
      assert(entries().length === 2 && entries()[0].textContent === 'jqMy note: 배포 <script>', 'Unique short label maps to installed tapped formula');
      assert(entries()[1].textContent === 'php' && !entries()[1].querySelector('.used-by-note'), 'No note line for the unannotated formula despite a same-name cask');
      assert(!entries()[0].querySelector('script'), 'Note renders as text');

      const refresh = (users, parents) => setInventory({...data,formulae:[{...library,usedBy:users},...parents]});
      const other = formula('jq','other/tools/jq');
      refresh(['other/tools/jq','vendor/tools/jq'], [jq,other]);
      assert(entries()[0].textContent.endsWith('Other tap') && entries()[1].textContent.endsWith('배포 <script>'), 'Two taps with the same short name keep distinct notes');
      refresh(['jq','vendor/tools/jq'], [formula('jq'),jq]);
      assert(entries()[0].textContent.endsWith('Old core note'), 'Core full name wins when a tapped formula shares its name');
      row(jq.id).querySelector('button').click();
      const edit = text => {
        detail(jq.id).querySelector('[data-note-action="edit"]').click();
        const input = detail(jq.id).querySelector('.note-editor');
        input.value = text; input.dispatchEvent(new Event('input',{bubbles:true}));
        detail(jq.id).querySelector('[data-note-action="save"]').click();
      };
      const previousRow = row(library.id);
      edit('Updated note');
      await waitFor(() => entries()[1]?.textContent.endsWith('Updated note'));
      assert(row(library.id) === previousRow, 'Saving preserves the existing package rows');
      edit('');
      await waitFor(() => entries()[1]?.textContent === 'vendor/tools/jq');
      refresh([], []);
      assert(!detail(library.id).querySelector('.used-by-list') &&
        [...detail(library.id).querySelectorAll('dt')].find(dt=>dt.textContent.startsWith('USED BY')).nextElementSibling.textContent === '—',
        'An empty relationship keeps its placeholder');
      return true;
      """)
  }

  func testUpdatePlanShowsSavedNotesForSelectedAndRelatedIdentities() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    _ = try store.save(id: "formula:demo", text: "After delivery")
    _ = try store.save(id: "formula:vendor/tools/demo", text: "영상 <clip>")
    let page = try WebTestPage(notesDirectory: directory)
    try page.run("""
      const pkg = (id, reason) => ({id, type:id.split(':')[0], name:'demo', version:'1',
        availableVersion:'2', reason, apps:[]});
      const a=pkg('formula:demo','Selected'), b=pkg('formula:vendor/tools/demo','Dependency'), c=pkg('cask:demo','Selected');
      b.relationship='Required by demo';
      setInventory({formulae:[a,b], casks:[c], taps:[], environment:{}});
      const plan={selectedCount:2,packages:[a,b,c],token:'fixture'};
      packageNotes.clear();
      showPlan(plan,false);
      const notes=()=>[...$('confirm-list').querySelectorAll('.confirmation-note:not([hidden])')];
      assert(!notes().length,'A plan can open before the note store replies');
      await loadPackageNotes();
      assert(notes().length===2 && notes()[0].textContent==='After delivery' && notes()[1].textContent==='영상 <clip>',
        'Selection and dependency notes follow their exact package IDs');
      assert(!$('confirm-list').querySelector('clip') && $('confirm-list').rows[1].textContent.includes('Required by demo'),
        'Notes render as text beneath the existing relationship');
      assert($('confirm-list').rows[2].querySelector('.confirmation-note').getClientRects().length===0,
        'Unannotated cask adds no space');
      showPlan({...plan,packages:[c,a]},true);
      assert(notes().length===1 && notes()[0].textContent==='After delivery','Rechecked plan drops removed dependencies');
      return true;
      """)
    XCTAssertTrue(page.messages.values.isEmpty)
  }

  func testSingleLineNoteEditingAndKeyboardActions() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    _ = try store.save(id: "formula:demo", text: "one\ntwo")
    let page = try WebTestPage(notesDirectory: directory)
    try page.run(#"""
      await loadPackageNotes();
      const pkg = {id:'formula:demo',name:'demo',type:'formula',version:'1',direct:true};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      document.querySelector('.package-button').click();
      const edit = () => document.querySelector('[data-note-action="edit"]').click();
      const keypress = (key, options={}) => document.querySelector('.note-editor').dispatchEvent(
        new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true,...options}));
      edit();
      const input = document.querySelector('.note-editor');
      assert(input.type==='text' && input.value==='one two' && input.maxLength===300, 'One line edit');
      keypress('Enter',{isComposing:true});
      keypress('Enter',{shiftKey:true});
      assert(input.isConnected && !input.readOnly, 'Ignore composing and modified Enter');
      keypress('Escape');
      assert(document.querySelector('.note-value').textContent==='one\ntwo', 'Cancel preserves original');
      edit();
      const editor=document.querySelector('.note-editor');
      editor.select();
      const paste=new Event('paste',{bubbles:true,cancelable:true});
      Object.defineProperty(paste,'clipboardData',{value:{getData:()=>'메모\r\n"two" <clip>'}});
      editor.dispatchEvent(paste);
      assert(editor.value==='메모 "two" <clip>', 'Paste with spaces');
      keypress('Enter');
      await Promise.all([...pendingNoteWrites]);
      assert(packageNotes.get(pkg.id)===editor.value, 'Enter saves pasted text');
      return true;
      """#)
    XCTAssertEqual(try store.read()["formula:demo"], "메모 \"two\" <clip>")
  }

  func testNoteSearchPatchesUnchangedRowsAndRefreshesMembership() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = {id:'formula:demo',name:'demo',type:'formula',version:'1',direct:true};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      const row = () => document.querySelector('.package-row');
      const change = text => {
        packageNotes.set(pkg.id, text);
        refreshPackageNotes(pkg.id);
      };
      $('search').value = 'work';
      $('search').dispatchEvent(new Event('input'));
      assert(!row(), 'No match before the note');
      change('work');
      const original = row();
      assert(original, 'A new match appears');
      change('Work <clip>');
      assert(row() === original && row().querySelector('.description mark').textContent === 'Work',
        'Keep the row and highlight the edited note');
      assert(!row().querySelector('clip'), 'Note markup stays plain text');
      change('personal');
      assert(!row(), 'A lost match disappears');
      return true;
      """)
  }

  @MainActor func testUpdateRestoresOnlyUnsavedNoteEdits() throws {
    let id = UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
    defer { try? FileManager.default.removeItem(at: directory) }
    let preferences = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { preferences.removePersistentDomain(forName: id) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    let formula = "formula:vendor/tools/demo"
    _ = try store.save(id: formula, text: "Original")
    let page = try WebTestPage(notesDirectory: directory)
    let app = DesktopApp(preferences: preferences)
    app.web = page.web
    app.notesBridge = try XCTUnwrap(page.notesBridge)
    app.pageReady = true
    app.hasDisplayedData = true
    app.installingAppUpdate = true
    let data = try page.run("""
      const pkg = id => ({id,type:id.split(':')[0],name:'demo',version:'1',direct:true,apps:[]});
      const data = {formulae:[pkg('formula:vendor/tools/demo')],casks:[pkg('cask:demo')],taps:[],environment:{}};
      setInventory(data);
      await loadPackageNotes();
      for (const row of document.querySelectorAll('.package-row')) {
        row.querySelector('button').click();
        const detail = row.nextElementSibling;
        detail.querySelector('[data-note-action="edit"]').click();
        const editor = detail.querySelector('.note-editor');
        editor.value = row.dataset.key.startsWith('formula:') ? '초안 <clip>' : 'Saved cask';
        editor.dispatchEvent(new Event('input', {bubbles:true}));
      }
      document.querySelector('#formula .package-button').click();
      document.querySelector('#cask [data-note-action="save"]').click();
      return data;
      """)
    var done = false
    app.captureViewForRelaunch(build: "14") { done = true }
    try page.wait { done }
    let saved = try XCTUnwrap(app.takeRelaunchView(build: "14"))
    XCTAssertEqual(saved["drafts"] as? [[String]], [[formula, "초안 <clip>"]])
    XCTAssertEqual(try store.read(), [formula:"Original", "cask:demo":"Saved cask"])

    let next = try WebTestPage(notesDirectory: directory)
    try next.run("""
      setInventory(data, {relaunchView:saved});
      await loadPackageNotes();
      setInventory(data);
      const editor = document.querySelector('#formula .note-editor');
      assert(editor.value === '초안 <clip>' && !editor.readOnly && !document.querySelector('clip'), 'Editable escaped draft');
      assert(!document.querySelector('#cask .note-editor'), 'Completed save stays saved');
      document.querySelector('#formula [data-note-action="cancel"]').click();
      assert(document.querySelector('#formula .note-value').textContent === 'Original', 'Cancel keeps original');
      return true;
      """, arguments: ["data":data, "saved":saved])
    XCTAssertEqual(try store.read()[formula], "Original")
  }

  @MainActor func testRelaunchTimeoutUsesInMemoryDraftsAndCancellationClearsThem() throws {
    let suite = UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: directory) }
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let page = try WebTestPage(notesDirectory: directory)
    let app = DesktopApp(preferences: prefs)
    app.web = page.web
    app.notesBridge = try XCTUnwrap(page.notesBridge)
    app.pageReady = true
    app.hasDisplayedData = true
    app.recoveryChecked = true
    try page.run("""
      await loadPackageNotes();
      const pkg = {id:'formula:demo',type:'formula',name:'demo',direct:false,leaf:false,version:'1'};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      document.querySelector('[data-scope="dependency"]').click();
      document.querySelector('.package-button').click();
      document.querySelector('[data-note-action="edit"]').click();
      const editor = document.querySelector('.note-editor');
      editor.value = 'first';
      editor.dispatchEvent(new Event('input',{bubbles:true}));
      return true;
      """)
    app.installingAppUpdate = true
    try page.wait { app.notesBridge?.relaunchBackup?.drafts == [["formula:demo","first"]] }
    try page.run("""
      const input = document.querySelector('.note-editor');
      input.value = 'latest';
      input.dispatchEvent(new Event('input',{bubbles:true}));
      window.captureRelaunchView = () => new Promise(resolve =>
        setTimeout(() => resolve({drafts:[]}), 1400));
      return true;
      """)
    try page.wait { app.notesBridge?.relaunchBackup?.drafts == [["formula:demo","latest"]] }
    var calls = 0
    app.captureViewForRelaunch(build: "14") { calls += 1 }
    try page.wait { calls == 1 }
    let saved = try XCTUnwrap(app.takeRelaunchView(build: "14"))
    let next = try WebTestPage()
    try next.run("""
      const pkg = {id:'formula:demo',type:'formula',name:'demo',direct:false,leaf:false,version:'1'};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}},{relaunchView:saved});
      assert(state.scope==='dependency' && document.querySelector('.note-editor')?.value==='latest',
        'Fallback keeps the dependency editor visible');
      return true;
      """, arguments: ["saved":saved])
    try page.run("await new Promise(resolve=>setTimeout(resolve,500)); return true;")
    XCTAssertEqual(calls, 1)
    XCTAssertNil(app.takeRelaunchView(build: "14"))
    app.pageReady = false
    app.captureViewForRelaunch(build: "14") { calls += 1 }
    try page.wait { calls == 2 }
    app.finishAppUpdate(offerAction: .keep)
    XCTAssertNil(app.notesBridge?.relaunchBackup)
    XCTAssertNil(app.takeRelaunchView(build: "14"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("notes.json").path))
  }

  func testRelaunchDefersMissingDraftsUntilFreshInventory() throws {
    let page = try WebTestPage()
    try page.run("""
      const pkg = name => ({id:'formula:'+name, type:'formula', name, direct:true, version:'1'});
      const first=pkg('first'), late=pkg('late'), absent=pkg('absent');
      const data={formulae:[first],casks:[],environment:{},taps:[]};
      const drafts=[[first.id,'old'],[late.id,'pending'],[absent.id,'discard']];
      setInventory(data,{relaunchView:{drafts},cached:true});
      assert(noteDrafts.size===1 && (await captureRelaunchView()).drafts.length===3,'Keep missing IDs pending');
      const editor=document.querySelector('.note-editor');
      editor.value='new';
      editor.dispatchEvent(new Event('input',{bubbles:true}));
      setInventory({...data,formulae:[first,late]});
      assert(noteDrafts.get(first.id).text==='new','Do not replay edits already restored');
      assert(noteDrafts.get(late.id).text==='pending' && document.querySelectorAll('.note-editor').length===2,
        'Restore a late package with its editor');
      setInventory({...data,formulae:[first,late,absent]});
      assert(!noteDrafts.has(absent.id),'Missing drafts expire after the first fresh inventory');
      return true;
      """)
  }

  func testRelaunchWaitsForNoteWritesAndKeepsFailedDrafts() throws {
    let page = try WebTestPage()
    try page.run("""
      const id = 'formula:demo';
      noteDrafts.set(id, {text:'retry', saving:true});
      let reject;
      const write = new Promise((_, fail) => { reject = fail; });
      pendingNoteWrites.add(write);
      let captured = false;
      const view = captureRelaunchView().then(value => { captured = true; return value; });
      await new Promise(resolve => setTimeout(resolve, 10));
      assert(!captured, 'Wait for the write');
      pendingNoteWrites.delete(write);
      reject(Error('Failed'));
      const saved = await view;
      assert(saved.drafts[0][1] === 'retry', 'Keep failed text');
      const pkg = {id,type:'formula',name:'demo',version:'1',direct:true};
      saved.drafts.push(['cask:missing','orphan']);
      noteDrafts.clear();
      setInventory({formulae:[pkg],casks:[],environment:{},taps:[]}, {relaunchView:saved});
      assert(noteDrafts.size === 1 && !noteDrafts.get(id).saving, 'Only installed editable drafts');
      return true;
      """)
  }

  func testNotesSurviveRefreshAndRelaunchAndFollowRemovalIdentities() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let inventory = """
      const pkg = (id) => ({id, name:'demo', type:id.split(':')[0], direct:true, apps:[], description:'Original description', version:'1'});
      const formula = pkg('formula:vendor/tools/demo'), cask = pkg('cask:demo');
      const data = {formulae:[formula], casks:[cask], environment:{}, taps:[]};
      setInventory(data);
      const ready = async predicate => {
        for (let i=0; i<150; i++) {
          if (predicate()) return;
          await new Promise(resolve => setTimeout(resolve, 15));
        }
        throw Error('Timed out waiting for note');
      };
      await ready(() => notesReady);
      const row = () => document.querySelector('#formula .package-row');
      """
    do {
      let page = try WebTestPage(notesDirectory: directory)
      try page.run(inventory + """
        row().querySelector('button').click();
        document.querySelector('[data-note-action="edit"]').click();
        const editor = document.querySelector('.note-editor');
        editor.value = '영상 <clip>';
        editor.dispatchEvent(new Event('input', {bubbles:true}));
        setInventory(data);
        assert(document.activeElement.value === '영상 <clip>', 'Refresh keeps draft and focus');
        document.querySelector('[data-note-action="save"]').click();
        await ready(() => row().querySelector('.personal-note')?.textContent === '영상 <clip>');
        assert(!document.querySelector('clip'), 'Note is plain text');
        const search = document.getElementById('search');
        search.value = '영상'; search.dispatchEvent(new Event('input'));
        assert(document.querySelectorAll('.package-row').length === 1, 'Note search uses the full package identity');
        setInventory({...data, formulae:[]}); setInventory(data);
        assert(row().querySelector('.personal-note'), 'Removing and reinstalling a package retains its note');
        const plan = {operation:'uninstall', token:'fixture', packages:[cask, formula], selectedCount:1};
        showPlan(plan, false);
        assert([...document.querySelectorAll('#confirm-list .confirmation-note:not([hidden])')].length === 1 &&
          document.querySelector('#confirm-list tr:nth-child(2) .confirmation-note').textContent === '영상 <clip>',
          'Only matching removal target receives the note');
        return true;
        """)
    }
    let reopened = try WebTestPage(notesDirectory: directory)
    try reopened.run(inventory + """
      assert(row().querySelector('.personal-note').textContent === '영상 <clip>', 'Load from disk');
      row().querySelector('button').click();
      assert(row().nextElementSibling.textContent.includes('Original description'), 'Original description in details');
      document.querySelector('[data-note-action="edit"]').click();
      document.querySelector('[data-note-action="cancel"]').click();
      assert(packageNotes.get(formula.id) === '영상 <clip>', 'Cancel keeps saved text');
      document.querySelector('[data-note-action="edit"]').click();
      const input = document.querySelector('.note-editor'); input.value='';
      input.dispatchEvent(new Event('input', {bubbles:true})); document.querySelector('[data-note-action="save"]').click();
      await ready(() => !row().querySelector('.personal-note'));
      assert(row().querySelector('.description').textContent === 'Original description', 'Clearing restores fallback');
      return true;
      """)
    XCTAssertEqual(try PackageNotes(file: directory.appendingPathComponent("notes.json")).read(), [:])
  }
}
