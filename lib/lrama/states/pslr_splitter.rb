# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class States
    # PSLR(1) state splitting. Definition numbers refer to Denny's dissertation.
    # An isocore must agree on the inadequacies of IELR(1) and have a compatible
    # pseudo-scanner, which depends on all lookaheads and not only on annotated ones.
    #
    # The final states depend on the order in which lookaheads are merged, so states
    # and transitions are visited in the order of the definitions.
    class PslrSplitter
      # @rbs!
      #   type kernel_lookaheads = LookaheadLanes::kernel_lookaheads
      #   type contributions = Array[Array[State::InadequacyAnnotation::action]?]
      #
      #   @states: Array[State]
      #   @successors: Array[Array[LookaheadLanes::lane]]
      #   @compatibility: PslrCompatibility?
      #   @canonical: bool
      #   @copy: ^(State) -> State
      #   @lalr_states: Array[State]
      #   @lalr_targets: Array[Array[Integer]]
      #   @originals: Array[Integer]
      #   @isocores: Array[Array[Integer]]
      #   @targets: Array[Array[Integer]]
      #   @lookaheads: Array[kernel_lookaheads?]
      #   @contexts: Array[Integer?]
      #   @masks: Array[kernel_lookaheads]
      #   @context_numbers: Array[Hash[kernel_lookaheads, Integer]]
      #   @context_lookaheads: Array[Array[kernel_lookaheads]]
      #   @compatible: Array[Array[Array[bool?]?]]
      #   @contributions: Array[Array[contributions?]]
      #   @filtered_contributions: Array[Hash[kernel_lookaheads, contributions]]

      # `states` must be the LALR(1) states of `lanes`. The block appends a copy of an
      # LALR(1) state to `states` and returns it. States merge only if their lookahead
      # sets are the same when `canonical` is true.
      #
      # @rbs (Array[State] states, LookaheadLanes lanes, PslrCompatibility? compatibility, canonical: bool) { (State) -> State } -> void
      def initialize(states, lanes, compatibility, canonical:, &copy)
        @states = states
        @successors = lanes.successors
        @compatibility = compatibility
        @canonical = canonical
        @copy = copy
        @lalr_states = states.dup
        # For the index of each state, the one of its LALR(1) isocore.
        @originals = states.each_index.to_a
        # For the index of each LALR(1) state, the ones of its isocores in creation order.
        @isocores = states.each_index.map { |id| [id] }
        # For the index of each state, the ones of its successors.
        @lalr_targets = @successors.map { |lanes_of_state| lanes_of_state.map(&:first) }
        @targets = @lalr_targets.map(&:dup)
        # Definition 3.41 (lookaheads_recomputed): nil until a lookahead set reaches the state.
        @lookaheads = Array.new(states.size)

        # Compatibility depends only on a part of the lookahead sets (`@masks`). For each
        # LALR(1) state, the different values of this part are numbered as contexts.
        @contexts = Array.new(states.size)
        @masks = states.map { |state| compared_lookaheads(state) }
        @context_numbers = states.map { {} }
        @context_lookaheads = states.map { [] }
        @compatible = states.map { [] }
        @contributions = states.map { [] }
        @filtered_contributions = states.map { {} }
      end

      # Definition 3.45 (split_states)
      #
      # @rbs () -> void
      def split
        # New isocores are appended to the targets.
        @targets.each_with_index do |targets, id|
          targets.each_index { |position| compute_state(id, position) }
        end
        apply
      end

      private

      # Definition 3.47 (compute_state)
      #
      # @rbs (Integer id, Integer position) -> void
      def compute_state(id, position)
        successor, sources = @successors[@originals[id]][position]
        lookaheads = @lookaheads[id] || lalr_lookaheads(id)
        incoming = sources.map { |source| LookaheadLanes.lookahead_set(source, lookaheads) }
        context = context_number(successor, incoming)
        isocore = @isocores[successor].find { |candidate| compatible?(candidate, successor, incoming, context) }
        isocore ||= create_isocore(successor)
        if @lookaheads[isocore]
          merge_lookaheads(isocore, successor, incoming)
        else
          update_lookaheads(isocore, incoming, context)
        end
        @targets[id][position] = isocore
      end

      # @rbs (Integer id, kernel_lookaheads lookaheads, Integer context) -> void
      def update_lookaheads(id, lookaheads, context)
        @lookaheads[id] = lookaheads
        @contexts[id] = context
      end

      # Definition 3.46 (merge_lookaheads)
      #
      # @rbs (Integer id, Integer original, kernel_lookaheads incoming) -> void
      def merge_lookaheads(id, original, incoming)
        current = @lookaheads[id] #: kernel_lookaheads
        merged = current.each_with_index.map { |bits, i| bits | incoming[i] }
        return if merged == current

        update_lookaheads(id, merged, context_number(original, merged))
        targets = @targets[id]
        targets.each_index do |position|
          # The main splitting loop will initialize the remaining successors.
          break unless @lookaheads[targets[position]]

          compute_state(id, position)
        end
      end

      # @rbs (Integer original) -> Integer
      def create_isocore(original)
        id = @originals.size
        @copy.call(@lalr_states[original])
        @originals << original
        @isocores[original] << id
        @targets << @targets[original].dup
        id
      end

      # Definition 3.43 (is_compatible), extended by the comparison of pseudo-scanners
      #
      # @rbs (Integer id, Integer original, kernel_lookaheads incoming, Integer context) -> bool
      def compatible?(id, original, incoming, context)
        lookaheads = @lookaheads[id]
        return true unless lookaheads
        return lookaheads == incoming if @canonical

        current = @contexts[id] #: Integer
        return true if current == context

        results = (@compatible[original][current] ||= [])
        result = results[context]
        return result unless result.nil?

        results[context] = same_contributions?(original, current, context) && same_scanners?(original, current, context)
      end

      # @rbs (Integer original, Integer left, Integer right) -> bool
      def same_scanners?(original, left, right)
        compatibility = @compatibility
        return true unless compatibility

        sets = @context_lookaheads[original]
        compatibility.compatible_lookaheads?(original, sets[left], sets[right])
      end

      # @rbs (Integer original, Integer left, Integer right) -> bool
      def same_contributions?(original, left, right)
        a = dominant_contributions(original, left)
        b = dominant_contributions(original, right)
        a.equal?(b) || a.each_index.all? { |i| a[i].nil? || b[i].nil? || a[i] == b[i] }
      end

      # Annotations are fixed during state splitting.
      #
      # @rbs (Integer original, Integer context) -> contributions
      def dominant_contributions(original, context)
        @contributions[original][context] ||= begin
          state = @lalr_states[original]
          kernels = state.kernels
          filters = state.lookahead_set_filters
          lookaheads = @context_lookaheads[original][context].each_with_index.map { |bits, i| bits & filters[kernels[i]] }
          # Contexts can differ in nothing but lookaheads for pseudo-scanners.
          @filtered_contributions[original][lookaheads] ||= begin
            sets = item_lookahead_set(state, lookaheads)
            state.annotation_list.map { |annotation| annotation.dominant_contribution(sets, kernels) }
          end
        end
      end

      # @rbs (Integer original, kernel_lookaheads lookaheads) -> Integer
      def context_number(original, lookaheads)
        masks = @masks[original]
        compared = lookaheads.each_with_index.map { |bits, i| bits & masks[i] }
        numbers = @context_numbers[original]
        numbers[compared] ||= begin
          @context_lookaheads[original] << compared
          numbers.size
        end
      end

      # @rbs (State state) -> kernel_lookaheads
      def compared_lookaheads(state)
        filters = state.lookahead_set_filters
        relevant = @compatibility&.relevant_lookaheads(state)
        state.kernels.each_with_index.map { |kernel, i| filters[kernel] | (relevant ? relevant[i] : 0) }
      end

      # @rbs (Integer id) -> kernel_lookaheads
      def lalr_lookaheads(id)
        state = @lalr_states[id]
        state.item_lookahead_set.fetch_values(*state.kernels)
      end

      # @rbs (State state, kernel_lookaheads lookaheads) -> State::lookahead_set
      def item_lookahead_set(state, lookaheads)
        sets = {} #: State::lookahead_set
        sets.compare_by_identity
        state.kernels.each_with_index { |kernel, i| sets[kernel] = lookaheads[i] }
        sets
      end

      # @rbs () -> void
      def apply
        @states.each_with_index do |state, id|
          lookaheads = @lookaheads[id]
          state.item_lookahead_set = item_lookahead_set(state, lookaheads) if lookaheads
          targets = @targets[id]
          state.redirect_transitions(targets.map { |target| @states[target] }) if targets != @lalr_targets[@originals[id]]
        end
      end
    end
  end
end
