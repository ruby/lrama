# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class States
    class PslrCompatibility
      # Follows the paths from two lookahead sets of a state for the tokens which can match
      # prefixes of the same input.
      #
      # A state with the lookahead sets of a path is a context. Contexts are numbered when a
      # path first reaches them, so what follows them is computed once, and two paths are
      # compared by pairs of numbers.
      class TokenGroup
        # @rbs!
        #   type kernel_lookaheads = LookaheadLanes::kernel_lookaheads
        #   # Like LookaheadLanes::lane, with the relevant lookaheads of each kernel item.
        #   type relevant_lane = [Integer, Array[[Bitmap::bitmap, Array[Integer], Bitmap::bitmap]]]
        #
        #   @checker: State::ScannerAccepts::CompatibilityChecker
        #   @lanes: LookaheadLanes
        #   @relevant: Array[kernel_lookaheads]
        #   @token_names: ^(Bitmap::bitmap) -> Set[String]
        #   @numbers: Hash[[Integer, kernel_lookaheads], Integer]
        #   @contexts: Array[[Integer, kernel_lookaheads]]
        #   @successors: Array[Array[Integer]?]
        #   @relevant_lanes: Array[Array[relevant_lane]?]
        #   @compatible: Hash[Integer, bool]
        #   @accepted: Array[Integer?]
        #   @accepted_numbers: Hash[Bitmap::bitmap, Integer]
        #   @accepted_names: Array[Set[String]]
        #   @same_scanners: Hash[Integer, bool]

        PAIR_SHIFT = 32 #: Integer
        PAIR_MASK = (1 << PAIR_SHIFT) - 1 #: Integer

        # The terms which stand for the tokens.
        attr_reader :terms #: Bitmap::bitmap

        # The block returns the tokens of the group which are accepted with terms of the group.
        #
        # @rbs (Bitmap::bitmap terms, State::ScannerAccepts::CompatibilityChecker checker, LookaheadLanes lanes, Array[kernel_lookaheads] relevant) { (Bitmap::bitmap) -> Set[String] } -> void
        def initialize(terms, checker, lanes, relevant, &token_names)
          @terms = terms
          @checker = checker
          @lanes = lanes
          @relevant = relevant
          @token_names = token_names
          @numbers = {}
          @contexts = []
          @successors = []
          @relevant_lanes = []
          # Whether no path from a pair of contexts has a conflict.
          @compatible = {}
          @accepted = []
          @accepted_numbers = {}
          @accepted_names = []
          @same_scanners = {}
        end

        # Shared shift prefixes must preserve scanner decisions made after those shifts.
        #
        # @rbs (Integer index, kernel_lookaheads left, kernel_lookaheads right) -> bool
        def compatible?(index, left, right)
          a = context_number(index, left.map { |bits| bits & @terms })
          b = context_number(index, right.map { |bits| bits & @terms })
          root = a << PAIR_SHIFT | b
          pending = [root]
          parents = { root => nil } #: Hash[Integer, Integer?]

          while (pair = pending.pop)
            compatible = @compatible[pair]
            next if compatible

            a = pair >> PAIR_SHIFT
            b = pair & PAIR_MASK
            compatible = same_scanners?(accepted_number(a), accepted_number(b)) if compatible.nil?
            unless compatible
              # Only the path to this conflict is known to be incompatible.
              cursor = pair #: Integer?
              while cursor
                @compatible[cursor] = false
                cursor = parents[cursor]
              end
              return false
            end

            others = successors(b)
            successors(a).each_with_index do |successor, i|
              other = others[i]
              next if successor == other

              child = successor << PAIR_SHIFT | other
              next if parents.key?(child)

              parents[child] = pair
              pending << child
            end
          end

          parents.each_key { |visited| @compatible[visited] = true }
          true
        end

        # Whether pseudo-scanners of states which accept the terms select the same tokens of the group.
        #
        # @rbs (Bitmap::bitmap left, Bitmap::bitmap right) -> bool
        def same_scanner?(left, right)
          same_scanners?(terms_number(left & @terms), terms_number(right & @terms))
        end

        private

        # @rbs (Integer index, kernel_lookaheads lookaheads) -> Integer
        def context_number(index, lookaheads)
          context = [index, lookaheads] #: [Integer, kernel_lookaheads]
          @numbers[context] ||= begin
            @contexts << context
            @numbers.size
          end
        end

        # @rbs (Integer context) -> Array[Integer]
        def successors(context)
          @successors[context] ||= begin
            index, lookaheads = @contexts[context]
            relevant_lanes(index).map do |successor, sources|
              sets = sources.map do |bits, indexes, relevant|
                next 0 if relevant == 0

                indexes.each { |i| bits |= lookaheads[i] }
                bits & relevant
              end
              context_number(successor, sets)
            end
          end
        end

        # The lanes which pass on relevant lookaheads.
        #
        # @rbs (Integer index) -> Array[relevant_lane]
        def relevant_lanes(index)
          @relevant_lanes[index] ||= begin
            lanes = [] #: Array[relevant_lane]
            @lanes.successors[index].each do |successor, sources|
              relevant = @relevant[successor].map { |bits| bits & @terms }
              next if sources.each_with_index.all? { |(_, indexes), i| indexes.empty? || relevant[i] == 0 }

              lanes << [successor, sources.each_with_index.map { |(follows, indexes), i| [follows, indexes, relevant[i]] }]
            end
            lanes
          end
        end

        # @rbs (Integer left, Integer right) -> bool
        def same_scanners?(left, right)
          return true if left == right

          pair = left << PAIR_SHIFT | right
          @same_scanners.fetch(pair) do
            @same_scanners[pair] = @checker.compatible?(@accepted_names[left], @accepted_names[right])
          end
        end

        # @rbs (Integer context) -> Integer
        def accepted_number(context)
          @accepted[context] ||= begin
            index, lookaheads = @contexts[context]
            terms_number(@lanes.accepted_terms(index, lookaheads) & @terms)
          end
        end

        # @rbs (Bitmap::bitmap terms) -> Integer
        def terms_number(terms)
          @accepted_numbers[terms] ||= begin
            @accepted_names << @token_names.call(terms)
            @accepted_numbers.size
          end
        end
      end
    end
  end
end
