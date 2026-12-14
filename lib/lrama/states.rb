# rbs_inline: enabled
# frozen_string_literal: true

require "forwardable"
require "set"
require_relative "lexer_context_classifier"
require_relative "tracer/duration"
require_relative "state/item"

module Lrama
  # States is passed to a template file
  #
  # "Efficient Computation of LALR(1) Look-Ahead Sets"
  #   https://dl.acm.org/doi/pdf/10.1145/69622.357187
  class States
    class StateLimitExceeded < StandardError; end

    # TODO: rbs-inline 0.11.0 doesn't support instance variables.
    #       Move these type declarations above instance variable definitions, once it's supported.
    #       see: https://github.com/soutaro/rbs-inline/pull/149
    #
    # @rbs!
    #   type state_id = Integer
    #   type rule_id = Integer
    #   type pslr_pair = [State, State::lookahead_set, State::lookahead_set]
    #
    #   include Grammar::_DelegatedMethods
    #
    #   @grammar: Grammar
    #   @tracer: Tracer
    #   @states: Array[State]
    #   @nterm_transitions: Array[State::Action::Goto]?
    #   @direct_read_sets: Hash[State::Action::Goto, Bitmap::bitmap]
    #   @reads_relation: Hash[State::Action::Goto, Array[State::Action::Goto]]
    #   @read_sets: Hash[State::Action::Goto, Bitmap::bitmap]
    #   @includes_relation: Hash[State::Action::Goto, Array[State::Action::Goto]]
    #   @lookback_relation: Hash[state_id, Hash[rule_id, Array[State::Action::Goto]]]
    #   @follow_sets: Hash[State::Action::Goto, Bitmap::bitmap]
    #   @la: Hash[state_id, Hash[rule_id, Bitmap::bitmap]]
    #   @bitmap_to_terms_cache: Hash[Bitmap::bitmap, Array[Grammar::Symbol]]
    #   @initial_items: Hash[Grammar::Rule, State::Item]
    #   @initial_items_by_id: Array[State::Item]
    #   @nterm_closure_bits: Array[Bitmap::bitmap]
    #   @max_states: Integer?
    #   @max_state_ratio: Float?
    #   @pslr_split_enabled: bool?
    #   @pslr_compatibility_checker: State::ScannerAccepts::CompatibilityChecker?
    #   @pslr_successors: Hash[pslr_pair, bool]

    extend Forwardable
    include Lrama::Tracer::Duration

    def_delegators "@grammar", :symbols, :terms, :nterms, :rules, :precedences,
      :accept_symbol, :eof_symbol, :undef_symbol, :find_symbol_by_s_value!, :ielr_defined?,
      :eliminate_unit_rules?, :pslr_defined?,
      :token_patterns, :lex_prec, :lex_tie, :pslr_max_states, :pslr_max_state_ratio

    attr_reader :states #: Array[State]
    attr_reader :reads_relation #: Hash[State::Action::Goto, Array[State::Action::Goto]]
    attr_reader :includes_relation #: Hash[State::Action::Goto, Array[State::Action::Goto]]
    attr_reader :lookback_relation #: Hash[state_id, Hash[rule_id, Array[State::Action::Goto]]]
    attr_reader :scanner_fsa #: ScannerFSA?
    attr_reader :length_precedences #: LengthPrecedences?
    attr_reader :scanner_accepts_table #: State::ScannerAccepts?
    attr_reader :pslr_inadequacies #: Array[State::PslrInadequacy]
    attr_reader :pslr_metrics #: Hash[Symbol, Integer | Float | nil]
    attr_reader :lexer_context_classifier #: LexerContextClassifier?
    attr_reader :lexical_tie_candidates #: Array[[String, String]]

    # @rbs (Grammar grammar, Tracer tracer) -> void
    def initialize(grammar, tracer)
      @grammar = grammar
      @tracer = tracer

      @states = []
      @pslr_successors = {}
      if pslr_defined?
        @max_states = pslr_max_states
        @max_state_ratio = pslr_max_state_ratio
      end

      # `DR(p, A) = {t ∈ T | p -(A)-> r -(t)-> }`
      #   where p is state, A is nterm, t is term.
      #
      # `@direct_read_sets` is a hash whose
      # key is goto,
      # value is bitmap of term.
      @direct_read_sets = {}

      # Reads relation on nonterminal transitions (pair of state and nterm)
      # `(p, A) reads (r, C) iff p -(A)-> r -(C)-> and C =>* ε`
      #   where p, r are state, A, C are nterm.
      #
      # `@reads_relation` is a hash whose
      # key is goto,
      # value is array of goto.
      @reads_relation = {}

      # `Read(p, A) =s DR(p, A) ∪ ∪{Read(r, C) | (p, A) reads (r, C)}`
      #
      # `@read_sets` is a hash whose
      # key is goto,
      # value is bitmap of term.
      @read_sets = {}

      # `(p, A) includes (p', B) iff B -> βAγ, γ =>* ε, p' -(β)-> p`
      #   where p, p' are state, A, B are nterm, β, γ is sequence of symbol.
      #
      # `@includes_relation` is a hash whose
      # key is goto,
      # value is array of goto.
      @includes_relation = {}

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
      @follow_sets = {}

      # `LA(q, A -> ω) = ∪{Follow(p, A) | (q, A -> ω) lookback (p, A)`
      #
      # `@la` is a two-stage hash whose
      # first key is state_id,
      # second key is rule_id,
      # value is bitmap of term.
      @la = {}
      @pslr_inadequacies = []
      @lexical_tie_candidates = []
      @pslr_metrics = {
        base_states_count: nil,
        total_states_count: nil,
        split_state_count: 0,
        growth_count: 0,
        growth_ratio: nil,
        token_pattern_count: 0,
        scanner_fsa_state_count: 0,
        inadequacies_count: 0
      }
      @bitmap_to_terms_cache = {}
    end

    # @rbs () -> void
    def compute
      report_duration(:compute_lr0_states) { compute_lr0_states }

      # Look Ahead Sets
      report_duration(:compute_look_ahead_sets) { compute_look_ahead_sets }

      # Conflicts
      report_duration(:compute_conflicts) { compute_conflicts(:lalr) }

      report_duration(:compute_default_reduction) { compute_default_reduction }
    end

    # @rbs () -> void
    def compute_ielr
      # Preparation
      report_duration(:clear_conflicts) { clear_conflicts }
      # Phase 1
      report_duration(:compute_predecessors) { compute_predecessors }
      report_duration(:compute_follow_kernel_items) { compute_follow_kernel_items }
      always_follows = report_duration(:compute_always_follows) { compute_always_follows }
      report_duration(:compute_goto_follows) { compute_goto_follows(always_follows) }
      # Phase 2
      report_duration(:compute_inadequacy_annotations) { compute_inadequacy_annotations }
      # Phase 3
      states_count_before_split = @states.count
      report_duration(:split_states) { split_states }
      # Phase 4
      if @states.count != states_count_before_split
        report_duration(:clear_look_ahead_sets) { clear_look_ahead_sets }
        report_duration(:compute_look_ahead_sets) { compute_look_ahead_sets }
      end
      # Phase 5
      report_duration(:compute_conflicts) { compute_conflicts(:ielr) }
      report_duration(:compute_default_reduction) { compute_default_reduction }
    end

    # Compute PSLR(1) states
    # Based on Section 3.4 of the PSLR dissertation
    # @rbs () -> void
    def compute_pslr
      capture_pslr_metrics_before_split
      # Preparation
      report_duration(:clear_conflicts) { clear_conflicts }
      # Phase 1
      report_duration(:compute_predecessors) { compute_predecessors }
      report_duration(:compute_follow_kernel_items) { compute_follow_kernel_items }
      always_follows = report_duration(:compute_always_follows) { compute_always_follows }
      report_duration(:compute_goto_follows) { compute_goto_follows(always_follows) }
      # Phase 2
      report_duration(:build_scanner_fsa) { build_scanner_fsa }
      report_duration(:build_length_precedences) { build_length_precedences }
      report_duration(:compute_inadequacy_annotations) { compute_inadequacy_annotations }
      # Phase 3a: PSLR split (Scanner FSA-based)
      @pslr_split_enabled = true
      report_duration(:split_states) { split_states }
      @pslr_successors.clear
      @pslr_split_enabled = false
      # Phase 3b: Lexer context classification + context-based split.
      # Lrama/Ruby extension, not part of the PSLR dissertation core.
      # No-op unless %lexer-context directives are present.
      if @grammar.lexer_contexts.any?
        report_duration(:split_states_by_context) { split_states_by_context }
      end
      if @states.size != @pslr_metrics[:base_states_count]
        @states.each(&:clear_predecessors)
        compute_predecessors
      end
      # Phase 4
      report_duration(:clear_look_ahead_sets) { clear_look_ahead_sets }
      report_duration(:compute_look_ahead_sets) { compute_look_ahead_sets }
      # Phase 5
      report_duration(:compute_conflicts) { compute_conflicts(:ielr) }
      report_duration(:compute_default_reduction) { compute_default_reduction }
      if @scanner_fsa
        transitions = reachable_parser_transitions
        report_duration(:build_scanner_accepts) { build_scanner_accepts(transitions.keys) }
        report_duration(:handle_pslr_inadequacies) { handle_pslr_inadequacies(transitions) }
      end
      finalize_pslr_metrics
    end

    # @rbs () -> Integer
    def states_count
      @states.count
    end

    # @rbs () -> Hash[State::Action::Goto, Array[Grammar::Symbol]]
    def direct_read_sets
      @_direct_read_sets ||= @direct_read_sets.transform_values do |v|
        bitmap_to_terms(v)
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[Grammar::Symbol]]
    def read_sets
      @_read_sets ||= @read_sets.transform_values do |v|
        bitmap_to_terms(v)
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[Grammar::Symbol]]
    def follow_sets
      @_follow_sets ||= @follow_sets.transform_values do |v|
        bitmap_to_terms(v)
      end
    end

    # @rbs () -> Hash[state_id, Hash[rule_id, Array[Grammar::Symbol]]]
    def la
      @_la ||= @la.transform_values do |second_hash|
        second_hash.transform_values do |v|
          bitmap_to_terms(v)
        end
      end
    end

    # @rbs () -> Integer
    def sr_conflicts_count
      @states.sum(&:sr_conflicts_count)
    end

    # @rbs () -> Integer
    def rr_conflicts_count
      @states.sum(&:rr_conflicts_count)
    end

    # @rbs (Logger logger) -> void
    def validate!(logger)
      validate_conflicts_within_threshold!(logger)
      validate_pslr_scanner_conflicts!(logger)
      validate_pslr_inadequacies!(logger)
      validate_pslr_pure_coverage!(logger)
      validate_pslr_useless_lex_prec!(logger)
      validate_pslr_lexical_tie_candidates!(logger)
    end

    # Return the lexer context table as an array of context values,
    # one per parser state (indexed by state id).
    #
    # @rbs () -> Array[Integer]
    def lexer_context_table
      @states.map { |state| state.lexer_context || 0 }
    end

    # Check if lexer context classification has been performed.
    #
    # @rbs () -> bool
    def lexer_context_enabled?
      pslr_defined? && @lexer_context_classifier != nil
    end

    def compute_la_sources_for_conflicted_states
      reflexive = {}
      @states.each do |state|
        state.nterm_transitions.each do |goto|
          reflexive[goto] = [goto]
        end
      end

      # compute_read_sets
      read_sets = Digraph.new(nterm_transitions, @reads_relation, reflexive).compute
      # compute_follow_sets
      follow_sets = Digraph.new(nterm_transitions, @includes_relation, read_sets).compute

      @states.select(&:has_conflicts?).each do |state|
        lookback_relation_on_state = @lookback_relation[state.id]
        next unless lookback_relation_on_state
        rules.each do |rule|
          ary = lookback_relation_on_state[rule.id]
          next unless ary

          sources = {}

          ary.each do |goto|
            source = follow_sets[goto]

            next unless source

            source.each do |goto2|
              tokens = direct_read_sets[goto2]
              tokens.each do |token|
                sources[token] ||= []
                sources[token] |= [goto2]
              end
            end
          end

          state.set_look_ahead_sources(rule, sources)
        end
      end
    end

    # Public accessor for reporting: acc(sp) with tie expansion and
    # layout injection, as used by the scanner_accepts construction.
    # @rbs (State state) -> Set[String]
    def pslr_acceptable_tokens(state)
      acceptable_tokens_for_pslr(state)
    end

    private

    # @rbs (Grammar::Symbol accessing_symbol, Array[State::Item] kernels, Hash[Array[State::Item], State] states_created) -> [State, bool]
    def create_state(accessing_symbol, kernels, states_created)
      # A item can appear in some states,
      # so need to use `kernels` (not `kernels.first`) as a key.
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
      if (existing = states_created[kernels])
        return [existing, false]
      end

      check_state_limit! if @max_states
      state = State.new(@states.count, accessing_symbol, kernels)
      @states << state
      states_created[kernels] = state

      return [state, true]
    end

    # @rbs (State state) -> void
    def setup_state(state)
      # closure: union of the precomputed closures of the nterms after the dot,
      # minus kernel items at position 0. Bit order == rule id order.
      closure_bits = nterm_closure_bits
      bits = 0
      kernel0 = 0
      state.kernels.each do |item|
        kernel0 |= 1 << item.rule_id if item.position == 0
        sym = item.next_sym
        bits |= closure_bits[sym.number] if sym && sym.nterm?
      end
      bits &= ~kernel0

      closure = []
      unless bits == 0
        str = bits.to_s(2)
        len = str.length
        i = len
        while (i = str.rindex("1", i - 1))
          closure << @initial_items_by_id[len - 1 - i]
          break if i == 0
        end
      end

      state.closure = closure

      # Trace
      @tracer.trace_closure(state)

      # shift & reduce
      state.compute_transitions_and_reduces
    end

    # For each nterm A (by number), bitmap of rule ids in the LR(0) closure of
    # `X -> . A ...`: A's productive rules plus those of every nterm reachable
    # through the leftmost symbol.
    #
    # @rbs () -> Array[Bitmap::bitmap]
    def nterm_closure_bits
      @nterm_closure_bits ||= begin
        nterms = @grammar.nterms
        base = {}
        relation = {}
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

    # @rbs (Array[State] states, State state) -> void
    def enqueue_state(states, state)
      # Trace
      @tracer.trace_state_list_append(@states.count, state)

      states << state
    end

    # @rbs () -> void
    def compute_lr0_states
      @nterm_transitions = nil
      # State queue
      states = []
      states_created = {}
      @initial_items = {} #: Hash[Grammar::Rule, State::Item]
      @initial_items.compare_by_identity
      @initial_items_by_id = []
      @grammar.rules.each do |rule|
        item = State::Item.new(rule: rule, position: 0)
        @initial_items[rule] = item
        @initial_items_by_id[rule.id] = item
      end

      state, _ = create_state(symbols.first, [@initial_items[@grammar.rules.first]], states_created)
      enqueue_state(states, state)

      while (state = states.shift) do
        # Trace
        @tracer.trace_state(state)

        setup_state(state)

        # `State#transitions` can not be used here
        # because `items_to_state` of the `state` is not set yet.
        state._transitions.each do |next_sym, to_items|
          new_state, created = create_state(next_sym, to_items, states_created)
          state.set_items_to_state(to_items, new_state)
          state.set_lane_items(next_sym, new_state)
          enqueue_state(states, new_state) if created
        end
      end
    end

    # @rbs () -> Array[State::Action::Goto]
    def nterm_transitions
      @nterm_transitions ||= @states.flat_map(&:nterm_transitions)
    end

    # @rbs () -> void
    def compute_look_ahead_sets
      report_duration(:compute_direct_read_sets) { compute_direct_read_sets }
      report_duration(:compute_reads_relation) { compute_reads_relation }
      report_duration(:compute_read_sets) { compute_read_sets }
      report_duration(:compute_includes_and_lookback_relations) { compute_includes_and_lookback_relations }
      report_duration(:compute_follow_sets) { compute_follow_sets }
      report_duration(:compute_la) { compute_la }
    end

    # @rbs () -> void
    def compute_direct_read_sets
      # DR(p, A) depends only on the destination state, which many gotos share.
      by_to_state = {} #: Hash[Integer, Bitmap::bitmap]
      @states.each do |state|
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
      @states.each do |state|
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
      @states.each do |state|
        state.nterm_transitions.each do |goto|
          @grammar.find_productive_rules_by_symbol(goto.next_sym).each do |rule|
            includes = [] #: Array[State::Action::Goto]
            state2 = state
            rule.rhs.each do |sym|
              step = state2.transitions_by_symbol_number[sym.number]
              raise "Can not transit by #{sym} #{state2}" unless step

              # A nonnullable symbol prevents earlier steps from contributing includes edges.
              includes.clear unless sym.nullable
              includes << step if step.is_a?(State::Action::Goto)
              state2 = step.to_state
            end

            @lookback_relation[state2.id] ||= {}
            @lookback_relation[state2.id][rule.id] ||= []
            @lookback_relation[state2.id][rule.id] << goto

            includes.reverse_each do |key|
              @includes_relation[key] ||= []
              @includes_relation[key] << goto
            end
          end
        end
      end
    end

    # @rbs () -> void
    def compute_follow_sets
      @follow_sets = Digraph.new(nterm_transitions, @includes_relation, @read_sets).compute
    end

    # @rbs (State state) -> bool
    def pure_reduction?(state)
      state.reduces.size == 1 && state.term_transitions.empty?
    end

    # @rbs () -> void
    def compute_la
      rules_by_id = {}
      rules.each do |rule|
        rules_by_id[rule.id] = rule
      end

      @states.each do |state|
        needs_look_ahead = !pure_reduction?(state)
        if needs_look_ahead
          # Splitting can leave reductions without any lookback paths.
          state.reduces.each { |reduce| reduce.look_ahead = [] }
        end

        lookback_relation_on_state = @lookback_relation[state.id]
        next unless lookback_relation_on_state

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

          next unless needs_look_ahead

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
      compute_shift_reduce_conflicts(lr_type)
      compute_reduce_reduce_conflicts
    end

    # @rbs () -> void
    def compute_shift_reduce_conflicts(lr_type)
      states.each do |state|
        reduces = state.reduces_in_rule_order
        state.term_transitions.each do |shift|
          sym = shift.next_sym
          shift_prec = sym.precedence
          reduces.each do |reduce|
            break if shift.not_selected
            next unless reduce.look_ahead&.include?(sym)

            reduce_prec = reduce.rule.precedence
            which = State.resolve_shift_reduce(shift_prec, reduce_prec)
            unless which
              state.conflicts << State::ShiftReduceConflict.new(symbols: [sym], shift: shift, reduce: reduce)
              next
            end

            conflict = State::ResolvedConflict.new(
              state: state, symbol: sym, reduce: reduce, which: which,
              resolved_by_precedence: which != :error && shift_prec == reduce_prec
            )
            state.resolved_conflicts << conflict
            shift.not_selected = true if which != :shift
            reduce.add_not_selected_symbol(sym) if which != :reduce
            mark_precedences_used(lr_type, shift_prec, reduce_prec, conflict)
          end
        end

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
        state.reduces.combination(2) do |reduce1, reduce2|
          next if reduce1.look_ahead.nil? || reduce2.look_ahead.nil?

          intersection = reduce1.selected_look_ahead & reduce2.selected_look_ahead

          unless intersection.empty?
            state.conflicts << State::ReduceReduceConflict.new(symbols: intersection, reduce1: reduce1, reduce2: reduce2)
          end
        end
      end
    end

    # @rbs () -> void
    def compute_default_reduction
      generated = pslr_defined? && @grammar.pslr_lexer_generated?
      states.each do |state|
        next if state.reduces.empty?
        # Only a pure LR(0) reduction can skip scanning in every context of the same core.
        next if generated && !pure_reduction?(state) && state.selected_term_transitions.empty?
        # Do not set, if conflict exist
        next unless state.conflicts.empty?
        # Do not set, if shift with `error` exists.
        next if state.term_transitions.map {|shift| shift.next_sym }.include?(@grammar.error_symbol)

        state.default_reduction_rule = state.reduces.map do |r|
          [r.rule, r.rule.id, (r.look_ahead || []).count]
        end.min_by do |rule, rule_id, count|
          [-count, rule_id]
        end.first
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
      @states.each do |state|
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
      relations = {}

      @states.each do |state|
        state.nterm_transitions.each do |goto|
          relations[goto] = state.internal_dependencies(goto)
        end
      end

      relations
    end

    # @rbs () -> Hash[State::Action::Goto, Bitmap::bitmap]
    def compute_goto_bitmaps
      nterm_transitions.map {|goto|
        bools = goto.from_state.kernels.map.with_index {|kernel, i| i if kernel.next_sym == goto.next_sym && kernel.symbols_after_transition.all?(&:nullable) }.compact
        [goto, Bitmap.from_array(bools)]
      }.to_h
    end

    # Definition 3.20 (always_follows, one closure)
    #
    # @rbs () -> Hash[State::Action::Goto, Bitmap::bitmap]
    def compute_always_follows
      set = nterm_transitions
      relation = compute_goto_successor_or_internal_relation
      base_function = compute_transition_bitmaps
      Digraph.new(set, relation, base_function).compute.each do |goto, always_follows_bitmap|
        goto.from_state.always_follows[goto] = always_follows_bitmap
      end
    end

    # @rbs () -> Hash[State::Action::Goto, Array[State::Action::Goto]]
    def compute_goto_successor_or_internal_relation
      relations = {}

      @states.each do |state|
        state.nterm_transitions.each do |goto|
          relations[goto] = state.successor_dependencies(goto) + state.internal_dependencies(goto)
        end
      end

      relations
    end

    # @rbs () -> Hash[State::Action::Goto, Bitmap::bitmap]
    def compute_transition_bitmaps
      nterm_transitions.map {|goto|
        [goto, Bitmap.from_array(goto.to_state.term_transitions.map {|shift| shift.next_sym.number })]
      }.to_h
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
      relations = {}
      # Scope origins to this construction, before state splitting changes predecessors.
      cache = {} #: State::item_origins_cache

      @states.each do |state|
        state.nterm_transitions.each do |goto|
          relations[goto] = state.internal_dependencies(goto) + state.predecessor_dependencies(goto, cache)
        end
      end

      relations
    end

    # @rbs () -> void
    def split_states
      @states.each do |state|
        state.transitions.each do |transition|
          compute_state(state, transition, transition.to_state)
        end
      end
      @nterm_transitions = nil
    end

    # Traverse pairs of parser state and lexer context. Reusing each pair also
    # closes cycles through symbols without a declared context.
    # @rbs () -> void
    def split_states_by_context
      original_count = @states.size
      classifier = LexerContextClassifier.new(@grammar.lexer_contexts, @grammar.parameterized_expansion_args)
      @lexer_context_classifier = classifier
      start = @states.first
      start.lexer_context = classifier.infer_item_context(start.kernels.first)
      variants = { start => { start.lexer_context => start } }
      originals = {} #: Hash[State, State]
      pending = [start]

      pending.each do |state|
        state.transitions.each do |transition|
          target = transition.to_state
          original = originals.fetch(target, target)
          context = classifier.classify_symbol_context(transition.next_sym)
          context = state.lexer_context if context.zero?
          by_context = (variants[original] ||= {})
          successor = by_context[context]
          unless successor
            successor = by_context.empty? ? original : copy_split_state(original)
            originals[successor] = original
            successor.lexer_context = context
            by_context[context] = successor
            pending << successor
          end
          state.update_transition(transition, successor) unless target.equal?(successor)
        end
      end
      recompute_context_lookaheads if @states.size != original_count
    end

    # Each context inherits only the lookaheads that reach it on the final graph.
    # @rbs () -> void
    def recompute_context_lookaheads
      @states.each do |state|
        state.item_lookahead_set = state.item_lookahead_set.transform_values { 0 }
      end
      pending = @states.dup
      queued = pending.to_set
      while (state = pending.shift)
        queued.delete(state)
        state.transitions.each do |transition|
          target = transition.to_state
          incoming = state.propagate_lookaheads(target, filter: false)
          merged = target.item_lookahead_set.merge(incoming) { |_, a, b| a | b }
          next if merged == target.item_lookahead_set

          target.item_lookahead_set = merged
          pending << target if queued.add?(target)
        end
      end
    end

    # @rbs (State original, ?State::lookahead_set lookaheads) -> State
    def copy_split_state(original, lookaheads = original.item_lookahead_set.dup)
      check_state_limit! if @max_states || @max_state_ratio
      base = original.lalr_isocore
      state = State.new(@states.size, base.accessing_symbol, base.kernels)
      state.closure = base.closure
      state.compute_transitions_and_reduces
      original.transitions.each do |transition|
        state.set_items_to_state(transition.to_items, transition.to_state)
      end
      @states << state
      state.lalr_isocore = base
      state.ielr_isocores = base.ielr_isocores
      base.ielr_isocores << state
      state.lookaheads_recomputed = true
      state.item_lookahead_set = lookaheads
      state
    end

    # @rbs () -> void
    def capture_pslr_metrics_before_split
      @pslr_metrics = {
        base_states_count: @states.count,
        total_states_count: @states.count,
        split_state_count: 0,
        growth_count: 0,
        growth_ratio: 1.0,
        token_pattern_count: token_patterns.size,
        scanner_fsa_state_count: 0,
        inadequacies_count: 0
      }
    end

    # @rbs () -> void
    def compute_inadequacy_annotations
      @states.each do |state|
        state.annotate_manifestation
      end

      queue = @states.reject {|state| state.annotation_list.empty? }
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
      if !@pslr_split_enabled && next_state.lalr_isocore.annotation_list.empty?
        unless next_state.lookaheads_recomputed
          next_state.lookaheads_recomputed = true
          sets = {} #: State::lookahead_set
          sets.compare_by_identity
          next_state.kernels.each {|kernel| sets[kernel] = 0 }
          next_state.item_lookahead_set = sets
        end
        return
      end

      filtered = state.propagate_lookaheads(next_state)
      lookaheads = @pslr_split_enabled ? state.propagate_lookaheads(next_state, filter: false) : filtered
      # @type var incoming_contributions: State::dominant_contributions
      incoming_contributions = {}
      isocore = next_state.ielr_isocores.find do |candidate|
        if @pslr_split_enabled
          compatible_split_state?(candidate, filtered, lookaheads)
        else
          candidate.is_compatible?(filtered, incoming_contributions)
        end
      end

      if isocore.nil?
        isocore = copy_split_state(next_state.lalr_isocore, lookaheads)
        state.update_transition(transition, isocore)
      elsif !isocore.lookaheads_recomputed
        isocore.lookaheads_recomputed = true
        isocore.item_lookahead_set = lookaheads
      else
        merge_lookaheads(isocore, lookaheads)
        state.update_transition(transition, isocore) unless state.items_to_state[transition.to_items].equal?(isocore)
      end
    end

    # @rbs (State state, State::lookahead_set filtered_lookaheads, ?State::lookahead_set pslr_lookaheads) -> bool
    def compatible_split_state?(state, filtered_lookaheads, pslr_lookaheads = nil)
      pslr_lookaheads ||= filtered_lookaheads

      if @pslr_split_enabled && @grammar.pslr_canonical_tables?
        return false unless canonical_lookaheads_match?(state, pslr_lookaheads)
      else
        return false unless state.is_compatible?(filtered_lookaheads)
      end
      return true unless @pslr_split_enabled && @scanner_fsa
      return true unless state.lookaheads_recomputed

      pslr_compatible_successors?(state, state.item_lookahead_set, pslr_lookaheads)
    end

    # Shared shift prefixes must preserve scanner decisions made after those shifts.
    # @rbs (State state, State::lookahead_set left, State::lookahead_set right) -> bool
    def pslr_compatible_successors?(state, left, right)
      return true if left == right

      root = [state.lalr_isocore, left, right] #: pslr_pair
      pending = [root]
      parents = { root => nil } #: Hash[pslr_pair, pslr_pair?]

      while (pair = pending.pop)
        compatible = @pslr_successors[pair]
        next if compatible

        current, left, right = pair
        if compatible.nil?
          left_acc = acceptable_tokens_for_pslr(current, left)
          right_acc = acceptable_tokens_for_pslr(current, right)
          compatible = pslr_compatible_accept_sets?(left_acc, right_acc)
        end
        unless compatible
          # Only the path to this conflict is known to be incompatible.
          cursor = pair #: pslr_pair?
          while cursor
            @pslr_successors[cursor] = false
            cursor = parents[cursor]
          end
          return false
        end

        current.transitions.each do |transition|
          successor = transition.to_state.lalr_isocore
          a = current.propagate_lookaheads(successor, left, filter: false)
          b = current.propagate_lookaheads(successor, right, filter: false)
          next if a == b

          child = [successor, a, b] #: pslr_pair
          next if parents.key?(child)

          parents[child] = pair
          pending << child
        end
      end

      parents.each_key { |visited| @pslr_successors[visited] = true }
      true
    end

    # Canonical LR(1) compatibility for %define pslr.tables canonical-lr:
    # states merge only when their kernel lookahead sets are identical,
    # so unresolved-conflict reports are not merged across contexts.
    # @rbs (State state, State::lookahead_set filtered_lookaheads) -> bool
    def canonical_lookaheads_match?(state, filtered_lookaheads)
      return true unless state.lookaheads_recomputed

      state.item_lookahead_set == filtered_lookaheads
    end

    # @rbs (State state, ?State::lookahead_set filtered_lookaheads) -> Array[[Integer, String?]]
    def pslr_state_signature(state, filtered_lookaheads = nil)
      return [] unless @scanner_fsa

      acc_sp = acceptable_tokens_for_pslr(state, filtered_lookaheads)
      table, conflicts = State::ScannerAccepts.compute_for_acceptable_tokens(
        @scanner_fsa,
        lex_prec,
        @length_precedences || LengthPrecedences.new(lex_prec),
        acc_sp
      )

      signature = @scanner_fsa.states.each_with_object([]) do |fsa_state, result|
        next unless fsa_state.accepting?

        result << [fsa_state.id, table[fsa_state.id]&.name]
      end

      conflicts.each do |conflict|
        signature << [
          :unresolved,
          conflict.scanner_state_id,
          conflict.shorter_tokens,
          conflict.selected_shorter_token,
          conflict.current_tokens
        ]
      end

      signature
    end

    # PSLR compatibility based on complete pseudo-scanner conflict profiles.
    # @rbs (Set[String] left_acc, Set[String] right_acc) -> bool
    def pslr_compatible_accept_sets?(left_acc, right_acc)
      return true unless @scanner_fsa

      @pslr_compatibility_checker ||= State::ScannerAccepts::CompatibilityChecker.new(
        @scanner_fsa,
        lex_prec,
        @length_precedences
      )
      @pslr_compatibility_checker.compatible?(left_acc, right_acc)
    end

    # @rbs (State state, ?State::lookahead_set filtered_lookaheads, ?expand_ties: bool, ?include_layout: bool) -> Set[String]
    def acceptable_tokens_for_pslr(state, filtered_lookaheads = nil, expand_ties: true, include_layout: true)
      tokens = State::ScannerAccepts.acceptable_tokens(state, symbols, filtered_lookaheads)
      tokens = @grammar.expand_lexical_ties(tokens) if expand_ties
      tokens | layout_token_names_for_pslr(include_layout: include_layout)
    end

    # @rbs (?include_layout: bool) -> Set[String]
    def layout_token_names_for_pslr(include_layout: true)
      return Set.new unless include_layout

      @grammar.layout_token_names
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
    end

    # Build Scanner FSA from token patterns
    # @rbs () -> void
    def build_scanner_fsa
      @grammar.synthesize_implicit_literal_token_patterns!
      @grammar.finalize_lexical_declarations!
      return if token_patterns.empty?

      @scanner_fsa = ScannerFSA.new(token_patterns)
      @grammar.finalize_lexical_ties!(@scanner_fsa)
      @pslr_compatibility_checker = nil
    end

    # Build length precedences table
    # @rbs () -> void
    def build_length_precedences
      @length_precedences = LengthPrecedences.new(lex_prec)
    end

    # Build scanner_accepts table
    # @rbs (Array[State] parser_states) -> void
    def build_scanner_accepts(parser_states)
      return unless @scanner_fsa

      collect_lexical_tie_candidates(parser_states)

      @scanner_accepts_table = State::ScannerAccepts.new(
        parser_states,
        @scanner_fsa,
        lex_prec,
        @length_precedences,
        lex_tie,
        symbols: symbols, layout_token_names: @grammar.layout_token_names
      )
      @scanner_accepts_table.build
    end

    # Handle PSLR inadequacies
    # Detects and splits states where pseudo-scanner behavior differs
    # @rbs (Hash[State, Array[State::transition]] transitions) -> void
    def handle_pslr_inadequacies(transitions)
      @pslr_inadequacies = detect_pslr_inadequacies(transitions)
      return if @pslr_inadequacies.empty?

      @tracer.warn("Detected #{@pslr_inadequacies.size} unresolved PSLR inadequacies") if @tracer.respond_to?(:warn)
    end

    # @rbs () -> void
    def finalize_pslr_metrics
      return unless pslr_defined?

      base_states_count = @pslr_metrics[:base_states_count] || @states.count
      total_states_count = @states.count

      @pslr_metrics = {
        base_states_count: base_states_count,
        total_states_count: total_states_count,
        split_state_count: @states.count(&:split_state?),
        growth_count: total_states_count - base_states_count,
        growth_ratio: base_states_count.zero? ? nil : total_states_count.to_f / base_states_count,
        token_pattern_count: token_patterns.size,
        scanner_fsa_state_count: @scanner_fsa ? @scanner_fsa.states.size : 0,
        inadequacies_count: @pslr_inadequacies.size
      }
    end

    # Detect PSLR inadequacies in isocore groups
    # @rbs (Hash[State, Array[State::transition]] transitions) -> Array[State::PslrInadequacy]
    def detect_pslr_inadequacies(transitions)
      inadequacies = []

      transitions.each do |state, outgoing|
        outgoing.each do |transition|
          next_state = transition.to_state

          propagating_lookaheads = state.propagate_lookaheads(next_state.lalr_isocore, filter: false)
          expected_acc = acceptable_tokens_for_pslr(next_state, propagating_lookaheads)
          actual_acc = acceptable_tokens_for_pslr(next_state)

          next if pslr_compatible_accept_sets?(expected_acc, actual_acc)

          matching_state = next_state.ielr_isocores.find do |candidate|
            pslr_compatible_accept_sets?(acceptable_tokens_for_pslr(candidate), expected_acc)
          end

          inadequacies << State::PslrInadequacy.new(
            type: State::PslrInadequacy::PSLR_RELATIVE,
            state: next_state,
            conflicting_states: [matching_state, next_state].compact.uniq,
            details: {
              reason: "Transition reaches a state with an incompatible PSLR scanner profile",
              from_state_id: state.id,
              transition_symbol: transition.next_sym.name,
              expected_profile: pslr_state_signature(next_state, propagating_lookaheads),
              actual_profile: pslr_state_signature(next_state),
              matching_state_id: matching_state&.id
            }
          )
        end
      end

      inadequacies
    end

    # @rbs (Array[State] parser_states) -> void
    def collect_lexical_tie_candidates(parser_states)
      @lexical_tie_candidates = []
      return unless @scanner_fsa

      pairs = @scanner_fsa.pairwise_conflict_pairs
      return if pairs.empty?

      candidates = Set.new
      parser_states.each do |state|
        pre_tie_tokens = acceptable_tokens_for_pslr(state, nil, expand_ties: false, include_layout: false)
        pairs.each do |left, right|
          next unless pre_tie_tokens.include?(left) ^ pre_tie_tokens.include?(right)
          next if lex_tie.tied?(left, right)
          next if lex_tie.no_tie?(left, right)

          candidates << [left, right]
        end
      end

      @lexical_tie_candidates = candidates.to_a.sort
    end

    # @rbs () -> Hash[State, Array[State::transition]]
    def reachable_parser_transitions
      gotos = reducible_gotos
      stack = @states.take(1)
      reachable = {} #: Hash[State, Array[State::transition]]

      until stack.empty?
        state = stack.pop
        next if reachable.key?(state)

        transitions = state.selected_term_transitions + state.nterm_transitions.select { |goto| gotos.include?(goto) }
        reachable[state] = transitions
        transitions.each { |transition| stack << transition.to_state }
      end

      reachable.sort_by { |state, _| state.id }.to_h
    end

    # An unchecked lookahead can change in any reduction before the next shift.
    # @rbs () -> Hash[State, bool]
    def mutable_lookahead_states
      return {} if @grammar.parse_lac_full?
      return Hash.new(true) if @grammar.before_reduce || @grammar.after_reduce || !@grammar.error_tokens.empty?

      successors = {} #: Hash[State, Array[State]]
      mutable = {} #: Hash[State, bool]
      @states.each do |state|
        successors[state] = @lookback_relation.fetch(state.id, {}).values.flatten.map(&:to_state)
        mutable[state] = state.reduces.any? { |reduce| reduce.rule.token_code } ||
          state.term_transitions.any? { |shift| shift.next_sym.error_symbol? }
      end
      Digraph.new(@states, successors, mutable).compute
    end

    # A goto on A can run after the parser traverses an entire RHS of A
    # from that goto's source and selects the matching reduction at its end.
    # @rbs () -> Set[State::Action::Goto]
    def reducible_gotos
      pending = [] #: Array[[State::Action::Goto, Array[State::Action::Goto]]]
      mutable = mutable_lookahead_states
      all_terminals = (1 << terms.size) - 1
      @states.each do |state|
        lookbacks = @lookback_relation[state.id]
        next unless lookbacks

        selected_reduction_lookaheads(state).each do |rule, lookaheads|
          next if lookaheads.zero?
          # Unconditional defaults can run before fetching a token.
          check_follow = !mutable[state] && lookaheads != all_terminals
          lookbacks.fetch(rule.id, []).each do |goto|
            next if check_follow && (@follow_sets.fetch(goto) & lookaheads).zero?

            current = goto.from_state
            required = [] #: Array[State::Action::Goto]
            shifts_selected = rule.rhs.all? do |symbol|
              step = current.transitions_by_symbol_number.fetch(symbol.number)
              current = step.to_state
              required << step if step.is_a?(State::Action::Goto)
              !(step.is_a?(State::Action::Shift) && step.not_selected)
            end
            pending << [goto, required] if shifts_selected
          end
        end
      end

      viable = Set.new #: Set[State::Action::Goto]
      waiting = {} #: Hash[State::Action::Goto, Array[[State::Action::Goto, Array[State::Action::Goto]]]]
      until pending.empty?
        goto, required = pending.pop
        next if viable.include?(goto)

        required.pop while !required.empty? && viable.include?(required.last)
        if (dependency = required.last)
          (waiting[dependency] ||= []) << [goto, required]
        else
          viable << goto
          pending.concat(waiting.delete(goto) || [])
        end
      end
      viable
    end

    # A selected shift or explicit error takes priority over reductions.
    # Among competing reductions the parse table selects the earliest rule.
    # @rbs (State state) -> Hash[Grammar::Rule, Bitmap::bitmap]
    def selected_reduction_lookaheads(state)
      selected = {} #: Hash[Grammar::Rule, Bitmap::bitmap]
      used = Bitmap.from_array(state.selected_term_transitions.map { |shift| shift.next_sym.number })
      used |= Bitmap.from_array(state.pslr_error_tokens.map(&:number))
      state.reduces_in_rule_order.each do |reduce|
        lookaheads = Bitmap.from_array(reduce.selected_look_ahead.map(&:number))
        selected[reduce.rule] = lookaheads & ~used
        used |= lookaheads
      end
      if (default = state.default_reduction_rule)
        selected[default] |= ((1 << terms.size) - 1) & ~used
      end
      selected
    end

    # @rbs (Logger logger) -> void
    def validate_pslr_inadequacies!(logger)
      return unless pslr_defined?
      return if @pslr_inadequacies.empty?

      @pslr_inadequacies.each do |inadequacy|
        logger.error(inadequacy.to_s)
      end

      exit false
    end

    # @rbs (Logger logger) -> void
    def validate_pslr_scanner_conflicts!(logger)
      return unless pslr_defined?
      return unless @scanner_accepts_table
      return unless @scanner_accepts_table.unresolved_conflicts?

      @scanner_accepts_table.conflicts.each do |conflict|
        logger.error(pslr_scanner_conflict_message(conflict))
      end

      exit false
    end

    # @rbs (Logger logger) -> void
    def validate_pslr_pure_coverage!(logger)
      return unless pslr_defined?
      return unless @grammar.pslr_lexer_generated?

      uncovered = @grammar.uncovered_pslr_terminals
      return if uncovered.empty?

      logger.error(
        "api.pslr.lexer generated requires a %token-pattern for every input terminal; " \
        "missing: #{uncovered.join(', ')}"
      )
      exit false
    end

    # @rbs (State::ScannerAccepts::Conflict conflict) -> String
    def pslr_scanner_conflict_message(conflict)
      state = conflict.parser_state_id || "unknown"
      shorter = conflict.shorter_tokens.empty? ? "(none)" : conflict.shorter_tokens.join(", ")
      selected = conflict.selected_shorter_token || "(none)"
      current = conflict.current_tokens.empty? ? "(none)" : conflict.current_tokens.join(", ")
      witness = conflict.witness ? " witness input: #{conflict.witness.inspect};" : ""

      "unresolved PSLR scanner conflict in state #{state}, scanner state #{conflict.scanner_state_id}:#{witness} " \
        "shorter matches: #{shorter}; selected shorter token: #{selected}; " \
        "current matches: #{current}; add an explicit %lex-prec rule or adjust lexical ties"
    end

    # @rbs () -> void
    def check_state_limit!
      count = @states.size + 1
      base = @pslr_metrics[:base_states_count]
      if @max_states && count > @max_states
        raise StateLimitExceeded, "PSLR state growth exceeded pslr.max-states=#{@max_states} (next state count=#{count})"
      end
      if @max_state_ratio && base && count.to_f / base > @max_state_ratio
        raise StateLimitExceeded, "PSLR state growth exceeded pslr.max-state-ratio=#{@max_state_ratio} (next state count=#{count}, base=#{base})"
      end
    end

    # Report %lex-prec rules that were never used in scanner conflict resolution.
    # @rbs (Logger logger) -> void
    def validate_pslr_useless_lex_prec!(logger)
      return unless pslr_defined?
      return unless @scanner_accepts_table

      useless = lex_prec.useless_rules
      return if useless.empty?

      useless.each do |rule|
        operator_label = LengthPrecedences.operator_label(rule.operator)
        logger.warn(
          "useless %lex-prec rule at line #{rule.lineno}: " \
          "#{rule.left_name} #{operator_label} #{rule.right_name} " \
          "does not resolve any PSLR scanner conflict"
        )
      end
    end

    # Report lexical tie candidates that are not covered by %lex-tie or %lex-no-tie.
    # @rbs (Logger logger) -> void
    def validate_pslr_lexical_tie_candidates!(logger)
      return unless pslr_defined?
      return if @lexical_tie_candidates.empty?

      @lexical_tie_candidates.each do |left, right|
        logger.warn(
          "PSLR lexical tie candidate: #{left} and #{right} have scanner conflicts " \
          "but are not always accepted together. " \
          "Add %lex-tie #{left} #{right} or %lex-no-tie #{left} #{right}."
        )
      end
    end
  end
end
