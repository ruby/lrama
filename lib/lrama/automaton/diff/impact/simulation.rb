# rbs_inline: enabled
# frozen_string_literal: true

require_relative "table"
require_relative "renaming"
require_relative "cover"

module Lrama
  module Automaton
    module Diff
      module Impact
        class Simulation
          # @rbs (Table old_table, Table new_table, ?mode: Symbol) -> void
          def initialize(old_table, new_table, mode: :named)
            @old = old_table
            @new = new_table
            @mode = mode
          end

          # @rbs () -> Hash[Symbol, untyped]
          def compare
            renames = Renaming.new(@old, @new).match
            if renames
              return { verdict: renames.empty? ? "identical" : "renamed", renames: renames,
                       forward: [], reverse: [], timing: [] }
            end

            if @mode != :named
              if optimized?(@old) || optimized?(@new)
                raise ArgumentError, "structural comparison requires tables without eliminated unit rules"
              end
              return structural
            end

            forward = Preservation.new(@old, @new).run
            reverse = Preservation.new(@new, @old).run
            { verdict: verdict(forward, reverse), renames: {}, timing: forward.timing,
              forward: forward.violations, reverse: reverse.violations }
          end

          private

          # @rbs (Table table) -> bool
          def optimized?(table)
            table.nodes.values.any? { |node| node.transitions.any?(&:target) }
          end

          # @rbs () -> Hash[Symbol, untyped]
          def structural
            forward = Structural.new(@old, @new, @mode).run
            reverse = Structural.new(@new, @old, @mode).run
            { verdict: verdict(forward, reverse), renames: {}, timing: forward.timing,
              forward: forward.violations, reverse: reverse.violations,
              paired: forward.paired.to_a | reverse.paired.map(&:reverse),
              ignored_old: (forward.ignored | reverse.extra).to_a,
              ignored_new: (reverse.ignored | forward.extra).to_a }
          end

          # @rbs (Preservation forward, Preservation reverse) -> String
          def verdict(forward, reverse)
            if forward.violations.empty?
              reverse.violations.empty? ? "equivalent" : "extension"
            else
              reverse.violations.empty? ? "restriction" : "changed"
            end
          end
        end

        class Preservation
          # @rbs!
          #   type pair = Cover::Pair
          #   type event = Hash[Symbol, untyped]
          #   @cover: Cover
          #   @paths: Hash[pair, Array[String]]
          #   @queue: Array[pair]
          #   @source: Table
          #   @target: Table

          attr_reader :violations, :timing #: Array[event]

          # @rbs (Table source, Table target) -> void
          def initialize(source, target)
            @source = source
            @target = target
            @terms = target.terms.to_set
            @optimized = source.nodes.values.any? { |node| node.transitions.any?(&:target) }
            @timing = []
            @violations = []
          end

          # @rbs () -> self
          def run
            @cover = Cover.new(@source) do |pair, symbol, id|
              next_pair(pair, symbol, id)
            end
            @paths = { @cover.start => [] }
            @queue = [@cover.start]
            @queue.each do |pair|
              compare(pair, @source.rows.fetch(pair.source), @target.rows.fetch(pair.target || raise))
            end
            self
          end

          private

          # @rbs (pair pair, String symbol, Integer id) -> pair
          def next_pair(pair, symbol, id)
            if (origin = pair.target)
              row = @target.rows.fetch(origin)
              target = @source.rows.fetch(pair.source).gotos.key?(symbol) ? row.gotos[symbol] : shifts(pair, row)[symbol]
            end
            Cover::Pair.new(source: id, target: target, width: 1)
          end

          # @rbs (pair pair, Row row) -> Hash[String, Integer]
          def shifts(pair, row)
            row.shifts
          end

          # @rbs (pair pair, Row a, Row b) -> void
          def compare(pair, a, b)
            return if a.accept && b.accept
            if a.accept != b.accept
              violation(pair, @source.eof, a.action(@source.eof), b.action(@target.eof))
              return
            end

            record_timing(pair, a, b) if a.reads? != b.reads?
            a.shifts.each_key do |token|
              next if token == "YYerror"
              if shifts(pair, b).key?(token)
                visit(pair, token)
              else
                violation(pair, token, a.action(token), b.action(token))
              end
            end
            a.gotos.each_key { |name| visit_goto(pair, name) }
            reductions(pair, a) do |rule, token|
              next if token == "YYerror" || a.action(token) != rule
              actual = b.action(token) if @terms.include?(token)
              compare_reduction(pair, token, rule, actual)
            end
          end

          # Eliminated unit rules bypass LR paths. Check every token conservatively.
          # @rbs (pair pair, Row row) { (String, String) -> void } -> void
          def reductions(pair, row)
            if @optimized
              @source.terms.each do |token|
                key = row.action(token)
                yield key, token if key.is_a?(String)
              end
            else
              @cover.reductions(pair) { |key, token| yield key, token }
            end
          end

          # @rbs (pair pair, String token, String key, untyped actual) -> void
          def compare_reduction(pair, token, key, actual)
            violation(pair, token, key, actual) unless key == actual
          end

          # @rbs (pair pair, String name) -> void
          def visit_goto(pair, name)
            if @cover.step(pair, name).target
              visit(pair, name)
            else
              violation(pair, name, :goto, :none)
            end
          end

          # @rbs (pair pair, String symbol) -> void
          def visit(pair, symbol)
            dest = @cover.step(pair, symbol)
            return if @paths.key?(dest)
            @paths[dest] = @paths.fetch(pair) + [symbol]
            @queue << dest
          end

          # @rbs (pair pair, Row a, Row b) -> void
          def record_timing(pair, a, b)
            row, table = a.reads? ? [b, @target] : [a, @source]
            key = row.default
            return unless key
            @timing << {old_id: pair.source, new_id: pair.target, reads_before_reduce: a.reads? ? "OLD" : "NEW",
                        rule: key, action: !table.rules.fetch(key).action.nil?}
          end

          # @rbs (pair pair, String symbol, untyped expected, untyped actual) -> void
          def violation(pair, symbol, expected, actual)
            @violations << {source: pair.source, target: pair.target, symbol: symbol, path: @paths.fetch(pair),
                            expected: describe(expected), actual: describe(actual)}
          end

          # @rbs (untyped action) -> String
          def describe(action)
            case action
            when String then "reduce #{action}"
            when Integer then "shift"
            when Symbol then action.to_s
            else "error"
            end
          end
        end
      end
    end
  end
end

require_relative "structural"
