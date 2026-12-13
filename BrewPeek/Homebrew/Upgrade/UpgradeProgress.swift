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
    var exactIDs: Set<HomebrewPackageName>?
    if let heading = HomebrewDependencyHeading.parse(line) {
      var relationshipsChanged = false
      let parentID = HomebrewPackageName.formula(heading.parent)
      let dependencies = heading.names.map(HomebrewPackageName.formula)
      exactIDs = Set(dependencies + [parentID])
      for dependency in dependencies {
        if !items.contains(where: { $0.identity == dependency }) {
          let old = before.first { $0.identity == dependency }
          let item = UpgradePackage(
            name: old?.name ?? dependency.token,
            fullName: old?.fullName ?? dependency.normalizedName, type: "formula",
            current: old?.current ?? [], next: "", receipt: old?.receipt ?? "", apps: [],
            reason: "Detected during execution", dependencies: old?.dependencies ?? [],
            installationReceipts: old?.installationReceipts)
          items.append(item)
          relationshipsChanged = true
          states[item.id] = "Waiting for Homebrew"
        }
      }
      // Homebrew can reveal a new dependency before JSON metadata includes it.
      let parents = items.indices.filter { items[$0].identity == parentID }
      if parents.count == 1, let parent = parents.first {
        for dependency in dependencies {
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
      let ambiguousNames = Set(Dictionary(grouping: items, by: \.name).filter { $0.value.count > 1 }.keys)
      for p in items {
        let matches: Bool
        if let exactIDs {
          matches = exactIDs.contains(p.identity)
        } else {
          matches = activityMatcher.matches(p.identity, in: line, allowBare: !ambiguousNames.contains(p.name))
        }
        guard matches else { continue }
        states[p.id] = phase
        if phase != "Downloading…" { touched.insert(p.id) }
      }
    }
    if let batch = activity.append(line, separator: "\n") { publishActivity(batch) }
  }
}
