import Foundation

struct InstalledVersion {
  let version: String
  let fingerprint: String
  let removable: Bool
}
struct VersionCleanupPlan {
  let token = UUID().uuidString
  let package: HomebrewPackageName
  var key: String { package.id }
  var name: String { package.token }
  let versions: [InstalledVersion]
  func accepts(_ selected: [String]) -> Bool {
    guard !selected.isEmpty, Set(selected).count == selected.count else { return false }
    let eligible = Set(versions.filter(\.removable).map(\.version))
    return selected.allSatisfy(eligible.contains)
  }
  var fingerprint: [String] {
    versions.map { $0.version + "|" + $0.fingerprint + "|" + String($0.removable) }.sorted()
  }
  var record: Record {
    [
      "operation": "version-cleanup", "token": token, "selectedCount": 1, "key": key,
      "packages": versions.map { v -> Record in
        [
          "id": key + "@" + v.version, "name": name, "version": v.version,
          "removable": v.removable,
          "reason": v.removable ? "Old installed version" : "Kept by Homebrew",
          "availableVersion": v.removable ? "Remove" : "Keep",
        ]
      },
    ]
  }
}

/// Use Homebrew's keg eligibility and cleanup routines, without touching caches or other packages.
struct VersionCleanup {
  let engine: HomebrewPackages
  init(brew: String) { engine = HomebrewPackages(brew: brew) }
  static let script = #"""
    require "json"
    require "digest"
    require "cleanup"
    request = JSON.parse(PAYLOAD.unpack1("m0"))
    name = request.fetch("name")
    formula = Formulary.factory(name)
    \#(HomebrewPackageName.rubyFormulaQualifier)
    raise "The selected Formula changed. Refresh and try again." unless qualified.call(formula.full_name) == name
    def same_origin?(contents, keg, name)
      # Missing origin data keeps Homebrew's legacy cleanup policy.
      tap = JSON.parse(contents).dig("source", "tap")
      return true if tap.nil?
      ref = "#{tap}/#{keg.name}"
      return true if ref == name
      return false unless tap.is_a?(String) && tap.include?("/") && %r{\#(HomebrewPackageName.pattern)}.match?(ref)
      short, source, mapping = Formulary.tap_formula_name_type(ref, warn: false)
      [:migration, :rename].include?(mapping) && "#{source}/#{short}" == name
    end
    def version_records(formula, name)
      eligible = if formula.pinned? || Homebrew::Cleanup.skip_clean_formula?(formula)
        []
      else
        formula.eligible_kegs_for_cleanup(quiet: true).reject(&:optlinked?)
      end
      formula.installed_kegs.sort_by(&:version).map do |keg|
        path = Pathname.new(keg)
        receipt = path/"INSTALL_RECEIPT.json"
        contents = begin
          receipt.binread
        rescue Errno::ENOENT
          nil
        end
        receipt_identity = contents ? Digest::SHA256.hexdigest(contents) : "missing"
        identity = [path.to_s, path.stat.ino, receipt_identity,
                    keg.linked?, keg.optlinked?].join("|")
        {"version" => keg.version.to_s, "fingerprint" => identity,
         "removable" => eligible.include?(keg) && (!contents || same_origin?(contents, keg, name))}
      end
    end
    if request["selected"]
      formula.lock
      begin
        records = version_records(formula, name)
        selected = request.fetch("selected")
        raise "No versions selected" if selected.empty?
        raise "Installed versions changed. Review them again." unless records == request.fetch("expected")
        targets = selected.map do |version|
          record = records.find { |r| r.fetch("version") == version }
          raise "This version is no longer eligible for cleanup" unless record && record.fetch("removable")
          formula.installed_kegs.find { |k| k.version.to_s == version } || raise("Version no longer installed")
        end
        cleaner = Homebrew::Cleanup.new
        targets.each { |keg| cleaner.cleanup_keg(keg) }
        raise "Some versions could not be removed" unless cleaner.unremovable_kegs.empty?
      ensure
        formula.unlock
      end
    else
      puts JSON.generate({"name" => formula.name, "fullName" => formula.full_name,
                          "versions" => version_records(formula, name)})
    end
    """#
  static func script(_ payload: Record) throws -> String {
    let encoded = try JSONSerialization.data(withJSONObject: payload).base64EncodedString()
    return script.replacingOccurrences(of: "PAYLOAD", with: "\"" + encoded + "\"")
  }
  func prepare(key: String, control: UpgradePreparation = UpgradePreparation()) throws
    -> VersionCleanupPlan
  {
    guard let identity = HomebrewPackageName(id: key), identity.type == "formula" else {
      throw InventoryError(message: "Select an installed Formula to review versions.")
    }
    let text = try engine.process.inspectMetadata(
      Self.script(["name": identity.qualifiedName]), control: control)
    guard let data = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record,
      let name = data["name"] as? String, let fullName = data["fullName"] as? String,
      name == identity.token, HomebrewPackageName.formula(fullName) == identity,
      let records = data["versions"] as? [Record], !records.isEmpty
    else { throw InventoryError(message: "Could not verify installed versions.") }
    let versions = try records.map { r -> InstalledVersion in
      guard let version = r["version"] as? String, !version.isEmpty,
        let fingerprint = r["fingerprint"] as? String, !fingerprint.isEmpty,
        let removable = r["removable"] as? Bool
      else { throw InventoryError(message: "Homebrew returned incomplete version information.") }
      return InstalledVersion(version: version, fingerprint: fingerprint, removable: removable)
    }
    guard Set(versions.map(\.version)).count == versions.count else {
      throw InventoryError(message: "Homebrew returned duplicate installed versions.")
    }
    return VersionCleanupPlan(package: identity, versions: versions)
  }
  func execute(_ plan: VersionCleanupPlan, selected: [String], event: @escaping (Record) -> Void)
    throws -> Record
  {
    guard plan.accepts(selected) else {
      throw InventoryError(message: "Select only old versions that Homebrew allows removing.")
    }
    let expected = plan.versions.map { v -> Record in
      ["version": v.version, "fingerprint": v.fingerprint, "removable": v.removable]
    }
    let result = try engine.command(
      [
        "ruby", "-e",
        Self.script([
          "name": plan.package.qualifiedName, "expected": expected, "selected": selected,
        ]),
      ], environmentOverrides: ["HOMEBREW_DEV_CMD_RUN": "1", "HOMEBREW_NO_AUTOREMOVE": "1"]
    ) { line in
      event(["kind": "activity", "line": line])
    }
    event(["kind": "verifying"])
    var verified = false
    var details = result.1
    var records: [Record] = []
    do {
      let remaining = try prepare(key: plan.key)
      verified = true
      records = selected.map { version in
        let removed = !remaining.versions.contains { $0.version == version }
        return [
          "id": plan.key + "@" + version, "name": plan.name + " " + version,
          "outcome": removed && result.0 == 0 ? "removed" : "attention",
          "actualVersion": removed ? "Removed" : "Still installed",
          "message": removed
            ? (result.0 == 0
              ? "Version removed" : "Removed, but Homebrew reported an error. Review activity.")
            : "Version remains installed. Review activity and retry.",
        ]
      }
    } catch {
      details += "\n" + error.localizedDescription
      records = selected.map { version in
        [
          "id": plan.key + "@" + version, "name": plan.name + " " + version,
          "outcome": "attention", "actualVersion": "Unknown",
          "message": "Could not verify version removal. Refresh before retrying.",
        ]
      }
    }
    return [
      "kind": "result", "operation": "version-cleanup", "packages": records,
      "details": details, "verified": verified, "exitCode": result.0, "retryKeys": [plan.key],
    ]
  }
}
