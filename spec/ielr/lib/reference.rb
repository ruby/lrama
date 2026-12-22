# frozen_string_literal: true

require_relative "grammar_reader"

module IELRVerify
  # Textbook canonical LR(1) automaton with the conflict resolution of yacc. It neither
  # merges states nor uses default reductions, and shares no code with Lrama.
  class Reference
    class TooLarge < StandardError; end

    State = Struct.new(:id, :kernel, :transitions, :actions, :complete)

    attr_reader :grammar, :states

    def initialize(grammar, limit: 50_000)
      @grammar = grammar
      @limit = limit
      @bit = {}
      grammar.terms.each_with_index { |t, i| @bit[t] = 1 << i }
      compute_first
      build
      @states.each { |s| resolve(s) }
    end

    private

    def compute_first
      @first = Hash.new(0).merge(@bit)
      loop do
        changed = false
        @grammar.productive_rules.each do |r|
          mask = @first[r.lhs]
          r.rhs.each do |s|
            mask |= @first[s]
            break unless @grammar.nullable[s]
          end
          changed ||= mask != @first[r.lhs]
          @first[r.lhs] = mask
        end
        break unless changed
      end
      # FIRST and nullability of what follows each position of each rule
      @after = @grammar.rules.map do |r|
        (0...r.rhs.size).map do |dot|
          mask = 0
          nullable = r.rhs[(dot + 1)..-1].all? do |s|
            mask |= @first[s]
            @grammar.nullable[s]
          end
          [mask, nullable]
        end
      end
    end

    # items: { [rule index, dot] => bits of lookaheads }
    def closure(kernel)
      items = kernel.dup
      queue = kernel.keys
      until queue.empty?
        rule_index, dot = item = queue.shift
        symbol = @grammar.rules[rule_index].rhs[dot]
        next if symbol.nil? || @bit[symbol]
        mask, nullable = @after[rule_index][dot]
        mask |= items[item] if nullable
        @grammar.rules_of(symbol).each do |r|
          key = [r.index, 0]
          old = items[key]
          next if old && (old | mask) == old
          items[key] = (old || 0) | mask
          queue << key
        end
      end
      items
    end

    def build
      kernel = { [0, 0] => 0 }
      @states = [State.new(0, kernel, {})]
      ids = { kernel => 0 }
      @states.each do |state| # grows while iterating
        items = closure(state.kernel)
        state.complete = items.select { |(r, dot), _| dot == @grammar.rules[r].rhs.size }
                              .map { |(r, _), mask| [r, mask] }.sort
        moves = Hash.new { |h, k| h[k] = {} }
        items.each do |(r, dot), mask|
          symbol = @grammar.rules[r].rhs[dot]
          moves[symbol][[r, dot + 1]] = mask if symbol
        end
        moves.each do |symbol, next_kernel|
          next_kernel = next_kernel.sort.to_h
          id = ids[next_kernel]
          unless id
            raise TooLarge, "more than #{@limit} states" if @states.size >= @limit
            id = ids[next_kernel] = @states.size
            @states << State.new(id, next_kernel, {})
          end
          state.transitions[symbol] = id
        end
      end
    end

    # The same order and rules as conflicts.c of Bison.
    def resolve(state)
      actions = {}
      shifts = state.transitions.keys.select { |s| @bit[s] }
      errors = {}
      lookaheads = state.complete.map { |r, mask| [r, mask] }
      lookaheads.each do |entry|
        r, = entry
        rule_prec = @grammar.precedence[@grammar.rules[r].prec]
        next unless rule_prec
        shifts.dup.each do |t|
          token_prec = @grammar.precedence[t]
          next if token_prec.nil? || (entry[1] & @bit[t]).zero?
          order = token_prec[0] <=> rule_prec[0]
          kind = order.zero? ? token_prec[1] : nil
          if order < 0 || kind == :left
            shifts.delete(t)
          elsif order > 0 || kind == :right
            entry[1] &= ~@bit[t]
          elsif kind == :nonassoc
            shifts.delete(t)
            entry[1] &= ~@bit[t]
            errors[t] = true
          end
        end
      end
      @grammar.terms.each do |t|
        reductions = lookaheads.select { |_, mask| (mask & @bit[t]) != 0 }.map(&:first)
        if errors[t]
          actions[t] = [:error]
        elsif shifts.include?(t)
          actions[t] = [:shift, state.transitions[t]]
        elsif !reductions.empty?
          actions[t] = [:reduce, reductions.min]
        end
      end
      state.actions = actions
    end
  end
end
