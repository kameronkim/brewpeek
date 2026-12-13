import Foundation

struct PackageRemovalPlan {
  let token = UUID().uuidString
  let package: UpgradePackage
  var dependencies: [UpgradePackage] = []
  var packages: [UpgradePackage] { [package] + dependencies }
  var uninstallArguments: [String] {
    package.type == "cask"
      ? ["uninstall", "--cask", package.argument]
      : PackageRemoval.formulaUninstallArguments([package])
  }
  var fingerprint: [String] {
    packages.map { [$0.id, $0.current.joined(separator: ","), $0.receipt] + $0.apps.sorted() }
      .map { $0.joined(separator: "|") }.sorted()
  }
  var record: Record {
    [
      "operation": "uninstall", "token": token, "selectedCount": 1,
      "packages": packages.map { p -> Record in
        var item = p.record
        item["action"] = "uninstall"
        item["availableVersion"] = "Not installed"
        item["installedVersions"] = p.current
        return item
      },
    ]
  }
}

/// Homebrew decides eligibility; only Formula dependencies of the selected package are in scope.
struct PackageRemoval {
  let engine: HomebrewPackages
  init(brew: String) { engine = HomebrewPackages(brew: brew) }

  // Keep this read-only. Homebrew's internal API may change; preparation must fail closed.
  static let dependencyScript = #"""
    require "json"
    require "set"
    require "cleanup"
    require "cask/caskroom"
    require "utils/autoremove"
    require "installed_dependents"
    class BrewPeekRemovalProjection
      Resolution = Struct.new(:confirmed, :direct, :cleanup)

      def initialize(request)
        @formulae = Formula.installed
        @casks = Cask::Caskroom.casks
        @type = request.fetch("type")
        @name = request.fetch("name")
        @scope = request["scope"]
        \#(HomebrewPackageName.rubyFormulaQualifier)
        @qualified = qualified
        @installed_names = @formulae.to_h { |f| [qualified.call(f.full_name), f.full_name] }
        @references = Hash.new { |cache, ref| cache[ref] = resolve(ref) }
        @blocked = []
        @dependencies = Hash.new { |map, f| map[f] = Set.new }
        if @type == "formula"
          @selected_formula = @formulae.find { |f| qualified.call(f.full_name) == qualified.call(@name) }
        else
          cask_key = ->(ref) { ref.delete_prefix("\#(HomebrewPackageName.caskTap)/") }
          @selected_cask = @casks.find { |c| cask_key.call(c.full_token) == cask_key.call(@name) }
        end
        @remaining = @formulae - [@selected_formula]
      end

      def call
        if @scope && (@selected_cask || (@type == "formula" && @references[@name].confirmed))
          abort "The selected package is installed again. Dependency cleanup stopped."
        end
        valid = read_primary_receipts
        check_selected_formula if @selected_formula
        scope = (@scope || initial_scope).map(&@qualified).to_set
        # Homebrew 7.0.16 moved the final check. Without it, keep all dependencies.
        safety = [InstalledDependents, Utils::Autoremove].find { |mod| mod.respond_to?(:formulae_safe_to_remove) }
        removable = safety && valid ? candidates(scope) : []
        check_installed_kegs(removable)
        names = prune(removable, safety).map(&:full_name).sort
        {"dependencies" => names, "blocked" => @blocked.uniq.sort}
      end

      private

      # Only an exact name or a Homebrew mapping can prove reinstallation.
      # Possible names can protect a dependency but never add a removal target.
      def resolve(ref)
        key = @qualified.call(ref)
        if (exact = @installed_names[key])
          return Resolution.new(true, [exact], [exact])
        end
        short, source, mapping = Formulary.tap_formula_name_type(key, warn: false)
        abort "Could not resolve the installed dependency #{ref}." unless short && source
        if (exact = @installed_names["#{source}/#{short}"])
          return Resolution.new(true, [exact], [exact])
        end
        @possible ||= @formulae.each_with_object({}) do |f, index|
          f.possible_names.each { |token| (index[token] ||= []) << f.full_name }
        end
        names = @possible.fetch(short, [])
        matches = names.select { |id| @qualified.call(id).start_with?("#{source}/") }
        # A missing tap can also mean its migration table disappeared.
        uncertain = matches.empty? && !mapping
        direct = uncertain && !ref.include?("/") ? names : matches
        Resolution.new(false, direct, uncertain ? names : matches)
      end

