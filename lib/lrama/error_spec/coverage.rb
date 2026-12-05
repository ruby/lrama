# rbs_inline: enabled
# frozen_string_literal: true

require_relative "reachability"

module Lrama
  module ErrorSpec
    class Coverage
      Gap = Struct.new(
        :rule,        #: String?
        :state,       #: Integer
        :stack,       #: Array[Integer]
        :lookahead,   #: String
        :sentence,    #: Array[String]
        :pattern,     #: String
        :conditional, #: bool
      )
      Redundancy = Struct.new(
        :rule,       #: String
        :clause,     #: Integer
        :line,       #: Integer
        :covered_by, #: Array[Integer]
      )
      Report = Struct.new(
        :complete,   #: bool
        :uncovered,  #: Array[Gap]
        :redundant,  #: Array[Redundancy]
      )
      # @rbs!
      #   type gap_key = [String?, Integer, Integer, bool]

      # @rbs (GrammarView view) -> void
      def initialize(view)
        @view = view
        @all = (1 << view.state_count) - 1
        @lookaheads = (0...view.term_count).to_a
        @lookaheads << Simulator::EMPTY if view.error_without_lookahead?
      end

      # @rbs (Syntax::Parser::Spec spec, Machine machine, String path) -> void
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

      # @rbs (?Syntax::Parser::Spec? spec, ?Machine? machine, ?timeout: Numeric) -> Report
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

      # @rbs (Reachability search, Syntax::Parser::Rule? rule, Array[Array[Machine::Pattern]] patterns, Hash[gap_key, Gap] gaps) -> Array[Redundancy]
      def analyze_rule(search, rule, patterns, gaps)
        reachable = {} #: Hash[Integer, bool]
        shadowed = Hash.new { |h, k| h[k] = [] } #: Hash[Integer, Array[Integer]]
        clauses = {} #: Hash[Integer, Integer]
        patterns.each_with_index { |group, c| group.each { |p| clauses[p.id] = c } }
        search.errors(patterns.flatten(1)) do |top, token, matches, prefix|
          total = nil #: Integer?
          matches.map { |id| clauses.fetch(id) }.uniq.each do |c|
            if total
              shadowed[c] << total + 1 unless shadowed[c].include?(total + 1)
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
          sentence = prefix.tokens { search.check_time }
          sentence << token unless token == Simulator::EMPTY
          result = search.parser.parse(sentence) { search.check_time }
          symbols = result.stack.drop(1).map { |s| @view.stack_symbol(s) }
          guard = token == Simulator::EMPTY ? "" : "@ #{@view.symbol_name(token)}"
          pattern = [symbols.join("; "), guard].reject(&:empty?).join(" ")
          gaps[key] = Gap.new(rule && rule.name, top, result.stack, @view.symbol_name(token),
                              sentence.map { |t| @view.symbol_name(t) }, pattern, conditional)
        end
        return [] unless rule
        rule.clauses.each_with_index.map do |clause, c|
          Redundancy.new(rule.name, c + 1, clause.line, shadowed[c].sort) unless reachable[c]
        end.compact
      end

      # @rbs (Dfa dfa) -> Integer
      def covered_tops(dfa)
        masks = {} #: Hash[Integer, Integer]
        states = 0
        dfa.rows.fetch(0).each_with_index do |edge, group|
          accepted = masks[edge] ||= accepting_mask(dfa, edge)
          states |= dfa.state_masks.fetch(group) & accepted
        end
        states
      end

      # Consuming a noninitial frame is safe only if every possible frame
      # below it immediately accepts. Deeper matches remain unproven.
      # @rbs (Dfa dfa, Integer edge) -> Integer
      def accepting_mask(dfa, edge)
        destination, _, accept = dfa.transitions.fetch(edge)
        return @all if accept
        return 0 if destination < 0
        return 0 unless dfa.rows.fetch(destination).all? { |e| dfa.transitions.fetch(e).last }
        @all & ~1
      end
    end
  end
end
