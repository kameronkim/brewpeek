import Foundation

final class UpgradeProgress {
  private let before: [UpgradePackage]
  private let event: (Record) -> Void
  private(set) var items: [UpgradePackage]
  private var states: [String: String]
  private var sentStates: [String: String]
  private var packagesChanged = false
  private var touched = Set<String>()
  private var activityMatcher = PackageActivityMatcher()
  private var activity = PackageActivityBuffer()

  init(items: [UpgradePackage], before: [UpgradePackage], event: @escaping (Record) -> Void) {
    self.items = items
    self.before = before
    self.event = event
    states = Dictionary(uniqueKeysWithValues: items.map { ($0.id, "Waiting for Homebrew") })
    sentStates = states
    event(["kind": "progress", "packages": items.map(\.record), "states": states, "processed": 0])
  }

  func takeBatchActivity() -> Set<String> {
    defer { touched.removeAll() }
    return touched
  }

  func finish() {
    if let batch = activity.flush() { publishActivity(batch) }
  }

  private func publishActivity(_ batch: String) {
    var update: Record = ["kind": "activity", "line": batch]
    if packagesChanged {
      update["packages"] = items.map(\.record)
      packagesChanged = false
    }
    if states != sentStates {
      update["states"] = states
      update["processed"] = states.values.filter { $0 == "Awaiting verification" }.count
      sentStates = states
    }
    event(update)
  }

  func consume(_ line: String) {
    let installing = line.contains("Installing")
    let phase: String?
    if installing || line.contains("Upgrading") || line.contains("Pouring") {
      phase = "Installing…"
    } else if line.contains("Downloading") || line.contains("Fetching") {
      phase = "Downloading…"
    } else if line.contains("successfully") || line.contains("🍺") {
      phase = "Awaiting verification"
    } else {
      phase = nil
    }
    let heading = HomebrewDependencyHeading.parse(line)
    if let heading {
      var relationshipsChanged = false
      let names = heading.names
      for name in names {
        let dependencyID = HomebrewPackages.relationshipID(name, type: "formula")
        if !items.contains(where: { HomebrewPackages.relationshipID($0.fullName, type: $0.type) == dependencyID }) {
          let old = before.first(where: {
            HomebrewPackages.relationshipID($0.fullName, type: $0.type) == dependencyID
          })
          let item = UpgradePackage(
            name: old?.name ?? name.split(separator: "/").last.map(String.init) ?? name,
            fullName: old?.fullName ?? HomebrewPackageName.formula(name).normalizedName, type: "formula",
            current: old?.current ?? [], next: "", receipt: old?.receipt ?? "", apps: [],
            reason: "Detected during execution", dependencies: old?.dependencies ?? [],
            installationReceipts: old?.installationReceipts)
          items.append(item)
          relationshipsChanged = true
          states[item.id] = "Waiting for Homebrew"
        }
      }
      // Homebrew can reveal a new dependency before JSON metadata includes it.
      let parentID = HomebrewPackages.relationshipID(heading.parent, type: "formula")
      let parents = items.indices.filter {
        HomebrewPackages.relationshipID(items[$0].fullName, type: items[$0].type) == parentID
      }
      if parents.count == 1, let parent = parents.first {
        for name in names {
          let dependency = HomebrewPackages.relationshipID(name, type: "formula")
          if !items[parent].dependencies.contains(dependency) {
            items[parent].dependencies.append(dependency)
            relationshipsChanged = true
          }
        }
      }
      if relationshipsChanged {
        items = Upgrade.explainRelationships(items)
        packagesChanged = true
      }
    }
    // Output is activity, not proof of success. Percentages are intentionally not inferred.
    if let phase {
      let exactIDs = heading.map { heading in
        Set(([heading.parent] + heading.names).map { HomebrewPackages.relationshipID($0, type: "formula") })
      }
      let ambiguousNames = Set(Dictionary(grouping: items, by: \.name).filter { $0.value.count > 1 }.keys)
      for p in items {
        let matches: Bool
        if let exactIDs {
          matches = exactIDs.contains(HomebrewPackages.relationshipID(p.fullName, type: p.type))
        } else if ambiguousNames.contains(p.name) {
          // Free-form activity cannot disambiguate a bare name shared by a Tap or Cask.
          let qualified = p.fullName.contains("/") ? p.fullName
            : "homebrew/" + (p.type == "cask" ? "cask/" : "core/") + p.name
          matches = activityMatcher.matches(qualified, in: line)
        } else {
          matches = activityMatcher.matches(p.fullName, in: line) || activityMatcher.matches(p.name, in: line)
        }
        guard matches else { continue }
        states[p.id] = phase
        if phase != "Downloading…" { touched.insert(p.id) }
      }
    }
    if let batch = activity.append(line, separator: "\n") { publishActivity(batch) }
  }
}
