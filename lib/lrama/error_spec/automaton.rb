# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorSpec
    # The graph reads the stack top first. Guards inspect a state without popping it.
    class Automaton
      # @rbs!
      #   type writes = Hash[Integer, Integer]
      #   type op = [:accept] | [:consume, Integer?, Integer] | [:guard | :save, Integer, Integer]
      #           | [:copy, writes, Integer] | [:split, Array[Integer]] | [:dispatch, Hash[Integer, Array[Integer]]]

      attr_reader :ordered #: bool
      attr_reader :register_count #: Integer
      attr_reader :ops #: Array[op]
      attr_reader :warnings #: Array[String]
      attr_reader :captures #: Hash[String, Integer]
      attr_reader :capture_symbols #: Hash[String, Array[Integer]?]

      # @rbs (GrammarView view, ?Array[String] warnings, ?Hash[String, Integer] captures,
      #       ?Hash[String, Array[Integer]?] capture_symbols) -> void
      def initialize(view, warnings = [], captures = {}, capture_symbols = {})
        @warnings = warnings
        @ordered = false
        @prepared = false
        @register_count = 2 * captures.size
        @view = view
        @ops = [[:accept]]
        @captures = captures
        @capture_symbols = capture_symbols
      end

      # @rbs (:consume, Integer?, Integer) -> Integer
      #    | (:guard | :save, Integer, Integer) -> Integer
      #    | (:copy, writes, Integer) -> Integer
      #    | (:split, Array[Integer]) -> Integer
      #    | (:dispatch, Hash[Integer, Array[Integer]]) -> Integer
      def add(*op)
        instruction = op #: op
        @ops << instruction
        @ops.size - 1
      end

      # @rbs (Syntax::Parser::expression expr, ?Integer tail, ?bool in_reduction) -> Integer
      def compile(expr, tail = 0, in_reduction = false)
        unless @prepared
          nodes = expr.flatten
          @ordered = nodes.include?(:longest_star) || nodes.include?(:longest_reduce)
          @register_count = [@register_count, 2 * nodes.count(:capture)].max || 0
          @prepared = true
        end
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
        when :star, :longest_star
          first = @ops.size
          branches = [@ordered ? 0 : tail]
          pc = add(:split, branches)
          branches << compile(a, pc, in_reduction)
          return pc unless @ordered
          tags = @ops.drop(first).flat_map do |instruction|
            op, arg = instruction #: Array[untyped]
            case op
            when :save then [arg]
            when :copy then arg.keys
            else []
            end
          end.uniq
          ranked(pc, tail, tags, kind == :longest_star)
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
                    when :reduce, :longest_reduce then nil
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
        when :reduce, :longest_reduce
          raise ArgumentError, "reductions cannot be nested" if in_reduction
          if @ordered
            entry = Reductions.new(@view, self, a, 0).build
            ranked(entry, tail, [], kind == :longest_reduce)
          else
            Reductions.new(@view, self, a, tail).build
          end
        else raise ArgumentError, "unknown stack expression #{kind}"
        end
      end

      # Determinize the operand before comparing lengths. Otherwise a shorter
      # path through a choice (or a different hypothetical lookahead) can hide
      # a longer match. Each live inner thread keeps its own capture endpoints.
      # @rbs (Integer entry, Integer tail, Array[Integer] tags, bool longest) -> Integer
      def ranked(entry, tail, tags, longest)
        classes = alphabet(@view.state_count)
        queue = [] #: Array[[Array[Integer], Hash[Integer, Array[Integer]]]]
        states = {} #: Hash[Array[Integer], Integer]
        dispatch = lambda do |threads|
          states[threads] ||= begin
            by_state = {} #: Hash[Integer, Array[Integer]]
            queue << [threads, by_state]
            add(:dispatch, by_state)
          end
        end
        slots = [] #: Array[writes]
        allocate = lambda do |n|
          while slots.size < n
            bank = {} #: writes
            tags.each do |tag|
              bank[tag] = @register_count
              @register_count += 1
            end
            slots << bank
          end
        end
        allocate.call(1)
        start = dispatch.call([entry])
        queue.each do |threads, by_state|
          classes.each do |members|
            next_threads = [] #: Array[Integer]
            continuing = {} #: writes
            exiting = nil #: writes?
            step(threads, members.fetch(0)) do |pc, source, writes|
              next if pc ? next_threads.include?(pc) : exiting
              values = {} #: writes
              tags.each do |tag|
                value = writes.fetch(tag, tag)
                values[tag] = value < 0 ? value : slots.fetch(source).fetch(value)
              end
              if pc
                next_threads << pc
                allocate.call(next_threads.size)
                destination = slots.fetch(next_threads.size - 1)
                values.each { |tag, value| continuing[destination.fetch(tag)] = value }
              else
                exiting = values
              end
            end
            choices = [] #: Array[Integer]
            unless next_threads.empty?
              consume = add(:consume, nil, dispatch.call(next_threads))
              choices << (continuing.empty? ? consume : add(:copy, continuing, consume))
            end
            if exiting
              finish = exiting.empty? ? tail : add(:copy, exiting, tail)
              longest ? choices.push(finish) : choices.unshift(finish)
            end
            members.each { |s| by_state[s] = choices } unless choices.empty?
          end
        end
        tags.empty? ? start : add(:copy, slots.fetch(0).invert, start)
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
          when :copy
            copied = arg.transform_values { |from| from < 0 ? from : tags.fetch(from, from) }
            work << [target, source, tags.merge(copied)]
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
        predicates = {1 => true}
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
    end

    class Reductions
      # @rbs (GrammarView view, Automaton graph, Syntax::Parser::expression expr, Integer tail) -> void
      def initialize(view, graph, expr, tail)
        @view, @graph, @tail = view, graph, tail
        inner = Automaton.new(view, graph.warnings)
        entry = inner.compile(expr, 0, true)
        @redgraph = view.redgraph
        @targets = inner.exact_matches(entry, @redgraph.targets)
        @live = @redgraph.viable(@targets)
        @pending, @pops, @queue = {}, {}, []
      end

      # @rbs () -> Integer
      def build
        entry = dispatch(nil, @live[nil])
        @queue.each do |lhs, domain, branches|
          @redgraph.nodes.fetch(lhs).each do |state, cell|
            children = [] #: Array[Integer]
            accepts = cell.targets.any? { |target, mask| @targets[target] && (domain & mask) != 0 }
            children << @tail if accepts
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
