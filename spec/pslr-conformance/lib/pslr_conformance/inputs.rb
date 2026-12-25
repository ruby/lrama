# frozen_string_literal: true

require_relative "exploration"
require_relative "reference_machine"

module PslrConformance
  # Inputs for the checks which run a parser. Three kinds are combined:
  #
  #   short     every string up to some length over one byte of each class. Two bytes are
  #             in the same class when no token pattern tells them apart.
  #   reached   for every parser state which can be reached, the tokens on a way to it
  #             followed by every terminal, so that no pair of a state and a token is missed
  #   contexts  the same for the top of the stack, because the states below decide whether
  #             a token which causes a reduction is an error
  class Inputs
    # Without the automaton only `short` and `special` are possible.
    def initialize(canonical, spec: canonical.spec, reading: nil)
      @canonical = canonical
      @spec = spec
      @reading = reading || (canonical && Exploration.new(canonical).reading)
    end

    def list(limit)
      (reached + contexts(limit) + short(limit) + special).uniq
    end

    # One byte of each class, printable if possible
    def alphabet
      @alphabet ||= @spec.dfa.classes.map { |bytes| (bytes.find { |b| b.between?(33, 126) } || bytes[0]).chr.b }
    end

    # All strings of a length, as long as the number does not exceed the limit
    def short(limit)
      list = [""]
      level = [""]
      loop do
        level = level.flat_map { |s| alphabet.map { |c| s + c } }
        return list if list.size + level.size > limit
        list += level
      end
    end

    def reached
      @reading.values.uniq.flat_map do |tokens|
        @spec.terminals.flat_map { |t| spellings(tokens + [t]) }
      end.uniq
    end

    FRAMES = 4

    def contexts(limit)
      machine = ReferenceMachine.new(@canonical)
      queue = [[settle([0]), []]]
      seen = {}
      found = {}
      until queue.empty? || seen.size > limit
        stack, tokens = queue.shift
        @spec.terminals.each do |t|
          good = machine.shiftable?(stack, t)
          found[[stack.last, t, good]] ||= tokens + [t]
          next if !good || t == Spec::END_TOKEN
          following = shift(stack, t)
          next if seen[following.last(FRAMES)]
          seen[following.last(FRAMES)] = true
          queue << [following, tokens + [t]]
        end
      end
      found.values.uniq.flat_map { |list| spellings(list) }.uniq
    end

    def special
      longest = @spec.tokens.map { |t| lexemes(t.name).last }.compact
      longest.flat_map { |s| [s * 40, s + "\0", "\0" + s, s + "\xFF".b, s + "\n"] } + ["\0", "\xFF".b, "\n"]
    end

    # Up to two texts for a token: a shortest one, and a longer one when there is any
    def lexemes(token)
      return [""] if token == Spec::END_TOKEN
      @lexemes ||= {}
      @lexemes[token] ||= begin
        bit = 1 << @spec.token_index(token)
        found = []
        queue = [[0, ""]]
        seen = Hash.new(0)
        until queue.empty? || found.size == 2
          state, text = queue.shift
          alphabet.each do |c|
            target = @spec.dfa.transitions[state][c.getbyte(0)] or next
            found << text + c if @spec.dfa.accepts[target] & bit != 0 && (found.empty? || text.size + 1 > found[0].size)
            next if (seen[target] += 1) > 2
            queue << [target, text + c]
          end
        end
        found.take(2)
      end
    end

    private

    # The stack after the reductions which need no token
    def settle(stack)
      reduce(stack, @canonical.only_reduction(stack.last)) until @canonical.reads_token?(stack.last)
      stack
    end

    def shift(stack, token)
      stack = stack.dup
      loop do
        kind, argument = @canonical.action(stack.last, token)
        return settle(stack << argument) if kind == :shift
        reduce(stack, argument)
      end
    end

    def reduce(stack, rule)
      stack.pop(@spec.rules[rule].rhs.size)
      stack << @canonical.goto(stack.last, rule)
    end

    def spellings(tokens)
      layout = @spec.layout_names.map { |n| lexemes(n)[0] }.first
      choices = [tokens.map { |t| lexemes(t)[0] }, tokens.map { |t| lexemes(t).last }]
      choices.uniq.reject { |words| words.any?(&:nil?) }.flat_map { |words| [words.join, (words.join(layout) if layout)].compact }
    end
  end
end
