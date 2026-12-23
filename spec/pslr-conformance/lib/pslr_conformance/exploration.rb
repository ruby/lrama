# frozen_string_literal: true

require_relative "canonical"

module PslrConformance
  # Runs the reference and a parser side by side on every string of tokens at once.
  #
  # The pair of the two stacks is a pushdown system. What it can reach from the start is
  # computed by saturation, so that the answer holds for all inputs of any length, and a
  # state which no input reaches is never blamed. The rules for a token are:
  #
  #   reference              parser must
  #   shift                  shift
  #   reduce by r            reduce by r
  #   accept                 accept
  #   error                  report an error, now or after reductions, but never shift
  #   reads no token         read no token, and reduce by the same rule
  class Exploration
    Violation = Struct.new(:kind, :tokens, :lookahead, :expected, :actual, :pair) do
      def to_s
        "state #{pair[1]} (after #{tokens.empty? ? 'the start' : tokens.join(' ')})#{lookahead && " with #{lookahead}"}: " \
          "expected #{Array(expected).join(' ')}, got #{Array(actual).join(' ')}"
      end
    end

    # { [state of the reference, state of the parser] => tokens before it }, for pairs
    # which read a token there
    attr_reader :reading, :violations

    def initialize(canonical, parser = canonical)
      @canonical = canonical
      @spec = canonical.spec
      @parser = parser
      @reading = {}
      @violations = []
      @tokens = { [:idle, [0, 0]] => [] } # head => tokens read before it
      @queue = @tokens.keys
      @pops = Hash.new { |h, k| h[k] = {} } # head => { control after its frame is popped => tokens read }
      @callers = Hash.new { |h, k| h[k] = {} } # head => { [caller, whether it pushed the frame] => tokens read }
      visit(*@queue.shift) until @queue.empty?
    end

    private

    # Heads are [control, pair on the top of the stack]. Controls are :idle, [:look,
    # token], [:pop, token, rule, frames], and after the reference has found an error
    # [:fail, token] and [:failpop, token, rule, frames].
    def visit(control, top)
      head = [control, top]
      state, parser_state = top
      kind, token, rule, count = control
      case kind
      when :idle then idle(head, state, parser_state)
      when :look then look(head, state, parser_state, token)
      when :fail then failing(head, parser_state, token)
      when :pop, :failpop
        return pop(head, [kind, token, rule, count - 1]) if count > 0
        target = @parser.goto(parser_state, rule)
        return violate(:goto, head, token, @spec.rules[rule].lhs, nil) unless target
        following = kind == :failpop ? [:fail, token] : token ? [:look, token] : :idle
        push(head, following, [kind == :pop ? @canonical.goto(state, rule) : nil, target], [])
      end
    end

    def idle(head, state, parser_state)
      reads = @canonical.reads_token?(state)
      unless reads == @parser.reads_token?(parser_state)
        return violate(:timing, head, nil, reads ? :reads_token : :reduces_first, reads ? :reduces_first : :reads_token)
      end
      if reads
        @reading[head[1]] ||= @tokens[head]
        @spec.terminals.each { |t| stay(head, [:look, t]) }
      else
        rule = @canonical.only_reduction(state)
        actual = @parser.only_reduction(parser_state)
        return violate(:action, head, nil, [:reduce, rule], [:reduce, actual]) unless actual == rule
        stay(head, [:pop, nil, rule, @spec.rules[rule].rhs.size])
      end
    end

    def look(head, state, parser_state, token)
      expected = @canonical.action(state, token)
      actual = @parser.action(parser_state, token)
      return stay(head, [:fail, token]) if expected[0] == :error
      return violate(:action, head, token, expected, actual) unless
        expected[0] == actual[0] && (expected[0] != :reduce || expected == actual)
      case expected[0]
      when :shift then push(head, :idle, [expected[1], actual[1]], [token])
      when :reduce then stay(head, [:pop, token, expected[1], @spec.rules[expected[1]].rhs.size])
      end
    end

    # The reference has found an error. The parser may reduce before it finds it, too.
    def failing(head, parser_state, token)
      action = @parser.action(parser_state, token)
      case action[0]
      when :reduce then stay(head, [:failpop, token, action[1], @spec.rules[action[1]].rhs.size])
      when :error then nil
      else violate(:shifts_error, head, token, [:error], action)
      end
    end

    def violate(kind, head, token, expected, actual)
      @violations << Violation.new(kind, @tokens[head], token, expected, actual, head[1])
    end

    def reach(head, tokens)
      return if @tokens.key?(head)
      @tokens[head] = tokens
      @queue << head
    end

    def stay(head, control)
      target = [control, head[1]]
      reach(target, @tokens[head])
      connect(target, head, false, [])
    end

    def push(head, control, frame, read)
      target = [control, frame]
      reach(target, @tokens[head] + read)
      connect(target, head, true, read)
    end

    def pop(head, control)
      popped(head, control, [])
    end

    # The caller learns now and later in which controls the frame of `target` is popped.
    def connect(target, caller, pushed, step)
      link = [caller, pushed]
      return if @callers[target].key?(link)
      @callers[target][link] = step
      @pops[target].to_a.each { |control, read| resume(link, step + read, control) }
    end

    def popped(head, control, read)
      return if @pops[head].key?(control)
      @pops[head][control] = read
      @callers[head].to_a.each { |link, step| resume(link, step + read, control) }
    end

    # When a pushed frame is gone, the parser goes on with the frame of the caller.
    # Otherwise it was the frame of the caller itself.
    def resume((caller, pushed), read, control)
      return popped(caller, control, read) unless pushed
      target = [control, caller[1]]
      reach(target, @tokens[caller] + read)
      connect(target, caller, false, read)
    end
  end
end
