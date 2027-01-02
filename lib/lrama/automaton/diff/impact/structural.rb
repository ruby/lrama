# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        class Structural < Preservation
          MAX_PASSES = 80

          # @rbs!
          #   type pair = Cover::Pair
          #   @prefix: pair
          #   type overrides = Hash[[pair, String], pair]
          #   @settled: Hash[[pair, String, String?], bool]

          attr_reader :paired #: Set[[String, String]]
          attr_reader :ignored, :extra #: Set[String]

          # @rbs (Table source, Table target, Symbol mode) -> void
          def initialize(source, target, mode)
            super(source, target, require_gotos: false)
            @mode = mode
            @left = aliases(source, target)
            @right = aliases(target, source)
            @overrides = {} #: overrides
            @ignored = Set.new
            @extra = Set.new
            @paired = Set.new
          end

          # Each new correspondence fixes a goto on the next pass. Conflicting
          # destinations for an already fixed goto count as a failed proof.
          # @rbs () -> self
          def run
            MAX_PASSES.times do |i|
              count = @overrides.size
              @settled = {}
              [violations, timing, paired, ignored, extra].each(&:clear)
              @prefix = advance(Cover::START, Cover::START)
              super
              break if @overrides.size == count
              violation(@cover.start, "goto", :fixed_point, :iteration_limit) if i == MAX_PASSES - 1
            end
            # A failed direction can include tentative rule pairs from a rejected path.
            [paired, ignored, extra].each(&:clear) unless violations.empty?
            self
          end

          private

          # @rbs (Table table, Table other) -> Hash[String, String]
          def aliases(table, other)
            return {} unless @mode == :unit

            # A second parent or a non-unit use permanently disqualifies an alias.
            parents = {} #: Hash[String, String?]
            table.rules.each_value do |rule|
              rule.rhs.each do |name|
                parent = rule.rhs.one? && rule.lhs != name ? rule.lhs : nil
                parents[name] = parents.fetch(name, parent) == parent ? parent : nil
              end
            end
            other.graph.symbols.each { |sym| parents.delete(sym.name) }
            table.terms.each { |name| parents.delete(name) }
            parents.compact
          end

          # @rbs (String name, Hash[String, String] map) -> String
          def canonical(name, map)
            resolve(name, map).sub(/\A(\$?@\{)([^:{}]+):/) { "#{$1}#{resolve($2 || raise, map)}:" }
          end

          # @rbs (String name, Hash[String, String] map) -> String
          def resolve(name, map)
            map.size.times { name = map[name] || break }
            name
          end

          # @rbs (RuleInfo rule, Table table, Hash[String, String] map) -> bool
          def silent?(rule, table, map)
            return @mode == :empty if rule.rhs.empty?
            return false unless rule.rhs.one?
            name = rule.rhs.fetch(0)
            @mode == :unit ? map[name] == rule.lhs : !table.terms.include?(name)
          end

          # The first shift also accounts for forced empty reductions before the first token.
          # @rbs (pair pair, String symbol, Integer id) -> pair
          def next_pair(pair, symbol, id)
            @overrides.fetch([pair, symbol]) do
              next advance(pair, super) unless pair.source.zero?
              row = @source.rows.fetch(0)
              dest = super(row.gotos.key?(symbol) ? pair : @prefix, symbol, id)
              next advance(pair, dest) unless row.shifts.key?(symbol)

              result = advance(@prefix, dest)
              result.width += @prefix.width - 1
              result
            end
          end

          # Only unit and empty reductions are silent. Neither exposes a third state.
          # @rbs (pair origin, pair dest) -> pair
          def advance(origin, dest)
            below, top = origin.target, dest.target
            return dest unless below && top
            rule = forced(top)
            return dest unless rule
            width = 1
            seen = Set.new #: Set[[Integer, Integer]]
            while rule && seen.add?([below, top])
              base = rule.rhs.empty? ? top : below
              id = @target.rows.fetch(base).gotos[rule.lhs]
              break unless id
              extra << rule.key
              width += 1 if rule.rhs.empty?
              below, top = base, id
              rule = forced(top)
            end
            Cover::Pair.new(source: dest.source, target: top, width: width)
          end

          # @rbs (Integer id) -> RuleInfo?
          def forced(id)
            row = @target.rows.fetch(id)
            key = row.default
            return if !key || row.reads? || @source.rules.key?(key)
            rule = @target.rules.fetch(key)
            rule if silent?(rule, @target, @right)
          end

          # @rbs (pair pair, String key, untyped actual) -> bool
          def reduction_matches?(pair, key, actual)
            other = actual.is_a?(String) ? actual : nil
            index = [pair, key, other] #: [pair, String, String?]
            @settled.fetch(index) do
              @settled[index] = settle(pair, @source.rules.fetch(key), other && @target.rules.fetch(other))
            end
          end

          # @rbs (pair pair, RuleInfo rule, RuleInfo? other) -> bool
          def settle(pair, rule, other)
            if !@target.rules.key?(rule.key) && silent?(rule, @source, @left)
              ignored << rule.key
              other = nil
            elsif other && compatible?(rule, other)
              paired << [rule.key, other.key] unless rule.key == other.key
            else
              return false
            end
            @cover.origins(pair, rule.key).all? do |origin|
              !origin.target || align(origin, pair, rule, other)
            end
          end

          # @rbs (RuleInfo a, RuleInfo b) -> bool
          def compatible?(a, b)
            return true if a.key == b.key
            return false if @target.rules.key?(a.key) || @source.rules.key?(b.key)
            return true unless @mode == :unit

            [a.lhs, *a.rhs].map { |name| canonical(name, @left) } ==
              [b.lhs, *b.rhs].map { |name| canonical(name, @right) }
          end

          # @rbs (pair origin, pair top, RuleInfo rule, RuleInfo? other) -> bool
          def align(origin, top, rule, other)
            dest = @cover.step(origin, rule.lhs)
            if other
              cursor = origin
              width = rule.rhs.sum { |name| (cursor = @cover.step(cursor, name)).width }
              return false unless width == other.rhs.size
              id = @target.rows.fetch(origin.target || raise).gotos[other.lhs]
              return false unless id
              expected = advance(origin, Cover::Pair.new(source: dest.source, target: id, width: 1))
            else
              expected = Cover::Pair.new(source: dest.source, target: top.target, width: rule.rhs.empty? ? 0 : top.width)
            end
            return true if dest == expected

            (@overrides[[origin, rule.lhs]] ||= expected) == expected
          end
        end
      end
    end
  end
end
