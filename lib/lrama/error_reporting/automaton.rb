# rbs_inline: enabled
# frozen_string_literal: true

require_relative "reductions"

module Lrama
  module ErrorReporting
    # The graph reads the stack top first. Guards inspect a state without popping it.
    class Automaton
      # @rbs!
      #   type writes = Hash[Integer, Integer]
      #   type op = [:accept] | [:consume, Integer?, Integer] | [:guard | :save, Integer, Integer]
      #           | [:split, Array[Integer]] | [:dispatch, Hash[Integer, Array[Integer]]]

      attr_reader :ops #: Array[op]
      attr_reader :warnings #: Array[String]
      attr_reader :captures #: Hash[String, Integer]
      attr_reader :capture_symbols #: Hash[String, Array[Integer]?]

      # @rbs (GrammarView view, ?Array[String] warnings) -> void
      def initialize(view, warnings = [])
        @warnings = warnings
        @view = view
        @ops = [[:accept]]
        @captures = {}
        @capture_symbols = {}
      end

      # @rbs (:consume, Integer?, Integer) -> Integer
      #    | (:guard | :save, Integer, Integer) -> Integer
      #    | (:split, Array[Integer]) -> Integer
      #    | (:dispatch, Hash[Integer, Array[Integer]]) -> Integer
      def add(*op)
        instruction = op #: op
        @ops << instruction
        @ops.size - 1
      end

      # @rbs (Syntax::Parser::expression expr, ?Integer tail, ?bool in_reduction) -> Integer
      def compile(expr, tail = 0, in_reduction = false)
        kind, a, b = expr #: Array[untyped]
        case kind
        when :empty then tail
        when :symbol
          states = @view.symbol_states(@view.symbol_number(a))
          add(:consume, bitmap(states), tail)
        when :any then add(:consume, nil, tail)
        when :seq then compile(b, compile(a, tail, in_reduction), in_reduction)
        when :alt then add(:split, [compile(a, tail, in_reduction), compile(b, tail, in_reduction)])
        when :optional then add(:split, [tail, compile(a, tail, in_reduction)])
        when :star
          branches = [tail]
          pc = add(:split, branches)
          branches << compile(a, pc, in_reduction)
          pc
        when :filter
          compile_filter(a, b, tail)
        when :capture
          raise Error, "captures are not allowed inside a reduction" if in_reduction
          compile_capture(a, b, tail)
        when :reduce
          raise Error, "reductions cannot be nested" if in_reduction
          Reductions.new(@view, self, a, tail).build
        when :longest_star, :longest_reduce then raise Error, "longest matching is not supported"
        else raise ArgumentError, "unknown stack expression #{kind}"
        end
      end

      # @rbs (Array[Integer] values) -> Integer
      def bitmap(values)
        values.inject(0) { |bits, i| bits | (1 << i) }
      end

      # Each yielded edge carries the register writes made on its epsilon path.
      # @rbs (Array[Integer] threads, Integer state) { (Integer?, Integer, writes) -> void } -> void
      def step(threads, state)
        seen = {} #: Hash[Integer, bool]
        work = [] #: Array[[Integer, Integer, writes]]
        threads.each_with_index { |pc, i| work << [pc, i, {}] }
        work.reverse!
        while (item = work.pop)
          pc, source, tags = item
          next if seen[pc]
          seen[pc] = true
          op, arg, target = @ops.fetch(pc) #: Array[untyped]
          case op
          when :accept then yield(nil, source, tags)
          when :consume
            yield(target, source, tags) if state != 0 && (!arg || arg[state] == 1)
          when :guard then work << [target, source, tags] if arg[state] == 1
          when :split then arg.reverse_each { |child| work << [child, source, tags] }
          when :save then work << [target, source, tags.merge(arg => (arg.even? ? -2 : -1))]
          when :dispatch
            children = arg[state]
            children.reverse_each { |child| work << [child, source, tags] } if children
          end
        end
      end

      # After selecting reduction targets, different lookahead domains often
      # leave identical continuations. Merge these before subset construction.
      # @rbs (Integer entry) -> Integer
      def compact(entry)
        return entry unless @ops.any? { |op| op.first == :dispatch }

        classes = Array.new(@ops.length, 0)
        loop do
          ids = {} #: Hash[op, Integer]
          merged = [] #: Array[op]
          groups = @ops.map do |instruction|
            op, arg, tail = instruction #: Array[untyped]
            signature = case op
                        when :dispatch then [op, arg.transform_values { |pcs| pcs.map { |pc| classes.fetch(pc) }.uniq }]
                        when :split then [op, arg.map { |pc| classes.fetch(pc) }.uniq]
                        when :accept then [op]
                        else [op, arg, classes.fetch(tail)]
                        end
            signature = signature #: op
            ids[signature] ||= begin
              merged << signature
              merged.size - 1
            end
          end
          if groups == classes
            @ops = merged
            return classes.fetch(entry)
          end
          classes = groups
        end
      end

      # States that satisfy the same guards have identical transitions.
      # @rbs (Integer count) -> Array[Array[Integer]]
      def alphabet(count)
        predicates = { 1 => true }
        @ops.each do |instruction|
          op, arg, _ = instruction #: Array[untyped]
          case op
          when :guard, :consume then predicates[arg] = true if arg
          when :dispatch
            arg.group_by { |_, children| children }.each_value do |pairs|
              predicates[bitmap(pairs.map(&:first))] = true
            end
          end
        end
        classes = [(1 << count) - 1]
        predicates.each_key do |mask|
          classes = classes.flat_map { |bits| [bits & mask, bits & ~mask] }.reject(&:zero?)
        end
        classes.map { |bits| Bitmap.to_array(bits) }
      end

      # Compare reduction targets by the guards they satisfy. Many targets
      # differ only in LR state numbers that this particular expression ignores.
      # @rbs (Integer entry, Array[Array[Integer]] stacks) -> Array[bool]
      def exact_matches(entry, stacks)
        classes = Array.new(@view.state_count, 0)
        groups = alphabet(@view.state_count)
        groups.each_with_index do |members, group|
          members.each { |state| classes[state] = group }
        end
        bits = groups.size.bit_length
        matches = {} #: Hash[Integer, bool]
        stacks.map do |stack|
          key = 1
          stack.each { |state| key = (key << bits) | classes.fetch(state) }
          matches.fetch(key) { matches[key] = exact?(entry, stack) }
        end
      end

      # @rbs (Integer entry, Array[Integer] stack) -> bool
      def exact?(entry, stack)
        threads = [entry]
        stack.reverse_each.with_index do |state, i|
          next_threads = [] #: Array[Integer]
          step(threads, state) do |pc, _, _|
            return true if !pc && i + 1 == stack.size
            next_threads << pc if pc
          end
          threads = next_threads.uniq
          return false if threads.empty?
        end
        false
      end

      private

      # @rbs (String? lhs, Array[String] parts, Integer tail) -> Integer
      def compile_filter(lhs, parts, tail)
        states = @view.filter(lhs, parts)
        if states.empty?
          spelling = ["/", ("#{lhs}:" if lhs), *parts].compact.join(" ")
          @warnings << "item filter #{spelling} matches no parser states"
        end
        add(:guard, bitmap(states), tail)
      end

      # @rbs (String name, Syntax::Parser::expression expr, Integer tail) -> Integer
      def compile_capture(name, expr, tail)
        kind, operand = expr #: Array[untyped]
        symbols = case kind
                  when :symbol then [@view.symbol_number(operand)]
                  when :any then @view.symbol_numbers
                  when :reduce then nil
                  else raise Error, "cannot capture #{kind}"
                  end
        if @captures.key?(name)
          previous = @capture_symbols[name]
          if previous.nil? != symbols.nil?
            raise Error, "#{name} captures both a reduction and a symbol"
          end
          @capture_symbols[name] = previous | symbols if previous && symbols
        else
          @capture_symbols[name] = symbols
        end
        slot = @captures[name] ||= @captures.size
        first = add(:save, 2 * slot, tail)
        add(:save, 2 * slot + 1, compile(expr, first))
      end
    end
  end
end
