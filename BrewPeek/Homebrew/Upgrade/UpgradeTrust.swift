import Foundation

struct UpgradeTrustTarget {
  let package: HomebrewPackageName
  let state: String
  let argument: String
  let reference: String
  var id: String { package.id }
  var type: String { package.type }
  var name: String { package.fullName }
  // Named upgrades can persist an item even when its entire tap is trusted.
  var requiresApproval: Bool {
    state == "untrusted" || (state == "tap" && argument == package.qualifiedName)
  }
  var fingerprint: [String] { [id, argument, reference] }
  var record: Record { ["id": id, "name": name, "type": type, "source": reference, "trust": state] }
}
struct UpgradeTrustPlan {
  let token = UUID().uuidString
  let keys: [String]
  let brew: String
  let targets: [UpgradeTrustTarget]
  var record: Record {
    ["operation": "trust", "token": token, "keys": keys, "packages": targets.map(\.record)]
  }
}
struct UpgradeTrustRequired: LocalizedError {
  let plan: UpgradeTrustPlan
  var errorDescription: String? { "Homebrew requires explicit trust before loading these packages." }
}

/// Inspect Tap metadata without loading third-party Formula/Cask Ruby or writing trust settings.
enum UpgradeTrust {
  static let script = #"""
    require "json"
    require "trust"
    require "keg"
    require "cask/caskroom"
    request = JSON.parse(PAYLOAD.unpack1("m0"))
    # 7.0.14 removed path arguments. Qualified dry runs stopped writing trust in 7.0.21.
    version = HOMEBREW_VERSION.match(/\A(\d+)\.(\d+)\.(\d+)/)
    raise "Could not verify Homebrew's preview behavior." unless version
    release = version.captures.map(&:to_i)
    named = (release <=> [7, 0, 14]) >= 0
    if named && (release <=> [7, 0, 21]) < 0
      raise "Update Homebrew to 7.0.21 or later to preview external tap upgrades without changing trust."
    end
    # Verify the installed origin without evaluating an untrusted recipe.
    installed = lambda do |type, token, origin|
      root = (type == :formula ? HOMEBREW_CELLAR : Cask::Caskroom.path)/token
      next false unless root.directory? && !root.symlink?
      entry = if type == :formula
        keg = Keg.from_rack(root)
        Pathname.new(keg) if keg
      elsif Cask::Caskroom.cask_installed?(token)
        root/".metadata"
      end
      next false unless entry && !entry.symlink?
      receipt = entry/"INSTALL_RECEIPT.json"
      next false unless receipt.file? && !receipt.symlink?
      data = JSON.parse(receipt.read)
      data.is_a?(Hash) && data["source"].is_a?(Hash) && data["source"]["tap"] == origin
    rescue SystemCallError, JSON::ParserError
      false
    end
    result = request.map do |item|
      type = item.fetch("type").to_sym
      raise "Invalid package type" unless [:formula, :cask].include?(type)
      tap_name = item.fetch("name").split("/").first(2).join("/")
      token = item.fetch("name").split("/").last
      tap = Tap.fetch(tap_name)
      if tap.official? && tap.name == (type == :formula ? "\#(HomebrewPackageName.coreTap)" : "\#(HomebrewPackageName.caskTap)")
        {"id" => item.fetch("id"), "state" => "official", "argument" => item.fetch("name"), "reference" => tap.name}
      else
        raise "Tap is not installed" unless tap.installed?
        files = type == :formula ? tap.formula_files_by_name : tap.cask_files_by_name
        path = files[token]
        raise "Canonical package file not found; aliases require explicit canonical selection" unless path && path.file?
        implicit = tap.respond_to?(:implicitly_trusted?) ? tap.implicitly_trusted? : tap.official?
        state = if implicit
          "official"
        elsif named
          # Use the exact entry Homebrew would store for this tap's current remote.
          _, entry = Homebrew::Trust.target(item.fetch("name"), type: type)
          if Homebrew::Trust.trusted_entries(type).include?(entry)
            "package"
          elsif Homebrew::Trust.trusted_tap?(tap)
            "tap"
          else
            "untrusted"
          end
        elsif Homebrew::Trust.trusted_tap?(tap)
          "tap"
        elsif Homebrew::Trust.trusted?(type, item.fetch("name"))
          "package"
        else
          "untrusted"
        end
        argument = named ? item.fetch("name") : path.expand_path.to_s
        {"id" => item.fetch("id"), "state" => state, "argument" => argument, "reference" => tap.reference,
         "installed" => installed.call(type, token, tap.name)}
      end
    end
    puts JSON.generate(result)
    """#

  struct Command {
    let arguments: [String]
    let targets: [UpgradePackage]
    fileprivate init(arguments: [String], targets: [UpgradePackage]) {
      self.arguments = arguments
      self.targets = targets
    }
  }

  private static func validArgument(_ value: String, for package: HomebrewPackageName) -> Bool {
    if value == package.qualifiedName { return true }
    return value.hasPrefix("/") && value.hasSuffix("/" + package.token + ".rb")
      && value.filter { $0 == "/" }.count > 2 && !value.contains("\n")
  }

  static func commands(_ packages: [UpgradePackage], preview: Bool) throws -> [Command] {
    guard !packages.isEmpty else { throw InventoryError(message: "Select at least one package.") }
    for package in packages {
      guard let identity = HomebrewPackageName(id: package.id) else {
        throw InventoryError(message: "Invalid package identity.")
      }
      if identity.isOfficial && package.upgradeTrust == nil { continue }
      guard let target = package.upgradeTrust, target.id == package.id, !target.requiresApproval,
        validArgument(target.argument, for: identity)
      else { throw InventoryError(message: "Unsafe upgrade arguments. Review package trust again.") }
    }
    let formulaNames = Set(packages.filter { $0.type == "formula" }.map(\.name))
    let hasSharedName = packages.contains { $0.type == "cask" && formulaNames.contains($0.name) }
    let groups = hasSharedName || packages.contains { !$0.identity.isOfficial }
      ? [packages.filter { $0.type == "formula" }, packages.filter { $0.type == "cask" }].filter { !$0.isEmpty }
      : [packages]
    return groups.map { group in
      var args = ["upgrade"] + (preview ? ["--dry-run"] : []) + ["--no-ask"]
      if groups.count > 1 || group.contains(where: { !$0.identity.isOfficial }) {
        args.append(group[0].type == "cask" ? "--cask" : "--formula")
      }
      return Command(arguments: args + group.map(\.upgradeArgument), targets: group)
    }
  }

  static func inspect(_ keys: [String], process: BrewProcess, control: UpgradePreparation) throws -> [UpgradeTrustTarget] {
    guard !keys.isEmpty else { throw InventoryError(message: "Select at least one package.") }
    var seen = Set<HomebrewPackageName>()
    var official: [String: UpgradeTrustTarget] = [:]
    var external: [HomebrewPackageName] = []
    for key in keys {
      guard let package = HomebrewPackageName(id: key), seen.insert(package).inserted else {
        throw InventoryError(message: "Invalid package trust target.")
      }
      if package.isOfficial {
        official[key] = UpgradeTrustTarget(package: package, state: "official",
          argument: package.qualifiedName, reference: package.officialTap)
      } else {
        external.append(package)
      }
    }
    var resolved = official
    if !external.isEmpty {
      let requests = external.map { ["id": $0.id, "type": $0.type, "name": $0.fullName] }
      let payload = try JSONSerialization.data(withJSONObject: requests).base64EncodedString()
      let text = try process.inspectMetadata(script.replacingOccurrences(of: "PAYLOAD", with: "\"" + payload + "\""), control: control)
      guard let records = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Record] else {
        throw InventoryError(message: "Homebrew returned invalid trust information.")
      }
      for row in records {
        guard let id = row["id"] as? String, let package = external.first(where: { $0.id == id }), resolved[id] == nil,
          let state = row["state"] as? String, ["official", "tap", "package", "untrusted"].contains(state),
          let argument = row["argument"] as? String, validArgument(argument, for: package),
          let reference = row["reference"] as? String, !reference.isEmpty else {
          throw InventoryError(message: "Homebrew returned invalid trust information.")
        }
        let target = UpgradeTrustTarget(package: package, state: state, argument: argument, reference: reference)
        guard !target.requiresApproval || row["installed"] as? Bool == true else {
          throw InventoryError(message: "Could not verify the installation of \(package.fullName). Refresh and try again.")
        }
        resolved[id] = target
      }
    }
    guard resolved.count == keys.count else { throw InventoryError(message: "Homebrew trust inspection was incomplete.") }
    return keys.compactMap { resolved[$0] }
  }

  static func requireTrusted(_ targets: [UpgradeTrustTarget], keys: [String], brew: String) throws {
    let blocked = targets.filter(\.requiresApproval)
    if !blocked.isEmpty { throw UpgradeTrustRequired(plan: UpgradeTrustPlan(keys: keys, brew: brew, targets: blocked)) }
  }
}
