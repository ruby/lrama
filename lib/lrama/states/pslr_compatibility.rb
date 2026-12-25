# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class States
    # Decides whether two lookahead sets of a state give the same pseudo-scanner in
    # the state and in all states after it. The definition compares the acceptable
    # tokens (acc(sp)) of the two sides along every path of shifts and gotos.
    #
    # A path maps each lookahead of a kernel item independently of the other ones,
    # and most of them never change what a pseudo-scanner selects. So this class
    # first computes, from the LALR(1) states, the lookaheads of each kernel item
    # which can. Lookahead sets which are the same on them are compatible without
    # following a path, and paths are followed with nothing but them.
    #
    # What a pseudo-scanner selects for an input depends only on the tokens which match
    # its prefixes. So paths are followed separately for each group of tokens which can
    # match the prefixes of one input. The number of the combinations of lookaheads
    # adds up over the groups instead of multiplying.
    #
    # A token matters in a state only if the state can also accept a token which has a
    # scanner conflict with it. States are split by subsets of the LALR(1) lookahead
    # sets, so the tokens which an LALR(1) state can accept are an upper bound.
    class PslrCompatibility
      # @rbs!
      #   type kernel_lookaheads = Array[Bitmap::bitmap]
      #   # The lookahead set is the union of the bitmap and the sets of the kernel items of the indexes.
      #   type source = [Bitmap::bitmap, Array[Integer]]
      #   type error_check = [Bitmap::bitmap, Array[[Integer, bool]]]
      #   type pair = [Integer, kernel_lookaheads, kernel_lookaheads]
      #
      #   @symbols: Array[Grammar::Symbol]
      #   @grammar: Grammar
      #   @groups: Array[Group]
      #   @index: Hash[State, Integer]
      #   @shifts: Array[Bitmap::bitmap]
      #   @reductions: Array[Array[source]]
      #   @error_checks: Array[Array[error_check]]
      #   @lanes: Array[Array[[Integer, Array[source]]]]
      #   @relevant: Array[Array[Bitmap::bitmap]]
      #   @compatible: Hash[pair, bool]

      # Tokens which can match prefixes of the same input, with what is known about them so far.
      class Group
        attr_reader :names #: Set[String]
        attr_reader :terms #: Bitmap::bitmap
        attr_reader :checker #: State::ScannerAccepts::CompatibilityChecker
        attr_reader :compatible #: Hash[pair, bool]
        attr_reader :tokens #: Hash[Bitmap::bitmap, Set[String]]

        # @rbs (Set[String] names, Bitmap::bitmap terms, State::ScannerAccepts::CompatibilityChecker checker) -> void
        def initialize(names, terms, checker)
          @names = names
          @terms = terms
          @checker = checker
          @compatible = {}
          @tokens = {}
        end
      end

      # `states` must be LALR(1) states with their goto tables, before any state is split.
      #
      # @rbs (Array[State] states, Grammar grammar, ScannerFSA scanner_fsa, LengthPrecedences length_precedences) -> void
      def initialize(states, grammar, scanner_fsa, length_precedences)
        @grammar = grammar
        @symbols = grammar.symbols
        index = {} #: Hash[State, Integer]
        @index = index.compare_by_identity
        states.each_with_index { |state, i| @index[state] = i }
        @shifts = states.map { |state| state.term_transitions.reduce(0) { |bits, shift| bits | 1 << shift.next_sym.number } }
        @reductions = states.map { |state| state.reduces.map { |reduce| reduction_source(state, reduce) } }
        @error_checks = states.map { |state| error_checks(state) }
        @lanes = states.map { |state| state.transitions.map { |transition| lane(state, transition.to_state) } }
        @groups = token_groups(scanner_fsa).map do |names|
          checker = State::ScannerAccepts::CompatibilityChecker.new(scanner_fsa, grammar.lex_prec, length_precedences, names)
          Group.new(names, terms_of(names), checker)
        end
        @compatible = {}
        compute_relevant(states, scanner_fsa)
      end

      # @rbs (State state, State::lookahead_set left, State::lookahead_set right) -> bool
      def compatible?(state, left, right)
        index = @index.fetch(state.lalr_isocore)
        relevant = @relevant[index]
        kernels = state.kernels
        a = kernels.each_with_index.map { |kernel, i| left.fetch(kernel) & relevant[i] }
        b = kernels.each_with_index.map { |kernel, i| right.fetch(kernel) & relevant[i] }
        return true if a == b

        pair = [index, a, b] #: pair
        @compatible.fetch(pair) do
          @compatible[pair] = @groups.all? do |group|
            left_group = a.map { |bits| bits & group.terms }
            right_group = b.map { |bits| bits & group.terms }
            left_group == right_group || compatible_paths?(group, [index, left_group, right_group])
          end
        end
      end

      private

      # Shared shift prefixes must preserve scanner decisions made after those shifts.
      #
      # @rbs (Group group, pair root) -> bool
      def compatible_paths?(group, root)
        compatible_pairs = group.compatible
        pending = [root]
        parents = { root => nil } #: Hash[pair, pair?]

        while (pair = pending.pop)
          compatible = compatible_pairs[pair]
          next if compatible

          index, left, right = pair
          if compatible.nil?
            compatible = group.checker.compatible?(acceptable_tokens(group, index, left), acceptable_tokens(group, index, right))
          end
          unless compatible
            # Only the path to this conflict is known to be incompatible.
            cursor = pair #: pair?
            while cursor
              compatible_pairs[cursor] = false
              cursor = parents[cursor]
            end
            return false
          end

          @lanes[index].each do |successor, sources|
            relevant = @relevant[successor]
            a = propagate(sources, left, relevant, group.terms)
            b = propagate(sources, right, relevant, group.terms)
            next if a == b

            child = [successor, a, b] #: pair
            next if parents.key?(child)

            parents[child] = pair
            pending << child
          end
        end

        parents.each_key { |visited| compatible_pairs[visited] = true }
        true
      end

      # @rbs (Array[source] sources, kernel_lookaheads lookaheads, Array[Bitmap::bitmap] relevant, Bitmap::bitmap terms) -> kernel_lookaheads
      def propagate(sources, lookaheads, relevant, terms)
        sources.each_with_index.map { |source, i| lookahead_set(source, lookaheads) & relevant[i] & terms }
      end

      # @rbs (source source, kernel_lookaheads lookaheads) -> Bitmap::bitmap
      def lookahead_set(source, lookaheads)
        bits, indexes = source
        indexes.each { |i| bits |= lookaheads[i] }
        bits
      end

      # @rbs (Group group, Integer index, kernel_lookaheads lookaheads) -> Set[String]
      def acceptable_tokens(group, index, lookaheads)
        reductions = @reductions[index].map { |source| lookahead_set(source, lookaheads) }
        bits = reductions.reduce(@shifts[index]) { |a, b| a | b }
        @error_checks[index].each do |token, checks|
          reduction, error = checks.find { |i, _| reductions[i] & token != 0 }
          bits &= ~token if reduction && error
        end
        bits &= group.terms

        group.tokens[bits] ||= begin
          names = Bitmap.to_array(bits).map { |number| @symbols[number].name }.to_set
          (@grammar.expand_lexical_ties(names) | @grammar.layout_token_names) & group.names
        end
      end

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
      # @rbs (State state, State successor) -> [Integer, Array[source]]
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
      def error_checks(state)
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

      # @rbs (Array[State] states, ScannerFSA scanner_fsa) -> void
      def compute_relevant(states, scanner_fsa)
        rivals = scanner_rivals(scanner_fsa)
        layout_rivals = rivals.pop #: Bitmap::bitmap
        lookaheads = states.map { |state| state.kernels.map { |kernel| state.item_lookahead_set.fetch(kernel) } }
        ties = tied_terms

        @relevant = states.each_index.map do |i|
          reductions = @reductions[i].map { |source| lookahead_set(source, lookaheads[i]) }
          accepted = reductions.reduce(@shifts[i]) { |a, b| a | b }
          matters = 0
          Bitmap.each(accepted) { |number| matters |= 1 << number if accepted & rivals[number] != 0 }
          matters |= accepted & layout_rivals

          # The state accepts these tokens, and the ones tied to them, with any lookahead set.
          always = @reductions[i].reduce(@shifts[i]) { |bits, (follows, _)| bits | follows }
          @error_checks[i].each { |token, _| always &= ~token }
          ties.each { |tied| always |= tied if always & tied != 0 }

          result = Array.new(states[i].kernels.size, 0) #: Array[Bitmap::bitmap]
          @reductions[i].each do |_, indexes|
            indexes.each { |index| result[index] |= matters & ~always & lookaheads[i][index] }
          end
          result
        end
        propagate_relevant(lookaheads)
      end

      # A lookahead also matters if a state after it uses it.
      #
      # @rbs (Array[kernel_lookaheads] lookaheads) -> void
      def propagate_relevant(lookaheads)
        predecessors = Array.new(@lanes.size) { [] } #: Array[Array[[Integer, Array[source]]]]
        @lanes.each_with_index do |lanes, i|
          lanes.each { |successor, sources| predecessors[successor] << [i, sources] }
        end

        pending = @relevant.each_index.reject { |i| @relevant[i].all?(0) }
        queued = Array.new(@relevant.size, false) #: Array[bool]
        pending.each { |i| queued[i] = true }
        while (i = pending.pop)
          queued[i] = false
          predecessors[i].each do |predecessor, sources|
            relevant = @relevant[predecessor]
            changed = false
            sources.each_with_index do |(follows, indexes), kernel|
              bits = @relevant[i][kernel] & ~follows
              next if bits == 0

              indexes.each do |index|
                added = bits & lookaheads[predecessor][index] & ~relevant[index]
                next if added == 0

                relevant[index] |= added
                changed = true
              end
            end
            next if !changed || queued[predecessor]

            queued[predecessor] = true
            pending << predecessor
          end
        end
      end

      # The largest sets of tokens which match prefixes of one input.
      #
      # @rbs (ScannerFSA scanner_fsa) -> Array[Set[String]]
      def token_groups(scanner_fsa)
        groups = Set.new #: Set[Set[String]]
        visited = Set.new
        pending = [[0, Set.new]] #: Array[[Integer, Set[String]]]
        while (entry = pending.pop)
          next unless visited.add?(entry)

          state_id, shorter = entry
          state = scanner_fsa.states[state_id]
          names = shorter | state.accepting_tokens.map(&:name)
          groups << names if names.size > 1
          state.transitions.each_value.to_a.uniq.each { |target| pending << [target, names] }
        end

        groups.sort_by { |names| -names.size }.each_with_object([]) do |names, largest|
          largest << names if largest.none? { |other| names.subset?(other) }
        end
      end

      # @rbs (Set[String] names) -> Bitmap::bitmap
      def terms_of(names)
        @grammar.terms.reduce(0) do |bits, term|
          @grammar.expand_lexical_ties(Set[term.name]).intersect?(names) ? bits | 1 << term.number : bits
        end
      end

      # The terms which are always accepted together.
      #
      # @rbs () -> Array[Bitmap::bitmap]
      def tied_terms
        terms = @grammar.terms.group_by { |term| @grammar.expand_lexical_ties(Set[term.name]) }.values
        terms.select { |tied| tied.size > 1 }.map { |tied| Bitmap.from_array(tied.map(&:number)) }
      end

      # For the number of each term, the terms with which it has scanner conflicts, and last the
      # terms which have scanner conflicts with layout tokens. Tied tokens are accepted together,
      # so conflicts between them do not depend on lookaheads.
      #
      # @rbs (ScannerFSA scanner_fsa) -> Array[Bitmap::bitmap]
      def scanner_rivals(scanner_fsa)
        rivals = {} #: Hash[String, Set[String]]
        scanner_fsa.pairwise_conflict_pairs.each do |left, right|
          (rivals[left] ||= Set.new) << right
          (rivals[right] ||= Set.new) << left
        end

        terms = @grammar.terms
        numbers = {} #: Hash[String, Bitmap::bitmap]
        ties = terms.map { |term| @grammar.expand_lexical_ties(Set[term.name]) }
        terms.each_with_index do |term, i|
          ties[i].each { |name| numbers[name] = (numbers[name] || 0) | 1 << term.number }
        end

        result = Array.new(@symbols.size, 0) #: Array[Bitmap::bitmap]
        layout = 0
        terms.each_with_index do |term, i|
          names = ties[i].reduce(Set.new) { |all, name| all | (rivals[name] || []) } - ties[i]
          names.each { |name| result[term.number] |= numbers[name] || 0 }
          layout |= 1 << term.number if names.intersect?(@grammar.layout_token_names)
        end
        result << layout
      end
    end
  end
end