      def dependency_name(dep)
        value = dep.is_a?(Hash) && dep["full_name"]
        value if value.is_a?(String) && %r{\#(HomebrewPackageName.pattern)}.match?(value)
      end

      def record_dependency(f, full_name)
        return if f == @selected_formula || !full_name
        match = @references[full_name]
        @blocked << f.full_name if @selected_formula && match.direct.include?(@selected_formula.full_name)
        @dependencies[f].merge(match.cleanup)
      end

      def read_primary_receipts
        # Legacy receipts without a list use Homebrew's own fallback.
        valid = true
        @formulae.each do |f|
          deps = f.any_installed_keg&.tab&.runtime_dependencies
          next if deps.nil?
          if deps.is_a?(Array)
            names = deps.map { |dep| dependency_name(dep) }
            names.each { |ref| record_dependency(f, ref) }
            next if names.all?
          end

          # Incomplete names suspend cleanup. Invalid types also break dependent lookup.
          valid = false
          next if deps.is_a?(Array) && deps.all? { |dep|
            dep.is_a?(Hash) && (dep["full_name"].nil? || dep["full_name"].is_a?(String))
          }
          action = @scope ? "Dependency cleanup stopped." : "No packages were removed."
          abort "Could not verify dependencies. The Homebrew installation record for #{f.full_name} is invalid. #{action}"
        end
        valid
      end

      def check_selected_formula
        @blocked << "Pinned Formula" if @selected_formula.pinned?
        kegs = @selected_formula.installed_kegs
        parents = InstalledDependents.find_some_installed_dependents(kegs)
        if !parents && InstalledDependents.respond_to?(:find_installed_build_dependents)
          parents = InstalledDependents.find_installed_build_dependents(kegs)
        end
        @blocked.concat(parents[1]) if parents
      end

      def initial_scope
        return @selected_formula.installed_runtime_formula_dependencies.map(&:full_name) if @selected_formula
        raise "Selected package is no longer installed" unless @selected_cask
        @selected_cask.depends_on.formula.flat_map do |dependency|
          f = Formulary.factory(dependency)
          [f.full_name, *f.installed_runtime_formula_dependencies.map(&:full_name)]
        rescue FormulaUnavailableError
          # An unavailable Formula cannot establish a safe cleanup scope.
          []
        end
      end

      def candidates(scope)
        eligible = @remaining
        protected = @remaining.select(&:pinned?).flat_map do |f|
          [f.full_name, *f.installed_runtime_formula_dependencies.map(&:full_name)]
        end.to_set
        unless Homebrew::EnvConfig.no_cleanup_formulae.to_s.empty?
          excluded = @remaining.select { |f| Homebrew::Cleanup.skip_clean_formula?(f) }
          eligible -= excluded.flat_map { |f| [f, *f.installed_runtime_formula_dependencies] }
        end
        Utils::Autoremove.removable_formulae(eligible, @casks - [@selected_cask])
          .select { |f| scope.include?(@qualified.call(f.full_name)) && !protected.include?(f.full_name) }
      end

      # Keep the whole Formula if any keg could survive the requested uninstall.
      def check_installed_kegs(removable)
        @remaining.each do |f|
          break unless @selected_formula || removable.any?
          versions = f.installed_kegs
          primary = f.any_installed_keg
          candidate = removable.include?(f)
          if candidate
            tap, _, rack = @qualified.call(f.full_name).rpartition("/")
            removable.delete(f) unless versions.include?(primary)
          end

          versions.each do |keg|
            next if !candidate && keg == primary
            begin
              tab = keg.tab
            rescue JSON::ParserError, SystemCallError
              # Skip unreadable receipts, but never swallow errors resolving a readable reference.
              removable.clear
              next
            end
            if candidate
              removable.delete(f) unless keg.name == rack && tab.tap.to_s == tap &&
                tab.installed_on_request_present? && tab.installed_on_request == false
            end
            # Primary dependencies were recorded above. Keep reading other versions
            # even after excluding the Formula so their dependencies stay protected.
            next if keg == primary
            dependencies = tab.runtime_dependencies
            unless dependencies.is_a?(Array)
              removable.clear
              next
            end
            dependencies.each do |dep|
              full_name = dependency_name(dep)
              unless full_name
                removable.clear
                next
              end
              record_dependency(f, full_name)
            end
          end
        end
      end

      def prune(removable, safety)
        while removable.any?
          count = removable.size
          kegs = removable.map(&:any_installed_keg).compact
          required = InstalledDependents.find_some_installed_dependents(
            kegs + (@selected_formula ? @selected_formula.installed_kegs : []),
            casks: @selected_cask ? [@selected_cask] : [])
          required_names = required ? required[0].map(&:name) : []
          removable = removable.reject { |f| required_names.include?(f.name) }
          removable &= safety.formulae_safe_to_remove(removable, @remaining)
          break if removable.empty?

          # A newly retained Formula can keep another candidate alive on the next pass.
          needed = Set.new
          (@dependencies.keys - removable).each { |f| needed.merge(@dependencies.delete(f)) }
          removable.reject! { |f| needed.include?(f.full_name) }
          break if count == removable.size
        end
        removable
      end
    end

    request = JSON.parse(PAYLOAD.unpack1("m0"))
    puts JSON.generate(BrewPeekRemovalProjection.new(request).call)
    """#

  func eligibleDependencies(
    package: UpgradePackage, scope: [String]? = nil,
    control: UpgradePreparation? = nil
  ) throws -> [String] {
    var payload: Record = ["type": package.type, "name": package.fullName]
    if let scope { payload["scope"] = scope }
    let encoded = try JSONSerialization.data(withJSONObject: payload).base64EncodedString()
    let script = Self.dependencyScript.replacingOccurrences(
      of: "PAYLOAD", with: "\"" + encoded + "\"")
    let text = try engine.process.inspectMetadata(script, control: control ?? UpgradePreparation())
    guard let data = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record else {
      throw InventoryError(message: "Homebrew could not verify removable dependencies.")
    }
    guard let blocked = data["blocked"] as? [String] else {
      throw InventoryError(message: "Homebrew could not verify package dependents.")
    }
    if !blocked.isEmpty {
      throw InventoryError(
        message: "This Formula cannot be uninstalled while it is pinned or required by: "
          + blocked.joined(separator: ", "))
    }
    guard let names = data["dependencies"] as? [String], names.allSatisfy(HomebrewPackageName.isValid),
      Set(names.map(HomebrewPackageName.formula)).count == names.count
    else {
      throw InventoryError(message: "Homebrew could not verify removable dependencies.")
    }
    return names
  }

  // Casks without dependencies normally skip the Ruby projection. If any keg has
  // incompatible data, let Homebrew identify the active keg rather than guessing from JSON order.
  private static func needsReceiptCheck(_ info: InstalledPackageInfo) -> Bool {
    info.formulae.contains { formula in
      formula.receipts.contains { receipt in
        guard let value = receipt["runtime_dependencies"], !(value is NSNull) else { return false }
        guard let dependencies = value as? [Record] else { return true }
        return dependencies.contains { dependency in
          guard let name = dependency["full_name"], !(name is NSNull) else { return false }
          return !(name is String)
        }
      }
    }
  }

  func prepare(key: String, control: UpgradePreparation = UpgradePreparation()) throws
    -> PackageRemovalPlan
  {
    guard let identity = HomebrewPackageName(id: key) else {
      throw InventoryError(message: "Select an installed package to uninstall.")
    }
    let info = try engine.installedMetadata(control: control)
    let installed = try engine.resolvedPackages(info, control: control).retainingIDs(of: [identity])
    guard
      var package = installed.first(where: {
        $0.id == key && !$0.current.isEmpty
      })
    else {
      throw InventoryError(message: "This package is no longer installed. Refresh and try again.")
    }
    if package.type == "formula" {
      let receipts = info.formulae.first { $0.identity == identity }?.receipts ?? []
      guard receipts.contains(where: { $0["installed_on_request"] as? Bool == true }) else {
        throw InventoryError(
          message:
            "This Formula was installed as a dependency. Remove it together with the package that requires it."
        )
      }
    }
    package.reason = "Selected"
    let names =
      package.type == "cask" && package.dependencies.isEmpty && !Self.needsReceiptCheck(info)
      ? [] : try eligibleDependencies(package: package, control: control)
    let dependencies = try names.map { name -> UpgradePackage in
      guard
        var p = installed.first(where: {
          $0.identity == .formula(name) && !$0.current.isEmpty
        })
      else {
        throw InventoryError(message: "Dependency information changed. Refresh and try again.")
      }
      p.reason = "Unused dependency"
      p.relationship = "No longer needed after removing " + package.name
      return p
    }
    return PackageRemovalPlan(package: package, dependencies: dependencies)
  }

  /// Use the same receipt-matched scope after uninstall and when resuming a saved cleanup.
  func reviewDependencies(
    of root: UpgradePackage, confirmed: [UpgradePackage], installed: [UpgradePackage],
    control: UpgradePreparation? = nil
  ) throws -> (targets: [UpgradePackage], kept: [Record]) {
    let byID = Dictionary(uniqueKeysWithValues: installed.retainingIDs(of: confirmed).map { ($0.id, $0) })
    let present = confirmed.compactMap { saved -> (package: UpgradePackage, unchanged: Bool)? in
      guard let actual = byID[saved.id] else { return nil }
      return (actual, actual.current == saved.current && actual.receipt == saved.receipt)
    }
    // Changed packages stay installed and may still need other candidates.
    let scope = present.filter { $0.unchanged }.map { $0.package.fullName }
    let eligible: Set<HomebrewPackageName> = scope.isEmpty ? [] : Set(
      try eligibleDependencies(package: root, scope: scope, control: control).map(HomebrewPackageName.formula))
    var targets: [UpgradePackage] = []
    var kept: [Record] = []
    for (actual, unchanged) in present {
      if unchanged && eligible.contains(actual.identity) {
        var package = actual
        package.reason = "Unused dependency"
        package.relationship = "No longer needed after removing " + root.name
        targets.append(package)
      } else {
        var row = actual.record
        row["status"] = "Kept"
        row["outcome"] = "kept"
        row["message"] = unchanged
          ? "Still required, directly installed, pinned, or excluded by Homebrew."
          : "Installation changed since the original confirmation."
        row["actualVersion"] = actual.current.joined(separator: ", ")
        kept.append(row)
      }
    }
    return (targets, kept)
  }

  static func formulaUninstallArguments(_ packages: [UpgradePackage]) -> [String] {
    ["uninstall", "--formula"]
      + (packages.contains { $0.current.count > 1 } ? ["--force"] : [])
      + packages.map(\.argument)
  }

  func runUninstall(
    _ arguments: [String], log: inout UpdateLogBuffer, event: @escaping (Record) -> Void
  ) throws -> Int32 {
    var activity = PackageActivityBuffer()
    let result = try engine.command(arguments, environmentOverrides: ["HOMEBREW_NO_AUTOREMOVE": "1"]) { line in
      if let batch = activity.append(line + "\n") {
        event(["kind": "activity", "line": batch])
      }
    }
    if let batch = activity.flush() { event(["kind": "activity", "line": batch]) }
    log.append(result.1)
    return result.0
  }

  func execute(_ plan: PackageRemovalPlan, event: @escaping (Record) -> Void) throws -> Record {
    var details = UpdateLogBuffer()
    var states = Dictionary(
      uniqueKeysWithValues: plan.packages.map { ($0.id, "Waiting for Homebrew") })
    func progress(_ processed: Int) {
      event([
        "kind": "progress", "packages": plan.record["packages"]!, "states": states,
        "processed": processed,
      ])
    }
    let package = plan.package
    states[package.id] = "Uninstalling…"
    progress(0)
    let packageExit = try runUninstall(plan.uninstallArguments, log: &details, event: event)
    var dependencyExit: Int32 = 0
    var kept = Set<String>()
    var attempted = Set<String>()
    // Never remove dependencies unless the selected package is confirmed absent and its command succeeded.
    do {
      let remaining = try engine.installed().retainingIDs(of: plan.packages)
      if packageExit == 0 && !remaining.contains(where: { $0.id == package.id })
        && !plan.dependencies.isEmpty
      {
        states[package.id] = "Uninstalled"
        let review = try reviewDependencies(
          of: package, confirmed: plan.dependencies, installed: remaining)
        let targets = review.targets
        attempted = Set(targets.map(\.id))
        kept = Set(review.kept.compactMap { $0["id"] as? String })
        for p in plan.dependencies {
          if attempted.contains(p.id) { states[p.id] = "Removing unused dependency…" }
          else if kept.contains(p.id) { states[p.id] = "Kept — no longer eligible for removal" }
          else { states[p.id] = "Uninstalled" }
        }
        progress(1)
        if !targets.isEmpty {
          dependencyExit = try runUninstall(
            Self.formulaUninstallArguments(targets), log: &details, event: event)
        }
      }
    } catch {
      dependencyExit = 1
      details.append("\nDependency removal stopped: " + error.localizedDescription)
    }
    event(["kind": "verifying"])
    var verified = false
    var records: [Record] = []
    do {
      let remaining = try engine.installed().retainingIDs(of: plan.packages)
      verified = true
      records = plan.packages.map { p in
        var item = p.record
        item["action"] = "uninstall"
        let actual = remaining.first { $0.id == p.id }
        item["actualVersion"] = actual?.current.joined(separator: ", ") ?? "Not installed"
        let exit = p.id == package.id ? packageExit : dependencyExit
        if actual == nil {
          item["outcome"] = exit == 0 ? "uninstalled" : "attention"
          item["message"] =
            exit == 0 ? "Uninstalled" : "Removed, but Homebrew reported an error. Review activity."
        } else if kept.contains(p.id) {
          item["outcome"] = "kept"
          item["message"] = "Kept because it is no longer eligible for removal."
        } else {
          item["outcome"] = "attention"
          item["message"] =
            p.id != package.id && !attempted.contains(p.id)
            ? "Dependency removal did not start. Review activity."
            : "Still registered as installed. Review activity and retry."
          if exit != 0 { item["outcome"] = "failed" }
        }
        return item
      }
    } catch {
      details.append("\n" + error.localizedDescription)
      records = plan.packages.map { p in
        var item = p.record
        item["action"] = "uninstall"
        item["outcome"] = "attention"
        item["message"] = "Could not verify removal. Refresh before retrying."
        item["actualVersion"] = "Unknown"
        return item
      }
    }
    return [
      "kind": "result", "operation": "uninstall", "packages": records,
      "details": details.text, "verified": verified,
      "exitCode": packageExit != 0 ? packageExit : dependencyExit,
    ]
  }
}
