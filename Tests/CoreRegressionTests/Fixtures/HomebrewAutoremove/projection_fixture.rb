# Runs only pinned upstream helper functions and BrewPeek's read-only projection.
# No Homebrew loader, Cellar, filesystem package metadata, or mutation command is used.
require "json"
require "set"

# Homebrew normally supplies Sorbet/ActiveSupport and Ruby >= 3.4. These adapters
# allow the unchanged helper files to run with macOS's system Ruby as well.
module Kernel
  def sig; end
end
module T
  Set = ::Set
  Array = ::Array
  Hash = ::Hash
  def self.let(value, _type); value; end
  def self.cast(value, _type); value; end
  def self.nilable(type); type; end
  def self.untyped; Object; end
end
module Enumerable
  def exclude?(item); !include?(item); end
  unless method_defined?(:filter_map)
    def filter_map; map { |item| yield item }.select { |item| item }; end
  end
end
if RUBY_VERSION < "2.7"
  class Set
    def intersect?(items); items.any? { |item| include?(item) }; end
  end
end
class FormulaUnavailableError < StandardError; end
Tab = Struct.new(:runtime_dependencies, :poured_from_bottle, :installed_on_request) do
  def installed_on_request_present?; true; end
  def tap; "homebrew/core"; end
end
class Dependency
  attr_reader :name
  def initialize(name, build = false); @name, @build = name, build; end
  def build?; @build; end
  def to_formula; Formulary.factory(name); end
  alias to_installed_formula to_formula
end
Keg = Struct.new(:formula, :tab) do
  def name; formula.name; end
  def to_formula; formula; end
  def optlinked?; true; end
  def scheme_and_version; 1; end
end
class Formula
  attr_reader :name, :full_name, :deps, :any_installed_keg
  def initialize(name, runtime: [], build: [], source: false, pinned: false, requested: false)
    @name = @full_name = name
    @pinned = pinned
    @deps = build.map { |name| Dependency.new(name, true) }
    @any_installed_keg = Keg.new(self, Tab.new(runtime.map { |name| { "full_name" => name } }, !source, requested))
  end
  def self.installed; @installed; end
  def self.installed=(items); @installed = items; end
  def pinned?; @pinned; end
  def possible_names; [name]; end
  def installed_kegs; @installed_kegs ||= [any_installed_keg]; end
  def tap; full_name.include?("/") ? full_name.rpartition("/").first : "homebrew/core"; end
  def to_s; name; end
  def installed_runtime_formula_dependencies
    any_installed_keg.tab.runtime_dependencies.map { |dep| Formulary.factory(dep.fetch("full_name")) }
  end
  # Formula#missing_dependencies in the pinned commit uses receipt runtime
  # dependencies and the hidden keg names. Build deps do not enter this list.
  def missing_dependencies(hide: [])
    any_installed_keg.tab.runtime_dependencies.filter_map do |dep|
      name = dep.fetch("full_name")
      Dependency.new(name) if hide.include?(name)
    end
  end
end
module Formulary
  # Return the final name and tap as Homebrew does, without loading tap files.
  def self.tap_formula_name_type(ref, warn:)
    case ref
    when "previous/tools/old-lib", "previous/tools/remove-me", "ancient/tools/first-name", "homebrew/core/original-lib"
      ["remove-me", "fixture/tools", :migration, nil]
    when "ancient/tools/old-build-tool", "homebrew/core/old-build-tool"
      ["cmake", "homebrew/core", :migration, nil]
    when "loop/tools/remove-me"
      nil
    else
      tap, _, short = ref.rpartition("/")
      [short, tap, nil, nil]
    end
  end
  def self.factory(name)
    raise "tap trust required" if name == "untrusted"
    Formula.installed.find { |formula| formula.full_name == name } || raise(FormulaUnavailableError, name)
  end
end
module Utils
  def self.name_from_full_name(name); name.split("/").last; end
end
module Cask
  class Cask
    attr_reader :full_token, :depends_on
    def initialize(name, dependencies)
      @full_token = name
      @depends_on = Struct.new(:formula).new(dependencies)
    end
    def to_s; full_token; end
  end
  class Caskroom
    def self.casks; @casks; end
    def self.casks=(items); @casks = items; end
  end
