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
            super(source, target)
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
            MAX_PASSES.times do
              count = @overrides.size
              @settled = {}
              [violations, timing, paired, ignored, extra].each(&:clear)
              start = Cover::Pair.new(source: 0, target: 0, width: 1)
              @prefix = advance(start, start)
              super
              return self if @overrides.size == count
            end
            violation(@cover.start, "goto", :fixed_point, :iteration_limit)
            self
          end

          private

          # @rbs (Table table, Table other) -> Hash[String, String]
          def aliases(table, other)
            map = {} #: Hash[String, String]
            return map unless @mode == :unit

            uses = Hash.new { |h, name| h[name] = [] } #: Hash[String, Array[RuleInfo]]
            table.rules.each_value { |rule| rule.rhs.each { |name| uses[name] << rule } }
            (table.first.keys - other.first.keys - table.terms).each do |name|
              rules = uses[name]
              next unless rules.all? { |r| r.rhs.size == 1 }
              parents = rules.map(&:lhs).uniq
              map[name] = parents.fetch(0) if parents.one? && parents.first != name
            end
            map
          end

          # @rbs (String name, Hash[String, String] map) -> String
          def canonical(name, map)
            resolve(name, map).sub(/\A(\$?@\{)([^:{}]+):/) { "#{$1}#{resolve($2 || raise, map)}:" }
          end

          # @rbs (String name, Hash[String, String] map) -> String
          def resolve(name, map)
            map.size.times do
              parent = map[name]
              break unless parent
              name = parent
            end
            name
          end

          # @rbs (RuleInfo rule, Table table, Hash[String, String] map) -> bool
          def silent?(rule, table, map)
            return @mode == :empty if rule.rhs.empty?
            return false unless rule.rhs.one?
            name = rule.rhs.fetch(0)
            @mode == :unit ? map[name] == rule.lhs : !table.terms.include?(name)
          end

          # If the first token follows forced empty reductions, its shift
          # accounts for those pushes too. State 0 itself stays on the stack.
          # @rbs (pair pair, Row row) -> Hash[String, Integer]
          def shifts(pair, row)
            pair.source.zero? ? @target.rows.fetch(@prefix.target || raise).shifts : row.shifts
          end

          # @rbs (pair pair, String symbol, Integer id) -> pair
          def next_pair(pair, symbol, id)
            @overrides.fetch([pair, symbol]) do
              if pair.source.zero? && @source.rows.fetch(0).shifts.key?(symbol)
                dest = advance(@prefix, super)
                dest.width += @prefix.width - 1
                dest
              else
                advance(pair, super)
              end
            end
          end

          # A forced reduction needs no token. A unit rule replaces the top
          # state, whereas an empty rule pushes one more target state.
          # @rbs (pair origin, pair dest) -> pair
          def advance(origin, dest)
            return dest unless origin.target && dest.target
            return dest unless forced(dest.target)
            stack = [origin.target, dest.target] #: Array[Integer]
            seen = Set.new #: Set[[Integer, Integer]]
            while seen.add?([stack.fetch(-2), stack.fetch(-1)])
              rule = forced(stack.fetch(-1))
              break unless rule
              below = stack.fetch(-1 - rule.rhs.size)
              id = @target.rows.fetch(below).gotos[rule.lhs]
              break unless id
              extra << rule.key
              stack.pop(rule.rhs.size)
              stack << id
            end
            Cover::Pair.new(source: dest.source, target: stack.last, width: stack.size - 1)
          end

          # @rbs (Integer id) -> RuleInfo?
          def forced(id)
            row = @target.rows.fetch(id)
            key = row.default
            return if !key || row.reads? || @source.rules.key?(key)
            rule = @target.rules.fetch(key)
            rule if silent?(rule, @target, @right)
          end

          # @rbs (pair pair, String name) -> void
          def visit_goto(pair, name)
            visit(pair, name) if @cover.step(pair, name).target
          end

          # @rbs (pair pair, String token, String key, untyped actual) -> void
          def compare_reduction(pair, token, key, actual)
            other = actual.is_a?(String) ? actual : nil
            index = [pair, key, other] #: [pair, String, String?]
            valid = @settled.fetch(index) do
              @settled[index] = settle(pair, @source.rules.fetch(key), other && @target.rules.fetch(other))
            end
            violation(pair, token, key, actual) unless valid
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
              return false unless width(origin, rule) == other.rhs.size
              id = @target.rows.fetch(origin.target || raise).gotos[other.lhs]
              return false unless id
              expected = advance(origin, Cover::Pair.new(source: dest.source, target: id, width: 1))
            else
              expected = Cover::Pair.new(source: dest.source, target: top.target, width: rule.rhs.empty? ? 0 : top.width)
            end
            return true if dest == expected

            (@overrides[[origin, rule.lhs]] ||= expected) == expected
          end

          # @rbs (pair pair, RuleInfo rule) -> Integer
          def width(pair, rule)
            rule.rhs.sum do |name|
              pair = @cover.step(pair, name)
              pair.width
            end
          end
        end
      end
    end
  end
end
