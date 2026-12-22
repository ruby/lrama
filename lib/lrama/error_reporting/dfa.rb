# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorReporting
    # Each state is an ordered set of NFA threads. Its edges also specify
    # where each thread's capture registers come from after the transition.
    class Dfa
      # @rbs!
      #   type move = [Integer, Array[Integer]]
      #   type transition = [Integer, Array[move]]
      #   type row = [Integer, Array[[Integer, Integer, Integer]]]

      attr_reader :rows #: Array[row]
      attr_reader :transitions #: Array[transition]
      attr_reader :width #: Integer

      # @rbs (Automaton graph, Integer entry, Integer count) -> void
      def initialize(graph, entry, count)
        @graph = graph
        entry = graph.compact(entry)
        @width = 1
        @rows = []
        @transitions = [[-1, []]]
        @transition_ids = { @transitions.first => 0 }
        @subsets = [[entry]]
        @ids = { @subsets.first => 0 }
        classes = alphabet(count)
        @subsets.each do |threads|
          by_state = Array.new(count)
          classes.each do |members|
            edge = transition(threads, members.first)
            members.each { |state| by_state[state] = edge }
          end
          @rows << compress(by_state)
        end
      end

      # @rbs (Array[Integer] stack, Integer count) -> [Integer, Array[Array[Integer]]]?
      def match(stack, count)
        registers = [Array.new(2 * count, -1)]
        row = 0
        (stack.size - 1).downto(0) do |i|
          row, moves = edge(row, stack.fetch(i))
          return nil if row == -1
          registers = moves.map do |source, writes|
            values = registers.fetch(source).dup
            writes.each { |tag| values[tag] = tag.even? ? i + 1 : i }
            values
          end
          return [stack.size - 1 - i, registers.first.each_slice(2).to_a] if row == -2
        end
        nil
      end

      # @rbs (Integer row, Integer state) -> [Integer, bool]
      def advance(row, state)
        destination, = edge(row, state)
        [destination, destination == -2]
      end

      private

      # @rbs (Integer row, Integer state) -> transition
      def edge(row, state)
        default, exceptions = @rows.fetch(row)
        range = exceptions.bsearch { |_, last, _| last >= state }
        id = range && range.first <= state ? range.last : default
        @transitions.fetch(id)
      end

      # @rbs (Array[Integer] threads, Integer state) -> Integer
      def transition(threads, state)
        next_threads = [] #: Array[Integer]
        moves = [] #: Array[move]
        accepted = false
        @graph.step(threads, state) do |pc, source, writes|
          unless pc
            moves = [[source, writes]]
            accepted = true
            break
          end
          next if next_threads.include?(pc)
          moves << [source, writes]
          next_threads << pc
        end
        return 0 if moves.empty?
        destination = if accepted
                        -2
                      else
                        @ids[next_threads] ||= begin
                          @subsets << next_threads
                          @width = [@width, next_threads.size].max
                          @subsets.size - 1
                        end
                      end
        edge = [destination, moves] #: transition
        @transition_ids[edge] ||= begin
          @transitions << edge
          @transitions.size - 1
        end
      end

      # States that satisfy the same guards have identical transitions.
      # @rbs (Integer count) -> Array[Array[Integer]]
      def alphabet(count)
        predicates = { 1 => true }
        @graph.ops.each do |op, arg, _|
          case op
          when :guard, :consume then predicates[arg] = true if arg
          when :dispatch
            arg.group_by { |_, children| children }.each_value do |pairs|
              predicates[Bitmap.from_array(pairs.map(&:first))] = true
            end
          end
        end
        classes = [(1 << count) - 1]
        predicates.each_key do |mask|
          classes = classes.flat_map { |bits| [bits & mask, bits & ~mask] }.reject(&:zero?)
        end
        classes.map do |bits|
          members = [] #: Array[Integer]
          until bits.zero?
            lowest = bits & -bits
            members << lowest.bit_length - 1
            bits ^= lowest
          end
          members
        end
      end

      # @rbs (Array[Integer] edges) -> row
      def compress(edges)
        default = edges.group_by { |e| e }.max_by { |_, members| members.length }
        raise "empty parser automaton" unless default
        default = default.first
        ranges = [] #: Array[[Integer, Integer, Integer]]
        edges.each_with_index do |edge, i|
          next if edge == default
          if ranges.last && ranges.last[1] == i - 1 && ranges.last[2] == edge
            ranges.last[1] = i
          else
            ranges << [i, i, edge]
          end
        end
        [default, ranges]
      end
    end
  end
end
