extension PackageRemoval {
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
}
