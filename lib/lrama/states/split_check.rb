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
      #   @stable: Hash[Integer, bool]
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
        @stable = {}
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
        # Tokens which two or more actions are possible on.
        seen = term_bits
        conflicted = 0
        look_aheads = reduces.map do |reduce|
          bits = reduce.look_ahead_bits
          if bits
            conflicted |= seen & bits
            seen |= bits
          end
          bits
        end
        return true if conflicted == 0

        lookaheads = @lookaheads
        kernels = state.kernels
        own = [] #: Array[Bitmap::bitmap?]
        dependencies = [] #: Array[[Bitmap::bitmap, Bitmap::bitmap]?]
        reduce_count = reduces.size

        while conflicted != 0
          bit = conflicted & -conflicted
          conflicted ^= bit
          token = bit.bit_length - 1

          # Kernel items which each action depends on. nil if the action is always possible.
          shift = term_bits & bit != 0
          signature = shift ? 1 : 0
          pattern = 0
          conditional = nil #: Bitmap::bitmap?
          conditional_count = 0
          values = [] #: Array[Bitmap::bitmap?]
          i = 0
          while i < reduce_count
            bits = look_aheads[i]
            if bits && bits & bit != 0
              signature |= 2 << i
              item = reduces[i].item
              if item.position == 0
                # An empty rule is reduced when the token follows the nonterminal.
                always_follows, kernel_bits = (dependencies[i] ||= lookaheads.goto_dependencies(state, item.lhs_num))
                if always_follows & bit != 0
                  value = nil
                else
                  value = 0
                  index = 0
                  while kernel_bits != 0
                    if kernel_bits & 1 == 1 && lookaheads.value(lookaheads.kernel_node(state, index)) & bit != 0
                      value |= 1 << index
                    end
                    kernel_bits >>= 1
                    index += 1
                  end
                end
              else
                value = (own[i] ||= begin
                  rule = item.rule
                  v = 0
                  kernels.each_with_index do |kernel, index|
                    v |= 1 << index if kernel.rule == rule && kernel.end_of_rule?
                  end
                  v
                end)
              end
              values << value
              pattern *= 3
              if value.nil?
                pattern += 1
              elsif value != 0
                pattern += 2
                conditional = value
                conditional_count += 1
              end
            end
            i += 1
          end

          # The annotation is discarded when the dominant action does not depend on the context.
          key = ((pattern << (reduce_count + 1) | signature) * @precedence_class_count + @precedence_classes[token]) * @states.size + state.id
          stable = @stable[key]
          if stable.nil?
            stable = @stable[key] = split_stable?(state, token, shift, signature, values)
          end
          next if stable

          return false unless conditional_count == 1 && conditional

          # The token is always in the lookahead set of a contributing kernel item.
          always = false
          index = 0
          contributions = conditional
          while contributions != 0
            if contributions & 1 == 1 && always_lookahead(lookaheads.kernel_node(state, index)) & bit != 0
              always = true
              break
            end
            contributions >>= 1
            index += 1
          end
          remaining << [state, token, conditional] unless always
        end
        true
      end

      # Definition 3.35 (Split-Stable Dominant Contribution), evaluated by InadequacyAnnotation.
      #
      # @rbs (State state, Integer token, bool shift, Integer signature, Array[Bitmap::bitmap?] values) -> bool
      def split_stable?(state, token, shift, signature, values)
        sym = @symbols[token]
        actions = [] #: Array[State::InadequacyAnnotation::action]
        matrix = {} #: Hash[State::InadequacyAnnotation::action, Bitmap::bitmap?]
        if shift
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
            k_syms = state.k_syms
            i = k_syms.size - 1
            while i >= 0 && (n = k_syms[i]) >= term_count
              extra |= lookaheads.read_set(state.k_dests[i]) if reach[n] == 1
              i -= 1
            end
            rest &= extra
            break if rest == 0
          end
          value |= rest
        end
        @always[node] = value
      end

      # Follows the annotation of the token through predecessors like
      # Definition 3.32 (annotate_predecessor), and checks that the action
      # is possible either from all predecessors or from none of them on
      # every state the annotation reaches.
      #
      # @rbs (State origin, Integer token, Bitmap::bitmap contributions) -> bool
      def consistent?(origin, token, contributions)
        bit = 1 << token
        lookaheads = @lookaheads
        predecessors = (@predecessors ||= compute_predecessors)

        # Instances of the annotation: state and kernel items which contribute to the action.
        ids = { [origin.id, contributions] => 0 } #: Hash[[Integer, Bitmap::bitmap], Integer]
        nodes = [[origin, contributions]] #: Array[[State, Bitmap::bitmap]]
        # For each instance, what each predecessor gives: true, false or the instance on the predecessor.
        edges = [] #: Array[Array[bool | Integer]]
        i = 0
        while i < nodes.size
          state, cs = nodes[i]
          kernels = state.kernels
          list = [] #: Array[bool | Integer]
          predecessors[state.id].each do |pred|
            always = false
            pred_cs = 0
            index = 0
            rest = cs
            while rest != 0
              if rest & 1 == 1
                kernel = kernels[index]
                if kernel.position == 1
                  always_follows, kernel_bits = lookaheads.goto_dependencies(pred, kernel.lhs_num)
                  if always_follows & bit != 0
                    always = true
                    break
                  end
                  pred_index = 0
                  while kernel_bits != 0
                    if kernel_bits & 1 == 1 && lookaheads.value(lookaheads.kernel_node(pred, pred_index)) & bit != 0
                      pred_cs |= 1 << pred_index
                    end
                    kernel_bits >>= 1
                    pred_index += 1
                  end
                else
                  uid = (kernel.uid || raise) - 1
                  pred_index = pred.kernels.index { |item| item.uid == uid }
                  if pred_index && lookaheads.value(lookaheads.kernel_node(pred, pred_index)) & bit != 0
                    pred_cs |= 1 << pred_index
                  end
                end
              end
              rest >>= 1
              index += 1
            end

            if always
              list << true
            elsif pred_cs == 0
              list << false
            else
              key = [pred.id, pred_cs] #: [Integer, Bitmap::bitmap]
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
