# rbs_inline: enabled
# frozen_string_literal: true

require "set"
require_relative "tracer/duration"
require_relative "state/item"
require_relative "states/lookaheads"
require_relative "states/split_check"

module Lrama
  # States is passed to a template file
  #
  # "Efficient Computation of LALR(1) Look-Ahead Sets"
  #   https://dl.acm.org/doi/pdf/10.1145/69622.357187
  class States
    # TODO: rbs-inline 0.11.0 doesn't support instance variables.
    #       Move these type declarations above instance variable definitions, once it's supported.
    #       see: https://github.com/soutaro/rbs-inline/pull/149
    #
    # @rbs!
    #   type state_id = Integer
    #   type rule_id = Integer
    #
    #   @grammar: Grammar
    #   @tracer: Tracer
    #   @states: Array[State]
    #   @original_states: Array[State]?
    #   @nterm_transitions: Array[State::Action::Goto]?
    #   @direct_read_sets: Hash[State::Action::Goto, Bitmap::bitmap]
    #   @reads_relation: Hash[State::Action::Goto, Array[State::Action::Goto]]
    #   @read_sets: Hash[State::Action::Goto, Bitmap::bitmap]
    #   @includes_relation: Hash[State::Action::Goto, Array[State::Action::Goto]]
    #   @lookback_relation: Hash[state_id, Hash[rule_id, Array[State::Action::Goto]]]
    #   @follow_sets: Hash[State::Action::Goto, Bitmap::bitmap]
    #   @la: Hash[state_id, Hash[rule_id, Bitmap::bitmap]]
    #   @bitmap_to_terms_cache: Hash[Bitmap::bitmap, Array[Grammar::Symbol]]
    #   @initial_items_by_id: Array[State::Item]
    #   @nterm_closure_bits: Array[Bitmap::bitmap]
    #   @look_ahead_relation_states: Array[State]?

    include Lrama::Tracer::Duration

    # The following methods are delegated to the grammar.

    # @rbs () -> Array[Grammar::Symbol]
    def symbols
      @grammar.symbols
    end

    # @rbs () -> Array[Grammar::Symbol]
    def terms
      @grammar.terms
    end

    # @rbs () -> Array[Grammar::Symbol]
    def nterms
      @grammar.nterms
    end

    # @rbs () -> Array[Grammar::Rule]
    def rules
      @grammar.rules
    end

    # @rbs () -> Array[Grammar::Precedence]
    def precedences
      @grammar.precedences
    end

    # @rbs () -> Grammar::Symbol
    def accept_symbol
      @grammar.accept_symbol
    end

    # @rbs () -> Grammar::Symbol
    def eof_symbol
      @grammar.eof_symbol
    end

    # @rbs () -> Grammar::Symbol
    def undef_symbol
      @grammar.undef_symbol
    end

    # @rbs (::String s_value) -> Grammar::Symbol
    def find_symbol_by_s_value!(s_value)
      @grammar.find_symbol_by_s_value!(s_value)
    end

    # @rbs () -> bool
    def ielr_defined?
      @grammar.ielr_defined?
    end

    # @rbs () -> bool
    def eliminate_unit_rules?
      @grammar.eliminate_unit_rules?
    end

    attr_reader :states #: Array[State]

    # @rbs (Grammar grammar, Tracer tracer) -> void
    def initialize(grammar, tracer)
      @grammar = grammar
      @tracer = tracer

      @states = []

      # `DR(p, A) = {t ∈ T | p -(A)-> r -(t)-> }`
      #   where p is state, A is nterm, t is term.
      #
      # `@direct_read_sets` is a hash whose
      # key is goto,
      # value is bitmap of term.
      @direct_read_sets = {}.compare_by_identity

      # Reads relation on nonterminal transitions (pair of state and nterm)
      # `(p, A) reads (r, C) iff p -(A)-> r -(C)-> and C =>* ε`
      #   where p, r are state, A, C are nterm.
      #
      # `@reads_relation` is a hash whose
      # key is goto,
      # value is array of goto.
      @reads_relation = {}.compare_by_identity

      # `Read(p, A) =s DR(p, A) ∪ ∪{Read(r, C) | (p, A) reads (r, C)}`
      #
      # `@read_sets` is a hash whose
      # key is goto,
      # value is bitmap of term.
      @read_sets = {}.compare_by_identity

      # `(p, A) includes (p', B) iff B -> βAγ, γ =>* ε, p' -(β)-> p`
      #   where p, p' are state, A, B are nterm, β, γ is sequence of symbol.
      #
      # `@includes_relation` is a hash whose
      # key is goto,
      # value is array of goto.
      @includes_relation = {}.compare_by_identity

      # `(q, A -> ω) lookback (p, A) iff p -(ω)-> q`
      #   where p, q are state, A -> ω is rule, A is nterm, ω is sequence of symbol.
      #
      # `@lookback_relation` is a two-stage hash whose
      # first key is state_id,
      # second key is rule_id,
      # value is array of goto.
      @lookback_relation = {}

      # `Follow(p, A) =s Read(p, A) ∪ ∪{Follow(p', B) | (p, A) includes (p', B)}`
      #
      # `@follow_sets` is a hash whose
      # key is goto,
      # value is bitmap of term.
      @follow_sets = {}.compare_by_identity

      # `LA(q, A -> ω) = ∪{Follow(p, A) | (q, A -> ω) lookback (p, A)`
      #
      # `@la` is a two-stage hash whose
      # first key is state_id,
      # second key is rule_id,
      # value is bitmap of term.
      @la = {}
      @bitmap_to_terms_cache = {}
    end

    # @rbs (?ielr: bool) -> void
    def compute(ielr: false)
      report_duration(:compute_lr0_states) { compute_lr0_states }

      # Look Ahead Sets
      report_duration(:compute_look_ahead_sets) { compute_look_ahead_sets }

      # Conflicts
      report_duration(:compute_conflicts) { compute_conflicts(:lalr) }

      ielr ? compute_ielr : finalize_states
    end

    # @rbs () -> void
    def compute_ielr
      # IELR needs the original LR(0) graph, including shifts disabled in LALR.
      if @original_states
        @states = @original_states
        @original_states = nil
        renumber_states(@states)
      end
      report_duration(:clear_conflicts) { clear_conflicts }
      if report_duration(:check_ielr_split) { splitless_ielr? }
        # No state is split, so IELR is the same as LALR.
        # The tables of IELR are computed when they are referred.
        @ielr_tables_deferred = true
        @states.each { |state| state.ielr_tables = self }
      else
        compute_ielr_tables
      end
      # Phase 5
      report_duration(:compute_conflicts) { compute_conflicts(:ielr) }
      finalize_states
    end

    # Computes the tables of IELR which States#compute_ielr skipped.
    #
    # @rbs () -> void
    def resolve_ielr_tables
      return unless @ielr_tables_deferred

      @ielr_tables_deferred = false
      states = states_in_creation_order
      states.each { |state| state.ielr_tables = nil }
      counts = [states.size, @states.size]
      compute_ielr_tables
      raise "[BUG] IELR split a state unexpectedly" unless counts == [states.size, @states.size]
    end

    # @rbs () -> void
    def compute_ielr_tables
      # Phase 1
      report_duration(:compute_predecessors) { compute_predecessors }
      lookaheads = @lookaheads
      if lookaheads && compact_states?
        report_duration(:compute_goto_tables) { compute_goto_tables(lookaheads) }
      else
        report_duration(:compute_follow_kernel_items) { compute_follow_kernel_items }
        always_follows = report_duration(:compute_always_follows) { compute_always_follows }
        report_duration(:compute_goto_follows) { compute_goto_follows(always_follows) }
      end
      # Phase 2
      report_duration(:compute_inadequacy_annotations) { compute_inadequacy_annotations }
      # Phase 3
      states = states_in_creation_order
      states_count_before_split = states.count
      report_duration(:split_states) { split_states }
      # Phase 4
      if states.count != states_count_before_split
        report_duration(:clear_look_ahead_sets) { clear_look_ahead_sets }
        report_duration(:compute_look_ahead_sets) { compute_look_ahead_sets }
      end
    end

    # Fills follow_kernel_items, always_follows and goto_follows of gotos from
    # what Lookaheads knows about the gotos. They are the same as the results
    # of compute_follow_kernel_items, compute_always_follows and
    # compute_goto_follows, which solve digraphs over all gotos.
    #
    # @rbs (Lookaheads lookaheads) -> void
    def compute_goto_tables(lookaheads)
      gotos = [] #: Array[State::Action::Goto]
      nodes = [] #: Array[Integer]
      states_in_creation_order.each do |state|
        kernels = state.kernels
        kernel_count = kernels.count
        state.nterm_transitions.each do |goto|
          nterm = goto.next_sym.number
          always_follows, kernel_bits = lookaheads.goto_dependencies(state, nterm)
          state.always_follows[goto] = always_follows
          bools = Bitmap.to_bool_array(kernel_bits, kernel_count)
          state.follow_kernel_items[goto] = kernels.zip(bools).to_h.compare_by_identity
          gotos << goto
          nodes << lookaheads.goto_node(state, nterm)
        end
      end

      lookaheads.solve(nodes)
      gotos.each_with_index do |goto, i|
        goto.from_state.goto_follows[goto] = lookaheads.value(nodes[i])
      end
    end

    # Whether IELR is proved to split no state. See SplitCheck.
    #
    # @rbs () -> bool
    def splitless_ielr?
      return false unless compact_states?

      # Lookahead sets of LALR are also the base of IELR.
      lookaheads = (@lookaheads ||= Lookaheads.new(@states, terms.size, symbols.map { |sym| sym.nullable ? true : false }))
      SplitCheck.new(@states, lookaheads, symbols, terms.size).splitless?
    end

    # @rbs () -> Integer
    def states_count
      @states.count
    end

    # The relations and sets of "Efficient Computation of LALR(1) Look-Ahead
    # Sets" are not needed to generate a parser. They are computed when
    # they are referred, mainly by reports.

    # @rbs () -> Hash[State::Action::Goto, Array[State::Action::Goto]]
    def reads_relation
      ensure_look_ahead_relations
      @reads_relation
    end

    # @rbs () -> Hash[State::Action::Goto, Array[State::Action::Goto]]
    def includes_relation
      ensure_look_ahead_relations
      @includes_relation
    end

    # @rbs () -> Hash[state_id, Hash[rule_id, Array[State::Action::Goto]]]
    def lookback_relation
      ensure_look_ahead_relations
      @lookback_relation
    end

    # @rbs () -> Hash[State::Action::Goto, Array[Grammar::Symbol]]
    def direct_read_sets
      ensure_look_ahead_relations
      @_direct_read_sets ||= @direct_read_sets.transform_values do |v|
        bitmap_to_terms(v)
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[Grammar::Symbol]]
    def read_sets
      ensure_look_ahead_relations
      @_read_sets ||= @read_sets.transform_values do |v|
        bitmap_to_terms(v)
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[Grammar::Symbol]]
    def follow_sets
      ensure_look_ahead_relations
      @_follow_sets ||= @follow_sets.transform_values do |v|
        bitmap_to_terms(v)
      end
    end

    # @rbs () -> Hash[state_id, Hash[rule_id, Array[Grammar::Symbol]]]
    def la
      ensure_look_ahead_relations
      @_la ||= @la.transform_values do |second_hash|
        second_hash.transform_values do |v|
          bitmap_to_terms(v)
        end
      end
    end

    # Used by State::Action::Reduce to convert lookahead sets on demand.
    #
    # @rbs (Bitmap::bitmap bit) -> Array[Grammar::Symbol]
    def terms_of_bitmap(bit)
      bitmap_to_terms(bit)
    end

    # Snapshots use the original LR graph, before parser states are renumbered.
    # @rbs () -> Array[State]
    def states_in_creation_order
      @original_states || @states
    end

    # @rbs (State state) -> bool
    def include?(state)
      @states[state.id].equal?(state)
    end

    # @rbs () -> Integer
    def sr_conflicts_count
      @states.sum(&:sr_conflicts_count)
    end

    # @rbs () -> Integer
    def rr_conflicts_count
      @states.sum(&:rr_conflicts_count)
    end

    # @rbs (State state) -> Array[Counterexamples::Example]
    def counterexamples_for(state)
      @counterexamples ||= Counterexamples.new(self)
      @examples_by_state ||= {} #: Hash[State, Array[Counterexamples::Example]]
      @examples_by_state[state] ||= @counterexamples.compute(state)
    end

    # @rbs (Logger logger) -> void
    def validate!(logger)
      validate_conflicts_within_threshold!(logger)
    end

    def compute_la_sources_for_conflicted_states
      conflicted_states = @states.select(&:has_conflicts?)
      return if conflicted_states.empty?

      ensure_look_ahead_relations
      # Propagate integer indexes in discovery order to preserve report ordering.
      gotos = nterm_transitions
      reflexive = {}.compare_by_identity
      gotos.each_with_index { |goto, i| reflexive[goto] = [i] }

      read_sets = Digraph.new(gotos, @reads_relation, reflexive).compute
      follow_sets = Digraph.new(gotos, @includes_relation, read_sets).compute

      conflicted_states.each do |state|
        lookback_relation_on_state = @lookback_relation[state.id]
        next unless lookback_relation_on_state
        rules.each do |rule|
          ary = lookback_relation_on_state[rule.id]
          next unless ary

          sources = {}
          seen = {}

          ary.each do |goto|
            next unless include?(goto.from_state)
            source = follow_sets[goto]

            next unless source

            source.each do |i|
              # A goto contributes the same tokens on every path. Keep first-seen order.
              next if seen[i]
              seen[i] = true
              goto2 = gotos[i]
              next unless include?(goto2.from_state)

              direct_read_sets[goto2].each do |token|
                (sources[token] ||= []) << goto2
              end
            end
          end

          state.set_look_ahead_sources(rule, sources)
        end
      end
    end

    private

    # LR(0) states are created in breadth-first order. The transitions of a
    # state are visited in symbol number order like Bison.
    #
    # An item can appear in some states, so the whole kernel is the identity
    # of a state.
    #
    # For example...
    #
    # %%
    # program: '+' strings_1
    #        | '-' strings_2
    #        ;
    #
    # strings_1: string_1
    #          ;
    #
    # strings_2: string_1
    #          | string_2
    #          ;
    #
    # string_1: string
    #         ;
    #
    # string_2: string '+'
    #         ;
    #
    # string: tSTRING
    #       ;
    # %%
    #
    # For these grammar, there are 2 states
    #
    # State A
    #    string_1: string •
    #
    # State B
    #    string_1: string •
    #    string_2: string • '+'
    #
    # Many states have the same closure, and most of their transitions come
    # only from the closure items. Such transitions go to the same state from
    # every state of the closure, so they are resolved once per closure
    # (State::SharedClosure). Only the transitions which kernel items take
    # part in are computed for each state.
    #
    # @rbs () -> void
    def compute_lr0_states
      @nterm_transitions = nil
      @initial_items_by_id = []
      uid = 0
      @grammar.rules.each do |rule|
        @initial_items_by_id[rule.id] = State::Item.chain(rule, uid)
        uid += rule.rhs.size + 1
      end
      # Kernels are identified by an integer which encodes the sequence of item numbers.
      radix = uid + 1
      closure_bits = nterm_closure_bits
      shared_closures = { 0 => nil } #: Hash[Bitmap::bitmap, State::SharedClosure?]
      states_created = {} #: Hash[Integer, State]
      tracer = @tracer if @tracer.trace_states?
      empty = State::EMPTY

      initial_item = @initial_items_by_id[@grammar.rules.first.id]
      states_created[initial_item.uid + 1] = append_lr0_state(symbols.first, [initial_item], tracer)

      closure_slots = [] #: Array[Array[State::Item]?]
      slots = {} #: Hash[Integer, Array[State::Item]]
      index = 0
      while (state = @states[index])
        index += 1
        tracer&.trace_state(state)

        # Group kernel items by the symbol after the dot.
        bits = 0
        kernel0 = 0
        reduces = nil
        slots.clear
        state.kernels.each do |item|
          kernel0 |= 1 << item.rule_id if item.position == 0
          n = item.next_num
          if n < 0
            (reduces ||= []) << State::Action::Reduce.new(item)
            next
          end
          bits |= closure_bits[n] || 0
          (slots[n] ||= []) << item.new_by_next_position
        end

        if slots.empty?
          state.setup_core(nil, empty, empty, empty, reduces.freeze)
          tracer&.trace_closure(state)
          next
        end
        k_syms = slots.keys.sort!
        k_items = slots.values_at(*k_syms)

        # Exclude items already in the kernel from the closure.
        bits &= ~kernel0 if kernel0 != 0
        sc = shared_closures.fetch(bits) { shared_closures[bits] = build_shared_closure(bits, radix, closure_slots) }
        if tracer
          state.setup_core(sc, empty, empty, empty, empty)
          tracer.trace_closure(state)
        end

        k_dests = resolve_lr0_transitions(sc, k_syms, k_items, radix) do |key, items|
          states_created[key] ||= append_lr0_state(items[0].previous_sym, items, tracer)
        end

        # Each reduction carries state-specific lookaheads.
        if sc
          sc.empty_items.each { |item| (reduces ||= []) << State::Action::Reduce.new(item) }
        end
        state.setup_core(sc, k_syms, k_items, k_dests, (reduces || empty).freeze)
      end
    end

    # @rbs (Grammar::Symbol symbol, Array[State::Item] items, Tracer? tracer) -> State
    def append_lr0_state(symbol, items, tracer)
      state = State.new(@states.size, symbol, items)
      @states << state
      tracer&.trace_state_list_append(@states.size, state)
      state
    end

    # Merge the two sorted symbol lists so states are numbered in Bison order.
    # @rbs (State::SharedClosure? sc, Array[Integer] k_syms, Array[Array[State::Item]] k_items, Integer radix) { (Integer, Array[State::Item]) -> State } -> Array[State]
    def resolve_lr0_transitions(sc, k_syms, k_items, radix)
      unresolved = sc ? sc.unresolved : State::EMPTY
      k_dests = Array.new(k_syms.size)
      still_unresolved = nil
      i = 0
      u = 0
      k_size = k_syms.size
      u_size = unresolved.size
      while i < k_size || u < u_size
        sym = k_syms[i]
        pending = unresolved[u]
        if pending && (!sym || pending < sym)
          ci = sc.index[pending]
          sc.dests[ci] = yield sc.keys[ci], sc.to_items[ci]
          u += 1
          next
        end

        # A mixed transition cannot supply the shared destination.
        if pending == sym
          (still_unresolved ||= []) << sym
          u += 1
        end
        items = k_items[i]
        items.concat(sc.to_items[ci]) if sc && (ci = sc.index[sym])
        k_dests[i] = yield kernel_key(items, radix), items
        i += 1
      end
      sc.unresolved = still_unresolved || State::EMPTY unless unresolved.empty?
      k_dests
    end

    # @rbs (Array[State::Item] items, Integer radix) -> Integer
    def kernel_key(items, radix)
      return items[0].uid + 1 if items.size == 1

      key = 0
      items.each { |item| key = key * radix + item.uid + 1 }
      key
    end

    # @rbs (Bitmap::bitmap bits, Integer radix, Array[Array[State::Item]?] slots) -> State::SharedClosure
    def build_shared_closure(bits, radix, slots)
      items = [] #: Array[State::Item]
      empty_items = [] #: Array[State::Item]
      syms = [] #: Array[Integer]
      initial_items = @initial_items_by_id
      # Scan from the lowest bit so each index is a rule id.
      str = bits.to_s(2).reverse!
      i = -1
      while (i = str.index("1", i + 1))
        item = initial_items[i]
        items << item
        n = item.next_num
        if n < 0
          empty_items << item
        else
          unless slots[n]
            slots[n] = []
            syms << n
          end
          slots[n] << item.new_by_next_position
        end
      end

      syms.sort!
      term_count = terms.size
      to_items = [] #: Array[Array[State::Item]]
      keys = [] #: Array[Integer]
      terms_in_syms = 0
      syms.each do |n|
        terms_in_syms += 1 if n < term_count
        list = slots[n]
        slots[n] = nil # Reuse the slot for the next closure.
        to_items << list
        keys << kernel_key(list, radix)
      end
      State::SharedClosure.new(items.freeze, empty_items.freeze, syms.freeze, to_items, keys, terms_in_syms)
    end

    # For each nterm A (by number), bitmap of rule ids in the LR(0) closure of
    # `X -> . A ...`: A's productive rules plus those of every nterm reachable
    # through the leftmost symbol.
    #
    # @rbs () -> Array[Bitmap::bitmap]
    def nterm_closure_bits
      @nterm_closure_bits ||= begin
        nterms = @grammar.nterms
        base = {}.compare_by_identity
        relation = {}.compare_by_identity
        nterms.each do |nterm|
          bits = 0
          succ = []
          @grammar.find_productive_rules_by_symbol(nterm).each do |rule|
            bits |= 1 << rule.id
            first = rule.rhs.first
            succ << first if first&.nterm?
          end
          base[nterm] = bits
          relation[nterm] = succ.uniq
        end
        result = Digraph.new(nterms, relation, base).compute
        ary = []
        result.each { |nterm, bits| ary[nterm.number] = bits }
        ary
      end
    end

    # @rbs () -> Array[State::Action::Goto]
    def nterm_transitions
      # Read and includes relations are computed before precedence disables shifts.
      @nterm_transitions ||= states_in_creation_order.flat_map(&:nterm_transitions)
    end

    # @rbs () -> void
    def compute_look_ahead_sets
      @look_ahead_relations_computed = false
      @lookaheads = nil
      if compact_states?
        report_duration(:compute_item_lookaheads) { compute_item_lookaheads }
      else
        @look_ahead_relations_computed = true
        compute_look_ahead_relations(true)
      end
    end

    # Whether all states are numbered by their position and have the compact
    # form of transitions which States::Lookaheads uses.
    #
    # @rbs () -> bool
    def compact_states?
      # Transitions still refer to the states which were removed as unreachable.
      return false if @original_states

      states = @states
      i = 0
      size = states.size
      while i < size
        state = states[i]
        return false unless state.id == i && state.core?
        i += 1
      end
      true
    end

    # @rbs () -> void
    def compute_item_lookaheads
      nullable = symbols.map { |sym| sym.nullable ? true : false }
      lookaheads = Lookaheads.new(@states, terms.size, nullable)
      @lookaheads = lookaheads

      reduces = [] #: Array[State::Action::Reduce]
      nodes = [] #: Array[Integer]
      @states.each do |state|
        list = state.reduces
        next if list.empty?
        # No risk of conflict when
        # * the state only has single reduce
        # * the state only has nterm_transitions (GOTO)
        next if list.size == 1 && state.term_bits == 0

        # Reductions of kernel items come first in the same order as the kernel.
        i = 0
        node = lookaheads.kernel_node(state, 0)
        state.kernels.each do |item|
          if item.next_num < 0
            reduces << list[i]
            nodes << node
            i += 1
          end
          node += 1
        end
        # The rest are reductions of empty rules.
        size = list.size
        while i < size
          reduce = list[i]
          reduces << reduce
          nodes << lookaheads.goto_node(state, reduce.item.lhs_num)
          i += 1
        end
      end

      lookaheads.solve(nodes)
      values = lookaheads.values
      i = 0
      reduces.each do |reduce|
        bits = values[nodes[i]]
        reduce.set_look_ahead_bits(bits, self) unless bits == 0
        i += 1
      end
    end

    # @rbs () -> void
    def ensure_look_ahead_relations
      return if @look_ahead_relations_computed

      @look_ahead_relations_computed = true
      compute_look_ahead_relations(false)
    end

    # @rbs (bool assign) -> void
    def compute_look_ahead_relations(assign)
      # Relations which are computed on demand are the ones of all states,
      # as they were when lookahead sets were computed.
      @look_ahead_relation_states = assign ? @states : states_in_creation_order
      report_duration(:compute_direct_read_sets) { compute_direct_read_sets }
      report_duration(:compute_reads_relation) { compute_reads_relation }
      report_duration(:compute_read_sets) { compute_read_sets }
      report_duration(:compute_includes_and_lookback_relations) { compute_includes_and_lookback_relations }
      report_duration(:compute_follow_sets) { compute_follow_sets }
      report_duration(:compute_la) { compute_la(assign) }
    ensure
      @look_ahead_relation_states = nil
    end

    # States whose relations compute_look_ahead_relations computes.
    #
    # @rbs () -> Array[State]
    def look_ahead_relation_states
      @look_ahead_relation_states || states_in_creation_order
    end

    # @rbs () -> void
    def compute_direct_read_sets
      # DR(p, A) depends only on the destination state, which many gotos share.
      by_to_state = {} #: Hash[Integer, Bitmap::bitmap]
      look_ahead_relation_states.each do |state|
        state.nterm_transitions.each do |goto|
          to_state = goto.to_state
          @direct_read_sets[goto] = (by_to_state[to_state.id] ||= begin
            bit = 0
            to_state.term_transitions.each { |shift| bit |= shift.next_sym.number_bitmap }
            bit
          end)
        end
      end
    end

    # @rbs () -> void
    def compute_reads_relation
      look_ahead_relation_states.each do |state|
        state.nterm_transitions.each do |goto|
          goto.to_state.nterm_transitions.each do |goto2|
            nterm2 = goto2.next_sym
            if nterm2.nullable
              @reads_relation[goto] ||= []
              @reads_relation[goto] << goto2
            end
          end
        end
      end
    end

    # @rbs () -> void
    def compute_read_sets
      @read_sets = Digraph.new(nterm_transitions, @reads_relation, @direct_read_sets).compute
    end

    # @rbs () -> void
    def compute_includes_and_lookback_relations
      includes = [] #: Array[State::Action::Goto]
      look_ahead_relation_states.each do |state|
        state.nterm_transitions.each do |goto|
          @grammar.find_productive_rules_by_symbol(goto.next_sym).each do |rule|
            includes.clear
            state2 = state
            rule.rhs.each do |sym|
              step = state2.transitions_by_symbol_number[sym.number]
              raise "Can not transit by #{sym} #{state2}" unless step

              # A nonnullable symbol prevents earlier steps from contributing includes edges.
              includes.clear unless sym.nullable
              includes << step if step.is_a?(State::Action::Goto)
              state2 = step.to_state
            end

            by_rule = @lookback_relation[state2.id] ||= {}
            (by_rule[rule.id] ||= []) << goto

            includes.reverse_each do |key|
              (@includes_relation[key] ||= []) << goto
            end
          end
        end
      end
    end

    # @rbs () -> void
    def compute_follow_sets
      @follow_sets = Digraph.new(nterm_transitions, @includes_relation, @read_sets).compute
    end

    # @rbs (?bool assign) -> void
    def compute_la(assign = true)
      rules_by_id = {}
      rules.each do |rule|
        rules_by_id[rule.id] = rule
      end

      look_ahead_relation_states.each do |state|
        lookback_relation_on_state = @lookback_relation[state.id]
        next unless lookback_relation_on_state

        needs_look_ahead = !(state.reduces.count == 1 && state.term_transitions.count == 0)

        lookback_relation_on_state.each do |rule_id, ary|
          look_ahead = 0

          ary.each do |goto|
            # q = state, A -> ω = rule, p = state2, A = nterm
            follows = @follow_sets[goto]

            next if follows == 0

            look_ahead |= follows
          end

          next if look_ahead == 0

          @la[state.id] ||= {}
          @la[state.id][rule_id] ||= 0
          @la[state.id][rule_id] |= look_ahead

          # No risk of conflict when
          # * the state only has single reduce
          # * the state only has nterm_transitions (GOTO)
          next unless needs_look_ahead && assign

          state.set_look_ahead(rules_by_id[rule_id], bitmap_to_terms(@la[state.id][rule_id]))
        end
      end
    end

    # @rbs (Bitmap::bitmap bit) -> Array[Grammar::Symbol]
    def bitmap_to_terms(bit)
      @bitmap_to_terms_cache[bit] ||= Bitmap.to_array(bit).map do |i|
        @grammar.find_symbol_by_number!(i)
      end.freeze
    end

    # @rbs () -> void
    def compute_conflicts(lr_type)
      @counterexamples = nil
      @examples_by_state = nil
      compute_shift_reduce_conflicts(lr_type)
      compute_reduce_reduce_conflicts
    end

    # @rbs () -> void
    def finalize_states
      report_duration(:compute_default_reduction) { compute_default_reduction }
      remove_unreachable_states unless @grammar.keep_unreachable_state?
    end

    # @rbs () -> void
    def remove_unreachable_states
      return unless states.any? { |state| state.not_selected_shifts != 0 }

      reachable = { 0 => true }
      queue = [states.fetch(0)]
      queue.each do |state|
        state.each_selected_destination do |target|
          next if reachable[target.id]

          reachable[target.id] = true
          queue << target
        end
      end
      return if reachable.size == states.size

      @original_states = @states
      @states, omitted = @states.partition { |state| reachable[state.id] }
      # Disabled shifts still reference their targets in the full graph.
      renumber_states(@states + omitted)
    end

    # @rbs (Array[State] ordered) -> void
    def renumber_states(ordered)
      ids = {} #: Hash[Integer, Integer]
      ordered.each_with_index do |state, id|
        ids[state.id] = id
        state.id = id
      end
      @lookback_relation = @lookback_relation.transform_keys { |id| ids.fetch(id) }
      @la = @la.transform_keys { |id| ids.fetch(id) }
      @_la = nil
      # Nodes of lookaheads are located by state IDs.
      @lookaheads = nil
    end

    # @rbs () -> void
    def compute_shift_reduce_conflicts(lr_type)
      syms = symbols
      states.each do |state|
        reduces = state.reduces
        next if reduces.empty?
        term_bits = state.term_bits
        next if term_bits == 0

        # Terms which are in a lookahead set and can be shifted.
        conflict_bits = 0
        reduces.each do |reduce|
          bits = reduce.look_ahead_bits
          conflict_bits |= bits & term_bits if bits
        end
        next if conflict_bits == 0

        reduces = reduces.sort_by { |reduce| reduce.rule.id } if reduces.size > 1
        # Visit shifts in symbol number order.
        while conflict_bits != 0
          bit = conflict_bits & -conflict_bits
          conflict_bits ^= bit
          number = bit.bit_length - 1
          sym = syms[number]

          reduces.each do |reduce|
            break if state.not_selected_shifts & bit != 0

            look_ahead_bits = reduce.look_ahead_bits
            next unless look_ahead_bits
            next if look_ahead_bits & bit == 0

            # Shift/Reduce conflict
            shift_prec = sym.precedence
            reduce_prec = reduce.item.rule.precedence

            # Can resolve only when both have prec
            unless shift_prec && reduce_prec
              state.conflicts << State::ShiftReduceConflict.new(symbols: [sym], shift: state.transitions_by_symbol_number.fetch(number), reduce: reduce)
              next
            end

            case
            when shift_prec < reduce_prec
              # Reduce is selected
              resolved_conflict = State::ResolvedConflict.new(state: state, symbol: sym, reduce: reduce, which: :reduce, resolved_by_precedence: false)
              state.resolved_conflicts << resolved_conflict
              state.not_selected_shifts |= bit
              mark_precedences_used(lr_type, shift_prec, reduce_prec, resolved_conflict)
              next
            when shift_prec > reduce_prec
              # Shift is selected
              resolved_conflict = State::ResolvedConflict.new(state: state, symbol: sym, reduce: reduce, which: :shift, resolved_by_precedence: false)
              state.resolved_conflicts << resolved_conflict
              reduce.add_not_selected_symbol(sym)
              mark_precedences_used(lr_type, shift_prec, reduce_prec, resolved_conflict)
              next
            end

            # shift_prec == reduce_prec, then check associativity
            case sym.precedence.type
            when :precedence
              # Can not resolve the conflict
              #
              # %precedence only specifies precedence and not specify associativity
              # then a conflict is unresolved if precedence is same.
              state.conflicts << State::ShiftReduceConflict.new(symbols: [sym], shift: state.transitions_by_symbol_number.fetch(number), reduce: reduce)
              next
            when :right
              # Shift is selected
              resolved_conflict = State::ResolvedConflict.new(state: state, symbol: sym, reduce: reduce, which: :shift, resolved_by_precedence: true)
              state.resolved_conflicts << resolved_conflict
              reduce.add_not_selected_symbol(sym)
              mark_precedences_used(lr_type, shift_prec, reduce_prec, resolved_conflict)
              next
            when :left
              # Reduce is selected
              resolved_conflict = State::ResolvedConflict.new(state: state, symbol: sym, reduce: reduce, which: :reduce, resolved_by_precedence: true)
              state.resolved_conflicts << resolved_conflict
              state.not_selected_shifts |= bit
              mark_precedences_used(lr_type, shift_prec, reduce_prec, resolved_conflict)
              next
            when :nonassoc
              # The conflict is resolved
              #
              # %nonassoc creates "run-time" error by removing both shift and reduce from
              # the state. This makes the state to get syntax error if the conflicted token appears.
              # On the other hand, %precedence creates "compile-time" error by keeping both
              # shift and reduce on the state. This makes the state to be conflicted on the token.
              #
              # https://www.gnu.org/software/bison/manual/html_node/Using-Precedence.html
              resolved_conflict = State::ResolvedConflict.new(state: state, symbol: sym, reduce: reduce, which: :error, resolved_by_precedence: false)
              state.resolved_conflicts << resolved_conflict
              state.not_selected_shifts |= bit
              reduce.add_not_selected_symbol(sym)
              mark_precedences_used(lr_type, shift_prec, reduce_prec, resolved_conflict)
            else
              raise "Unknown precedence type. #{sym}"
            end
          end
        end

        next unless state.has_conflicts?

        state.conflicts.reject! do |conflict|
          conflict.is_a?(State::ShiftReduceConflict) && conflict.shift.not_selected
        end
      end
    end

    # @rbs (Grammar::Precedence shift_prec, Grammar::Precedence reduce_prec, State::ResolvedConflict resolved_conflict) -> void
    def mark_precedences_used(lr_type, shift_prec, reduce_prec, resolved_conflict)
      case lr_type
      when :lalr
        shift_prec.mark_used_by_lalr(resolved_conflict)
        reduce_prec.mark_used_by_lalr(resolved_conflict)
      when :ielr
        shift_prec.mark_used_by_ielr(resolved_conflict)
        reduce_prec.mark_used_by_ielr(resolved_conflict)
      end
    end

    # @rbs () -> void
    def compute_reduce_reduce_conflicts
      states.each do |state|
        next if state.reduces.size < 2

        state.reduces.combination(2) do |reduce1, reduce2|
          bits1 = reduce1.look_ahead_bits
          bits2 = reduce2.look_ahead_bits
          next if bits1.nil? || bits2.nil?
          next if (bits1 & ~reduce1.not_selected_bits) & (bits2 & ~reduce2.not_selected_bits) == 0

          intersection = reduce1.selected_look_ahead & reduce2.selected_look_ahead

          unless intersection.empty?
            state.conflicts << State::ReduceReduceConflict.new(symbols: intersection, reduce1: reduce1, reduce2: reduce2)
          end
        end
      end
    end

    # @rbs () -> void
    def compute_default_reduction
      error_bit = 1 << @grammar.error_symbol.number
      states.each do |state|
        reduces = state.reduces
        next if reduces.empty?
        # Do not set, if conflict exist
        next if state.has_conflicts?
        # Do not set, if shift with `error` exists.
        term_bits = state.term_bits
        next if term_bits & error_bit != 0

        # compute_la skips lookaheads in consistent states.
        if reduces.size == 1 && term_bits == 0
          state.default_reduction_rule = reduces.first.rule
          next
        end

        errors = 0
        state.resolved_conflicts.each do |conflict|
          errors |= 1 << conflict.symbol.number if conflict.which == :error
        end
        errors = ~errors

        if reduces.size == 1
          reduce = reduces.first
          state.default_reduction_rule = reduce.rule if reduce.selected_look_ahead_bits & errors != 0
          next
        end

        # The rule with the largest lookahead set. The rule defined first wins a tie.
        max = 0
        rule = nil
        reduces.each do |reduce|
          bits = reduce.selected_look_ahead_bits & errors
          next if bits == 0
          count = bits.to_s(2).count("1")
          candidate = reduce.rule
          if count > max || (count == max && candidate.id < rule.id)
            max = count
            rule = candidate
          end
        end

        state.default_reduction_rule = rule if rule
      end
    end

    # @rbs () -> void
    def clear_conflicts
      states.each(&:clear_conflicts)
    end

    # Definition 3.15 (Predecessors)
    #
    # @rbs () -> void
    def compute_predecessors
      states_in_creation_order.each do |state|
        state.transitions.each do |transition|
          transition.to_state.append_predecessor(state)
        end
      end
    end

    # Definition 3.16 (follow_kernel_items)
    #
    # @rbs () -> void
    def compute_follow_kernel_items
      set = nterm_transitions
      relation = compute_goto_internal_relation
      base_function = compute_goto_bitmaps
      Digraph.new(set, relation, base_function).compute.each do |goto, follow_kernel_items|
        state = goto.from_state
        bools = Bitmap.to_bool_array(follow_kernel_items, state.kernels.count)
        state.follow_kernel_items[goto] = state.kernels.zip(bools).to_h.compare_by_identity
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[State::Action::Goto]]
    def compute_goto_internal_relation
      relations = {}.compare_by_identity

      states_in_creation_order.each do |state|
        state.nterm_transitions.each do |goto|
          relations[goto] = state.internal_dependencies(goto)
        end
      end

      relations
    end

    # @rbs () -> Hash[State::Action::Goto, Bitmap::bitmap]
    def compute_goto_bitmaps
      bitmaps = {}.compare_by_identity #: Hash[State::Action::Goto, Bitmap::bitmap]
      nterm_transitions.each do |goto|
        bools = goto.from_state.kernels.map.with_index {|kernel, i| i if kernel.next_sym == goto.next_sym && kernel.symbols_after_transition.all?(&:nullable) }.compact
        bitmaps[goto] = Bitmap.from_array(bools)
      end
      bitmaps
    end

    # Definition 3.20 (always_follows, one closure)
    #
    # @rbs () -> Hash[State::Action::Goto, Bitmap::bitmap]
    def compute_always_follows
      ensure_look_ahead_relations
      set = nterm_transitions
      relation = compute_goto_successor_or_internal_relation
      # Before splitting, the outgoing terminals of each destination are its direct read set.
      Digraph.new(set, relation, @direct_read_sets).compute.each do |goto, always_follows_bitmap|
        goto.from_state.always_follows[goto] = always_follows_bitmap
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[State::Action::Goto]]
    def compute_goto_successor_or_internal_relation
      relations = {}.compare_by_identity

      states_in_creation_order.each do |state|
        state.nterm_transitions.each do |goto|
          relations[goto] = state.successor_dependencies(goto) + state.internal_dependencies(goto)
        end
      end

      relations
    end

    # Definition 3.24 (goto_follows, via always_follows)
    #
    # @rbs (Hash[State::Action::Goto, Bitmap::bitmap] always_follows) -> void
    def compute_goto_follows(always_follows)
      set = nterm_transitions
      relation = compute_goto_internal_or_predecessor_dependencies
      Digraph.new(set, relation, always_follows).compute.each do |goto, goto_follows_bitmap|
        goto.from_state.goto_follows[goto] = goto_follows_bitmap
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[State::Action::Goto]]
    def compute_goto_internal_or_predecessor_dependencies
      relations = {}.compare_by_identity
      # Scope origins to this construction, before state splitting changes predecessors.
      cache = {} #: State::item_origins_cache

      states_in_creation_order.each do |state|
        state.nterm_transitions.each do |goto|
          relations[goto] = state.internal_dependencies(goto) + state.predecessor_dependencies(goto, cache)
        end
      end

      relations
    end

    # @rbs () -> void
    def split_states
      states_in_creation_order.each do |state|
        state.transitions.each do |transition|
          compute_state(state, transition, transition.to_state)
        end
      end
      @nterm_transitions = nil
    end

    # @rbs () -> void
    def compute_inadequacy_annotations
      states = states_in_creation_order
      states.each do |state|
        state.annotate_manifestation
      end

      queue = states.reject {|state| state.annotation_list.empty? }
      queued = Set.new(queue.map(&:id))
      propagated = {} #: Hash[State::InadequacyAnnotation, Hash[State::InadequacyAnnotation::action, Bitmap::bitmap?]]
      # Scope insertion indexes to this pass, while contribution matrices are fixed.
      indexes = {} #: State::annotation_indexes

      while (curr = queue.shift) do
        queued.delete(curr.id)
        annotations = curr.annotation_list.select do |annotation|
          matrix = annotation.contribution_matrix
          next false if propagated[annotation] == matrix

          # Snapshot before propagation so changes made through cycles are retried.
          propagated[annotation] = matrix.dup
          true
        end
        curr.predecessors.each do |pred|
          changed = curr.annotate_predecessor(pred, annotations, indexes)
          queue << pred if changed && queued.add?(pred.id)
        end
      end
    end

    # @rbs (State state, State::lookahead_set filtered_lookaheads) -> void
    def merge_lookaheads(state, filtered_lookaheads)
      return if state.kernels.all? {|item| (filtered_lookaheads[item] & ~state.item_lookahead_set[item]) == 0 }

      state.item_lookahead_set = state.item_lookahead_set.merge(filtered_lookaheads) {|_, v1, v2| v1 | v2 }
      state.transitions.each do |transition|
        # The main splitting loop will initialize the remaining successors.
        break unless transition.to_state.lookaheads_recomputed
        compute_state(state, transition, transition.to_state)
      end
    end

    # @rbs (State state, State::Action::Shift | State::Action::Goto transition, State next_state) -> void
    def compute_state(state, transition, next_state)
      if next_state.lalr_isocore.annotation_list.empty?
        unless next_state.lookaheads_recomputed
          next_state.lookaheads_recomputed = true
          sets = {} #: State::lookahead_set
          sets.compare_by_identity
          next_state.kernels.each {|kernel| sets[kernel] = 0 }
          next_state.item_lookahead_set = sets
        end
        return
      end

      propagating_lookaheads = state.propagate_lookaheads(next_state)
      # @type var incoming_contributions: State::dominant_contributions
      incoming_contributions = {}
      s = next_state.ielr_isocores.find {|st| st.is_compatible?(propagating_lookaheads, incoming_contributions) }

      if s.nil?
        s = next_state.lalr_isocore
        if s.core?
          new_state = s.core_copy(@states.count)
        else
          new_state = State.new(@states.count, s.accessing_symbol, s.kernels)
          new_state.closure = s.closure
          new_state.compute_transitions_and_reduces
          s.transitions.each do |transition|
            new_state.set_items_to_state(transition.to_items, transition.to_state)
          end
        end
        @states << new_state
        new_state.lalr_isocore = s
        s.ielr_isocores << new_state
        s.ielr_isocores.each do |st|
          st.ielr_isocores = s.ielr_isocores
        end
        new_state.lookaheads_recomputed = true
        new_state.item_lookahead_set = propagating_lookaheads
        state.update_transition(transition, new_state)
      elsif(!s.lookaheads_recomputed)
        s.lookaheads_recomputed = true
        s.item_lookahead_set = propagating_lookaheads
      else
        merge_lookaheads(s, propagating_lookaheads)
        state.update_transition(transition, s) if state.items_to_state[transition.to_items].id != s.id
      end
    end

    # @rbs (Logger logger) -> void
    def validate_conflicts_within_threshold!(logger)
      exit false unless conflicts_within_threshold?(logger)
    end

    # @rbs (Logger logger) -> bool
    def conflicts_within_threshold?(logger)
      return true unless @grammar.expect

      [sr_conflicts_within_threshold?(logger), rr_conflicts_within_threshold?(logger)].all?
    end

    # @rbs (Logger logger) -> bool
    def sr_conflicts_within_threshold?(logger)
      return true if @grammar.expect == sr_conflicts_count

      logger.error("shift/reduce conflicts: #{sr_conflicts_count} found, #{@grammar.expect} expected")
      false
    end

    # @rbs (Logger logger) -> bool
    def rr_conflicts_within_threshold?(logger, expected: 0)
      return true if expected == rr_conflicts_count

      logger.error("reduce/reduce conflicts: #{rr_conflicts_count} found, #{expected} expected")
      false
    end

    # @rbs () -> void
    def clear_look_ahead_sets
      @states.each do |state|
        state.reduces.each do |reduce|
          reduce.look_ahead = []
          reduce.look_ahead_sources = {}
        end
      end
      @direct_read_sets.clear
      @reads_relation.clear
      @read_sets.clear
      @includes_relation.clear
      @lookback_relation.clear
      @follow_sets.clear
      @la.clear

      @_direct_read_sets = nil
      @_read_sets = nil
      @_follow_sets = nil
      @_la = nil
      @look_ahead_relations_computed = false
      @lookaheads = nil
    end
  end
end
