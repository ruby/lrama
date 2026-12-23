# frozen_string_literal: true

module IELRVerify
  # Compares a parser with the reference for all inputs. It follows both automata from
  # the initial states and checks the actions of every pair of states which is reached.
  #
  # When no violation is found, the parser accepts the same sentences with the same
  # shifts and reductions as canonical LR(1), and reports an error at the same token:
  #
  #   reference            parser must
  #   shift                shift, and the pair of the next states is checked too
  #   reduce by r          reduce by r
  #   error by %nonassoc   report an error
  #   error (no item)      report an error, or reduce by a rule which is complete in the
  #                        reference state. The token stays an error after that reduction.
  #
  # The grammar must be free from cycles and hidden left recursion. Otherwise reductions
  # in the last case may not end.
  class ProductCheck
    Violation = Struct.new(:path, :term, :expected, :actual, :reference_state, :state)

    attr_reader :violations

    def initialize(reference, parser)
      @reference = reference
      @parser = parser
      @grammar = reference.grammar
      @terms = @grammar.terms.map { |t| [t, true] }.to_h
      @violations = []
      @parents = { [0, 0] => nil }
      @queue = [[0, 0]]
      @done = []
      @used = {} # rules which the parser reduces by, and only their gotos matter
      run
    end

    def equivalent?
      violations.empty?
    end

    private

    def run
      return violate([0, 0], "$end", [:start], [:accept]) if @parser.final.zero?
      until @queue.empty?
        pair = @queue.shift
        check_actions(*pair)
        @used.each_key { |rule| follow_goto(pair, rule) }
        @done << pair
      end
    end

    def check_actions(c, m)
      state = @reference.states[c]
      complete = state.complete.map(&:first)
      @grammar.terms.each do |t|
        expected = state.actions[t] || [:none]
        actual = @parser.action(m, t)
        use(actual[1]) if actual[0] == :reduce
        ok =
          case expected[0]
          when :shift
            actual[0] == :shift && follow([c, m], t, [expected[1], actual[1]])
          when :reduce then actual.first(2) == expected
          when :error then actual[0] == :error
          when :none
            actual[0] == :error || (actual[0] == :reduce && complete.include?(actual[1]))
          end
        violate([c, m], t, expected, actual) unless ok
      end
    end

    def use(rule)
      return if @used[rule]
      @used[rule] = true
      @done.each { |pair| follow_goto(pair, rule) }
    end

    def follow_goto(pair, rule)
      lhs = @grammar.rules[rule].lhs
      to = @reference.states[pair[0]].transitions[lhs] or return
      target = @parser.goto(pair[1], rule)
      ok = @parser.accessing(target) == lhs && follow(pair, lhs, [to, target])
      violate(pair, lhs, [:goto, to], [:goto, target]) unless ok
    end

    # The parser accepts as soon as it enters its final state, so that only the shift of
    # $end may lead there.
    def follow(from, symbol, pair)
      return false unless (symbol == "$end") == (pair[1] == @parser.final)
      return true if @parents.key?(pair)
      @parents[pair] = [from, symbol]
      @queue << pair
      true
    end

    def violate(pair, term, expected, actual)
      path = []
      step = pair
      while (parent, symbol = @parents[step])
        path.unshift(symbol)
        step = parent
      end
      @violations << Violation.new(path, term, expected, actual, *pair)
    end
  end
end
