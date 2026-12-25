# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class States
    # How lookahead sets of kernel items reach the reductions of a state and the kernel
    # items of its successors. Splitting states does not change it, so the tables are
    # computed once from the LALR(1) states and shared by all isocores.
    #
    # Lookahead sets of a state are arrays of bitmaps in the order of State#kernels, and
    # states are identified by the index of their LALR(1) isocore.
    class LookaheadLanes
      # @rbs!
      #   type kernel_lookaheads = Array[Bitmap::bitmap]
      #   # The lookahead set is the union of the bitmap and the sets of the kernel items of the indexes.
      #   type source = [Bitmap::bitmap, Array[Integer]]
      #   type error_check = [Bitmap::bitmap, Array[[Integer, bool]]]
      #   type lane = [Integer, Array[source]]
      #
      #   @index: Hash[State, Integer]
      #   @positions: Array[Hash[Integer, Integer]?]

      # The shifted terms of each state.
      attr_reader :shifts #: Array[Bitmap::bitmap]
      # The lookahead sets of the reductions of each state, in the order of State#reduces.
      attr_reader :reductions #: Array[Array[source]]
      attr_reader :error_checks #: Array[Array[error_check]]
      # The successors of each state with the lookahead sets of their kernel items,
      # in the order of State#transitions.
      attr_reader :successors #: Array[Array[lane]]

      # @rbs (source source, kernel_lookaheads lookaheads) -> Bitmap::bitmap
      def self.lookahead_set(source, lookaheads)
        bits, indexes = source
        indexes.each { |i| bits |= lookaheads[i] }
        bits
      end

      # `states` must be LALR(1) states with their goto tables, before any state is split.
      #
      # @rbs (Array[State] states) -> void
      def initialize(states)
        index = {} #: Hash[State, Integer]
        @index = index.compare_by_identity
        states.each_with_index { |state, i| @index[state] = i }
        @shifts = states.map(&:term_bits)
        @reductions = states.map { |state| state.reduces.map { |reduce| reduction_source(state, reduce) } }
        @error_checks = states.map { |state| error_checks_of(state) }
        @successors = states.map { |state| state.transitions.map { |transition| lane(state, transition.to_state) } }
        @positions = []
      end

      # @rbs (State state) -> Integer
      def index(state)
        @index.fetch(state.lalr_isocore)
      end

      # The lookahead sets which the state passes on by the transition.
      #
      # @rbs (State state, State::transition transition) -> kernel_lookaheads
      def propagate(state, transition)
        i = index(state)
        positions = (@positions[i] ||= state.transitions.each_with_index.map { |t, position| [t.next_sym.number, position] }.to_h)
        _, sources = @successors[i][positions.fetch(transition.next_sym.number)]
        lookaheads = state.item_lookahead_set.fetch_values(*state.kernels)
        sources.map { |source| LookaheadLanes.lookahead_set(source, lookaheads) }
      end

      # The terms on which a state with the lookahead sets has an action other than an error.
      #
      # @rbs (Integer index, kernel_lookaheads lookaheads) -> Bitmap::bitmap
      def accepted_terms(index, lookaheads)
        bits = @shifts[index]
        checks = @error_checks[index]
        if checks.empty?
          @reductions[index].each { |source| bits |= LookaheadLanes.lookahead_set(source, lookaheads) }
          return bits
        end

        reductions = @reductions[index].map { |source| LookaheadLanes.lookahead_set(source, lookaheads) }
        reductions.each { |reduction| bits |= reduction }
        checks.each do |token, actions|
          _, error = actions.find { |i, _| reductions[i] & token != 0 }
          bits &= ~token if error
        end
        bits
      end

      private

      # @rbs (State state, State::Action::Reduce reduce) -> source
      def reduction_source(state, reduce)
        return goto_source(state, reduce.item.lhs) if reduce.item.position.zero?

        [0, [state.kernel_indices.fetch(reduce.item)]]
      end

      # Definition 3.39 (compute_goto_follow_set)
      #
      # @rbs (State state, Grammar::Symbol nterm) -> source
      def goto_source(state, nterm)
        return [0, []] if nterm.accept_symbol?

        goto = state.transitions_by_symbol_number.fetch(nterm.number) #: State::Action::Goto
        follows = state.follow_kernel_items[goto]
        indexes = state.kernels.each_index.select { |i| follows[state.kernels[i]] }
        [state.always_follows[goto], indexes]
      end

      # Definition 3.40 (propagate_lookaheads)
      #
      # @rbs (State state, State successor) -> lane
      def lane(state, successor)
        sources = successor.kernels.map do |kernel|
          next goto_source(state, kernel.lhs) unless kernel.position > 1

          index = state.kernels.index { |item| item.predecessor_item_of?(kernel) } #: Integer
          [0, [index]] #: source
        end
        [@index.fetch(successor), sources]
      end

      # Shifts by nonassociative tokens which a reduction can turn into errors, with the
      # indexes of the reductions which decide first. See State#pslr_error_tokens.
      #
      # @rbs (State state) -> Array[error_check]
      def error_checks_of(state)
        reduces = state.reduces_in_rule_order
        state.term_transitions.each_with_object([]) do |shift, result|
          token = shift.next_sym
          precedence = token.precedence
          next unless precedence && precedence.type == :nonassoc

          checks = reduces.each_with_object([]) do |reduce, list|
            which = State.resolve_shift_reduce(precedence, reduce.rule.precedence)
            next unless which == :reduce || which == :error

            list << [state.reduces.index { |other| other.equal?(reduce) }, which == :error]
          end
          result << [1 << token.number, checks] if checks.any? { |_, error| error }
        end
      end
    end
  end
end
