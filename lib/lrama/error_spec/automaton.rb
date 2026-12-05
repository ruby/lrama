# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorSpec
    # The graph reads the stack top first. Guards inspect a state without popping it.
    class Automaton
      # @rbs!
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
          states = @view.filter(a, b)
          if states.empty?
            spelling = ["/", ("#{a}:" if a), *b].compact.join(" ")
            @warnings << "item filter #{spelling} matches no parser states"
          end
          add(:guard, bitmap(states), tail)
        when :capture
          raise ArgumentError, "captures are not allowed inside a reduction" if in_reduction
          symbols = case b[0]
                    when :symbol then [@view.symbol_number(b[1])]
                    when :any then @view.symbol_numbers
                    when :reduce then nil
                    else raise ArgumentError, "cannot capture #{b[0]}"
                    end
          if @captures.key?(a)
            previous = @capture_symbols[a]
            if previous.nil? != symbols.nil?
              raise ArgumentError, "#{a} captures both a reduction and a symbol"
            end
            @capture_symbols[a] = previous | symbols if previous && symbols
          else
            @capture_symbols[a] = symbols
          end
          slot = @captures[a] ||= @captures.size
          first = add(:save, 2 * slot, tail)
          add(:save, 2 * slot + 1, compile(b, first, in_reduction))
        when :reduce
          raise ArgumentError, "reductions cannot be nested" if in_reduction
          Reductions.new(@view, self, a, tail).build
        when :longest_star, :longest_reduce then raise ArgumentError, "longest matching is not supported"
        else raise ArgumentError, "unknown stack expression #{kind}"
        end
      end

      # @rbs (Array[Integer] values) -> Integer
      def bitmap(values)
        values.inject(0) { |bits, i| bits | (1 << i) }
      end

      # Each yielded edge carries the register writes made on its epsilon path.
      # @rbs (Array[Integer] threads, Integer state) { (Integer?, Integer, Array[Integer]) -> void } -> void
      def step(threads, state)
        seen = {} #: Hash[Integer, bool]
        work = [] #: Array[[Integer, Integer, Array[Integer]]]
        threads.each_with_index { |pc, i| work << [pc, i, []] }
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
          when :save then work << [target, source, tags + [arg]]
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
    end

    class Reductions
      # @rbs (GrammarView view, Automaton graph, Syntax::Parser::expression expr, Integer tail) -> void
      def initialize(view, graph, expr, tail)
        @view, @graph, @tail = view, graph, tail
        inner = Automaton.new(view, graph.warnings)
        entry = inner.compile(expr, 0, true)
        @redgraph = view.redgraph
        @targets = @redgraph.targets.map { |frames| inner.exact?(entry, frames) }
        @live = @redgraph.viable(@targets)
        @pending, @pops, @queue = {}, {}, []
      end

      # @rbs () -> Integer
      def build
        entry = dispatch(nil, @live[nil])
        @queue.each do |lhs, domain, branches|
          @redgraph.nodes.fetch(lhs).each do |state, cell|
            children = [] #: Array[Integer]
            if cell.targets.any? { |target, mask| @targets[target] && (domain & mask) != 0 }
              children << @tail
            end
            cell.reductions.each do |count, sym, allowed|
              mask = domain & allowed & @live[sym]
              next if mask.zero?
              pc = dispatch(sym, mask)
              count.times { pc = @pops[pc] ||= @graph.add(:consume, nil, pc) }
              children << pc
            end
            branches[state] = children.uniq unless children.empty?
          end
        end
        entry
      end

      private

      # @rbs (Integer? lhs, Integer la) -> Integer
      def dispatch(lhs, la)
        la = @redgraph.canonical(lhs, la)
        @pending[[lhs, la]] ||= begin
          branches = {} #: Hash[Integer, Array[Integer]]
          @queue << [lhs, la, branches]
          @graph.add(:dispatch, branches)
        end
      end
    end
  end
end
