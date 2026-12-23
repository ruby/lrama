# frozen_string_literal: true

require_relative "lexical_rules"

module PslrConformance
  # What a pseudo-scanner must select (Definition 3.1.1), in two ways which share only
  # the rule set R:
  #
  #   select    lists all matches M(input, tokens) with the regexp engine of Ruby and
  #             looks for the one which beats all others (Definitions 2.2.4 and 3.2.5)
  #   Decision  reads one byte at a time and keeps a finite state, so that a question
  #             about all inputs can be answered by visiting all states
  #
  # `selftest` compares the two on every short input.
  class ScannerOracle
    # kind is :match, :none (M is empty) or :conflict (no match beats all others)
    Selection = Struct.new(:kind, :token, :length)
    NONE = Selection.new(:none).freeze
    CONFLICT = Selection.new(:conflict).freeze

    attr_reader :spec, :rules

    def initialize(spec, rules = LexicalRules.new(spec))
      @spec = spec
      @rules = rules
      @regexps = {}
    end

    # M(input, names) as pairs of a length and a token
    def matches(input, names)
      input = input.b
      (1..input.bytesize).flat_map do |length|
        lexeme = input.byteslice(0, length)
        names.select { |n| n != Spec::END_TOKEN && source(n) && regexp(n).match?(lexeme) }.map { |n| [length, n] }
      end
    end

    # The highest precedence match, which is the function Delta of Definition 3.2.5.
    def select(input, names)
      highest(matches(input, names)) { |a, b, order| @rules.beats?(a, b, order) }
    end

    # Section 3.5.1: the matches of all tokens. The rules of the user decide for the pairs
    # which they relate, and the traditional rules of Lex for all other pairs.
    def select_fallback(input)
      all = matches(input, @spec.tokens.map(&:name))
      result = highest(all) { |a, b, order| completed?(a, b, order) }
      return result unless result.kind == :conflict
      length = all.map(&:first).max
      Selection.new(:match, @spec.tokens.map(&:name).find { |n| all.include?([length, n]) }, length)
    end

    # Whether the two kinds of rules form a cycle. Then the dissertation does not say which
    # match to choose (decision D-07).
    def fallback_open?(input)
      highest(matches(input, @spec.tokens.map(&:name))) { |a, b, order| completed?(a, b, order) }.kind == :conflict
    end

    # Case 3 of Observation 3.2.18, for a profile which a generator reports: neither does
    # the best shorter match win nor does one of the tokens at the end.
    def unresolved?(shorter, best, current)
      wins = ->(t, o, order) { @rules.beats?(t, o, order) && !@rules.beats?(o, t, -order) }
      return false if best && current.all? { |t| wins.call(best, t, -1) }
      current.none? { |t| (current - [t]).all? { |o| wins.call(t, o, 0) } && shorter.all? { |o| wins.call(t, o, 1) } }
    end

    # The decisions for all inputs in a parser state which accepts `names`.
    def decision(names)
      Decision.new(@spec, @rules, names)
    end

    private

    def completed?(a, b, order)
      return @rules.beats?(a, b, order) if @rules.beats?(a, b, order) || @rules.beats?(b, a, -order)
      order.zero? ? @spec.token_index(a) < @spec.token_index(b) : order > 0
    end

    def highest(all)
      return NONE if all.empty?
      winners = all.select do |length, token|
        all.all? do |other_length, other|
          next true if length == other_length && token == other
          order = length <=> other_length
          yield(token, other, order) && !yield(other, token, -order)
        end
      end
      winners.size == 1 ? Selection.new(:match, winners[0][1], winners[0][0]) : CONFLICT
    end

    def source(name)
      @spec.tokens.fetch(@spec.token_index(name)).source
    end

    def regexp(name)
      @regexps[name] ||= begin
        verbose, $VERBOSE = $VERBOSE, nil # Ruby warns about patterns such as (a+)*
        # With this encoding it is not compiled again for each input.
        Regexp.new("\\A(?:#{ruby_source(name)})\\z".b, Regexp::FIXEDENCODING)
      ensure
        $VERBOSE = verbose
      end
    end

    # The same pattern for the engine of Ruby, where `[` and `&&` are special in a class.
    # Groups must not capture: Ruby 3.3.6 does not match /\A((a*|\db)+\d)+\z/ with "00".
    def ruby_source(name)
      in_class = false
      source(name).gsub(/\\.|\{\w+\}|./m) do |part|
        if part.size > 1
          part[0] == "{" && !in_class ? "(?:#{ruby_source(part[1..-2])})" : part
        elsif in_class && "[&".include?(part)
          "\\#{part}"
        else
          in_class = part == "[" || (in_class && part != "]")
          part == "(" && !in_class ? "(?:" : part
        end
      end
    end

    # A state is [state of the DFA, tokens with a shorter match, best]. `best` is the
    # token of the highest precedence match, :none or :conflict. At most one match can be
    # undefeated, and a defeated one stays defeated, so that nothing else is needed.
    class Decision
      START = [0, 0, :none].freeze
      Step = Struct.new(:state, :current, :best, :updated, :shorter)

      attr_reader :mask

      def initialize(spec, rules, names)
        @spec = spec
        @rules = rules
        @dfa = spec.dfa
        @mask = names.reduce(0) { |m, n| n == Spec::END_TOKEN ? m : m | (1 << spec.token_index(n)) }
        @steps = {}
      end

      # nil when no token can match beyond this point. `updated` says whether the best
      # match ends at this byte.
      def step(state, byte)
        target = @dfa.transitions[state[0]][byte] or return
        @steps[[state, target]] ||= begin
          _, shorter, best = state
          current = @dfa.accepts[target] & @mask
          following, updated = resolve(shorter, best, current)
          Step.new([target, shorter | current, following], current, following, updated, shorter)
        end
      end

      # Visits every state which some input reaches. Yields the step, an input and the best
      # match before the last byte.
      def each_step
        seen = { START => true }
        queue = [[START, "".b]]
        until queue.empty?
          state, input = queue.shift
          (@classes ||= @dfa.classes.map(&:first)).each do |byte|
            step = step(state, byte) or next
            text = input + byte.chr
            yield step, text, state[2]
            next if seen[step.state]
            seen[step.state] = true
            queue << [step.state, text]
          end
        end
      end

      # The conflicts which no rule resolves, one for each profile (Definition 3.2.17).
      def conflicts
        @conflicts ||= begin
          found = {}
          each_step do |step, input|
            next unless step.best == :conflict && step.current != 0
            found[[step.shorter, step.current]] ||= input
          end
          found.map { |(shorter, current), input| Conflict.new(names(shorter), names(current), input) }
        end
      end

      def names(mask)
        @spec.tokens.each_index.select { |i| mask[i] == 1 }.map { |i| @spec.tokens[i].name }
      end

      private

      def resolve(shorter, best, current)
        return [best, false] if current.zero?
        now = names(current)
        winners = now.select do |t|
          (now - [t]).all? { |o| @rules.beats?(t, o, 0) && !@rules.beats?(o, t, 0) } &&
            names(shorter).all? { |o| @rules.beats?(t, o, 1) && !@rules.beats?(o, t, -1) }
        end
        stays = best.is_a?(String) && now.all? { |t| @rules.beats?(best, t, -1) && !@rules.beats?(t, best, 1) }
        return [best, false] if stays && winners.empty?
        return [winners[0], true] if winners.size == 1 && !stays
        [:conflict, true]
      end
    end

    Conflict = Struct.new(:shorter, :current, :input) do
      def to_s
        "#{input.inspect} (shorter matches: #{shorter.empty? ? 'none' : shorter.join(' ')}, matches at the end: #{current.join(' ')})"
      end
    end
  end
end
