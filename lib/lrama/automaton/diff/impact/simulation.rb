# rbs_inline: enabled
# frozen_string_literal: true

require_relative "renaming"

module Lrama
  module Automaton
    module Diff
      module Impact
        class Simulation
          attr_reader :renaming #: Renaming

          # @rbs (Table old_table, Table new_table) -> void
          def initialize(old_table, new_table)
            @old = old_table
            @new = new_table
            @renaming = Renaming.new(@old, @new)
          end

          # @rbs () -> Hash[Symbol, untyped]
          def compare
            renames = renaming.match
            if renames
              return { verdict: renames.empty? ? "identical" : "renamed", renames: renames,
                       forward: [], reverse: [], timing: [] }
            end

            forward = Preservation.new(@old, @new).run
            reverse = Preservation.new(@new, @old).run
            result = { verdict: verdict(forward, reverse), renames: {}, timing: forward.timing,
                       forward: forward.violations, reverse: reverse.violations } #: Hash[Symbol, untyped]
            if result[:verdict] == "changed" && (reference = structural_reference)
              result[:reference] = reference
            end
            result
          end

          private

          # Structural comparisons ignore some reductions and never replace the named verdict.
          # @rbs () -> Hash[Symbol, untyped]?
          def structural_reference
            return if @old.optimized? || @new.optimized?

            rules = @new.rules.values.reject { |r| @old.rules.key?(r.key) }
            rules.concat(@old.rules.values.reject { |r| @new.rules.key?(r.key) })
            return if rules.empty?
            modes = [] #: Array[Symbol]
            terms = @old.terms | @new.terms
            modes << :unit if rules.any? { |r| r.rhs.one? && !terms.include?(r.rhs.fetch(0)) }
            modes << :structural
            modes << :empty if rules.any? { |r| r.rhs.empty? }
            modes.each do |mode|
              forward = Structural.new(@old, @new, mode).run
              reverse = Structural.new(@new, @old, mode).run
              result = verdict(forward, reverse)
              next if result == "changed"
              return { mode: mode, verdict: result, paired: forward.paired.to_a | reverse.paired.map(&:reverse),
                       ignored_old: (forward.ignored | reverse.extra).to_a, ignored_new: (reverse.ignored | forward.extra).to_a }
            end
            nil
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
          #   @parents: Hash[pair, [pair, String]?]
          #   @queue: Array[pair]
          #   @source: Table
          #   @target: Table

          attr_reader :violations, :timing #: Array[event]

          # @rbs (Table source, Table target, ?require_gotos: bool) -> void
          def initialize(source, target, require_gotos: true)
            @require_gotos = require_gotos
            @source = source
            @target = target
            @terms = target.terms.to_set
            @optimized = source.optimized?
            @timing = []
            @violations = []
          end

          # @rbs () -> self
          def run
            @cover = Cover.new(@source) { |pair, symbol, id| next_pair(pair, symbol, id) }
            @parents = { @cover.start => nil }
            @queue = []
            Cover.traverse(@source, @target, @queue) { |pair, a, b| compare(pair, a, b) }
            self
          end

          private

          # @rbs (pair pair, String symbol, Integer id) -> pair
          def next_pair(pair, symbol, id)
            if (origin = pair.target)
              row = @target.rows.fetch(origin)
              target = @source.rows.fetch(pair.source).gotos.key?(symbol) ? row.gotos[symbol] : row.shifts[symbol]
            end
            Cover::Pair.new(source: id, target: target, width: 1)
          end

          # @rbs (pair pair, Row a, Row b) -> void
          def compare(pair, a, b)
            if a.accept || b.accept
              violation(pair, @source.eof, a.action(@source.eof), b.action(@target.eof)) unless a.accept == b.accept
              return
            end

            record_timing(pair, a, b) if a.reads? != b.reads?
            a.shifts.each_key do |token|
              next if token == "YYerror" || visit(pair, token)
              violation(pair, token, a.action(token), b.action(token))
            end
            a.gotos.each_key do |name|
              violation(pair, name, :goto, :none) if !visit(pair, name) && @require_gotos
            end
            @cover.reductions(pair, @optimized ? a : nil) do |rule, token|
              next if token == "YYerror" || a.action(token) != rule
              actual = b.action(token) if @terms.include?(token)
              violation(pair, token, rule, actual) unless reduction_matches?(pair, rule, actual)
            end
          end

          # @rbs (pair pair, String key, untyped actual) -> bool
          def reduction_matches?(pair, key, actual)
            key == actual
          end

          # Cover already resolved the destination. Keep only the first BFS predecessor.
          # @rbs (pair pair, String symbol) -> bool
          def visit(pair, symbol)
            dest = @cover.step(pair, symbol)
            return false unless dest.target
            unless @parents.key?(dest)
              @parents[dest] = [pair, symbol]
              @queue << dest
            end
            true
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
            path = [] #: Array[String]
            cursor = pair
            while (edge = @parents.fetch(cursor))
              cursor, label = edge
              path << label
            end
            @violations << {source: pair.source, target: pair.target, symbol: symbol, path: path.reverse!,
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
