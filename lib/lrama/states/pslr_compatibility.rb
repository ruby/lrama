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
      autoload :TokenGroup, File.expand_path("pslr_compatibility/token_group", File.dirname(__FILE__))

      # @rbs!
      #   type kernel_lookaheads = LookaheadLanes::kernel_lookaheads
      #
      #   @symbols: Array[Grammar::Symbol]
      #   @grammar: Grammar
      #   @groups: Array[TokenGroup]
      #   @lanes: LookaheadLanes
      #   @relevant: Array[kernel_lookaheads]
      #   @compatible: Hash[[Integer, kernel_lookaheads, kernel_lookaheads], bool]

      # @rbs (Array[State] states, LookaheadLanes lanes, Grammar grammar, ScannerFSA scanner_fsa, LengthPrecedences length_precedences) -> void
      def initialize(states, lanes, grammar, scanner_fsa, length_precedences)
        @lanes = lanes
        @grammar = grammar
        @symbols = grammar.symbols
        @compatible = {}
        compute_relevant(states, scanner_fsa)
        @groups = token_groups(scanner_fsa).map do |names|
          checker = State::ScannerAccepts::CompatibilityChecker.new(scanner_fsa, grammar.lex_prec, length_precedences, names)
          TokenGroup.new(terms_of(names), checker, lanes, @relevant) { |terms| tokens_of(terms) & names }
        end
      end

      # The lookaheads of each kernel item which can change what a pseudo-scanner selects.
      #
      # @rbs (State state) -> kernel_lookaheads
      def relevant_lookaheads(state)
        @relevant[@lanes.index(state)]
      end

      # @rbs (State state, State::lookahead_set left, State::lookahead_set right) -> bool
      def compatible?(state, left, right)
        kernels = state.kernels
        compatible_lookaheads?(@lanes.index(state), left.fetch_values(*kernels), right.fetch_values(*kernels))
      end

      # @rbs (Integer index, kernel_lookaheads left, kernel_lookaheads right) -> bool
      def compatible_lookaheads?(index, left, right)
        relevant = @relevant[index]
        a = left.each_with_index.map { |bits, i| bits & relevant[i] }
        b = right.each_with_index.map { |bits, i| bits & relevant[i] }
        return true if a == b

        key = [index, a, b] #: [Integer, kernel_lookaheads, kernel_lookaheads]
        @compatible.fetch(key) do
          different = 0
          a.each_with_index { |bits, i| different |= bits ^ b[i] }
          @compatible[key] = @groups.all? { |group| different & group.terms == 0 || group.compatible?(index, a, b) }
        end
      end

      # Whether pseudo-scanners of two states which accept the terms select the same tokens,
      # without the states after them.
      #
      # @rbs (Bitmap::bitmap left, Bitmap::bitmap right) -> bool
      def same_scanner?(left, right)
        different = left ^ right
        @groups.all? { |group| different & group.terms == 0 || group.same_scanner?(left, right) }
      end

      private

      # The tokens which a state accepts with the terms.
      #
      # @rbs (Bitmap::bitmap terms) -> Set[String]
      def tokens_of(terms)
        names = Bitmap.to_array(terms).map { |number| @symbols[number].name }.to_set
        @grammar.expand_lexical_ties(names) | @grammar.layout_token_names
      end

      # @rbs (Array[State] states, ScannerFSA scanner_fsa) -> void
      def compute_relevant(states, scanner_fsa)
        rivals = scanner_rivals(scanner_fsa)
        layout_rivals = rivals.pop #: Bitmap::bitmap
        lookaheads = states.map { |state| state.kernels.map { |kernel| state.item_lookahead_set.fetch(kernel) } }
        ties = tied_terms

        @relevant = states.each_index.map do |i|
          reductions = @lanes.reductions[i].map { |source| LookaheadLanes.lookahead_set(source, lookaheads[i]) }
          accepted = reductions.reduce(@lanes.shifts[i]) { |a, b| a | b }
          matters = 0
          Bitmap.each(accepted) { |number| matters |= 1 << number if accepted & rivals[number] != 0 }
          matters |= accepted & layout_rivals

          # The state accepts these tokens, and the ones tied to them, with any lookahead set.
          always = @lanes.reductions[i].reduce(@lanes.shifts[i]) { |bits, (follows, _)| bits | follows }
          @lanes.error_checks[i].each { |token, _| always &= ~token }
          ties.each { |tied| always |= tied if always & tied != 0 }

          result = Array.new(states[i].kernels.size, 0) #: Array[Bitmap::bitmap]
          @lanes.reductions[i].each do |_, indexes|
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
        predecessors = Array.new(@relevant.size) { [] } #: Array[Array[LookaheadLanes::lane]]
        @lanes.successors.each_with_index do |lanes, i|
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
