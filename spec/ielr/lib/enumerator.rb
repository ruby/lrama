# frozen_string_literal: true

module IELRVerify
  # Feeds every sentence up to `maxlen` tokens which the first machine does not reject
  # early to all machines at once, and returns the first sentence on which one differs.
  class Enumerator
    def initialize(grammar, machines, maxlen, limit: 200_000)
      @grammar = grammar
      @machines = machines
      @maxlen = maxlen
      @limit = limit
      @alphabet = grammar.terms - ["$end", "error", "$undefined"]
      @count = 0
    end

    # => { machine index => first differing sentence }
    def differences
      found = {}
      level = [[[], @machines.map { [0] }]]
      (0..@maxlen).each do |len|
        following = []
        level.each do |prefix, stacks|
          (len == @maxlen ? ["$end"] : @alphabet + ["$end"]).each do |t|
            return found if (@count += 1) > @limit
            results = @machines.each_with_index.map { |m, i| stacks[i] && advance(m, stacks[i], t) }
            results.each_with_index { |r, i| found[i] ||= prefix + [t] if i > 0 && r && key(r) != key(results[0]) }
            next unless results[0][0] == :shift
            following << [prefix + [t], results.each_with_index.map { |r, i| r && !found[i] ? r[1] : nil }]
          end
        end
        level = following
      end
      found
    end

    private

    def key(result)
      [:reject, :endless, :broken].include?(result[0]) ? result[0] : [result[0], result[2]]
    end

    def advance(machine, stack, t)
      stack = stack.dup
      reductions = []
      budget = 50 * (stack.size + machine.state_count)
      loop do
        return [:accept, nil, reductions] if stack.last == machine.final
        kind, arg = machine.action(stack.last, t)
        case kind
        when :shift
          return [:accept, nil, reductions] if arg == machine.final
          return [:shift, stack << arg, reductions]
        when :reduce
          stack.pop(@grammar.rules[arg].rhs.size)
          reductions << arg
          stack << machine.goto(stack.last, arg)
          return [:endless] if (budget -= 1) < 0
        when :broken then return [:broken]
        else return [:reject, nil, reductions]
        end
      end
    end
  end
end
