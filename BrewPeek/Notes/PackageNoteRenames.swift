import Foundation

extension Inventory {
  /// A package's oldnames/old_tokens can include migrations from another Tap.
  /// Verify candidate pairs against the owning Tap's rename table before showing a note.
  func formerNoteIDs(in installed: InstalledPackageInfo, notesFile: URL?) -> [String: [String]] {
    guard let notesFile, let notes = try? PackageNotes(file: notesFile).read(), !notes.isEmpty else { return [:] }
    let packages = installed.formulae.map(\.identity) + installed.casks.map(\.identity)
    let installedIDs = Set(packages.map(\.id))
    let orphans = Dictionary(grouping: notes.keys.filter { !installedIDs.contains($0) }
      .compactMap { HomebrewPackageName(id: $0) }, by: { $0 })
    guard !orphans.isEmpty else { return [:] }

    // Alternate official spellings need no rename lookup. Keep the original note keys.
    var result: [String: [String]] = [:]
    for package in packages {
      if let matches = orphans[package] { result[package.id] = matches.map(\.id).sorted() }
    }
    let current = Set(packages)
    struct Pair: Encodable {
      let type, tap, old, new, oldID, newID: String
    }
    var pairs: [Pair] = []
    func consider(_ raw: Record, package: HomebrewPackageName, formerNames: Any?) {
      guard let tap = raw["tap"] as? String, tap == package.tap,
        let formerNames = formerNames as? [String] else { return }
      for old in Set(formerNames) {
        let previous = HomebrewPackageName(type: package.type, fullName: old.contains("/") ? old : tap + "/" + old)
        guard package.sharesTap(with: previous), !current.contains(previous) else { continue }
        for note in orphans[previous] ?? [] {
          pairs.append(Pair(type: package.type, tap: tap, old: note.token, new: package.token,
            oldID: note.id, newID: package.id))
        }
      }
    }
    for f in installed.formulae { consider(f.raw, package: f.identity, formerNames: f.raw["oldnames"]) }
    for c in installed.casks { consider(c.raw, package: c.identity, formerNames: c.raw["old_tokens"]) }
    guard !pairs.isEmpty, let encoded = try? JSONEncoder().encode(pairs).base64EncodedString() else { return result }
    let script = """
      require "json"
      pairs = JSON.parse("\(encoded)".unpack1("m0"))
      matches = pairs.each_index.select do |i|
        p = pairs.fetch(i)
        tap = Tap.fetch(p.fetch("tap"))
        next false unless tap.installed? || (tap.official? && !Homebrew::EnvConfig.no_install_from_api?)
        names = p.fetch("type") == "formula" ? tap.formula_renames : tap.cask_renames
        names[p.fetch("old")] == p.fetch("new")
      rescue StandardError
        false
      end
      puts JSON.generate(matches)
      """
    guard let output = try? run("/usr/bin/env", ["HOMEBREW_DEV_CMD_RUN=1", brew, "ruby", "-e", script], timeout: 10),
      let indices = try? JSONDecoder().decode([Int].self, from: Data(output.utf8)) else { return result }
    for index in Set(indices) where pairs.indices.contains(index) {
      let pair = pairs[index]
      result[pair.newID, default: []].append(pair.oldID)
    }
    return result.mapValues { Array(Set($0)).sorted() }
  }
}
