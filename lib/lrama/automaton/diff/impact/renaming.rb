# rbs_inline: enabled
# frozen_string_literal: true

require_relative "table"
require_relative "cover"

module Lrama
  module Automaton
    module Diff
      module Impact
        class Renaming
          attr_reader :rules #: Hash[String, String]

          # @rbs (Table old_table, Table new_table) -> void
          def initialize(old_table, new_table)
            @old = old_table
            @new = new_table
            @states = { 0 => 0 } #: Hash[Integer, Integer]
            @rules = {} #: Hash[String, String]
            @symbols = {} #: Hash[String, String]
            @pending = Hash.new { |hash, name| hash[name] = [] } #: Hash[String, Array[[Integer, Hash[String, Integer]]]]
            @queue = [] #: Array[Cover::Pair]
          end

          # @rbs () -> Hash[String, String]?
          def match
            return unless @old.reported.size == @new.reported.size
            return unless @old.eof == @new.eof && @old.terms.sort == @new.terms.sort
            return {} if @old.rows == @new.rows

            @terms = @old.terms.to_set
            Cover.traverse(@old, @new, @queue) do |_, a, b|
              compare(a, b)
              bind_unused_gotos if @queue.empty? && !@pending.empty?
            end
            return unless [@states, @rules, @symbols].all? { |map| map.invert.size == map.size }

            old_positions, new_positions = duplicate_positions(@old), duplicate_positions(@new)
            return if @rules.any? { |a, b| old_positions.fetch(a) != new_positions.fetch(b) }

            renames = @symbols.reject { |a, b| a == b }
            # Names shared by both grammars cannot participate in a rename.
            return if @new.graph.symbols.any? { |sym| renames.key?(sym.name) }
            targets = renames.values.to_set
            return if @old.graph.symbols.any? { |sym| targets.include?(sym.name) }
            renames
          rescue Mismatch
            nil
          end

          private

          class Mismatch < StandardError; end

          # Keep the occurrence number even if two identical productions have different actions.
          # @rbs (Table table) -> Hash[String, Integer]
          def duplicate_positions(table)
            counts = Hash.new(0) #: Hash[[String, Array[String]], Integer]
            table.rules.transform_values { |rule| counts[[rule.lhs, rule.rhs]] += 1 }
          end

          # @rbs () -> void
          def bind_unused_gotos
            left = unused_gotos(@old, @states.keys, @symbols.keys)
            right = unused_gotos(@new, @states.values, @symbols.values)
            raise Mismatch unless left.transform_values(&:size) == right.transform_values(&:size)

            left.each do |rows, names|
              others = right.fetch(rows)
              (names & others).each { |name| bind(name, name) }
              (names - others).zip(others - names) { |a, b| bind(a, b || raise(Mismatch)) }
            end
          end

          # Group the nonterminals by the positions of the rows with their gotos.
          # @rbs (Table table, Array[Integer] ids, Array[String] bound) -> Hash[Array[Integer], Array[String]]
          def unused_gotos(table, ids, bound)
            rows = Hash.new { |hash, name| hash[name] = [] } #: Hash[String, Array[Integer]]
            ids.each_with_index do |id, i|
              table.rows.fetch(id).gotos.each_key { |name| rows[name] << i }
            end
            (rows.keys - bound).group_by { |name| rows.fetch(name) }
          end

          # Only the first occurrence of a mapping needs to be explored.
          # @rbs [T < Object] (Hash[T, T] map, T a, T b) -> bool
          def register(map, a, b)
            return false if map[a] == b
            raise Mismatch if map.key?(a)
            map[a] = b
            true
          end

          # @rbs (Integer a, Integer? b) -> void
          def pair(a, b)
            raise Mismatch unless b
            return unless register(@states, a, b)
            dest = Cover::START.dup
            dest.source, dest.target = a, b
            @queue << dest
          end

          # Defer gotos until a corresponding reduction identifies the nonterminal.
          # @rbs (String a, String b) -> void
          def bind(a, b)
            return if a == b && @terms.include?(a)
            raise Mismatch if @terms.include?(a) || @terms.include?(b)
            return unless register(@symbols, a, b)
            @pending.delete(a)&.each { |id, targets| pair(id, targets[b]) }
          end

          # @rbs (String? a, String? b) -> void
          def reduction(a, b)
            return if a.nil? && b.nil?
            raise Mismatch unless a && b
            return unless register(@rules, a, b)

            x = @old.rules.fetch(a)
            y = @new.rules.fetch(b)
            raise Mismatch unless x.rhs.size == y.rhs.size
            bind(x.lhs, y.lhs)
            x.rhs.each_with_index { |name, i| bind(name, y.rhs.fetch(i)) }
          end

          # @rbs (Row a, Row b) -> void
          def compare(a, b)
            raise Mismatch unless a.accept == b.accept && a.errors.sort == b.errors.sort
            raise Mismatch unless a.shifts.size == b.shifts.size && a.gotos.size == b.gotos.size
            raise Mismatch unless a.reductions.size == b.reductions.size

            reduction(a.default, b.default)
            a.reductions.each { |token, key| reduction(key, b.reductions[token]) }
            a.shifts.each { |token, id| pair(id, b.shifts[token]) }
            a.gotos.each do |name, id|
              if (mapped = @symbols[name])
                pair(id, b.gotos[mapped])
              else
                @pending[name] << [id, b.gotos]
              end
            end
          end
        end
      end
    end
  end
end
