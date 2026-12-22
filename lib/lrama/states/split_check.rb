# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class States
    # Proves that IELR does not split any LALR state, without annotating
    # every state with every inadequacy.
    #
    # IELR splits a state only when two lookahead contexts of the state lead
    # an inadequacy (a conflict of a state) to different dominant actions.
    # The dominant action of an inadequacy depends only on which of its
    # actions are possible in the context. A shift is always possible, and
    # a reduction is possible when the conflicted token is in a lookahead
    # set of the kernel items which contribute to the reduction.
    #
    # This check handles the inadequacies which have exactly one action
    # depending on the context, like usual shift/reduce conflicts. For them
    # an annotation keeps its shape on every state it is propagated to, and
    # whether the action is possible in a context from a predecessor is
    # determined by the same annotation on the predecessor. So no state is
    # split if, on every state an annotation reaches, the action is possible
    # either from all predecessors or from none of them.
    #
    # Most conflicts are of the former kind: the token is in the lookahead
    # set whatever the context is. Such tokens are found for each kernel
    # item as "always" sets at once, where `always_follows(p, A)` is the
    # one of the IELR paper:
    #
    #   always(q, B: X • β)   = ∩ { always_follows(p, B)   | p ∈ pred(q) }
    #   always(q, B: α X • β) = ∩ { always(p, B: α • X β) | p ∈ pred(q) }   (α ≠ ε)
    #
    # A token of always(q, k) is in the lookahead set of the kernel item k
    # in every context, because it does not come from the lookahead sets of
    # the kernel items of the states where the rule started.
    #
    # The remaining annotations are followed through the predecessors one by one.
    #
    # When an inadequacy of another shape is not stable, or the check can not
    # prove the consistency, the answer is "unknown" and the caller runs the
    # full IELR algorithm.
    class SplitCheck
      # The number of annotation instances to follow before giving up.
      NODE_LIMIT = 20_000 #: Integer

      # @rbs!
      #   @states: Array[State]
      #   @lookaheads: Lookaheads
      #   @symbols: Array[Grammar::Symbol]
      #   @term_count: Integer
      #   @all_terms: Bitmap::bitmap
      #   @always: Array[Bitmap::bitmap?]
      #   @precedence_classes: Array[Integer]
      #   @precedence_class_count: Integer
      #   @predecessors: Array[Array[State]]?
      #   @node_count: Integer

      # States must be numbered by their position, and lookaheads must be the ones of the states.
      #
      # @rbs (Array[State] states, Lookaheads lookaheads, Array[Grammar::Symbol] symbols, Integer term_count) -> void
      def initialize(states, lookaheads, symbols, term_count)
        @states = states
        @lookaheads = lookaheads
        @symbols = symbols
        @term_count = term_count
        @all_terms = (1 << term_count) - 1
        @always = []
        @node_count = 0

        # Tokens of the same precedence and associativity resolve conflicts in the same way.
        classes = {} #: Hash[[::Symbol, Integer]?, Integer]
        @precedence_classes = symbols.first(term_count).map do |sym|
          prec = sym.precedence
          key = prec ? [prec.type, prec.precedence] : nil #: [::Symbol, Integer]?
          classes[key] ||= classes.size
        end
        @precedence_class_count = classes.size + 1
      end

      # Returns true if no state is split. false means unknown.
      #
      # @rbs () -> bool
      def splitless?
        remaining = [] #: Array[[State, Integer, Bitmap::bitmap]]
        @states.each do |state|
          return false unless collect_remaining(state, remaining)
        end
        remaining.each do |state, token, contributions|
          return false unless consistent?(state, token, contributions)
        end
        true
      rescue SystemStackError
        # Recursion over too long rules. The full algorithm handles them.
        false
      end

      private

      # Collects the annotations of the inadequacies of the state which
      # depend on the context. Returns false if the state has an inadequacy
      # this check can not handle.
      #
      # @rbs (State state, Array[[State, Integer, Bitmap::bitmap]] remaining) -> bool
      def collect_remaining(state, remaining)
        reduces = state.reduces
        return true if reduces.empty?

        term_bits = state.term_bits
        conflicted = conflicted_tokens(term_bits, reduces)
        return true if conflicted == 0

        stable = {} #: Hash[Integer, bool]
        own = [] #: Array[Bitmap::bitmap?]
        values = [] #: Array[Bitmap::bitmap?]
        while conflicted != 0
          bit = conflicted & -conflicted
          conflicted ^= bit
          token = bit.bit_length - 1

          # The signature identifies the shift and reductions on this token.
          signature = term_bits[token]
          pattern = 0
          conditional = nil #: Bitmap::bitmap?
          conditional_count = 0
          values.clear
          reduces.each_index do |i|
            reduce = reduces[i]
            bits = reduce.look_ahead_bits
            next unless bits && bits[token] == 1

            signature |= 2 << i
            item = reduce.item
            value =
              if item.position == 0
                goto_contributions(state, item.lhs_num, token)
              else
                own[i] ||= completed_kernels(state, item.rule)
              end
            values << value
            # Each reduction is impossible (0), unconditional (1) or conditional (2).
            pattern *= 3
            if value.nil?
              pattern += 1
            elsif value != 0
              pattern += 2
              conditional = value
              conditional_count += 1
            end
          end

          key = (pattern << (reduces.size + 1)) | signature
          key = key * @precedence_class_count + @precedence_classes[token]
          next if stable.fetch(key) { stable[key] = split_stable?(state, token, signature, values) }
          return false unless conditional_count == 1 && conditional

          next if Bitmap.any?(conditional) { |i| always_lookahead(@lookaheads.kernel_node(state, i))[token] == 1 }
          remaining << [state, token, conditional]
        end
        true
      end

      # Tokens on which two or more actions are possible.
      # @rbs (Bitmap::bitmap seen, Array[State::Action::Reduce] reduces) -> Bitmap::bitmap
      def conflicted_tokens(seen, reduces)
        return seen & (reduces.first.look_ahead_bits || 0) if reduces.size == 1

        conflicted = 0
        reduces.each do |reduce|
          bits = reduce.look_ahead_bits
          next unless bits
          conflicted |= seen & bits
          seen |= bits
        end
        conflicted
      end

      # @rbs (State state, Grammar::Rule rule) -> Bitmap::bitmap
      def completed_kernels(state, rule)
        bits = 0
        state.kernels.each_with_index do |kernel, index|
          bits |= 1 << index if kernel.rule == rule && kernel.end_of_rule?
        end
        bits
      end

      # nil means the token always follows the nonterminal. Otherwise return
      # the kernel items whose lookahead sets contribute the token.
      # @rbs (State state, Integer nterm, Integer token) -> Bitmap::bitmap?
      def goto_contributions(state, nterm, token)
        always, kernels = @lookaheads.goto_dependencies(state, nterm)
        return nil if always[token] == 1

        contributions = 0
        while kernels != 0
          bit = kernels & -kernels
          kernels ^= bit
          node = @lookaheads.kernel_node(state, bit.bit_length - 1)
          contributions |= bit if @lookaheads.value(node)[token] == 1
        end
        contributions
      end

      # Definition 3.35 (Split-Stable Dominant Contribution), evaluated by InadequacyAnnotation.
      #
      # @rbs (State state, Integer token, Integer signature, Array[Bitmap::bitmap?] values) -> bool
      def split_stable?(state, token, signature, values)
        sym = @symbols[token]
        actions = [] #: Array[State::InadequacyAnnotation::action]
        matrix = {} #: Hash[State::InadequacyAnnotation::action, Bitmap::bitmap?]
        if signature.odd?
          action = State::Action::Shift.new(state, sym, State::EMPTY, state)
          actions << action
          matrix[action] = nil
        end
        j = 0
        state.reduces.each_with_index do |reduce, i|
          next if signature & (2 << i) == 0
          actions << reduce
          matrix[reduce] = values[j]
          j += 1
        end
        State::InadequacyAnnotation.new(state, sym, actions, matrix).split_stable?
      end

      # Terms which are in the lookahead set of the kernel item whatever the context is.
      #
      # @rbs (Integer node) -> Bitmap::bitmap
      def always_lookahead(node)
        value = @always[node]
        return value if value

        successors = @lookaheads.relation[node]
        return @always[node] = 0 if successors.nil? || successors.empty?

        kernel_node_count = @lookaheads.kernel_node_count
        value = @all_terms
        successors.each do |successor|
          value &=
            if successor < kernel_node_count
              # The same item of a predecessor before the transition.
              always_lookahead(successor)
            else
              always_follow(successor)
            end
          break if value == 0
        end
        @always[node] = value
      end

      # Terms which always follow the nonterminal transition of the node:
      # of a state, or of all states of a closure.
      #
      # @rbs (Integer node) -> Bitmap::bitmap
      def always_follow(node)
        value = @always[node]
        return value if value

        lookaheads = @lookaheads
        if (source = lookaheads.goto_node_source(node))
          value = lookaheads.goto_dependencies(source[0], source[1])[0]
        else
          sc, li = lookaheads.closure_node_source(node) #: [State::SharedClosure, Integer]
          # The transitions shared by the states always give their read sets.
          reach, value = lookaheads.reach_and_reads(sc, sc.nterms[li]) #: [Bitmap::bitmap, Bitmap::bitmap]
          # The rest depend on the transitions which kernel items of each state take part in.
          rest = @all_terms
          term_count = @term_count
          sc.states.each do |state|
            extra = 0
            own_syms = state.own_syms
            i = own_syms.size - 1
            while i >= 0 && (n = own_syms[i]) >= term_count
              extra |= lookaheads.read_set(state.own_dests[i]) if reach[n] == 1
              i -= 1
            end
            rest &= extra
            break if rest == 0
          end
          value |= rest
        end
        @always[node] = value
      end

      # @rbs (State pred, Array[State::Item] kernels, Bitmap::bitmap contributions, Integer token) -> Bitmap::bitmap?
      def predecessor_contributions(pred, kernels, contributions, token)
        result = 0
        while contributions != 0
          bit = contributions & -contributions
          contributions ^= bit
          kernel = kernels[bit.bit_length - 1]
          if kernel.position == 1
            bits = goto_contributions(pred, kernel.lhs_num, token)
            return nil if bits.nil?
            result |= bits
          else
            uid = (kernel.uid || raise) - 1
            index = pred.kernels.index { |item| item.uid == uid }
            if index && @lookaheads.value(@lookaheads.kernel_node(pred, index))[token] == 1
              result |= 1 << index
            end
          end
        end
        result
      end

      # Follows the annotation of the token through predecessors like
      # Definition 3.32 (annotate_predecessor), and checks that the action
      # is possible either from all predecessors or from none of them on
      # every state the annotation reaches.
      #
      # @rbs (State origin, Integer token, Bitmap::bitmap contributions) -> bool
      def consistent?(origin, token, contributions)
        predecessors = (@predecessors ||= compute_predecessors)

        # Instances of the annotation: state and kernel items which contribute to the action.
        # State ids are in 0...state_count, so the pair has a unique integer key.
        state_count = @states.size
        ids = { contributions * state_count + origin.id => 0 } #: Hash[Integer, Integer]
        nodes = [[origin, contributions]] #: Array[[State, Bitmap::bitmap]]
        # For each instance, what each predecessor gives: true, false or the instance on the predecessor.
        edges = [] #: Array[Array[bool | Integer]]
        i = 0
        while i < nodes.size
          state, cs = nodes[i]
          kernels = state.kernels
          list = [] #: Array[bool | Integer]
          predecessors[state.id].each do |pred|
            pred_cs = predecessor_contributions(pred, kernels, cs, token)
            if pred_cs.nil?
              list << true
            elsif pred_cs == 0
              list << false
            else
              key = pred_cs * state_count + pred.id
              unless (id = ids[key])
                id = ids[key] = nodes.size
                nodes << [pred, pred_cs]
                @node_count += 1
                return false if @node_count > NODE_LIMIT
              end
              list << id
            end
          end
          edges << list
          i += 1
        end

        # Whether the action is possible on each instance: the least fixed point.
        possible = Array.new(nodes.size, false)
        changed = true
        while changed
          changed = false
          edges.each_with_index do |list, id|
            next if possible[id]
            if list.any? { |edge| edge.is_a?(Integer) ? possible[edge] : edge }
              possible[id] = true
              changed = true
            end
          end
        end

        edges.each_with_index do |list, id|
          next unless possible[id]
          return false unless list.all? { |edge| edge.is_a?(Integer) ? possible[edge] : edge }
        end
        true
      end

      # @rbs () -> Array[Array[State]]
      def compute_predecessors
        predecessors = Array.new(@states.size) { [] } #: Array[Array[State]]
        @states.each do |state|
          state.each_destination do |dest|
            predecessors[dest.id] << state
          end
        end
        predecessors
      end
    end
  end
end