end
class CaskDependent
  def initialize(cask); @cask = cask; end
  def runtime_dependencies
    @cask.depends_on.formula.flat_map do |name|
      formula = Formulary.factory(name)
      [formula, *formula.installed_runtime_formula_dependencies]
    end.uniq.map { |formula| Dependency.new(formula.full_name) }
  end
end
module Homebrew
  module EnvConfig
    def self.no_cleanup_formulae; ["cleanup-excluded", "mixed-excluded"].include?($scenario) ? "bar" : ""; end
  end
  class Cleanup
    def self.skip_clean_formula?(formula); formula.name == "bar"; end
  end
end

scenario, phase, capability, projection_path = ARGV
$LOADED_FEATURES.concat(["cleanup.rb", "cask/caskroom.rb", "utils/autoremove.rb", "installed_dependents.rb", "cask_dependent.rb"])
load File.join(__dir__, "autoremove.rb")
load File.join(__dir__, "installed_dependents.rb")
# Simulate the 7.0.16 move without duplicating the pinned safety algorithm.
if capability == "moved"
  def InstalledDependents.find_installed_build_dependents(kegs)
    [kegs, ["bar"]] if kegs.map(&:name) == ["cmake"]
  end
  InstalledDependents.define_singleton_method(:formulae_safe_to_remove, &Utils::Autoremove.method(:formulae_safe_to_remove))
  Utils::Autoremove.singleton_class.send(:remove_method, :formulae_safe_to_remove)
elsif capability == "missing"
  Utils::Autoremove.singleton_class.send(:remove_method, :formulae_safe_to_remove)
elsif capability == "broken"
  Utils::Autoremove.define_singleton_method(:formulae_safe_to_remove) { |*args| raise "fixture safety API failure" }
end

