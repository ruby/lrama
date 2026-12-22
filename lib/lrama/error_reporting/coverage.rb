# rbs_inline: enabled
# frozen_string_literal: true

require_relative "reachability"
require_relative "coverage/gap"
require_relative "coverage/redundancy"
require_relative "coverage/report"

module Lrama
  module ErrorReporting
    class Coverage
      # @rbs!
      #   type gap_key = [String?, Integer, Integer, bool]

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

      # @rbs (?Syntax::Spec? spec, ?Machine? machine, ?timeout: Numeric) -> Report
      def analyze(spec = nil, machine = nil, timeout: 30)
        gaps = {} #: Hash[gap_key, Gap]
        redundant = [] #: Array[Redundancy]
        begin
          search = Reachability.new(@view, timeout)
          search.build
          if spec && machine
            spec.rules.each_with_index do |rule, r|
              redundant.concat(analyze_rule(search, rule, machine.patterns.fetch(r), gaps))
            end
          else
            analyze_rule(search, nil, [], gaps)
          end
        rescue Reachability::Incomplete
          return Report.new(false, gaps.values, [])
        end
        Report.new(true, gaps.values, redundant)
      end

      private

      # @rbs (Reachability search, Syntax::Rule? rule, Array[Array[Machine::Pattern]] patterns, Hash[gap_key, Gap] gaps) -> Array[Redundancy]
      def analyze_rule(search, rule, patterns, gaps)
        reachable = {} #: Hash[Integer, bool]
        shadowed = Hash.new { |h, k| h[k] = [] } #: Hash[Integer, Array[Integer]]
        clauses = {} #: Hash[Integer, Integer]
        patterns.each_with_index { |group, c| group.each { |p| clauses[p.id] = c } }
        last_prefix = nil #: Reachability::Word?
        stack = [] #: Array[Integer]
        words = [] #: Array[String]
        pattern = ""
        search.errors(patterns.flatten(1)) do |top, token, matches, prefix|
          total = nil #: Integer?
          matches.map { |id| clauses.fetch(id) }.uniq.each do |c|
            if total
              shadowed[c] << total unless shadowed[c].include?(total)
            else
              reachable[c] = true
              total = c unless rule && rule.clauses.fetch(c).partial
            end
          end
          next if total
          conditional = !matches.empty?
          key = [rule && rule.name, top, token, conditional] #: gap_key
          previous = gaps[key]
          length = prefix.length + (token == Simulator::EMPTY ? 0 : 1)
          next if previous && previous.sentence.length <= length
          # Consecutive lookaheads share the stack at the last shift.
          unless prefix.equal?(last_prefix)
            stack, words, pattern = describe_prefix(search, prefix, token)
            last_prefix = prefix
          end
          lookahead = @view.symbol_name(token)
          sentence = token == Simulator::EMPTY ? words : words + [lookahead]
          suggestion = token == Simulator::EMPTY ? pattern : "#{pattern} @ #{lookahead}".lstrip
          gaps[key] = Gap.new(rule && rule.name, top, stack, lookahead, sentence, suggestion, conditional)
        end
        return [] unless rule
        rule.clauses.each_with_index.map do |clause, c|
          next if reachable[c]
          covered_by = shadowed[c].sort.map { |earlier| rule.clauses.fetch(earlier).number }
          Redundancy.new(rule.name, clause.number, clause.line, covered_by)
        end.compact
      end

      # @rbs (Reachability search, Reachability::Word prefix, Integer token) -> [Array[Integer], Array[String], String]
      def describe_prefix(search, prefix, token)
        tokens = prefix.tokens { search.check_time }
        input = token == Simulator::EMPTY ? tokens : tokens + [token]
        stack = @view.simulator.parse(input) { search.check_time }.stack
        words = tokens.map { |t| @view.symbol_name(t) }
        symbols = stack.drop(1).map { |state| @view.stack_symbol(state) }
        [stack, words, symbols.join("; ")]
      end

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
