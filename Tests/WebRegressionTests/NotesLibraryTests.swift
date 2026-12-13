import Cocoa
import XCTest
@testable import BrewPeek

final class NotesLibraryTests: XCTestCase {
  func testLibraryFindsRenamedPackagesAndDeletesOnlyTheNoteUnderTheSavedName() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    let notes = ["cask:docker": "Containers", "cask:docker-desktop": "New setup",
      "formula:docker": "CLI only", "formula:vendor/tools/old": "Build", "formula:other/tools/old": "Other tap"]
    for (id, text) in notes { _ = try store.save(id: id, text: text) }

    let page = try WebTestPage(notesDirectory: directory)
    try page.run("""
      const app={id:'cask:docker-desktop',name:'docker-desktop',displayName:'Docker Desktop',type:'cask',
        version:'1',apps:[],formerNoteIDs:['cask:docker']};
      const tool={id:'formula:vendor/tools/new',name:'new',type:'formula',version:'1',formerNoteIDs:['formula:vendor/tools/old']};
      const data={formulae:[tool],casks:[app],taps:[],environment:{}};
      setInventory(data); await loadPackageNotes(); showPackageNotes();
      const row=id=>[...notesList.children].find(li=>li.dataset.noteId===id);
      const search=value=>{notesSearch.value=value;notesSearch.dispatchEvent(new Event('input'));};
      assert(!row('cask:docker').textContent.includes('Not installed'),'Confirmed Cask rename is installed');
      assert(row('formula:docker').textContent.includes('Not installed') && row('formula:other/tools/old').textContent.includes('Not installed'),
        'Matching short names in another type or tap stay uninstalled');
      for (const query of ['DOCKER-DESKTOP','Docker Desktop']) {
        search(query);
        assert(notesList.children.length===2 && row('cask:docker') && row('cask:docker-desktop'),'New name finds both separate Cask notes');
      }
      search('vendor/tools/new');
      assert(notesList.children.length===1 && row('formula:vendor/tools/old').textContent.includes('vendor/tools/new'),
        'Qualified current Formula name finds and identifies the note under the old tap-qualified name');
      search('formula:vendor/tools/old'); assert(notesList.children.length===1,'Original ID remains searchable');
      setInventory({...data,formulae:[]});
      assert(row('formula:vendor/tools/old').textContent.includes('Not installed'),'Removing the renamed Formula updates the open library');
      search('vendor/tools/new'); assert(!notesList.children.length,'Removed rename no longer matches its former installed identity');
      setInventory(data); assert(notesList.children.length===1,'Reinstall restores the name match without changing the query');
      search('docker-desktop');
      row('cask:docker').querySelector('[data-action="ask"]').click();
      row('cask:docker').querySelector('[data-action="delete"]').click();
      return true;
      """)
    try page.wait { (try? page.run("return !deletingNote;") as? Bool) == true }
    XCTAssertEqual(try store.read(), notes.filter { $0.key != "cask:docker" })
    try page.run("""
      assert(notesList.children.length===1 && notesList.firstElementChild.dataset.noteId==='cask:docker-desktop',
        'Deleting the old note leaves the current note in the search results');return true;
      """)
  }

  func testDeletingSavedNotePreservesOnlyChangedDrafts() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    _ = try store.save(id: "formula:demo", text: "Saved")
    let page = try WebTestPage(notesDirectory: directory)
    try page.run("""
      const pkg = {id:'formula:demo',name:'demo',type:'formula',version:'1',direct:true};
      setInventory({formulae:[pkg],casks:[],taps:[],environment:{}});
      await loadPackageNotes();
      document.querySelector('.package-button').click();
      document.querySelector('[data-note-action="edit"]').click();
      const editor = document.querySelector('.note-editor');
      editor.value = 'Unsaved';
      editor.dispatchEvent(new Event('input', {bubbles:true}));
      showPackageNotes();
      notesList.querySelector('[data-action="ask"]').click();
      notesList.querySelector('[data-action="delete"]').click();
      return true;
      """)
    try page.wait { (try? page.run("return !deletingNote;") as? Bool) == true }
    XCTAssertTrue(try store.read().isEmpty)
    try page.run("""
      $('notes-done').click();
      assert(document.querySelector('.note-editor')?.value === 'Unsaved', 'Library deletion preserves draft');
      assert((await captureRelaunchView()).drafts[0]?.[1] === 'Unsaved', 'Keep edits across relaunch');
      document.querySelector('[data-note-action="save"]').click();
      return true;
      """)
    try page.wait { (try? page.run("return !noteDrafts.size;") as? Bool) == true }
    XCTAssertEqual(try store.read(), ["formula:demo": "Unsaved"])

    try page.run("""
      document.querySelector('[data-note-action="edit"]').click();
      assert(document.querySelector('.note-editor').value === 'Unsaved', 'Reopen the saved note without editing');
      showPackageNotes();
      notesList.querySelector('[data-action="ask"]').click();
      notesList.querySelector('[data-action="delete"]').click();
      return true;
      """)
    try page.wait { (try? page.run("return !deletingNote;") as? Bool) == true }
    try page.run("""
      $('notes-done').click();
      assert(!document.querySelector('.note-editor'), 'Close the untouched copy when deleting the note');
      assert(!(await captureRelaunchView()).drafts.length, 'No deleted note in relaunch drafts');
      return true;
      """)
    XCTAssertTrue(try store.read().isEmpty)
  }

  func testLibraryDeletionDuringRelaunchChecksDeferredAndRestoredEditorsAfterWrite() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    for name in ["early", "edited", "racing", "other"] {
      _ = try store.save(id: "formula:" + name, text: "Saved")
    }
    let page = try WebTestPage(notesDirectory: directory)
    try page.run("""
      const names = ['early','edited','racing','other'];
      const drafts = names.map(name => ['formula:' + name, name === 'edited' ? 'Unsaved' : 'Saved']);
      window.fullInventory = {formulae:names.map(name => ({id:'formula:' + name,name,type:'formula',version:'1',direct:true})),
        casks:[],taps:[],environment:{}};
      setInventory({...fullInventory,formulae:[]}, {cached:true,relaunchView:{drafts}});
      await loadPackageNotes();
      showPackageNotes();
      window.deleteFromLibrary = name => {
        const button = action => notesList.querySelector('[data-note-id="formula:' + name + '"] [data-action="' + action + '"]');
        button('ask')?.click();
        button('delete').click();
      };
      assert(currentNoteDrafts().length === 4 && !noteDrafts.size, 'Missing packages defer all editors');
      return true;
      """)
    try HomebrewOperationLock.withLock(at: store.file, lockName: ".package-notes.lock") {
      try page.run("deleteFromLibrary('early'); return true;")
      try page.wait { (try? page.run("return !deletingNote;") as? Bool) == true }
      try page.run("""
        assert(noteDeleteError && packageNotes.has('formula:early') && currentNoteDrafts().length === 4,
          'A rejected write retains the note and all pending editors');
        return true;
        """)
    }
    for name in ["early", "edited"] {
      try page.run("deleteFromLibrary('\(name)'); return true;")
      try page.wait { (try? page.run("return !deletingNote;") as? Bool) == true }
    }
    try page.run("""
      const pending = new Map((await captureRelaunchView()).drafts);
      assert(!pending.has('formula:early') && pending.get('formula:edited') === 'Unsaved' && pending.size === 3,
        'Remove only the untouched deferred copy before refreshing');
      deleteFromLibrary('racing');
      setInventory(fullInventory);
      assert(deletingNote && noteDrafts.has('formula:racing'), 'Fresh inventory restores an editor before write completion');
      return true;
      """)
    try page.wait { (try? page.run("return !deletingNote;") as? Bool) == true }
    try page.run("""
      const restored = new Map((await captureRelaunchView()).drafts);
      assert(restored.size === 2 && restored.get('formula:edited') === 'Unsaved' && restored.get('formula:other') === 'Saved',
        'Only the edited and unrelated drafts survive the refresh and the next relaunch');
      assert(document.querySelectorAll('.note-editor').length === 2, 'Deleted notes do not return as editors');
      return true;
      """)
    XCTAssertEqual(try store.read(), ["formula:other": "Saved"])
  }

  func testReportMenuFindsInstalledAndRemovedNotesAndDeletesOnlyTheConfirmedNote() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = PackageNotes(file: directory.appendingPathComponent("notes.json"))
    let formula = "formula:vendor/tools/demo", cask = "cask:demo", orphan = "formula:wget"
    _ = try store.save(id: formula, text: "Use for <clips>")
    _ = try store.save(id: cask, text: "Player")
    _ = try store.save(id: orphan, text: "Old downloads")

    let page = try WebTestPage(notesDirectory: directory)
    try page.run("""
      window.until = async condition => {
        for (let i=0; i<200; i++) {
          if (condition()) return;
          await new Promise(resolve => setTimeout(resolve, 10));
        }
        throw Error('Note action timed out');
      };
      window.sample = {formulae:[{id:'formula:vendor/tools/demo', type:'formula', name:'demo', version:'1'}],
        casks:[{id:'cask:demo', type:'cask', name:'demo', version:'1'}], taps:[], environment:{}};
      setInventory(sample); await until(() => notesReady);
      $('search').focus(); return true;
      """)

    let desktop = DesktopApp(output: directory.appendingPathComponent("inventory.json"))
    desktop.web = page.web
    let previousMenu = NSApp.mainMenu
    defer { NSApp.mainMenu = previousMenu }
    desktop.installMenu()
    let item = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
      .first { $0.action == #selector(DesktopApp.showPackageNotes) })
    XCTAssertFalse(desktop.validateMenuItem(item))
    desktop.hasDisplayedData = true
    XCTAssertTrue(desktop.validateMenuItem(item))
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    try page.run("""
      await until(() => notesDialog.open);
      window.row = id => [...notesList.children].find(li => li.dataset.noteId === id);
      window.filterNotes = value => { notesSearch.value=value; notesSearch.dispatchEvent(new Event('input')); };
      const id='formula:vendor/tools/demo', orphan='formula:wget';
      assert(document.activeElement===notesSearch && notesList.children.length===3,'Menu opens searchable sheet');
      assert(row(id).textContent.includes('vendor/tools/demo') && row(id).textContent.includes('Formula')
        && row('cask:demo').textContent.includes('Cask'),'Tap and type distinguish names');
      assert(row(id).textContent.includes('<clips>') && !notesList.querySelector('clips'),'Literal note text');
      filterNotes('PLAYER'); assert(notesList.children.length===1 && row('cask:demo'),'Find by note text');
      filterNotes('vendor/tools'); assert(notesList.children.length===1 && row(id),'Find by package identity');
      filterNotes('nothing matches'); assert($('notes-status').textContent==='No matching notes.','Empty search');
      filterNotes('wget'); assert(row(orphan).textContent.includes('Not installed'),'Removed package remains visible');
      const wget={id:orphan,type:'formula',name:'wget',version:'1'};
      setInventory({...sample,formulae:[...sample.formulae,wget]});
      assert(!row(orphan).textContent.includes('Not installed') && notesSearch.value==='wget','Reinstall updates badge in place');
      setInventory(sample);row(orphan).querySelector('[data-action="ask"]').click();
      row(orphan).querySelector('[data-action="cancel"]').click();
      assert(packageNotes.has(orphan) && notesDialog.open,'Cancel keeps the note');
      row(orphan).querySelector('[data-action="ask"]').click();
      return true;
      """)
    try HomebrewOperationLock.withLock(at: store.file, lockName: ".package-notes.lock") {
      _ = try page.run("""
        row('formula:wget').querySelector('[data-action="delete"]').click();
        await until(() => $('notes-status').textContent.includes('Could not delete'));
        assert(packageNotes.has('formula:wget'),'Failed delete retains the note');return true;
        """)
    }
    try page.run("""
      row('formula:wget').querySelector('[data-action="delete"]').click();
      await until(() => !packageNotes.has('formula:wget'));
      filterNotes('');assert(notesList.children.length===2,'Only the confirmed note disappears');
      $('notes-done').click(); await until(() => !popupScroll);
      assert(document.activeElement===$('search'),'Done returns focus to the inventory');
      return true;
      """)
    XCTAssertEqual(try store.read(), [formula: "Use for <clips>", cask: "Player"])
    XCTAssertTrue(page.messages.values.isEmpty)
  }
}
