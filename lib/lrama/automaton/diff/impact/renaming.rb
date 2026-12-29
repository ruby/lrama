# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        class Renaming
          # @rbs (Table old_table, Table new_table) -> void
          def initialize(old_table, new_table)
            @old = old_table
            @new = new_table
            @states = {} #: Hash[Integer, Integer]
            @rules = {} #: Hash[String, String]
            @symbols = {} #: Hash[String, String]
            @pending = Hash.new { |hash, name| hash[name] = [] } #: Hash[String, Array[[Integer, Hash[String, Integer]]]]
            @queue = [] #: Array[[Integer, Integer]]
          end

          # @rbs () -> Hash[String, String]?
          def match
            return unless parser_states(@old) == parser_states(@new)
            return unless @old.terms.sort == @new.terms.sort
            return {} if @old.rows == @new.rows

            pair(0, 0)
            @queue.each { |a, b| compare(@old.rows.fetch(a), @new.rows.fetch(b)) }
            return unless @states.values.uniq.size == @states.size

            bind_unused_gotos
            return unless @rules.values.uniq.size == @rules.size && @symbols.values.uniq.size == @symbols.size

            @symbols.reject { |a, b| a == b }
          rescue Mismatch
            nil
          end

          private

          class Mismatch < StandardError; end

          # @rbs (Table table) -> Integer
          def parser_states(table)
            table.nodes.values.count(&:report_id)
          end

          # The parser never follows a goto of a nonterminal it never reduces.
          # Such a goto needs a consistent name, but its target does not matter.
          # @rbs () -> void
          def bind_unused_gotos
            left = unused_gotos(@old, @states.keys, @symbols.keys)
            right = unused_gotos(@new, @states.values, @symbols.values)
            raise Mismatch unless left.transform_values(&:size) == right.transform_values(&:size)

            left.each do |rows, names|
              others = right.fetch(rows)
              (names - others).zip(others - names) { |a, b| @symbols[a] = b || raise(Mismatch) }
            end
          end

          # Group the nonterminals by the positions of the rows with their gotos.
          # @rbs (Table table, Array[Integer] ids, Array[String] bound) -> Hash[Array[Integer], Array[String]]
          def unused_gotos(table, ids, bound)
            rows = Hash.new { |hash, name| hash[name] = [] } #: Hash[String, Array[Integer]]
            ids.each_with_index do |id, i|
              (table.rows.fetch(id).gotos.keys - bound).each { |name| rows[name] << i }
            end
            rows.keys.group_by { |name| rows.fetch(name) }
          end

          # @rbs (Integer a, Integer? b) -> void
          def pair(a, b)
            raise Mismatch unless b
            raise Mismatch if @states[a] && @states[a] != b
            return if @states[a]

            @states[a] = b
            @queue << [a, b]
          end

          # Defer gotos until a corresponding reduction identifies the nonterminal.
          # @rbs (String a, String b) -> void
          def bind(a, b)
            raise Mismatch if @symbols[a] && @symbols[a] != b
            @symbols[a] = b
            @pending.delete(a)&.each { |id, targets| pair(id, targets[b]) }
          end

          # @rbs (String? a, String? b) -> void
          def reduction(a, b)
            return if a.nil? && b.nil?
            raise Mismatch unless a && b
            raise Mismatch if @rules[a] && @rules[a] != b
            return if @rules[a]

            @rules[a] = b
            x = @old.rules.fetch(a)
            y = @new.rules.fetch(b)
            raise Mismatch unless x.rhs.size == y.rhs.size
            bind(x.lhs, y.lhs)
            x.rhs.each_with_index do |name, i|
              other = y.rhs.fetch(i)
              if @old.terms.include?(name) || @new.terms.include?(other)
                raise Mismatch unless name == other
              else
                bind(name, other)
              end
            end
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
