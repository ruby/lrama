# rbs_inline: enabled
# frozen_string_literal: true

require_relative "simulator"

module Lrama
  module ErrorSpec
    # Paths back to START represent reachable LR stacks. Goto nodes keep their
    # pending lookahead because the next reduction or shift must use that same token.
    # A link carries the shortest terminal sequence deriving its stack frame.
    class Reachability
      class Incomplete < StandardError; end
      # @rbs!
      #   type node = [Integer, Integer]
      #   type cursor = [Integer, Integer, Integer]
      #   type outcome = Integer | cursor
      #   type search_state = [node, outcome, Array[Integer]]

      # Share derivations: even a small grammar can have an exponentially long shortest word.
      class Word
        attr_reader :length #: Integer

        # @rbs (Integer? token, ?Word? left, ?Word? right) -> void
        def initialize(token, left = nil, right = nil)
          @token, @left, @right = token, left, right
          @length = token ? 1 : (left ? left.length : 0) + (right ? right.length : 0)
        end

        # @rbs (Word suffix) -> Word
        def append(suffix)
          return suffix if length.zero?
          return self if suffix.length.zero?
          Word.new(nil, self, suffix)
        end

        # @rbs () { () -> void } -> Array[Integer]
        def tokens(&check_time)
          result = [] #: Array[Integer]
          todo = [self] #: Array[Word]
          until todo.empty?
            check_time.call
            word = todo.pop or raise
            if word.token
              result << word.token
            elsif word.left && word.right
              todo << word.right << word.left
            end
          end
          result
        end

        protected

        attr_reader :token #: Integer?
        attr_reader :left, :right #: Word?
      end

      EMPTY_WORD = Word.new(nil) #: Word
      FRESH = -1
      NO_ERROR = -3
      START = [0, FRESH].freeze #: node
      BEFORE_READ = [Simulator::EMPTY, -1, 0].freeze #: cursor

      attr_reader :parser #: Simulator

      # @rbs (GrammarView view, Numeric timeout) -> void
      def initialize(view, timeout)
        @parser = Simulator.new(view.context)
        @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        @tokens = (0...view.term_count).to_a - [view.terminal_number("YYerror")]
        @words = @tokens.map { |t| [t, Word.new(t)] }.to_h
        @links = {START => {}} #: Hash[node, Hash[node, Word]]
      end

      # @rbs () -> void
      def check_time
        raise Incomplete if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= @deadline
      end

      # Saturate the graph with the parser's resolved shifts and reductions.
      # A reduction replaces exactly its RHS links while retaining their yield.
      # @rbs () -> void
      def build
        loop do
          check_time
          changed = false
          @links.keys.each do |top|
            state, pending = top
            reductions = {} #: Hash[Integer, Hash[node, Word]]
            (pending == FRESH ? @tokens : [pending]).each do |token|
              check_time
              action = @parser.action(state, token)
              if action > 0 && action != @parser.final
                changed = true if link([action, FRESH], top, @words.fetch(token))
              elsif action < 0
                rule = -action
                count = @parser.rhs_lengths.fetch(rule)
                lhs = @parser.lhs_by_rule.fetch(rule)
                (reductions[count] ||= pop(top, count)).each do |base, word|
                  changed = true if link([@parser.goto(base[0], lhs), token], base, word)
                end
              end
            end
          end
          break unless changed
        end
      end

      # @rbs (Array[Machine::Pattern] patterns) { (Integer, Integer, Array[Integer], Word) -> void } -> void
      def errors(patterns, &emit)
        @tokens.each do |token|
          @steps = {} #: Hash[[Integer, cursor], outcome]
          patterns_here = patterns.select { |p| !p.lookahead || p.lookahead.include?(token) }
          @links.each_key do |top|
            next unless top[1] == FRESH
            walk(top, token, patterns_here, &emit)
          end
        end
      end

      private

      # @rbs (node top, node base, Word word) -> bool
      def link(top, base, word)
        edges = @links[top] ||= Hash.new
        previous = edges[base]
        return false if previous && previous.length <= word.length
        edges[base] = word
        true
      end

      # @rbs (node top, Integer count) -> Hash[node, Word]
      def pop(top, count)
        paths = {top => EMPTY_WORD}
        count.times do
          below = {} #: Hash[node, Word]
          paths.each do |node, suffix|
            @links.fetch(node).each do |base, word|
              check_time
              previous = below[base]
              below[base] = word.append(suffix) unless previous && previous.length <= word.length + suffix.length
            end
          end
          paths = below
        end
        paths
      end

      # Read original stack frames top first. The product tracks the rule patterns and
      # reductions on the actual lookahead, which can expose a different error state.
      # @rbs (node top, Integer token, Array[Machine::Pattern] patterns) { (Integer, Integer, Array[Integer], Word) -> void } -> void
      def walk(top, token, patterns)
        start = [top, BEFORE_READ, Array.new(patterns.size, 0)] #: search_state
        paths = {start => EMPTY_WORD} #: Hash[search_state, Word]
        queue = [start] #: Array[search_state]
        queue.each do |key|
          check_time
          node, cursor, rows = key
          state = node.first
          result = cursor.is_a?(Integer) ? cursor : step(state, token, cursor)
          next if result == NO_ERROR
          rows = patterns.each_with_index.map do |pattern, i|
            row = rows.fetch(i)
            next row if row < 0
            destination, accepted = pattern.dfa.advance(row, state)
            accepted ? -2 : destination
          end
          suffix = paths.fetch(key)
          if node == START
            next unless result.is_a?(Integer)
            matched = [] #: Array[Integer]
            patterns.each_with_index do |pattern, i|
              matched << pattern.id if rows.fetch(i) == -2 && (!pattern.lookahead || pattern.lookahead.include?(result))
            end
            yield top.first, result, matched, suffix
          else
            @links.fetch(node).each do |base, word|
              check_time
              next_key = [base, result, rows] #: search_state
              previous = paths[next_key]
              next if previous && previous.length <= word.length + suffix.length
              paths[next_key] = word.append(suffix)
              queue << next_key
            end
          end
        end
      end

      # Summarize the reduction-only parser on one original frame. An integer is a
      # shift/error outcome; a cursor says how many more frames a reduction must pop.
      # @rbs (Integer state, Integer token, cursor initial) -> outcome
      def step(state, token, initial)
        first = [state, initial] #: [Integer, cursor]
        cached = @steps[first]
        return cached if cached
        # Explicit continuations also handle long chains of nullable productions.
        todo = [[:enter, first]] #: Array[[Symbol, [Integer, cursor]]]
        active = {} #: Hash[[Integer, cursor], bool]
        value = NO_ERROR #: outcome
        until todo.empty?
          check_time
          task, key = (todo.pop or raise)
          if task == :save
            @steps[key] = value
            active.delete(key)
          elsif task == :resume
            todo << [:enter, [key.first, value]] unless value.is_a?(Integer)
          elsif (known = @steps[key])
            value = known
          elsif active[key]
            # Re-entering a pending summary repeats reductions without reading a token or exposing a lower frame.
            value = NO_ERROR
          else
            active[key] = true
            todo << [:save, key]
            current, control = key
            lookahead, lhs, count = control
            if lhs < 0
              lookahead = token if @parser.reads_lookahead?(current)
              action = @parser.action(current, lookahead)
              if action >= 0
                value = action.zero? ? lookahead : NO_ERROR
                next
              end
              lhs = @parser.lhs_by_rule.fetch(-action)
              count = @parser.rhs_lengths.fetch(-action)
            end
            if count > 0
              value = [lookahead, lhs, count - 1]
            else
              todo << [:resume, key]
              todo << [:enter, [@parser.goto(current, lhs), [lookahead, -1, 0]]]
            end
          end
        end
        value
      end
    end
  end
end