# Every case gets fresh package objects and an isolated module. Only the upstream
# implementation (including its API version) is shared within a batch.
def project(scenario, phase, script, path)
  $scenario = scenario
  cmake = Formula.new("cmake")
  bar = Formula.new("bar", build: ["cmake"], source: $scenario != "bottle", pinned: $scenario == "pinned")
  Formula.installed = [bar, cmake]
  selected = Cask::Cask.new("remove-me", ["bar", "cmake"])
  Cask::Caskroom.casks = [selected]
  case $scenario
  when "older-runtime", "older-runtime-chain", "unused-older-runtime", "missing-source-tap", "unrelated-source-tap"
    # The active keg has no dependencies. Only the older receipt requires the tool.
    bar = Formula.new("bar")
    cmake.define_singleton_method(:possible_names) { ["cmake", "old-cmake"] }
    dependency = case $scenario
    when "missing-source-tap" then "prior/tools/old-cmake"
    when "unrelated-source-tap" then "prior/tools/unrelated"
    else "homebrew/core/old-cmake"
    end
    older = Tab.new([{ "full_name" => dependency }], true, ["older-runtime", "missing-source-tap", "unrelated-source-tap"].include?($scenario))
    bar.installed_kegs.unshift(Keg.new(bar, older))
    Formula.installed = [bar, cmake]
    if $scenario == "older-runtime-chain"
      # First keep bar for an older keg of mid, then protect bar's own older dependency.
      mid = Formula.new("mid")
      mid.installed_kegs.unshift(Keg.new(mid, Tab.new([{ "full_name" => "bar" }], true, true)))
      Formula.installed << mid
    end
  when "mixed-taps", "missing-tap", "split-racks", "foreign-single", "mixed-active", "same-external"
    # Only the keg that could remain installed requires cmake.
    bar = Formula.new("bar")
    active = bar.any_installed_keg
    bar.installed_kegs.unshift(Keg.new(bar, Tab.new([], true, false))) unless $scenario == "foreign-single"
    kept = $scenario == "mixed-active" ? active : bar.installed_kegs.first
    kept.tab.runtime_dependencies = [{ "full_name" => "cmake" }]
    case $scenario
    when "split-racks"
      kept.define_singleton_method(:name) { "former-bar" }
    when "missing-tap"
      kept.tab.define_singleton_method(:tap) { nil }
    when "same-external"
      bar.define_singleton_method(:full_name) { "vendor/tools/bar" }
      bar.installed_kegs.each { |k| k.tab.define_singleton_method(:tap) { "vendor/tools" } }
      selected = Cask::Cask.new("remove-me", ["vendor/tools/bar", "cmake"])
      Cask::Caskroom.casks = [selected]
    else
      kept.tab.define_singleton_method(:tap) { "old/tap" }
    end
    Formula.installed = [bar, cmake]
  when "trailing-space", "partial-tap"
    other = Formula.new("other", requested: true)
    name = $scenario == "trailing-space" ? "cmake " : "fixture/cmake"
    other.installed_kegs.unshift(Keg.new(other, Tab.new([{ "full_name" => name }], true, true)))
    Formula.installed << other
  when "invalid-cask-dependency"
    bar.any_installed_keg.tab.runtime_dependencies = [{ "full_name" => 42 }]
  when "invalid-pinned-type"
    # An incomplete but readable entry must not hide the malformed receipt that follows.
    bar.any_installed_keg.tab.runtime_dependencies = [{ "version" => "1.0" }]
    cmake.define_singleton_method(:pinned?) { true }
    cmake.any_installed_keg.tab.runtime_dependencies = [{ "full_name" => 42 }]
  when "single-trailing-space", "primary-missing-name", "primary-invalid-type", "legacy-primary"
    other = Formula.new("other", requested: true)
    other.installed_kegs.unshift(Keg.new(other, Tab.new([], true, true))) if $scenario == "primary-missing-name"
    other.any_installed_keg.tab.runtime_dependencies = case $scenario
    when "single-trailing-space" then [{ "full_name" => "cmake " }]
    when "primary-missing-name" then [{ "version" => "1.0" }]
    when "primary-invalid-type" then [{ "full_name" => 42 }]
    when "legacy-primary"
      # A missing list lets Homebrew resolve the installed runtime dependencies instead.
      other.define_singleton_method(:installed_runtime_formula_dependencies) { [cmake] }
      nil
    end
    other.define_singleton_method(:missing_dependencies) { |hide: []| [] }
    Formula.installed << other
  when "migrated-primary", "migrated-older", "core-migrated-primary", "core-migrated-older"
    consumer = Formula.new("consumer", requested: true)
    older = Keg.new(consumer, Tab.new([], true, true))
    consumer.installed_kegs.unshift(older)
    keg = $scenario.end_with?("-older") ? older : consumer.any_installed_keg
    reference = $scenario.start_with?("core-") ? "old-build-tool" : "ancient/tools/old-build-tool"
    keg.tab.runtime_dependencies = [{ "full_name" => reference }]
    Formula.installed << consumer
  when "unknown-older-origin"
    bar = Formula.new("bar")
    older = Tab.new([], false, false)
    older.define_singleton_method(:installed_on_request_present?) { false }
    bar.installed_kegs.unshift(Keg.new(bar, older))
    Formula.installed = [bar, cmake]
  when "direct-older", "direct-active", "direct-both", "unused-both"
    bar.any_installed_keg.tab.installed_on_request = ["direct-active", "direct-both"].include?($scenario)
    older = Tab.new([], false, ["direct-older", "direct-both"].include?($scenario))
    bar.installed_kegs.unshift(Keg.new(bar, older))
  when "mixed-runtime", "mixed-excluded"
    bar = Formula.new("bar", runtime: ["cmake", "shared"])
    pinned = Formula.new("pinned", runtime: ["pinned-child"], pinned: true)
    Formula.installed = [bar, cmake, pinned, Formula.new("pinned-child"), Formula.new("shared"), Formula.new("unrelated")]
    selected = Cask::Cask.new("remove-me", ["bar", "pinned"])
    Cask::Caskroom.casks = [selected, Cask::Cask.new("keep-me", ["shared"])]
  when "cask-kept", "bottle"
    Cask::Caskroom.casks << Cask::Cask.new("keep-me", ["bar"])
  when "missing-only", "missing-mixed", "untrusted"
    names = $scenario == "untrusted" ? ["untrusted"] : ["unavailable"]
    names << "bar" if $scenario == "missing-mixed"
    selected = Cask::Cask.new("remove-me", names)
    Cask::Caskroom.casks = [selected]
  when "outside-scope"
    selected = Cask::Cask.new("remove-me", ["cmake"])
    Cask::Caskroom.casks = [selected]
  when "runtime"
    bar = Formula.new("bar", runtime: ["cmake"])
    Formula.installed = [bar, cmake]
    Cask::Caskroom.casks << Cask::Cask.new("keep-me", ["bar"])
  when "chain"
    mid = Formula.new("mid", build: ["cmake"], source: true)
    bar = Formula.new("bar", build: ["mid"], source: true)
    Formula.installed = [bar, mid, cmake]
    selected = Cask::Cask.new("remove-me", ["bar", "mid", "cmake"])
    Cask::Caskroom.casks = [selected, Cask::Cask.new("keep-me", ["bar"])]
  end
  if ["invalid-selected-type", "invalid-dependent-type"].include?($scenario)
    selected = Formula.new("remove-me", requested: true)
    other = Formula.new("other", requested: true)
    broken = $scenario == "invalid-selected-type" ? selected : other
    broken.any_installed_keg.tab.runtime_dependencies = [{ "full_name" => 42 }]
    # Homebrew reads the name as a string before checking automatic cleanup candidates.
    other.define_singleton_method(:missing_dependencies) do |hide: []|
      any_installed_keg.tab.runtime_dependencies.each { |dep| dep["full_name"].match(/./) }
      []
    end
    Formula.installed = [selected, other]
    Cask::Caskroom.casks = []
  elsif $scenario.start_with?("renamed-")
    selected = Formula.new("remove-me", requested: true)
    selected.define_singleton_method(:full_name) { "fixture/tools/remove-me" }
    selected.any_installed_keg.tab.define_singleton_method(:tap) { "fixture/tools" }
    selected.define_singleton_method(:possible_names) { ["remove-me", "old-lib"] }
    reference = case $scenario
    when "renamed-single", "renamed-both", "renamed-core-collision-older" then "old-lib"
    when "renamed-core-migration-older", "renamed-core-migration" then "original-lib"
    when "renamed-migrated" then "previous/tools/old-lib"
    when "renamed-tap-only", "renamed-tap-only-older" then "previous/tools/remove-me"
    when "renamed-chain-older" then "ancient/tools/first-name"
    when "renamed-loop" then "loop/tools/remove-me"
    when "renamed-other-tap-current" then "other/tools/remove-me"
    when "renamed-other-tap", "renamed-other-tap-older" then "other/tools/old-lib"
    else "fixture/tools/old-lib"
    end
    primary = $scenario.end_with?("-older") ? [] : [reference]
    primary.unshift("incomplete ") if $scenario == "renamed-primary"
    bar = Formula.new("bar", requested: true, runtime: primary)
    if $scenario.end_with?("-older", "-both", "-primary")
      older = $scenario == "renamed-primary" ? [] : [{ "full_name" => reference, "version" => "1" }]
      bar.installed_kegs.unshift(Keg.new(bar, Tab.new(older, true, true)))
    end
    Formula.installed = [selected, bar]
    if $scenario == "renamed-core-collision-older" || $scenario == "renamed-unrelated"
      core = Formula.new("old-lib", requested: true)
      Formula.installed << core
      selected = core if $scenario == "renamed-unrelated"
    end
    Cask::Caskroom.casks = []
  elsif ["selected-formula", "malformed-older-runtime", "missing-older-runtime"].include?($scenario)
    selected = Formula.new("remove-me", runtime: ["cmake"], build: ["cmake"], source: true, requested: true)
    Formula.installed = [selected, cmake]
    Cask::Caskroom.casks = []
    unless $scenario == "selected-formula"
      # An unrelated Formula's older receipt cannot establish what else is safe to remove.
      other = Formula.new("other", requested: true)
      runtime = $scenario == "malformed-older-runtime" ? [{ "version" => "1.0" }] : nil
      other.installed_kegs.unshift(Keg.new(other, Tab.new(runtime, true, true)))
      Formula.installed << other
    end
  end
  if $scenario == "build-tool"
    selected = cmake
    Cask::Caskroom.casks = []
  end
  if phase == "after"
    Cask::Caskroom.casks -= [selected]
    Formula.installed -= [selected]
  end
  Module.new.module_eval(script, path)
end

if scenario == "--batch"
  JSON.parse(File.read(projection_path)).each do |name, step, script|
    project(name, step, script, "#{name}-#{step}.rb")
  end
else
  project(scenario, phase, File.read(projection_path), projection_path)
end
