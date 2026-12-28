# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        class Examples
          # @rbs!
          #   type sequence = Array[String]
          #   type expansions = Hash[String, sequence]

          # @rbs (Table old, Table current) -> void
          def initialize(old, current)
            @old = old
            @new = current
          end

          # @rbs (change language) -> Array[change]
          def find(language)
            examples = [] #: Array[change]
            { forward: @old, reverse: @new }.each do |side, table|
              violations = language.fetch(side)
              next if violations.empty?
              words = shortest_words(table)
              violations.first(24).each do |v|
                prefix = expand(v[:path] + [v[:symbol]], words)
                next unless prefix
                example = complete(table, prefix - [table.eof])
                examples << example if example && !examples.include?(example)
                return examples if examples.size >= 6
              end
            end
            examples
          end

          # @rbs (Table table) -> expansions
          def shortest_words(table)
            words = {} #: expansions
            (table.terms - %w[YYerror YYUNDEF]).each { |t| words[t] = [t] }
            changed = true
            while changed
              changed = false
              table.rules.each_value do |r|
                word = expand(r.rhs, words)
                next unless word
                prev = words[r.lhs]
                next if prev && prev.size <= word.size

                words[r.lhs] = word
                changed = true
              end
            end
            words
          end

          # @rbs (sequence symbols, expansions words) -> sequence?
          def expand(symbols, words)
            tokens = [] #: sequence
            symbols.each do |s|
              word = words[s]
              return unless word && tokens.size + word.size <= 128
              tokens.concat(word)
            end
            tokens
          end

          # A failed bounded search says nothing about preservation.
          # @rbs (Table table, sequence prefix) -> change?
          def complete(table, prefix)
            queue = [prefix]
            32.times do
              tokens = queue.shift
              break unless tokens
              outcome, _, row = replay(table, tokens)
              return verify(tokens) if outcome == :accept
              next unless row && outcome == :reject && tokens.size < 128
              choices = row.shifts.keys | row.reductions.keys
              (choices - ["YYerror", "YYUNDEF", table.eof]).first(8).each { |t| queue << tokens + [t] }
            end
            nil
          end

          # @rbs (sequence tokens) -> change?
          def verify(tokens)
            old, a, = replay(@old, tokens)
            current, b, = replay(@new, tokens)
            return if old == :unknown || current == :unknown || (old == current && a == b)
            index = (0...[a.size, b.size].max).find { |i| a[i] != b[i] }
            { tokens: tokens, old: old, new: current, first_difference: index && index + 1 }
          end

          # @rbs (Table table, sequence tokens) -> [Symbol, sequence, Row?]
          def replay(table, tokens)
            stack = [0]
            trace = [] #: sequence
            pos = 0
            2048.times do
              row = table.rows.fetch(stack.fetch(-1))
              token = tokens.fetch(pos, table.eof)
              action = table.terms.include?(token) ? row.action(token) : nil
              case action
              when :accept
                return [:accept, trace, nil]
              when Integer
                trace << "shift #{token}"
                stack << action
                pos += 1
              when String
                rule = table.rules.fetch(action)
                trace << action
                stack.pop(rule.rhs.size)
                return [:unknown, trace, nil] if stack.empty?
                dest = table.rows.fetch(stack.fetch(-1)).gotos[rule.lhs]
                return [:unknown, trace, nil] unless dest
                stack << dest
              else
                return [:reject, trace, pos == tokens.size ? row : nil]
              end
            end
            [:unknown, trace, nil]
          end
        end
      end
    end
  end
end
