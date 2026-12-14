# rbs_inline: enabled
# frozen_string_literal: true

require "set"
require_relative "state/action"
require_relative "state/inadequacy_annotation"
require_relative "state/item"
require_relative "state/pslr_inadequacy"
require_relative "state/reduce_reduce_conflict"
require_relative "state/resolved_conflict"
require_relative "state/scanner_accepts"
require_relative "state/shift_reduce_conflict"

module Lrama
  class State
    # TODO: rbs-inline 0.11.0 doesn't support instance variables.
    #       Move these type declarations above instance variable definitions, once it's supported.
    #       see: https://github.com/soutaro/rbs-inline/pull/149
    #
    # @rbs!
    #   type conflict = State::ShiftReduceConflict | State::ReduceReduceConflict
    #   type transition = Action::Shift | Action::Goto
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

    attr_reader :id #: Integer
    attr_reader :accessing_symbol #: Grammar::Symbol
    attr_reader :kernels #: Array[Item]
    attr_reader :conflicts #: Array[conflict]
    attr_reader :resolved_conflicts #: Array[ResolvedConflict]
    attr_reader :default_reduction_rule #: Grammar::Rule?
    attr_reader :closure #: Array[Item]
    attr_reader :items #: Array[Item]
    attr_reader :annotation_list #: Array[InadequacyAnnotation]
    attr_reader :predecessors #: Array[State]
    attr_reader :items_to_state #: Hash[Array[Item], State]
    attr_reader :lane_items #: Hash[State, Array[[Item, Item]]]

    attr_accessor :_transitions #: Array[[Grammar::Symbol, Array[Item]]]
    attr_accessor :reduces #: Array[Action::Reduce]
    attr_accessor :ielr_isocores #: Array[State]
    attr_accessor :lalr_isocore #: State
    attr_accessor :lookaheads_recomputed #: bool
    attr_accessor :follow_kernel_items #: Hash[Action::Goto, Hash[Item, bool]]
    attr_accessor :always_follows #: Hash[Action::Goto, Bitmap::bitmap]
    attr_accessor :goto_follows #: Hash[Action::Goto, Bitmap::bitmap]
    attr_accessor :lexer_context #: Integer?

    # @rbs (Integer id, Grammar::Symbol accessing_symbol, Array[Item] kernels) -> void
    def initialize(id, accessing_symbol, kernels)
      @id = id
      @accessing_symbol = accessing_symbol
      @kernels = kernels.freeze
      @items = @kernels
      # Manage relationships between items to state
      # to resolve next state
      @items_to_state = {}
      @conflicts = []
      @resolved_conflicts = []
      @default_reduction_rule = nil
      @predecessors = []
      @lalr_isocore = self
      @ielr_isocores = [self]
      @internal_dependencies = {}
      @successor_dependencies = {}
      @annotation_list = []
      @lookaheads_recomputed = false
      @follow_kernel_items = {}
      @always_follows = {}
      @goto_follows = {}
      @lexer_context = nil
      @lhs_contributions = {}
      @lane_items = {}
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
      @internal_dependencies.clear
    end

    # @rbs () -> Array[Action::Reduce]
    def non_default_reduces
      reduces.reject do |reduce|
        reduce.rule == @default_reduction_rule
      end
    end

    # @rbs () -> Array[Action::Reduce]
    def reduces_in_rule_order
      reduces.sort_by { |reduce| reduce.rule.id }
    end

    # @rbs (Grammar::Precedence? shift_prec, Grammar::Precedence? reduce_prec) -> ResolvedConflict::which_enum?
    def self.resolve_shift_reduce(shift_prec, reduce_prec)
      return unless shift_prec && reduce_prec
      return :reduce if shift_prec < reduce_prec
      return :shift if shift_prec > reduce_prec

      case shift_prec.type
      when :precedence then nil
      when :right then :shift
      when :left then :reduce
      when :nonassoc then :error
      else raise "Unknown precedence type. #{shift_prec.symbol}"
      end
    end

    # @rbs () -> void
    def compute_transitions_and_reduces
      _transitions = {}
      @_lane_items ||= {}
      reduces = []
      items.each do |item|
        # TODO: Consider what should be pushed
        if item.end_of_rule?
          reduces << Action::Reduce.new(item)
        else
          key = item.next_sym
          _transitions[key] ||= []
          @_lane_items[key] ||= []
          next_item = item.new_by_next_position
          _transitions[key] << next_item
          @_lane_items[key] << [item, next_item]
        end
      end

      # It seems Bison 3.8.2 iterates transitions order by symbol number
      transitions = _transitions.sort_by do |next_sym, to_items|
        next_sym.number
      end

      self._transitions = transitions.freeze
      self.reduces = reduces.freeze
    end

    # @rbs (Grammar::Symbol next_sym, State next_state) -> void
    def set_lane_items(next_sym, next_state)
      @lane_items[next_state] = @_lane_items[next_sym]
    end

    # @rbs (Array[Item] items, State next_state) -> void
    def set_items_to_state(items, next_state)
      @items_to_state[items] = next_state
    end

    # @rbs (Grammar::Rule rule, Array[Grammar::Symbol] look_ahead) -> void
    def set_look_ahead(rule, look_ahead)
      reduce = reduces.find do |r|
        r.rule.id == rule.id
      end

      reduce.look_ahead = look_ahead
    end

    # @rbs (Action::Reduce reduce, ?lookahead_set lookaheads) -> Bitmap::bitmap
    def acceptable_pslr_reduce_lookahead(reduce, lookaheads = item_lookahead_set)
      if reduce.item.position.zero?
        goto_follow_set(reduce.item.lhs, lookaheads)
      else
        lookaheads.fetch(reduce.item, 0)
      end
    end

    # @rbs (?lookahead_set? lookaheads) -> Array[Grammar::Symbol]
    def pslr_error_tokens(lookaheads = nil)
      unless lookaheads
        return resolved_conflicts.select { |conflict| conflict.which == :error }.map(&:symbol)
      end

      # Resolve the prospective lane before its conflicts have been recorded.
      term_transitions.each_with_object([]) do |shift, errors|
        token = shift.next_sym
        precedence = token.precedence
        next unless precedence && precedence.type == :nonassoc

        reduces_in_rule_order.each do |reduce|
          which = State.resolve_shift_reduce(precedence, reduce.rule.precedence)
          next unless which == :reduce || which == :error
          next unless acceptable_pslr_reduce_lookahead(reduce, lookaheads)[token.number] == 1

          errors << token if which == :error
          break
        end
      end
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
      @transitions ||= _transitions.map do |next_sym, to_items|
        if next_sym.term?
          Action::Shift.new(self, next_sym, to_items, @items_to_state[to_items])
        else
          Action::Goto.new(self, next_sym, to_items, @items_to_state[to_items])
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
      set_items_to_state(transition.to_items, next_state)
      next_state.append_predecessor(self)
      update_transitions_caches(transition)
    end

    # @rbs () -> void
    def update_transitions_caches(transition)
      new_transition =
        if transition.next_sym.term?
          Action::Shift.new(self, transition.next_sym, transition.to_items, @items_to_state[transition.to_items])
        else
          Action::Goto.new(self, transition.next_sym, transition.to_items, @items_to_state[transition.to_items])
        end

      @transitions.map! do |current_transition|
        next current_transition unless current_transition.next_sym == transition.next_sym

        @follow_kernel_items[new_transition] = @follow_kernel_items.delete(current_transition)
        @always_follows[new_transition] = @always_follows.delete(current_transition)
        new_transition
      end
      @nterm_transitions = nil
      @term_transitions = nil
      @transitions_by_symbol_number = nil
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
      !@conflicts.empty?
    end

    # @rbs () -> Array[conflict]
    def sr_conflicts
      @conflicts.select do |conflict|
        conflict.type == :shift_reduce
      end
    end

    # @rbs () -> Array[conflict]
    def rr_conflicts
      @conflicts.select do |conflict|
        conflict.type == :reduce_reduce
      end
    end

    # @rbs () -> Integer
    def sr_conflicts_count
      return 0 if @conflicts.empty?
      sr_conflicts.flat_map(&:symbols).uniq.count
    end

    # @rbs () -> Integer
    def rr_conflicts_count
      return 0 if @conflicts.empty?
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
      @conflicts = []
      @resolved_conflicts = []
      @default_reduction_rule = nil

      term_transitions.each(&:clear_conflicts)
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
    # @rbs (State next_state, ?lookahead_set? lookaheads, ?filter: bool) -> lookahead_set
    def propagate_lookaheads(next_state, lookaheads = nil, filter: true)
      filters = next_state.lookahead_set_filters if filter
      sets = {} #: lookahead_set
      sets.compare_by_identity
      next_state.kernels.each {|next_kernel|
        mask = filters && filters[next_kernel]
        if mask == 0
          sets[next_kernel] = 0
          next
        end

        lookahead_sets =
          if next_kernel.position > 1
            kernel = kernels.find {|k| k.predecessor_item_of?(next_kernel) }
            (lookaheads || item_lookahead_set).fetch(kernel)
          else
            goto_follow_set(next_kernel.lhs, lookaheads)
          end

        sets[next_kernel] = mask ? lookahead_sets & mask : lookahead_sets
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
      return @inadequacy_list if @inadequacy_list

      inadequacy_list = {}

      term_transitions.each do |shift|
        inadequacy_list[shift.next_sym] ||= []
        inadequacy_list[shift.next_sym] << shift.dup
      end
      reduces_in_rule_order.each do |reduce|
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
        @annotation_list << annotation unless annotation.split_stable?
      }
    end

    # Definition 3.32 (annotate_predecessor)
    #
    # @rbs (State predecessor, ?Array[InadequacyAnnotation] annotations, ?annotation_indexes indexes) -> bool
    def annotate_predecessor(predecessor, annotations = annotation_list, indexes = {})
      always_contributions = {} #: Hash[Grammar::Symbol, Hash[Item, bool]]
      propagating_list = []
      annotations.each {|annotation|
        always_by_kernel = always_contributions[annotation.token] ||= {}.compare_by_identity
        contribution_matrix = {}
        propagates = false
        annotation.contribution_matrix.each {|action, contributions|
          if contributions.nil?
            contribution_matrix[action] = nil
          elsif Bitmap.any?(contributions) {|index|
            kernel = kernels[index]
            kernel.position == 1 && always_by_kernel.fetch(kernel) {
              always_by_kernel[kernel] = predecessor.lhs_contributions(kernel.lhs, annotation.token).empty?
            }
          }
            contribution_matrix[action] = nil
          else
            cs = 0
            predecessor.lane_items[self].each {|pred_kernel, kernel|
              next unless contributions[kernel_indices.fetch(kernel)] == 1

              if kernel.position == 1
                # Enclosing rules can contribute through kernels outside this transition lane.
                predecessor.lhs_contributions(kernel.lhs, annotation.token).each do |contributing_kernel, contributes|
                  cs |= (1 << predecessor.kernel_indices.fetch(contributing_kernel)) if contributes
                end
              else
                pred_index = predecessor.kernel_indices[pred_kernel]
                next unless pred_index
                cs |= (1 << pred_index) if predecessor.item_lookahead_set[pred_kernel][annotation.token.number] == 1
              end
            }
            propagates = true if cs != 0
            contribution_matrix[action] = cs
          end
        }

        # Observation 3.33 (Simple Split-Stable Dominance)
        #
        # If all of contributions in the contribution_matrix are
        # always contribution or never contribution, we can stop annotate propagations
        # to the predecessor state.
        next unless propagates

        propagated = InadequacyAnnotation.new(annotation.state, annotation.token, annotation.actions, contribution_matrix)
        propagating_list << propagated unless propagated.split_stable?
      }
      predecessor.append_annotation_list(propagating_list, indexes)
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
      @annotation_list.concat(appending)
      !appending.empty?
    end

    # Definition 3.31 (compute_lhs_contributions)
    #
    # @rbs (Grammar::Symbol sym, Grammar::Symbol token) -> Hash[Item, bool]
    def lhs_contributions(sym, token)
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
          @item_lookahead_set[item] = @predecessors.reduce(0) do |lookaheads, predecessor|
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
      @predecessors.each do |pre|
        pre.items_for_rule(item.rule, item.position - 1).each do |i|
          result << [pre, i]
        end
      end
      result
    end

    # @rbs (Grammar::Rule rule, Integer position) -> Array[Item]
    def items_for_rule(rule, position)
      # Rule equality ignores IDs, so retain all matching rules at a source location.
      index = (@item_index ||= @items.group_by {|item| [item.lhs, item.rule.lineno, item.position] })
      candidates = index[[rule.lhs, rule.lineno, position]] || []
      candidates.select {|item| item.rule == rule }
    end

    # @rbs () -> void
    def clear_predecessors
      @predecessors.clear
      @predecessor_set = nil
    end

    # @rbs (State prev_state) -> void
    def append_predecessor(prev_state)
      seen = (@predecessor_set ||= {}.compare_by_identity)
      return if seen[prev_state]
      seen[prev_state] = true
      @predecessors << prev_state
    end

    # Definition 3.39 (compute_goto_follow_set)
    #
    # @rbs (Grammar::Symbol nterm_token, ?lookahead_set? lookaheads) -> Bitmap::bitmap
    def goto_follow_set(nterm_token, lookaheads = nil)
      return 0 if nterm_token.accept_symbol?
      goto = @lalr_isocore.transitions_by_symbol_number[nterm_token.number] #: Action::Goto?

      @kernels
        .select {|kernel| @lalr_isocore.follow_kernel_items[goto][kernel] }
        .map {|kernel| (lookaheads || item_lookahead_set).fetch(kernel) }
        .reduce(@lalr_isocore.always_follows[goto]) {|result, bitmap| result | bitmap }
    end

    # Definition 3.8 (Goto Follows Internal Relation)
    #
    # @rbs (Action::Goto goto) -> Array[Action::Goto]
    def internal_dependencies(goto)
      return @internal_dependencies[goto] if @internal_dependencies[goto]

      dependency_symbols = (@internal_dependency_symbols ||= begin
        # @type var symbols: Hash[Grammar::Symbol, Hash[Grammar::Symbol, bool]]
        symbols = {}
        @items.each do |item|
          next unless item.position == 0
          next_sym = item.next_sym
          next unless next_sym && item.symbols_after_transition.all?(&:nullable)
          (symbols[next_sym] ||= {})[item.lhs] = true
        end
        symbols
      end)
      syms = dependency_symbols[goto.next_sym]
      @internal_dependencies[goto] = nterm_transitions.select {|goto2| syms && syms[goto2.next_sym] }
    end

    # Definition 3.5 (Goto Follows Successor Relation)
    #
    # @rbs (Action::Goto goto) -> Array[Action::Goto]
    def successor_dependencies(goto)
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
