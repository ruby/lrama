# frozen_string_literal: true

module IELRVerify
  # Whether two parsers do the same up to the numbers of states. One walk follows both
  # parsers from their initial states, and every pair of states which it meets must have
  # the same actions.
  #
  # Gotos are followed only where a reduction can expose the state: from each state which
  # reduces by a rule, the walk goes back over as many transitions as the rule has
  # symbols. Other goto entries are never read by a parser and hold arbitrary values. No
  # grammar item is used, so that this also holds without a reference.
  class Isomorphism
    Difference = Struct.new(:path, :symbol, :left, :right)

    attr_reader :difference

    def initialize(grammar, left, right)
      @grammar = grammar
      @left = left
      @right = right
      @to_right = { 0 => 0 }
      @to_left = { 0 => 0 }
      @paths = { 0 => [] }
      @sources = Hash.new { |h, k| h[k] = {} } # state => { state before it => true }
      @reductions = {} # state => rules
      @followed = {}
      @queue = [0]
      @difference = catch(:different) { walk }
    end

    def same?
      difference.nil?
    end

    # The same automaton with other state numbers.
    def renumbered?
      same? && @to_right.any? { |left, right| left != right }
    end

    private

    def walk
      compare_actions(@queue.shift) until @queue.empty?
      loop do
        edges = @followed.size
        # A new transition can expose more states to the reductions after it.
        @reductions.keys.each do |state|
          @reductions[state].each { |rule| exposed(state, @grammar.rules[rule].rhs.size).each_key { |l| follow_goto(l, rule) } }
        end
        compare_actions(@queue.shift) until @queue.empty?
        break if @followed.size == edges
      end
      # Resolved conflicts can leave a parser without any sentence. Then neither is met.
      met = [@to_right.key?(@left.final), @to_left.key?(@right.final)]
      return if met.none? || @to_right[@left.final] == @right.final
      throw :different, Difference.new([], "$accept", @left.final, @right.final)
    end

    def compare_actions(l)
      r = @to_right[l]
      rules = {}
      @grammar.terms.each do |t|
        a = @left.action(l, t)
        b = @right.action(r, t)
        if a[0] == :shift && b[0] == :shift
          follow(l, t, a[1], b[1])
        elsif a.first(2) != b.first(2) || a[0] == :broken
          throw :different, Difference.new(@paths[l], t, a, b)
        elsif a[0] == :reduce
          rules[a[1]] = true
        end
      end
      @reductions[l] = rules.keys unless rules.empty?
    end

    # The states which are on top of the stack after `size` states are popped.
    def exposed(state, size)
      level = { state => true }
      size.times do
        before = {}
        level.each_key { |s| before.update(@sources[s]) }
        level = before
      end
      level
    end

    def follow_goto(l, rule)
      return if @followed[[l, rule]]
      @followed[[l, rule]] = true
      a = @left.goto(l, rule)
      b = @right.goto(@to_right[l], rule)
      symbol = @grammar.rules[rule].lhs
      throw :different, Difference.new(@paths[l], symbol, a, b) if a.nil? || b.nil?
      follow(l, symbol, a, b)
    end

    def follow(l, symbol, next_l, next_r)
      if @to_right.key?(next_l) || @to_left.key?(next_r)
        throw :different, Difference.new(@paths[l], symbol, next_l, next_r) unless @to_right[next_l] == next_r
      else
        @to_right[next_l] = next_r
        @to_left[next_r] = next_l
        @paths[next_l] = @paths[l] + [symbol]
        @queue << next_l
      end
      @sources[next_l][l] = true
    end
  end
end
