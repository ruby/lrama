# rbs_inline: enabled
# frozen_string_literal: true

require "set"
require_relative "state/action"
require_relative "state/item"
require_relative "state/reduce_reduce_conflict"
require_relative "state/resolved_conflict"
require_relative "state/shared_closure"
require_relative "state/shift_reduce_conflict"

module Lrama
  class State
    # Full annotations are only needed when inspecting IELR states.
    autoload :InadequacyAnnotation, File.expand_path("state/inadequacy_annotation", File.dirname(__FILE__))

    # TODO: rbs-inline 0.11.0 doesn't support instance variables.
    #       Move these type declarations above instance variable definitions, once it's supported.
    #       see: https://github.com/soutaro/rbs-inline/pull/149
    #
    # @rbs!
    #   type conflict = State::ShiftReduceConflict | State::ReduceReduceConflict
    #   type transition = Action::Shift | Action::Goto
    #   type item_groups = [Hash[Grammar::Symbol, Array[Item]], Array[Item]]
    #   type lookahead_set = Hash[Item, Bitmap::bitmap]
    #   type dominant_contributions = Hash[InadequacyAnnotation, Array[InadequacyAnnotation::action]?]
    #   type item_pair = [State, Item]
    #   type item_lookahead_dependencies = Hash[Integer, Array[[State, Item, Array[item_pair]]]]
    #   type item_origins_cache = Hash[item_pair, Array[item_pair]]
    #   type annotation_key = [Integer, Grammar::Symbol, Array[InadequacyAnnotation::action], Hash[InadequacyAnnotation::action, Bitmap::bitmap?]]
    #   type annotation_indexes = Hash[Integer, Set[annotation_key]]
    #
    #   @id: Integer
    #   @accessing_symbol: Grammar::Symbol
    #   @kernels: Array[Item]
    #   @items: Array[Item]
    #   @items_to_state: Hash[Array[Item], State]
    #   @conflicts: Array[conflict]
    #   @resolved_conflicts: Array[ResolvedConflict]
    #   @default_reduction_rule: Grammar::Rule?
    #   @closure: Array[Item]
    #   @nterm_transitions: Array[Action::Goto]
    #   @term_transitions: Array[Action::Shift]
    #   @transitions: Array[transition]
    #   @transitions_by_symbol_number: Hash[Integer, transition]
    #   @internal_dependencies: Hash[Action::Goto, Array[Action::Goto]]
    #   @successor_dependencies: Hash[Action::Goto, Array[Action::Goto]]
    #   @dominant_contributions: dominant_contributions?
    #   @predecessor_set: Hash[State, bool]?
    #   @item_index: Hash[[Grammar::Symbol, Integer?, Integer], Array[Item]]?
    #   @internal_dependency_symbols: Hash[Grammar::Symbol, Hash[Grammar::Symbol, bool]]?
    #   @kernel_indices: Hash[Item, Integer]?

    EMPTY = [].freeze #: Array[untyped]

    attr_accessor :id #: Integer
    attr_reader :accessing_symbol #: Grammar::Symbol
    attr_reader :kernels #: Array[Item]
    attr_reader :default_reduction_rule #: Grammar::Rule?

    attr_writer :_transitions #: Array[[Grammar::Symbol, Array[Item]]]
    attr_accessor :reduces #: Array[Action::Reduce]
    attr_writer :ielr_isocores #: Array[State]
    attr_accessor :lalr_isocore #: State
    attr_writer :lookaheads_recomputed #: bool
    attr_writer :follow_kernel_items #: Hash[Action::Goto, Hash[Item, bool]]
    attr_writer :always_follows #: Hash[Action::Goto, Bitmap::bitmap]
    attr_writer :goto_follows #: Hash[Action::Goto, Bitmap::bitmap]

    # The transitions of a state which States creates are kept in a compact
    # form ("core"): the transitions coming only from closure items are shared
    # with all states of the same closure (SharedClosure), and the state stores
    # only its own transitions, which replace the shared ones by the same
    # symbols. They are the transitions which kernel items take part in, and
    # the ones which IELR redirected.
    # Transition objects and the other views are built from it on demand.
    attr_reader :shared_closure #: SharedClosure?
    attr_reader :own_syms #: Array[Integer]
    attr_reader :own_to_items #: Array[Array[Item]]
    attr_reader :own_dests #: Array[State]
    # Bitmap of the terms whose shift is disabled by the conflict resolution.
    attr_accessor :not_selected_shifts #: Bitmap::bitmap
    attr_writer :term_bits #: Bitmap::bitmap

    # @rbs (Integer id, Grammar::Symbol accessing_symbol, Array[Item] kernels) -> void
    def initialize(id, accessing_symbol, kernels)
      @id = id
      @accessing_symbol = accessing_symbol
      @kernels = kernels.freeze
      @items = @kernels
      # Manage relationships between items to state
      # to resolve next state
      @items_to_state = {}
      @default_reduction_rule = nil
      @lalr_isocore = self
      @lookaheads_recomputed = false
      @not_selected_shifts = 0
      @core = false
    end

    # @rbs (SharedClosure? shared_closure, Array[Integer] own_syms, Array[Array[Item]] own_to_items, Array[State] own_dests, Array[Action::Reduce] reduces) -> void
    def setup_core(shared_closure, own_syms, own_to_items, own_dests, reduces)
      @core = true
      @shared_closure = shared_closure
      @own_syms = own_syms.freeze
      @own_to_items = own_to_items.freeze
      @own_dests = own_dests.freeze
      @reduces = reduces
      @items = nil
      @items_to_state = nil
    end

    # @rbs () -> bool
    def core?
      @core
    end

    # A state with the same core as this state (an IELR isocore).
    #
    # @rbs (Integer id) -> State
    def core_copy(id)
      state = State.new(id, @accessing_symbol, @kernels)
      reduces = @reduces.map { |reduce| Action::Reduce.new(reduce.item) }.freeze
      state.setup_core(@shared_closure, @own_syms, @own_to_items, @own_dests, reduces)
      state
    end

    # @rbs () -> Array[conflict]
    def conflicts
      @conflicts ||= []
    end

    # @rbs () -> Array[ResolvedConflict]
    def resolved_conflicts
      @resolved_conflicts ||= []
    end

    # @rbs () -> bool
    def resolved_conflicts?
      !(@resolved_conflicts.nil? || @resolved_conflicts.empty?)
    end

    # @rbs () -> Array[Item]
    def closure
      @closure || (@core ? (@closure = @shared_closure ? @shared_closure.items : EMPTY) : nil)
    end

    # @rbs () -> Array[Item]
    def items
      @items ||= @kernels + closure
    end

    # Compute the full IELR tables on first access.
    attr_writer :ielr_tables #: States?

    # @rbs () -> Array[InadequacyAnnotation]
    def annotation_list
      @ielr_tables&.resolve_ielr_tables
      @annotation_list ||= []
    end

    # @rbs () -> Array[State]
    def predecessors
      @ielr_tables&.resolve_ielr_tables
      @predecessors ||= []
    end

    # @rbs () -> bool
    def lookaheads_recomputed
      @ielr_tables&.resolve_ielr_tables
      @lookaheads_recomputed
    end

    # @rbs () -> Hash[Array[Item], State]
    def items_to_state
      @items_to_state ||= begin
        h = {} #: Hash[Array[Item], State]
        items, dests = core_transitions
        i = -1
        items.each { |to_items| h[to_items] = dests[i += 1] }
        h
      end
    end

    # @rbs () -> Array[[Grammar::Symbol, Array[Item]]]
    def _transitions
      @_transitions ||= begin
        items, dests = core_transitions
        i = -1
        items.map { |to_items| [dests[i += 1].accessing_symbol, to_items] }.freeze
      end
    end

    # @rbs () -> Array[State]
    def ielr_isocores
      @ielr_isocores ||= [self]
    end

    # @rbs () -> Hash[Action::Goto, Hash[Item, bool]]
    def follow_kernel_items
      @ielr_tables&.resolve_ielr_tables
      @follow_kernel_items ||= {}.compare_by_identity
    end

    # @rbs () -> Hash[Action::Goto, Bitmap::bitmap]
    def always_follows
      @ielr_tables&.resolve_ielr_tables
      @always_follows ||= {}.compare_by_identity
    end

    # @rbs () -> Hash[Action::Goto, Bitmap::bitmap]
    def goto_follows
      @ielr_tables&.resolve_ielr_tables
      @goto_follows ||= {}.compare_by_identity
    end

    # Bitmap of the terms which the state shifts, including disabled ones.
    #
    # @rbs () -> Bitmap::bitmap
    def term_bits
      @term_bits ||=
        if @core
          bits = @shared_closure ? @shared_closure.term_bits : 0
          @own_dests.each do |dest|
            sym = dest.accessing_symbol
            bits |= 1 << sym.number if sym.term
          end
          bits
        else
          bits = 0
          term_transitions.each { |shift| bits |= 1 << shift.next_sym.number }
          bits
        end
    end

    # Yields the destinations of all transitions.
    #
    # @rbs () { (State) -> void } -> void
    def each_destination
      unless @core
        transitions.each { |transition| yield transition.to_state }
        return
      end

      own_syms = @own_syms
      if (sc = @shared_closure)
        c_dests = sc.dests
        if own_syms.empty?
          c_dests.each { |dest| yield dest }
        else
          c_syms = sc.syms
          i = 0
          size = c_syms.size
          while i < size
            yield c_dests[i] unless own_syms.include?(c_syms[i])
            i += 1
          end
        end
      end
      @own_dests.each { |dest| yield dest }
    end

    # Yields the destinations of the transitions except for disabled shifts.
    #
    # @rbs () { (State) -> void } -> void
    def each_selected_destination
      unless @core
        selected_transitions.each { |transition| yield transition.to_state }
        return
      end

      disabled = @not_selected_shifts
      own_syms = @own_syms
      if (sc = @shared_closure)
        c_dests = sc.dests
        if disabled == 0 && own_syms.empty?
          c_dests.each { |dest| yield dest }
        else
          c_syms = sc.syms
          i = 0
          size = c_syms.size
          while i < size
            n = c_syms[i]
            yield c_dests[i] unless disabled[n] == 1 || own_syms.include?(n)
            i += 1
          end
        end
      end
      i = 0
      size = own_syms.size
      while i < size
        yield @own_dests[i] unless disabled[own_syms[i]] == 1
        i += 1
      end
    end

    # Kernel items and destinations of all transitions in symbol number order.
    #
    # @rbs () -> [Array[Array[Item]], Array[State]]
    def core_transitions
      sc = @shared_closure
      return [@own_to_items, @own_dests] unless sc

      own_syms = @own_syms
      c_items = sc.to_items
      c_dests = sc.dests
      return [c_items, c_dests] if own_syms.empty?

      c_syms = sc.syms
      items = [] #: Array[Array[Item]]
      dests = [] #: Array[State]
      i = 0
      j = 0
      n = c_syms.size
      m = own_syms.size
      while j < m
        k = own_syms[j]
        while i < n && c_syms[i] < k
          items << c_items[i]
          dests << c_dests[i]
          i += 1
        end
        i += 1 if i < n && c_syms[i] == k
        items << @own_to_items[j]
        dests << @own_dests[j]
        j += 1
      end
      while i < n
        items << c_items[i]
        dests << c_dests[i]
        i += 1
      end
      [items, dests]
    end

    # Changes the destination of the transition by the symbol. `to_items` is
    # used when the transition was shared with the other states of the closure.
    #
    # @rbs (Integer sym_number, Array[Item] to_items, State next_state) -> void
    def core_redirect(sym_number, to_items, next_state)
      if (j = @own_syms.index(sym_number))
        @own_dests = @own_dests.dup
        @own_dests[j] = next_state
      else
        j = @own_syms.bsearch_index { |n| n > sym_number } || @own_syms.size
        @own_syms = @own_syms.dup.insert(j, sym_number)
        @own_to_items = @own_to_items.dup.insert(j, to_items)
        @own_dests = @own_dests.dup.insert(j, next_state)
      end
    end

    # @rbs (Array[Integer] own_syms, Array[Array[Item]] own_to_items, Array[State] own_dests) -> void
    def replace_core_transitions(own_syms, own_to_items, own_dests)
      @own_syms = own_syms.freeze
      @own_to_items = own_to_items.freeze
      @own_dests = own_dests.freeze
      @items_to_state = nil
      @_transitions = nil
      @transitions = nil
      @nterm_transitions = nil
      @term_transitions = nil
      @transitions_by_symbol_number = nil
      @lane_items = nil
    end

    # @rbs (State other) -> bool
    def ==(other)
      self.id == other.id
    end

    # @rbs (Array[Item] closure) -> void
    def closure=(closure)
      @closure = closure
      @items = @kernels + @closure
      @item_index = nil
      @internal_dependency_symbols = nil
      @internal_dependencies = nil
    end

    # @rbs () -> Array[Grammar::Symbol]
    def nonassoc_error_symbols
      resolved_conflicts.select { |conflict| conflict.which == :error }.map(&:symbol)
    end

    # @rbs () -> Array[Action::Reduce]
    def non_default_reduces
      reduces.reject do |reduce|
        reduce.rule == @default_reduction_rule
      end
    end

    # @rbs (Array[Item] items) -> item_groups
    def self.group_items(items)
      transitions = {}.compare_by_identity #: Hash[Grammar::Symbol, Array[Item]]
      completed = [] #: Array[Item]
      items.each do |item|
        if item.end_of_rule?
          completed << item
        else
          (transitions[item.next_sym] ||= []) << item.new_by_next_position
        end
      end
      [transitions, completed]
    end

    # @rbs (?item_groups? closure_groups) -> void
    def compute_transitions_and_reduces(closure_groups = nil)
      transitions, completed = State.group_items(closure_groups ? kernels : items)
      if closure_groups
        shifts, empty = closure_groups
        transitions.merge!(shifts) { |_, kernel_items, closure_items| kernel_items.concat(closure_items) }
        completed.concat(empty)
      end

      # Bison visits transitions in symbol number order.
      self._transitions = transitions.sort_by { |sym, _| sym.number }.freeze
      # Each reduction carries state-specific lookaheads.
      self.reduces = completed.map { |item| Action::Reduce.new(item) }.freeze
    end

    # Only IELR annotation propagation needs predecessor/successor pairs.
    # @rbs () -> Hash[State, Array[[Item, Item]]]
    def lane_items
      @ielr_tables&.resolve_ielr_tables
      @lane_items ||= begin
        lanes = {} #: Hash[State, Array[[Item, Item]]]
        unless items_to_state.empty?
          items.each do |item|
            next if item.end_of_rule?
            # Definition 3.32 follows lanes on the original LALR graph.
            destination = transitions_by_symbol_number.fetch(item.next_sym.number).to_state.lalr_isocore
            (lanes[destination] ||= []) << [item, item.new_by_next_position]
          end
        end
        lanes
      end
    end

    # @rbs (Array[Item] items, State next_state) -> void
    def set_items_to_state(items, next_state)
      items_to_state[items] = next_state
      core_redirect(next_state.accessing_symbol.number, items, next_state) if @core
    end

    # @rbs (Grammar::Rule rule, Array[Grammar::Symbol] look_ahead) -> void
    def set_look_ahead(rule, look_ahead)
      reduce = reduces.find do |r|
        r.rule.id == rule.id
      end

      reduce.look_ahead = look_ahead
    end

    # @rbs (Grammar::Rule rule, Hash[Grammar::Symbol, Array[Action::Goto]] sources) -> void
    def set_look_ahead_sources(rule, sources)
      reduce = reduces.find do |r|
        r.rule.id == rule.id
      end

      reduce.look_ahead_sources = sources
    end

    # @rbs () -> Array[Action::Goto]
    def nterm_transitions # steep:ignore
      @nterm_transitions ||= transitions.select {|transition| transition.is_a?(Action::Goto) }
    end

    # @rbs () -> Array[Action::Shift]
    def term_transitions # steep:ignore
      @term_transitions ||= transitions.select {|transition| transition.is_a?(Action::Shift) }
    end

    # @rbs () -> Array[transition]
    def transitions
      @transitions ||=
        if @core
          items, dests = core_transitions
          i = -1
          items.map do |to_items|
            dest = dests[i += 1]
            next_sym = dest.accessing_symbol
            if next_sym.term
              Action::Shift.new(self, next_sym, to_items, dest)
            else
              Action::Goto.new(self, next_sym, to_items, dest)
            end
          end
        else
          _transitions.map do |next_sym, to_items|
            if next_sym.term?
              Action::Shift.new(self, next_sym, to_items, items_to_state[to_items])
            else
              Action::Goto.new(self, next_sym, to_items, items_to_state[to_items])
            end
          end
        end
    end

    # @rbs () -> Hash[Integer, transition]
    def transitions_by_symbol_number
      @transitions_by_symbol_number ||= begin
        h = {}
        transitions.each do |transition|
          h[transition.next_sym.number] = transition
        end
        h
      end
    end

    # @rbs (transition transition, State next_state) -> void
    def update_transition(transition, next_state)
      items_to_state[transition.to_items] = next_state
      core_redirect(transition.next_sym.number, transition.to_items, next_state) if @core
      next_state.append_predecessor(self)
      update_transitions_caches(transition)
    end

    # @rbs () -> void
    def update_transitions_caches(transition)
      new_transition =
        if transition.next_sym.term?
          Action::Shift.new(self, transition.next_sym, transition.to_items, items_to_state[transition.to_items])
        else
          Action::Goto.new(self, transition.next_sym, transition.to_items, items_to_state[transition.to_items])
        end

      transitions.map! do |current_transition|
        next current_transition unless current_transition.next_sym == transition.next_sym

        follow_kernel_items[new_transition] = follow_kernel_items.delete(current_transition)
        always_follows[new_transition] = always_follows.delete(current_transition)
        new_transition
      end
      @nterm_transitions = nil
      @term_transitions = nil
      @transitions_by_symbol_number = nil
    end

    # @rbs () -> Array[transition]
    def selected_transitions
      transitions.reject { |transition| transition.is_a?(Action::Shift) && transition.not_selected }
    end

    # @rbs () -> Array[Action::Shift]
    def selected_term_transitions
      term_transitions.reject do |shift|
        shift.not_selected
      end
    end

    # Move to next state by sym
    #
    # @rbs (Grammar::Symbol sym) -> State
    def transition(sym)
      result = transitions_by_symbol_number[sym.number]&.to_state

      raise "Can not transit by #{sym} #{self}" if result.nil?

      result
    end

    # @rbs (Item item) -> Action::Reduce
    def find_reduce_by_item!(item)
      reduces.find do |r|
        r.item == item
      end || (raise "reduce is not found. #{item}")
    end

    # @rbs (Grammar::Rule default_reduction_rule) -> void
    def default_reduction_rule=(default_reduction_rule)
      @default_reduction_rule = default_reduction_rule

      reduces.each do |r|
        if r.rule == default_reduction_rule
          r.default_reduction = true
        end
      end
    end

    # @rbs () -> bool
    def has_conflicts?
      !(@conflicts.nil? || @conflicts.empty?)
    end

    # @rbs () -> Array[conflict]
    def sr_conflicts
      conflicts.select do |conflict|
        conflict.type == :shift_reduce
      end
    end

    # @rbs () -> Array[conflict]
    def rr_conflicts
      conflicts.select do |conflict|
        conflict.type == :reduce_reduce
      end
    end

    # @rbs () -> Integer
    def sr_conflicts_count
      return 0 unless has_conflicts?
      sr_conflicts.flat_map(&:symbols).uniq.count
    end

    # @rbs () -> Integer
    def rr_conflicts_count
      return 0 unless has_conflicts?
      # Pairs follow reduction order, so each reduction after the first counts once per token.
      rr_conflicts.flat_map do |conflict|
        # @type var conflict: ReduceReduceConflict
        conflict.symbols.map { |symbol| [symbol, conflict.reduce2] }
      end.uniq.count
    end

    # Clear information related to conflicts.
    # IELR computation re-calculates conflicts and default reduction of states
    # after LALR computation.
    # Call this method before IELR computation to avoid duplicated conflicts information
    # is stored.
    #
    # @rbs () -> void
    def clear_conflicts
      @conflicts = nil
      @resolved_conflicts = nil
      @default_reduction_rule = nil
      @not_selected_shifts = 0

      reduces.each(&:clear_conflicts)
    end

    # @rbs () -> bool
    def split_state?
      @lalr_isocore != self
    end

    # @rbs () -> Hash[Item, Integer]
    def kernel_indices
      @kernel_indices ||= begin
        indices = {} #: Hash[Item, Integer]
        indices.compare_by_identity
        kernels.each_with_index {|kernel, index| indices[kernel] = index }
        indices
      end
    end

    # Definition 3.40 (propagate_lookaheads)
    #
    # @rbs (State next_state, ?lookahead_set filters) -> lookahead_set
    def propagate_lookaheads(next_state, filters = next_state.lookahead_set_filters)
      sets = {} #: lookahead_set
      sets.compare_by_identity
      next_state.kernels.each {|next_kernel|
        filter = filters[next_kernel]
        if filter == 0
          sets[next_kernel] = 0
          next
        end

        lookahead_sets =
          if next_kernel.position > 1
            kernel = kernels.find {|k| k.predecessor_item_of?(next_kernel) }
            item_lookahead_set[kernel]
          else
            goto_follow_set(next_kernel.lhs)
          end

        sets[next_kernel] = lookahead_sets & filter
      }
      sets
    end

    # Definition 3.43 (is_compatible)
    #
    # @rbs (lookahead_set filtered_lookahead, ?dominant_contributions incoming_contributions) -> bool
    def is_compatible?(filtered_lookahead, incoming_contributions = {})
      return true if !lookaheads_recomputed || filtered_lookahead == item_lookahead_set

      # Annotations are fixed during state splitting.
      stored_contributions = (@dominant_contributions ||= {})
      @lalr_isocore.annotation_list.all? {|annotation|
        a = stored_contributions.fetch(annotation) {
          stored_contributions[annotation] = annotation.dominant_contribution(item_lookahead_set, kernels)
        }
        next true if a.nil?

        b = incoming_contributions.fetch(annotation) {
          incoming_contributions[annotation] = annotation.dominant_contribution(filtered_lookahead, kernels)
        }
        b.nil? || a == b
      }
    end

    # Definition 3.38 (lookahead_set_filters)
    #
    # @rbs () -> lookahead_set
    def lookahead_set_filters
      return @lalr_isocore.lookahead_set_filters if split_state?

      @lookahead_set_filters ||= begin
        # @type var filters: lookahead_set
        filters = {}
        filters.compare_by_identity
        kernels.each {|kernel| filters[kernel] = 0 }
        annotation_list.each do |annotation|
          token = Bitmap.from_integer(annotation.token.number)
          contributions = annotation.contribution_matrix.each_value.reduce(0) {|bits, cs| bits | (cs || 0) }
          Bitmap.to_array(contributions).each {|index| filters[kernels[index]] |= token }
        end
        filters
      end
    end

    # Definition 3.27 (inadequacy_lists)
    #
    # @rbs () -> Hash[Grammar::Symbol, Array[Action::Shift | Action::Reduce]]
    def inadequacy_list
      @ielr_tables&.resolve_ielr_tables
      @inadequacy_list || compute_inadequacy_list
    end

    # Definition 3.27 (inadequacy_lists). A redirected shift still contributed
    # to the conflict at its original LALR destination.
    #
    # @rbs (?Array[Action::Reduce]? lalr_reductions) -> Hash[Grammar::Symbol, Array[Action::Shift | Action::Reduce]]
    def compute_inadequacy_list(lalr_reductions = nil)
      inadequacy_list = {}

      term_transitions.each do |shift|
        dest = shift.to_state
        action =
          if lalr_reductions && dest.split_state?
            Action::Shift.new(self, shift.next_sym, shift.to_items, dest.lalr_isocore)
          else
            shift.dup
          end
        inadequacy_list[shift.next_sym] = [action]
      end
      (lalr_reductions || reduces).each do |reduce|
        next if reduce.look_ahead.nil?

        reduce.look_ahead.each do |token|
          inadequacy_list[token] ||= []
          inadequacy_list[token] << reduce.dup
        end
      end

      @inadequacy_list = inadequacy_list.select {|token, actions| actions.size > 1 }
    end

    # Definition 3.30 (annotate_manifestation)
    #
    # @rbs () -> void
    def annotate_manifestation
      inadequacy_list.each {|token, actions|
        contribution_matrix = {}
        actions.each {|action|
          if action.is_a?(Action::Shift)
            contribution_matrix[action] = nil
          elsif action.rule.empty_rule?
            lhs = lhs_contributions(action.rule.lhs, token)
            if lhs.empty?
              # The token always follows the goto, independently of the kernels' lookaheads.
              contribution_matrix[action] = nil
              next
            end
            contributions = 0
            kernels.each_with_index {|kernel, index| contributions |= (1 << index) if lhs[kernel] }
            contribution_matrix[action] = contributions
          else
            contributions = 0
            kernels.each_with_index {|kernel, index| contributions |= (1 << index) if kernel.rule == action.item.rule && kernel.end_of_rule? }
            contribution_matrix[action] = contributions
          end
        }
        annotation = InadequacyAnnotation.new(self, token, actions, contribution_matrix)
        annotation_list << annotation unless annotation.split_stable?
      }
    end

    # Definition 3.32 (annotate_predecessor)
    #
    # @rbs (State predecessor, ?Array[InadequacyAnnotation] annotations, ?annotation_indexes indexes) -> bool
    def annotate_predecessor(predecessor, annotations = annotation_list, indexes = {})
      # The same token can reach several actions through the same kernel.
      lhs = [] #: Array[Hash[Grammar::Symbol, Hash[Item, bool]]?]
      propagating_list = []
      annotations.each do |annotation|
        token = annotation.token
        propagates = false
        matrix = annotation.contribution_matrix.transform_values do |contributions|
          next unless contributions

          bits = predecessor_contributions(predecessor, contributions, token, lhs)
          propagates = true if bits && bits != 0
          bits
        end

        # Observation 3.33 (Simple Split-Stable Dominance)
        # Propagation stops when every action is either always or never possible.
        next unless propagates

        propagated = InadequacyAnnotation.new(annotation.state, token, annotation.actions, matrix)
        propagating_list << propagated unless propagated.split_stable?
      end
      predecessor.append_annotation_list(propagating_list, indexes)
    end

    # Definition 3.32 (annotate_predecessor). A token that always follows
    # a contributing first-position item makes this action unconditional.
    #
    # @rbs (State predecessor, Bitmap::bitmap contributions, Grammar::Symbol token, Array[Hash[Grammar::Symbol, Hash[Item, bool]]?] lhs) -> Bitmap::bitmap?
    def predecessor_contributions(predecessor, contributions, token, lhs)
      return 0 if contributions == 0
      return nil if Bitmap.any?(contributions) do |index|
        kernel = kernels[index]
        next false unless kernel.position == 1
        by_token = lhs[index] ||= {}
        (by_token[token] ||= predecessor.lhs_contributions(kernel.lhs, token)).empty?
      end

      bits = 0
      predecessor.lane_items[self].each do |pred_kernel, kernel|
        index = kernel_indices.fetch(kernel)
        next if contributions[index] == 0

        if kernel.position == 1
          # Enclosing rules can contribute through kernels outside this lane.
          (lhs[index] || raise).fetch(token).each do |item, contributes|
            bits |= 1 << predecessor.kernel_indices.fetch(item) if contributes
          end
        elsif (pred_index = predecessor.kernel_indices[pred_kernel])
          bits |= 1 << pred_index if predecessor.item_lookahead_set[pred_kernel][token.number] == 1
        end
      end
      bits
    end

    # @rbs (Array[InadequacyAnnotation] propagating_list, ?annotation_indexes indexes) -> bool
    def append_annotation_list(propagating_list, indexes = {})
      return false if propagating_list.empty?

      # Unioning distinct paths can hide differences in their dominant actions.
      keys = indexes[id] ||= Set.new(annotation_list.map do |annotation|
        [annotation.state.id, annotation.token, annotation.actions, annotation.contribution_matrix] #: annotation_key
      end)
      appending = propagating_list.select do |annotation|
        keys.add?([annotation.state.id, annotation.token, annotation.actions, annotation.contribution_matrix])
      end
      annotation_list.concat(appending)
      !appending.empty?
    end

    # Definition 3.31 (compute_lhs_contributions)
    #
    # @rbs (Grammar::Symbol sym, Grammar::Symbol token) -> Hash[Item, bool]
    def lhs_contributions(sym, token)
      @lhs_contributions ||= {}
      return @lhs_contributions[sym][token] unless @lhs_contributions.dig(sym, token).nil?

      transition = transitions_by_symbol_number[sym.number] #: Action::Goto?
      @lhs_contributions[sym] ||= {}
      @lhs_contributions[sym][token] =
        if always_follows[transition][token.number] == 1
          {}
        else
          contributions = {} #: Hash[Item, bool]
          contributions.compare_by_identity
          kernels.each {|kernel| contributions[kernel] = follow_kernel_items[transition][kernel] && item_lookahead_set[kernel][token.number] == 1 }
          contributions
        end
    end

    # Definition 3.26 (item_lookahead_sets)
    #
    # @rbs () -> lookahead_set
    def item_lookahead_set
      @ielr_tables&.resolve_ielr_tables
      return @item_lookahead_set if @item_lookahead_set

      pending = [self] #: Array[State]
      dependencies = {} #: item_lookahead_dependencies
      while (state = pending.pop)
        state.collect_item_lookahead_dependencies(pending, dependencies)
      end

      # Predecessor states can form cycles, but the predecessor item's dot is one position earlier.
      dependencies.keys.sort.each do |position|
        dependencies.fetch(position).each do |state, item, predecessors|
          state.item_lookahead_set[item] = predecessors.reduce(0) do |bits, (predecessor, previous_item)|
            bits | predecessor.item_lookahead_set.fetch(previous_item)
          end
        end
      end
      @item_lookahead_set
    end

    # @rbs (Array[State] pending, item_lookahead_dependencies dependencies) -> void
    def collect_item_lookahead_dependencies(pending, dependencies)
      return if @item_lookahead_set

      @item_lookahead_set = {} #: lookahead_set
      @item_lookahead_set.compare_by_identity
      kernels.each do |item|
        if item.lhs.accept_symbol?
          @item_lookahead_set[item] = 0
        elsif item.position == 1
          @item_lookahead_set[item] = predecessors.reduce(0) do |lookaheads, predecessor|
            goto = predecessor.transitions_by_symbol_number.fetch(item.lhs.number) #: Action::Goto
            lookaheads | predecessor.goto_follows.fetch(goto)
          end
        else
          predecessors = predecessors_with_item(item)
          (dependencies[item.position] ||= []) << [self, item, predecessors]
          predecessors.each { |predecessor, _| pending << predecessor }
        end
      end
    end

    # @rbs (lookahead_set k) -> void
    def item_lookahead_set=(k)
      @item_lookahead_set = k
      @dominant_contributions = nil
    end

    # @rbs (Item item) -> Array[[State, Item]]
    def predecessors_with_item(item)
      result = []
      predecessors.each do |pre|
        pre.items_for_rule(item.rule, item.position - 1).each do |i|
          result << [pre, i]
        end
      end
      result
    end

    # @rbs (Grammar::Rule rule, Integer position) -> Array[Item]
    def items_for_rule(rule, position)
      # Rule equality ignores IDs, so retain all matching rules at a source location.
      index = (@item_index ||= items.group_by {|item| [item.lhs, item.rule.lineno, item.position] })
      candidates = index[[rule.lhs, rule.lineno, position]] || []
      candidates.select {|item| item.rule == rule }
    end

    # @rbs (State prev_state) -> void
    def append_predecessor(prev_state)
      seen = (@predecessor_set ||= {}.compare_by_identity)
      return if seen[prev_state]
      seen[prev_state] = true
      predecessors << prev_state
    end

    # Definition 3.39 (compute_goto_follow_set)
    #
    # @rbs (Grammar::Symbol nterm_token) -> Bitmap::bitmap
    def goto_follow_set(nterm_token)
      return 0 if nterm_token.accept_symbol?
      goto = @lalr_isocore.transitions_by_symbol_number[nterm_token.number] #: Action::Goto?

      @kernels
        .select {|kernel| @lalr_isocore.follow_kernel_items[goto][kernel] }
        .map {|kernel| item_lookahead_set[kernel] }
        .reduce(@lalr_isocore.always_follows[goto]) {|result, bitmap| result | bitmap }
    end

    # Definition 3.8 (Goto Follows Internal Relation)
    #
    # @rbs (Action::Goto goto) -> Array[Action::Goto]
    def internal_dependencies(goto)
      @internal_dependencies ||= {}.compare_by_identity
      return @internal_dependencies[goto] if @internal_dependencies[goto]

      dependency_symbols = (@internal_dependency_symbols ||= begin
        # @type var symbols: Hash[Grammar::Symbol, Hash[Grammar::Symbol, bool]]
        symbols = {}
        items.each do |item|
          next unless item.position == 0
          next_sym = item.next_sym
          next unless next_sym && item.symbols_after_transition.all?(&:nullable)
          (symbols[next_sym] ||= {})[item.lhs] = true
        end
        symbols
      end)
      syms = dependency_symbols[goto.next_sym]
      @internal_dependencies[goto] = syms ? nterm_transitions.select {|goto2| syms[goto2.next_sym] } : []
    end

    # Definition 3.5 (Goto Follows Successor Relation)
    #
    # @rbs (Action::Goto goto) -> Array[Action::Goto]
    def successor_dependencies(goto)
      @successor_dependencies ||= {}.compare_by_identity
      return @successor_dependencies[goto] if @successor_dependencies[goto]

      @successor_dependencies[goto] = goto.to_state.nterm_transitions.select {|next_goto| next_goto.next_sym.nullable }
    end

    # Definition 3.9 (Goto Follows Predecessor Relation)
    #
    # @rbs (Action::Goto goto, ?item_origins_cache cache) -> Array[Action::Goto]
    def predecessor_dependencies(goto, cache = {})
      state_items = []
      @kernels.select {|kernel|
        kernel.position > 0 && kernel.next_sym == goto.next_sym && kernel.symbols_after_transition.all?(&:nullable)
      }.each do |item|
        state_items.concat(item_origins(item, cache))
      end

      state_items.map {|state, item|
        state.transitions_by_symbol_number[item.lhs.number] #: Action::Goto
      }.uniq
    end

    # @rbs (Item item, item_origins_cache cache) -> Array[item_pair]
    def item_origins(item, cache)
      stack = [[self, item]] #: Array[item_pair]
      while (key = stack.last)
        state, current = key
        if cache.key?(key)
          stack.pop
        elsif current.position == 0
          cache[key] = [key]
          stack.pop
        else
          predecessors = state.predecessors_with_item(current)
          pending = predecessors.reject {|pair| cache.key?(pair) }
          if pending.empty?
            cache[key] = predecessors.reverse.flat_map {|pair| cache.fetch(pair) }.uniq
            stack.pop
          else
            stack.concat(pending)
          end
        end
      end

      cache.fetch([self, item])
    end
  end
end
