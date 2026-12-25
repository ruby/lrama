# rbs_inline: enabled
# frozen_string_literal: true

require "set"

module Lrama
  class State
    # scanner_accepts[parser_state, accepting_scanner_state] for PSLR(1).
    #
    # Construction follows complete pseudo-scanner conflict profiles. A profile
    # contains the shorter token set Ts, the selected shorter token ts, and the
    # current/longest token set Tl.
    #
    # Normal parser-state rows are strict: unresolved pseudo-scanner
    # conflicts are reported and are not resolved by token declaration order.
    #
    # The fallback row is used only for syntax-error handling. It first
    # applies explicit PSLR lexical precedence declarations. For scanner
    # conflicts that remain unresolved only in the fallback universe, it
    # completes the decision with traditional scanner behavior: fallback
    # length defaults are handled by LengthPrecedences#fallback_precedes?,
    # and otherwise-unresolved identity conflicts are resolved by token
    # declaration order.
    # Fallback profile transitions retain the matching history when winners differ.
    #
    class ScannerAccepts
      class Conflict
        attr_reader :parser_state_id #: Integer?
        attr_reader :scanner_state_id #: Integer
        attr_reader :shorter_tokens #: Array[String]
        attr_reader :selected_shorter_token #: String?
        attr_reader :current_tokens #: Array[String]
        attr_reader :witness #: String?

        # @rbs (parser_state_id: Integer?, scanner_state_id: Integer, shorter_tokens: Array[String], selected_shorter_token: String?, current_tokens: Array[String], ?witness: String?) -> void
        def initialize(parser_state_id:, scanner_state_id:, shorter_tokens:, selected_shorter_token:, current_tokens:, witness: nil)
          @parser_state_id = parser_state_id
          @scanner_state_id = scanner_state_id
          @shorter_tokens = shorter_tokens
          @selected_shorter_token = selected_shorter_token
          @current_tokens = current_tokens
          @witness = witness
        end

        # @rbs (Integer parser_state_id) -> Conflict
        def in_parser_state(parser_state_id)
          self.class.new(
            parser_state_id: parser_state_id,
            scanner_state_id: scanner_state_id,
            shorter_tokens: shorter_tokens,
            selected_shorter_token: selected_shorter_token,
            current_tokens: current_tokens,
            witness: witness
          )
        end
      end

      class ProfileOutcome
        EMPTY = :empty #: Symbol
        RESOLVED = :resolved #: Symbol
        FALLBACK = :fallback #: Symbol
        UNRESOLVED = :unresolved #: Symbol

        attr_reader :kind #: Symbol
        attr_reader :token_name #: String?
        attr_reader :conflict #: Conflict?

        # @rbs (kind: Symbol, ?token_name: String?, ?conflict: Conflict?, ?current_match: bool) -> void
        def initialize(kind:, token_name: nil, conflict: nil, current_match: false)
          @kind = kind
          @token_name = token_name
          @conflict = conflict
          @current_match = current_match
        end

        # @rbs () -> bool
        def empty?
          @kind == EMPTY
        end

        # @rbs () -> bool
        def resolved?
          @kind == RESOLVED
        end

        # @rbs () -> bool
        def unresolved?
          @kind == UNRESOLVED
        end

        # @rbs () -> bool
        def current_match?
          @current_match
        end
      end

      class ProfileResolver
        # @rbs (Grammar::LexPrec lex_prec, LengthPrecedences length_prec, ?fallback: bool, ?token_order: Hash[String, Integer], ?track_rule_usage: bool) -> void
        def initialize(lex_prec, length_prec, fallback: false, token_order: {}, track_rule_usage: false)
          @lex_prec = lex_prec
          @length_prec = length_prec
          @fallback = fallback
          @token_order = token_order
          @track_rule_usage = track_rule_usage
        end

        # @rbs (Set[String] shorter_tokens, String? selected_shorter_token, Set[String] current_tokens) -> ProfileOutcome
        def resolve(shorter_tokens, selected_shorter_token, current_tokens)
          if @fallback
            resolve_fallback(shorter_tokens, selected_shorter_token, current_tokens)
          else
            resolve_normal(shorter_tokens, selected_shorter_token, current_tokens)
          end
        end

        private

        # @rbs (Set[String] shorter_tokens, String? selected_shorter_token, Set[String] current_tokens) -> ProfileOutcome
        def resolve_normal(shorter_tokens, selected_shorter_token, current_tokens)
          if current_tokens.empty?
            return ProfileOutcome.new(kind: ProfileOutcome::RESOLVED, token_name: selected_shorter_token) if selected_shorter_token

            return ProfileOutcome.new(kind: ProfileOutcome::EMPTY)
          end

          if selected_shorter_token && current_tokens.all? {|token| length_prefers_old?(selected_shorter_token, token) }
            mark_shorter_win_rules_used(selected_shorter_token, current_tokens)
            return ProfileOutcome.new(kind: ProfileOutcome::RESOLVED, token_name: selected_shorter_token)
          end

          winners = current_tokens.select do |candidate|
            identity_winner?(candidate, current_tokens) &&
              shorter_tokens.all? {|shorter| @length_prec.resolution(shorter, candidate) == LengthPrecedences::PREFER_NEW }
          end

          if winners.size == 1
            winner = winners.first #: String
            mark_longer_win_rules_used(winner, shorter_tokens, current_tokens)
            return ProfileOutcome.new(kind: ProfileOutcome::RESOLVED, token_name: winner, current_match: true)
          end

          ProfileOutcome.new(kind: ProfileOutcome::UNRESOLVED)
        end

        # @rbs (Set[String] shorter_tokens, String? selected_shorter_token, Set[String] current_tokens) -> ProfileOutcome
        def resolve_fallback(shorter_tokens, selected_shorter_token, current_tokens)
          if current_tokens.empty?
            return ProfileOutcome.new(kind: ProfileOutcome::RESOLVED, token_name: selected_shorter_token) if selected_shorter_token

            return ProfileOutcome.new(kind: ProfileOutcome::EMPTY)
          end

          if selected_shorter_token && current_tokens.all? {|token| fallback_length_prefers_old?(selected_shorter_token, token) }
            return ProfileOutcome.new(kind: ProfileOutcome::RESOLVED, token_name: selected_shorter_token)
          end

          explicit_winners = current_tokens.select do |candidate|
            identity_winner?(candidate, current_tokens) &&
              shorter_tokens.all? {|shorter| @length_prec.fallback_precedes?(shorter, candidate) }
          end

          if explicit_winners.size == 1
            return ProfileOutcome.new(kind: ProfileOutcome::RESOLVED, token_name: explicit_winners.first, current_match: true)
          end

          declaration_order_winner = current_tokens.sort_by {|token| token_order_key(token) }.find do |candidate|
            shorter_tokens.all? {|shorter| @length_prec.fallback_precedes?(shorter, candidate) }
          end
          if declaration_order_winner
            return ProfileOutcome.new(kind: ProfileOutcome::RESOLVED, token_name: declaration_order_winner, current_match: true)
          end

          # A length cycle falls back to longest match without a winner to carry forward.
          winner = current_tokens.min_by { |token| token_order_key(token) }
          ProfileOutcome.new(kind: ProfileOutcome::FALLBACK, token_name: winner, current_match: true)
        end

        # @rbs (String old_token, String new_token) -> bool
        def length_prefers_old?(old_token, new_token)
          @length_prec.resolution(old_token, new_token) == LengthPrecedences::PREFER_OLD
        end

        # @rbs (String old_token, String new_token) -> bool
        def fallback_length_prefers_old?(old_token, new_token)
          !@length_prec.fallback_precedes?(old_token, new_token)
        end

        # @rbs (String candidate, Set[String] current_tokens) -> bool
        def identity_winner?(candidate, current_tokens)
          current_tokens.all? do |other|
            next true if candidate == other
            next false if @lex_prec.identity_precedes?(other, candidate)

            @lex_prec.identity_precedes?(candidate, other) || (@fallback && token_order_precedes?(candidate, other))
          end
        end

        # Mark the %lex-prec rules that made the profile decision as used.
        # Only normal-row scanner_accepts construction tracks usage:
        # the fallback row spans the whole token universe and exploratory
        # resolutions (state compatibility probes) must not mark rules.
        # @rbs (String selected_shorter_token, Set[String] current_tokens) -> void
        def mark_shorter_win_rules_used(selected_shorter_token, current_tokens)
          return unless @track_rule_usage

          current_tokens.each do |token|
            @length_prec.resolution(selected_shorter_token, token, track: true)
          end
        end

        # @rbs (String winner, Set[String] shorter_tokens, Set[String] current_tokens) -> void
        def mark_longer_win_rules_used(winner, shorter_tokens, current_tokens)
          return unless @track_rule_usage

          current_tokens.each do |other|
            next if other == winner

            @lex_prec.identity_precedes?(winner, other, track: true)
          end
          shorter_tokens.each do |shorter|
            @length_prec.resolution(shorter, winner, track: true)
          end
        end

        # @rbs (String candidate, String other) -> bool
        def token_order_precedes?(candidate, other)
          (token_order_key(candidate) <=> token_order_key(other)) == -1
        end

        # @rbs (String token) -> [Integer, String]
        def token_order_key(token)
          [@token_order.fetch(token, @token_order.size), token]
        end
      end

      class CompleteProfileComputer
        attr_reader :table #: Hash[Integer, Grammar::TokenPattern]
        attr_reader :conflicts #: Array[Conflict]
        attr_reader :fallback_profiles #: Array[Hash[Integer, [Integer, Grammar::TokenPattern?]]]

        # @rbs (ScannerFSA scanner_fsa, Grammar::LexPrec lex_prec, LengthPrecedences length_prec, Set[String] acceptable_tokens, ?Integer? parser_state_id, ?fallback: bool, ?token_order: Hash[String, Integer], ?track_rule_usage: bool) -> void
        def initialize(scanner_fsa, lex_prec, length_prec, acceptable_tokens, parser_state_id = nil, fallback: false, token_order: {}, track_rule_usage: false)
          @scanner_fsa = scanner_fsa
          @resolver = ProfileResolver.new(lex_prec, length_prec, fallback: fallback, token_order: token_order, track_rule_usage: track_rule_usage)
          @acceptable_tokens = acceptable_tokens
          @parser_state_id = parser_state_id
          @fallback = fallback
          @table = {}
          @conflicts = []
          @fallback_profiles = []
          @fallback_profile_ids = {} #: Hash[[Array[String], String?], Integer]
          fallback_profile_id(Set.new, nil) if fallback
          @reported_conflict_profiles = Set.new
          token_patterns_by_name = {} #: Hash[String, Grammar::TokenPattern]
          @token_patterns_by_name = scanner_fsa.token_patterns.each_with_object(token_patterns_by_name) do |token_pattern, hash|
            hash[token_pattern.name] ||= token_pattern
          end
        end

        # @rbs () -> void
        def compute
          visited = Set.new
          pending = [[0, Set.new, nil, ""]] #: Array[[Integer, Set[String], String?, String]]
          while (entry = pending.pop)
            state_id, shorter_tokens, selected_shorter_token, path = entry
            next unless visited.add?([state_id, shorter_tokens, selected_shorter_token])

            state = @scanner_fsa.states[state_id]
            next unless state

            current_tokens = current_acceptable_tokens(state)
            result = @resolver.resolve(shorter_tokens, selected_shorter_token, current_tokens)
            record_outcome(state_id, shorter_tokens, selected_shorter_token, current_tokens, result, path)

            next_shorter_tokens = shorter_tokens | current_tokens
            next_selected = result.resolved? ? result.token_name : nil
            if @fallback && !current_tokens.empty?
              profile_id = fallback_profile_id(shorter_tokens, selected_shorter_token)
              next_profile_id = fallback_profile_id(next_shorter_tokens, next_selected)
              token = result.current_match? && result.token_name ? token_pattern_for(result.token_name) : nil
              @fallback_profiles[profile_id][state_id] = [next_profile_id, token]
            end

            # Keep depth-first order so conflicts retain their first witness.
            state.transitions.uniq { |_char, target| target }.reverse_each do |char, target|
              pending << [target, next_shorter_tokens, next_selected, path + char]
            end
          end
        end

        private

        # @rbs (Integer fsa_state_id, Set[String] shorter_tokens, String? selected_shorter_token, Set[String] current_tokens, ProfileOutcome result, String path) -> void
        def record_outcome(fsa_state_id, shorter_tokens, selected_shorter_token, current_tokens, result, path)
          if result.unresolved?
            report_conflict(fsa_state_id, shorter_tokens, selected_shorter_token, current_tokens, path)
          elsif result.resolved? && result.current_match? && result.token_name
            existing = @table[fsa_state_id]
            if existing && existing.name != result.token_name
              report_conflict(fsa_state_id, shorter_tokens, selected_shorter_token, current_tokens, path)
            else
              @table[fsa_state_id] = token_pattern_for(result.token_name)
            end
          end
        end

        # @rbs (Set[String] shorter_tokens, String? selected_shorter_token) -> Integer
        def fallback_profile_id(shorter_tokens, selected_shorter_token)
          key = [shorter_tokens.to_a.sort, selected_shorter_token] #: [Array[String], String?]
          @fallback_profile_ids.fetch(key) do
            id = @fallback_profiles.size
            @fallback_profiles << {}
            @fallback_profile_ids[key] = id
          end
        end

        # @rbs (ScannerFSA::State fsa_state) -> Set[String]
        def current_acceptable_tokens(fsa_state)
          fsa_state.accepting_tokens.each_with_object(Set.new) do |token_pattern, tokens|
            tokens << token_pattern.name if @acceptable_tokens.include?(token_pattern.name)
          end
        end

        # @rbs (String token_name) -> Grammar::TokenPattern
        def token_pattern_for(token_name)
          @token_patterns_by_name.fetch(token_name)
        end

        # @rbs (Integer fsa_state_id, Set[String] shorter_tokens, String? selected_shorter_token, Set[String] current_tokens, String path) -> void
        def report_conflict(fsa_state_id, shorter_tokens, selected_shorter_token, current_tokens, path)
          sorted_shorter_tokens = shorter_tokens.to_a.sort
          sorted_current_tokens = current_tokens.to_a.sort
          profile = [sorted_shorter_tokens, selected_shorter_token, sorted_current_tokens]
          return unless @reported_conflict_profiles.add?(profile)

          @conflicts << Conflict.new(
            parser_state_id: @parser_state_id,
            scanner_state_id: fsa_state_id,
            shorter_tokens: sorted_shorter_tokens,
            selected_shorter_token: selected_shorter_token,
            current_tokens: sorted_current_tokens,
            witness: path
          )
        end
      end

      class CompatibilityChecker
        # Compares only matches of `token_names` if they are given, and leaves out
        # inputs which also match other tokens.
        #
        # @rbs (ScannerFSA scanner_fsa, Grammar::LexPrec lex_prec, LengthPrecedences length_prec, ?Set[String]? token_names) -> void
        def initialize(scanner_fsa, lex_prec, length_prec, token_names = nil)
          @scanner_fsa = scanner_fsa
          @token_names = token_names
          @resolver = ProfileResolver.new(lex_prec, length_prec)
          @cache = {} #: Hash[[Set[String], Set[String]], bool]
        end

        # @rbs (Set[String] left_tokens, Set[String] right_tokens) -> bool
        def compatible?(left_tokens, right_tokens)
          return true if left_tokens == right_tokens

          key = [left_tokens, right_tokens] #: [Set[String], Set[String]]
          @cache.fetch(key) do
            @cache[key] = compare_profiles(left_tokens, right_tokens)
          end
        end

        private

        # @rbs (Set[String] left_acc, Set[String] right_acc) -> bool
        def compare_profiles(left_acc, right_acc)
          visited = Set.new
          pending = [[0, Set.new, nil, Set.new, nil]] #: Array[[Integer, Set[String], String?, Set[String], String?]]
          while (entry = pending.pop)
            next unless visited.add?(entry)

            state_id, left_shorter, left_selected, right_shorter, right_selected = entry
            state = @scanner_fsa.states[state_id]
            next unless state
            next if @token_names && !state.accepting_tokens.all? { |token_pattern| @token_names.include?(token_pattern.name) }

            left_current = tokens_accepted_by(state, left_acc)
            right_current = tokens_accepted_by(state, right_acc)
            left_outcome = @resolver.resolve(left_shorter, left_selected, left_current)
            right_outcome = @resolver.resolve(right_shorter, right_selected, right_current)
            next_left = left_shorter | left_current
            next_right = right_shorter | right_current
            # A side without any match so far does not matter. Otherwise the same token must win
            # on both sides, or none must, because an earlier conflict can still be unresolved.
            return false unless next_left.empty? || next_right.empty? || left_outcome.token_name == right_outcome.token_name

            state.transitions.values.uniq.reverse_each do |target|
              pending << [target, next_left, left_outcome.token_name, next_right, right_outcome.token_name]
            end
          end
          true
        end

        # @rbs (ScannerFSA::State fsa_state, Set[String] accepted_names) -> Set[String]
        def tokens_accepted_by(fsa_state, accepted_names)
          fsa_state.accepting_tokens.each_with_object(Set.new) do |token_pattern, tokens|
            tokens << token_pattern.name if accepted_names.include?(token_pattern.name)
          end
        end
      end

      # @rbs!
      #   type row = Hash[Integer, Grammar::TokenPattern]
      #
      #   @rows: Hash[Integer, row]
      #   @selections: Hash[Set[String], [row, Array[Conflict]]]
      #   @computers: Hash[Set[String], CompleteProfileComputer]
      #   @contested_names: Set[String]?

      FALLBACK_ROW_ID = -1 #: Integer

      attr_reader :fallback_table #: Hash[Integer, Grammar::TokenPattern]
      attr_reader :fallback_profiles #: Array[Hash[Integer, [Integer, Grammar::TokenPattern?]]]
      attr_reader :conflicts #: Array[Conflict]

      # @rbs (Array[State] parser_states, ScannerFSA scanner_fsa, Grammar::LexPrec lex_prec, LengthPrecedences length_prec, ?Grammar::LexTie? lex_tie, symbols: Array[Grammar::Symbol], ?layout_token_names: Set[String]) -> void
      def initialize(parser_states, scanner_fsa, lex_prec, length_prec, lex_tie = nil, symbols:, layout_token_names: Set.new)
        @parser_states = parser_states
        @symbols = symbols
        @scanner_fsa = scanner_fsa
        @lex_prec = lex_prec
        @length_prec = length_prec
        @lex_tie = lex_tie
        @layout_token_names = layout_token_names.to_set
        @rows = {}
        @fallback_table = {}
        @fallback_profiles = []
        @conflicts = []
        @selections = {}
        @computers = {}
        @contested_names = nil
      end

      # @rbs (ScannerFSA scanner_fsa, Grammar::LexPrec lex_prec, LengthPrecedences length_prec, Set[String] acceptable_tokens) -> [Hash[Integer, Grammar::TokenPattern], Array[Conflict]]
      def self.compute_for_acceptable_tokens(scanner_fsa, lex_prec, length_prec, acceptable_tokens)
        computer = CompleteProfileComputer.new(scanner_fsa, lex_prec, length_prec, acceptable_tokens)
        computer.compute
        [computer.table, computer.conflicts]
      end

      # @rbs (State state, Array[Grammar::Symbol] symbols, ?State::lookahead_set? lookaheads) -> Set[String]
      def self.acceptable_tokens(state, symbols, lookaheads = nil)
        tokens = state.term_transitions.map { |shift| shift.next_sym.name }.to_set
        state.reduces.each do |reduce|
          bitmap = state.acceptable_pslr_reduce_lookahead(reduce, lookaheads || state.item_lookahead_set)
          Bitmap.to_array(bitmap).each { |number| tokens << symbols.fetch(number).name }
        end
        state.pslr_error_tokens(lookaheads).each { |token| tokens.delete(token.name) }
        tokens
      end

      # @rbs () -> void
      def build
        @parser_states.each do |parser_state|
          compute_for_parser_state(parser_state)
        end
        compute_fallback_row
      end

      # @rbs (Integer parser_state_id, Integer accepting_state_id) -> Grammar::TokenPattern?
      def [](parser_state_id, accepting_state_id)
        row(parser_state_id)[accepting_state_id]
      end

      # The token which the parser state selects in each scanner state. Parser states which
      # accept the same tokens share the row.
      #
      # @rbs (Integer parser_state_id) -> row
      def row(parser_state_id)
        @rows[parser_state_id] || {}
      end

      # @rbs () -> Hash[[Integer, Integer], Grammar::TokenPattern]
      def table
        table = {} #: Hash[[Integer, Integer], Grammar::TokenPattern]
        @rows.each do |parser_state_id, row|
          row.each { |scanner_state_id, token_pattern| table[[parser_state_id, scanner_state_id]] = token_pattern }
        end
        table
      end

      # @rbs () -> bool
      def unresolved_conflicts?
        !@conflicts.empty?
      end

      private

      # @rbs (State parser_state) -> void
      def compute_for_parser_state(parser_state)
        # The row depends on nothing but the acceptable tokens, which many parser states share.
        tokens = self.class.acceptable_tokens(parser_state, @symbols)
        row, conflicts = (@selections[tokens] ||= select_tokens(expand_lexical_ties(tokens) | @layout_token_names))
        @rows[parser_state.id] = row
        @conflicts.concat(conflicts.map { |conflict| conflict.in_parser_state(parser_state.id) })
      end

      # A token without scanner conflicts never matches the same input as another token, so
      # its part of the row does not depend on the other tokens and is computed once.
      #
      # @rbs (Set[String] acceptable_tokens) -> [row, Array[Conflict]]
      def select_tokens(acceptable_tokens)
        contested_names = (@contested_names ||= @scanner_fsa.contested_names)
        contested, others = acceptable_tokens.partition { |name| contested_names.include?(name) }
        computers = [contested.to_set, *others.map { |name| Set[name] }].map { |names| compute_profiles(names) }
        if computers.all? { |computer| computer.conflicts.empty? }
          row = {} #: row
          computers.each { |computer| row.update(computer.table) }
          return [row, []]
        end

        # Report conflicts in the order of all acceptable tokens.
        computer = compute_profiles(acceptable_tokens)
        [computer.table, computer.conflicts]
      end

      # @rbs (Set[String] acceptable_tokens) -> CompleteProfileComputer
      def compute_profiles(acceptable_tokens)
        @computers[acceptable_tokens] ||= CompleteProfileComputer.new(
          @scanner_fsa,
          @lex_prec,
          @length_prec,
          acceptable_tokens,
          track_rule_usage: true
        ).tap(&:compute)
      end

      # @rbs () -> void
      def compute_fallback_row
        all_tokens = @scanner_fsa.token_patterns.map(&:name).to_set
        computer = CompleteProfileComputer.new(
          @scanner_fsa,
          @lex_prec,
          @length_prec,
          all_tokens,
          FALLBACK_ROW_ID,
          fallback: true,
          token_order: token_order
        )
        computer.compute
        @fallback_profiles = computer.fallback_profiles

        # Only history-independent winners belong in the flat diagnostic row.
        @scanner_fsa.states.each do |state|
          tokens = @fallback_profiles.map do |profile|
            profile[state.id]
          end.compact.map(&:last).uniq
          next unless tokens.size == 1 && (token_pattern = tokens.first)

          scanner_state_id = state.id
          @fallback_table[scanner_state_id] = token_pattern
        end
        @rows[FALLBACK_ROW_ID] = @fallback_table
      end

      # @rbs (Set[String] tokens) -> Set[String]
      def expand_lexical_ties(tokens)
        return tokens unless @lex_tie

        tokens.each_with_object(Set.new) do |token, expanded|
          @lex_tie.tied_names(token).each {|name| expanded << name }
        end
      end

      # @rbs () -> Hash[String, Integer]
      def token_order
        initial = {} #: Hash[String, Integer]
        @scanner_fsa.token_patterns.each_with_object(initial) do |token_pattern, order|
          order[token_pattern.name] ||= token_pattern.definition_order
        end
      end
    end
  end
end
