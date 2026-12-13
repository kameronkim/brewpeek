require "cleanup"
require "cask/caskroom"
require "utils/autoremove"
require "tab"

# Loaded by brew ruby before the product projection. Only the installed packages are doubles.
TestKeg = Struct.new(:name, :tab, :to_formula) do
  def optlinked? = true
end
TestBuildDependency = Struct.new(:to_formula) do
  def name = to_formula.name
  def build? = true
end
class TestFormula < Formula
  attr_reader :name, :installed_kegs, :deps
  alias full_name name
  def initialize(name, flags, deps = [])
    @name = name
    @installed_kegs = flags.map do |flag|
      tab = Tab.new(homebrew_version: HOMEBREW_VERSION, installed_on_request: flag,
                    runtime_dependencies: [], poured_from_bottle: false)
      tab.tap = "homebrew/core"
      TestKeg.new(name, tab, self)
    end
    @deps = deps
  end
  def possible_names = [name]
  def any_installed_keg = installed_kegs.last
  def pinned? = false
  def tap = nil
  def installed_runtime_dependency_names = []
  def missing_dependencies(hide: []) = []
end

# Keep both the current build tool and the older keg's recorded runtime dependency.
shared = TestFormula.new("shared", [false])
mixed = TestFormula.new("mixed", [true, false], [TestBuildDependency.new(shared)])
# Only the tap metadata is simulated. Homebrew resolves both migration formats.
prior, middle, current = %w[prior/tools middle/tools fixture/tools].map { |name| Tap.fetch(name) }
core = CoreTap.instance
[core, prior, middle, current].each do |tap|
  tap.define_singleton_method(:alias_table) { {} }
  tap.define_singleton_method(:formula_renames) { {} }
end
prior.define_singleton_method(:tap_migrations) { { "old-runtime" => "middle/tools" } }
middle.define_singleton_method(:tap_migrations) { { "old-runtime" => "fixture/tools/older-runtime" } }
current.define_singleton_method(:tap_migrations) { {} }
# An older core receipt omits the tap. Its dependency moved, then changed name.
core.define_singleton_method(:tap_migrations) { { "core-old" => "fixture/tools/intermediate" } }
current.define_singleton_method(:formula_renames) { { "intermediate" => "core-moved" } }
external = lambda do |name|
  f = TestFormula.new(name, [false])
  f.define_singleton_method(:full_name) { "fixture/tools/#{name}" }
  f.define_singleton_method(:tap) { current }
  f.any_installed_keg.tab.tap = current
  f
end
mixed.installed_kegs.first.tab.runtime_dependencies = [
  { "full_name" => "prior/tools/old-runtime" }, { "full_name" => "core-old" },
  { "full_name" => "prior/tools/unmapped" },
]
foreign = TestFormula.new("foreign", [false, false])
foreign.installed_kegs.first.tab.tap = "other/tools"
foreign.installed_kegs.first.tab.runtime_dependencies = [{ "full_name" => "foreign-runtime" }]
packages = [
  foreign, TestFormula.new("foreign-runtime", [false]),
  mixed, shared, external.call("older-runtime"), external.call("core-moved"), external.call("unmapped"),
  # An omitted request flag reads as false, but is not evidence of a dependency install.
  TestFormula.new("unknown-origin", [nil, false]), TestFormula.new("unused", [false, false]),
]
Formula.define_singleton_method(:installed) { packages }
Cask::Caskroom.define_singleton_method(:casks) { [] }
