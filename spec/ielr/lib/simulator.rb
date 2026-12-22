# frozen_string_literal: true

module IELRVerify
  # Parses sentences with ACTION and GOTO. It stops at the first error.
  class Simulator
    Result = Struct.new(:outcome, :position, :trace, :at_last_shift)

    def initialize(machine, grammar)
      @machine = machine
      @grammar = grammar
    end

    def parse(sentence)
      stack = [0]
      trace = []
      shifted = 0
      return Result.new(:accept, 0, trace, shifted) if @machine.final == 0
      (sentence + ["$end"]).each_with_index do |t, position|
        budget = 50 * (stack.size + @machine.state_count)
        loop do
          kind, arg = @machine.action(stack.last, t)
          case kind
          when :shift
            stack << arg
            trace << t
            shifted = trace.size
            return Result.new(:accept, position, trace, shifted) if arg == @machine.final
            break
          when :reduce
            rule = @grammar.rules[arg]
            stack.pop(rule.rhs.size)
            trace << arg
            stack << @machine.goto(stack.last, arg)
            return Result.new(:accept, position, trace, shifted) if stack.last == @machine.final
            return Result.new(:endless, position, trace, shifted) if (budget -= 1) < 0
          when :broken
            return Result.new(:broken, position, trace, shifted)
          else
            return Result.new(:reject, position, trace, shifted)
          end
        end
      end
    end

    # Rejections are compared up to the last shift, because a default reduction may
    # run before the error is reported.
    def self.same?(a, b)
      return false unless a.outcome == b.outcome && a.position == b.position
      a.outcome == :accept ? a.trace == b.trace : a.trace.first(a.at_last_shift) == b.trace.first(b.at_last_shift)
    end
  end

  # The reference seen through the interface of CTables.
  class ReferenceMachine
    def initialize(reference)
      @reference = reference
      @rules = reference.grammar.rules
    end

    def state_count
      @reference.states.size
    end

    def final
      @final ||= @reference.states[@reference.states[0].transitions[@reference.grammar.start]].transitions["$end"]
    end

    def action(state, term)
      @reference.states[state].actions[term] || [:error]
    end

    def goto(state, rule)
      @reference.states[state].transitions.fetch(@rules[rule].lhs)
    end
  end
end
