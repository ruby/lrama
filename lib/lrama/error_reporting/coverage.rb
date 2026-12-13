# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorReporting
    # A bit for a stack-top state means the pattern accepts whatever is below it.
    class Coverage
      # @rbs (GrammarView view) -> void
      def initialize(view)
        @view = view
        @all = (1 << view.state_count) - 1
        @lookaheads = (0...view.term_count).to_a - [view.terminal_number("YYerror")]
        @lookaheads << Simulator::EMPTY if view.error_without_lookahead?
      end

      # @rbs (Syntax::Spec spec, Machine machine, String path) -> void
      def warn_uncovered(spec, machine, path)
        spec.rules.each_with_index do |rule, r|
          any_token = 0
          guarded = Hash.new(0) #: Hash[Integer, Integer]
          rule.clauses.each_with_index do |clause, c|
            next if clause.partial
            machine.patterns[r][c].each do |pattern|
              mask = covered_tops(pattern.dfa)
              if pattern.lookahead
                pattern.lookahead.each { |token| guarded[token] |= mask }
              else
                any_token |= mask
              end
            end
            break if any_token == @all
          end
          next if any_token == @all
          token = @lookaheads.find { |t| (any_token | guarded[t]) != @all }
          next unless token
          missing = @all & ~(any_token | guarded[token])
          state = (missing & -missing).bit_length - 1
          warn "#{path}:#{rule.line}: warning: rule #{rule.name} may leave syntax errors uncovered " \
               "(stack-top state #{state}, lookahead #{@view.symbol_name(token)})"
        end
      end

      private

      # @rbs (Dfa dfa) -> Integer
      def covered_tops(dfa)
        masks = {} #: Hash[Integer, Integer]
        default, exceptions = dfa.rows.fetch(0)
        states = accepting_mask(dfa, default)
        exceptions.each do |low, high, edge|
          range = ((1 << (high - low + 1)) - 1) << low
          accepted = masks[edge] ||= accepting_mask(dfa, edge)
          states = (states & ~range) | (accepted & range)
        end
        states
      end

      # Consuming a noninitial frame is safe only if every possible frame
      # below it immediately accepts. Deeper matches remain unproven.
      # @rbs (Dfa dfa, Integer edge) -> Integer
      def accepting_mask(dfa, edge)
        destination = dfa.transitions.fetch(edge).first
        return @all if destination == -2
        return 0 if destination == -1
        default, exceptions = dfa.rows.fetch(destination)
        return 0 unless dfa.transitions.fetch(default).first == -2
        return 0 unless exceptions.all? { |_, _, e| dfa.transitions.fetch(e).first == -2 }
        @all & ~1
      end
    end
  end
end
