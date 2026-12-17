# frozen_string_literal: true

require_relative "tracer/duration"

module Lrama
  # This is passed to a template
  class Context
    include Tracer::Duration

    ErrorActionNumber = -Float::INFINITY
    BaseMin = -Float::INFINITY

    # TODO: It might be better to pass `states` to Output directly?
    attr_reader :states, :yylast, :yypact_ninf, :yytable_ninf, :yydefact, :yydefgoto

    def initialize(states, preserve_unit_rules: false)
      @states = states
      @eliminate_unit_rules = states.eliminate_unit_rules? && !preserve_unit_rules
      @yydefact = nil
      @yydefgoto = nil
      @eliminable_unit_rules = {}
      # Array of array
      @_actions = []

      compute_tables
    end

    # enum yytokentype
    def yytokentype
      @states.terms.select(&:c_identifier?).map do |term|
        [term.name, term.token_id, term.display_name]
      end.unshift(["YYEMPTY", -2, nil])
    end

    # enum yysymbol_kind_t
    def yysymbol_kind_t
      @states.symbols.map do |sym|
        [sym.enum_name, sym.number, sym.comment]
      end.unshift(["YYSYMBOL_YYEMPTY", -2, nil])
    end

    # State number of final (accepted) state
    def yyfinal
      @states.states.find do |state|
        state.items.find do |item|
          item.lhs.accept_symbol? && item.end_of_rule?
        end
      end.id
    end

    # Number of terms
    def yyntokens
      @states.terms.count
    end

    # Number of nterms
    def yynnts
      @states.nterms.count
    end

    # Number of rules
    def yynrules
      @states.rules.count
    end

    # Number of states
    def yynstates
      @states.states.count
    end

    # Last token number
    def yymaxutok
      @states.terms.map(&:token_id).max
    end

    # YYTRANSLATE
    #
    # yytranslate is a mapping from token id to symbol number
    def yytranslate
      # 2 is YYSYMBOL_YYUNDEF
      a = Array.new(yymaxutok, 2)

      @states.terms.each do |term|
        a[term.token_id] = term.number
      end

      return a
    end

    def yytranslate_inverted
      a = Array.new(@states.symbols.count, @states.undef_symbol.token_id)

      @states.terms.each do |term|
        a[term.number] = term.token_id
      end

      return a
    end

    # Mapping from rule number to line number of the rule is defined.
    # Dummy rule is appended as the first element whose value is 0
    # because 0 means error in yydefact.
    def yyrline
      a = [0]

      @states.rules.each do |rule|
        a << rule.lineno
      end

      return a
    end

    # Mapping from symbol number to its name
    def yytname
      @states.symbols.sort_by(&:number).map do |sym|
        sym.display_name
      end
    end

    def yypact
      @base[0...yynstates]
    end

    def yypgoto
      @base[yynstates..-1]
    end

    def yytable
      @table
    end

    def yycheck
      @check
    end

    def yystos
      @states.states.map do |state|
        state.accessing_symbol.number
      end
    end

    # Mapping from rule number to symbol number of LHS.
    # Dummy rule is appended as the first element whose value is 0
    # because 0 means error in yydefact.
    def yyr1
      a = [0]

      @states.rules.each do |rule|
        a << rule.lhs.number
      end

      return a
    end

    # Mapping from rule number to length of RHS.
    # Dummy rule is appended as the first element whose value is 0
    # because 0 means error in yydefact.
    def yyr2
      a = [0]

      @states.rules.each do |rule|
        a << rule.rhs.count
      end

      return a
    end

    # Mapping from rule number to YYPGOTO of LHS, the base of the gotos
    # after a reduction by the rule.
    # Dummy rule is appended as the first element.
    def yyrbase
      @yyrbase ||= begin
        pgoto = yypgoto
        [0] + @states.rules.map { |rule| pgoto[nterm_number_to_sequence_number(rule.lhs.number)] }
      end
    end

    # Mapping from rule number to YYDEFGOTO of LHS.
    # Dummy rule is appended as the first element.
    def yyrgoto
      @yyrgoto ||= [0] + @states.rules.map { |rule| yydefgoto[nterm_number_to_sequence_number(rule.lhs.number)] }
    end

    # Mapping from state number to YYR2 of its default reduction rule.
    #
    # The default reduction is the most frequent action of a parser. With
    # this, YYDBASE and YYDGOTO, the parser does not need to wait for the rule
    # number to know what the reduction pops and where it goes to.
    def yydlen
      @yydlen ||= begin
        lengths = yyr2
        yydefact.map { |rule_number| lengths[rule_number] }
      end
    end

    # Mapping from state number to YYRBASE of its default reduction rule.
    def yydbase
      @yydbase ||= yydefact.map { |rule_number| yyrbase[rule_number] }
    end

    # Mapping from state number to YYRGOTO of its default reduction rule.
    def yydgoto
      @yydgoto ||= yydefact.map { |rule_number| yyrgoto[rule_number] }
    end

    # Mapping from rule number to whether the rule is a unit rule without
    # semantic action.
    def yyunit
      a = [0]

      @states.rules.each do |rule|
        a << (unit_rule_without_action?(rule) ? 1 : 0)
      end

      return a
    end

    private

    # Compute these
    #
    # See also: "src/tables.c" of Bison.
    #
    # * yydefact
    # * yydefgoto
    # * yypact and yypgoto
    # * yytable
    # * yycheck
    # * yypact_ninf
    # * yytable_ninf
    def compute_tables
      report_duration(:compute_yydefact) { compute_yydefact }
      report_duration(:compute_yydefgoto) { compute_yydefgoto }
      report_duration(:sort_actions) { sort_actions }
      # debug_sorted_actions
      report_duration(:compute_packed_table) { compute_packed_table }
    end

    def vectors_count
      @states.states.count + @states.nterms.count
    end

    # In compressed table, rule 0 is appended as an error case
    # and reduce is represented as minus number.
    def rule_id_to_action_number(rule_id)
      (rule_id + 1) * -1
    end

    # Symbol number is assigned to term first then nterm.
    # This method calculates sequence_number for nterm.
    def nterm_number_to_sequence_number(nterm_number)
      nterm_number - @states.terms.count
    end

    # Vector is states + nterms
    def nterm_number_to_vector_number(nterm_number)
      @states.states.count + (nterm_number - @states.terms.count)
    end

    # @rbs (Grammar::Rule rule) -> bool
    def unit_rule_without_action?(rule)
      rule.rhs.count == 1 && rule.token_code.nil? && !rule.initial_rule?
    end

    # Returns `A: X`, a unit rule without semantic action, if reducing by it
    # is the only action of the state. Then a transition by X into the state
    # can go directly to the destination of A from the same state.
    #
    # @rbs (State state) -> Grammar::Rule?
    def eliminable_unit_rule(state)
      return nil unless @eliminate_unit_rules
      return @eliminable_unit_rules[state.id] if @eliminable_unit_rules.key?(state.id)

      rule = state.default_reduction_rule
      @eliminable_unit_rules[state.id] =
        if rule && unit_rule_without_action?(rule) &&
           state.term_transitions.empty? && state.nterm_transitions.empty? && state.reduces.count == 1
          rule
        end
    end

    # @rbs (State from_state, State to_state) -> State
    def follow_eliminated_unit_rules(from_state, to_state)
      while (rule = eliminable_unit_rule(to_state))
        to_state = from_state.transition(rule.lhs)
      end
      to_state
    end

    def terms_count
      @terms_count ||= @states.terms.count
    end

    def compute_yydefact
      # Default action (shift/reduce/error) for each state.
      # Index is state id, value is `rule id + 1` of a default reduction.
      @yydefact = Array.new(@states.states.count, 0)

      @states.states.each do |state|
        # Action number means
        #
        # * number = 0, default action
        # * number = -Float::INFINITY, error by %nonassoc
        # * number > 0, shift then move to state "number"
        # * number < 0, reduce by "-number" rule. Rule "number" is already added by 1.
        actions = Array.new(terms_count, 0)

        selected = state.reduces.map { |reduce| [reduce, reduce.selected_look_ahead] }
        if selected.any? {|_, la| !la.empty? }
          # Visit later rules first so earlier rules win reduce/reduce conflicts.
          selected.sort_by {|reduce, _| reduce.rule.id }.reverse_each do |reduce, la|
            n = rule_id_to_action_number(reduce.rule.id)
            la.each do |term|
              actions[term.number] = n
            end
          end
        end

        # Shift is selected when S/R conflict exists.
        state.selected_term_transitions.each do |shift|
          actions[shift.next_sym.number] = follow_eliminated_unit_rules(state, shift.to_state).id
        end

        state.resolved_conflicts.select do |conflict|
          conflict.which == :error
        end.each do |conflict|
          actions[conflict.symbol.number] = ErrorActionNumber
        end

        # If default_reduction_rule, entries equal to it are dropped (default action).
        # If no default_reduction_rule, default behavior is an error, so
        # ErrorActionNumber entries are dropped instead.
        drop = state.default_reduction_rule ? rule_id_to_action_number(state.default_reduction_rule.id) : ErrorActionNumber
        s = []
        i = 0
        size = actions.size
        while i < size
          n = actions[i]
          s << [i, n] unless n == 0 || n == drop
          i += 1
        end

        if s.count != 0
          # Entry of @_actions is an array of
          #
          # * State id
          # * Array of tuple, [from, to] where from is term number and to is action.
          # * The number of "Array of tuple" used by sort_actions
          # * "width" used by sort_actions
          @_actions << [state.id, s, s.count, s.last[0] - s.first[0] + 1]
        end

        @yydefact[state.id] = state.default_reduction_rule ? state.default_reduction_rule.id + 1 : 0
      end
    end

    def compute_yydefgoto
      # Default GOTO (nterm transition) for each nterm.
      # Index is sequence number of nterm, value is state id
      # of a default nterm transition destination.
      @yydefgoto = Array.new(@states.nterms.count, 0)
      # Mapping from nterm to next_states
      nterm_to_to_states = {}.compare_by_identity

      @states.states.each do |state|
        state.nterm_transitions.each do |goto|
          key = goto.next_sym
          nterm_to_to_states[key] ||= []
          nterm_to_to_states[key] << [state, follow_eliminated_unit_rules(state, goto.to_state)] # [from_state, to_state]
        end
      end

      @states.nterms.each do |nterm|
        if (states = nterm_to_to_states[nterm])
          default_state = states.map(&:last).group_by {|s| s }.max_by {|_, v| v.count }.first
          default_goto = default_state.id
          not_default_gotos = []
          states.each do |from_state, to_state|
            next if to_state.id == default_goto
            not_default_gotos << [from_state.id, to_state.id]
          end
        else
          default_goto = 0
          not_default_gotos = []
        end

        k = nterm_number_to_sequence_number(nterm.number)
        @yydefgoto[k] = default_goto

        if not_default_gotos.count != 0
          v = nterm_number_to_vector_number(nterm.number)

          # Entry of @_actions is an array of
          #
          # * Nterm number as vector number
          # * Array of tuple, [from, to] where from is state number and to is state number.
          # * The number of "Array of tuple" used by sort_actions
          # * "width" used by sort_actions
          @_actions << [v, not_default_gotos, not_default_gotos.count, not_default_gotos.last[0] - not_default_gotos.first[0] + 1]
        end
      end
    end

    def sort_actions
      # Preserve insertion order when width and count tie, since it affects table placement.
      @sorted_actions = @_actions.each_with_index.sort_by do |(_, _, count, width), index|
        [-width, -count, index]
      end.map(&:first)
    end

    def debug_sorted_actions
      ary = Array.new
      @sorted_actions.each do |state_id, froms_and_tos, count, width|
        ary[state_id] = [state_id, froms_and_tos, count, width]
      end

      print sprintf("table_print:\n\n")

      print sprintf("order [\n")
      vectors_count.times do |i|
        print sprintf("%d, ", @sorted_actions[i] ? @sorted_actions[i][0] : 0)
        print "\n" if i % 10 == 9
      end
      print sprintf("]\n\n")

      print sprintf("width [\n")
      vectors_count.times do |i|
        print sprintf("%d, ", ary[i] ? ary[i][3] : 0)
        print "\n" if i % 10 == 9
      end
      print sprintf("]\n\n")

      print sprintf("tally [\n")
      vectors_count.times do |i|
        print sprintf("%d, ", ary[i] ? ary[i][2] : 0)
        print "\n" if i % 10 == 9
      end
      print sprintf("]\n\n")
    end

    # Bit p is a candidate if all slots at p + (from - from0) are free.
    # Start with a small window so each shift only copies the bits we need.
    def find_table_offset(occupied, used_res, offset, froms_and_tos)
      from0 = froms_and_tos.first[0]
      span = froms_and_tos.last[0] - from0
      window = 1024

      loop do
        free = ~(occupied >> offset) & ((1 << (window + span)) - 1)
        candidates = free & ((1 << window) - 1)
        froms_and_tos.each do |from, _|
          candidates &= free >> (from - from0)
          break if candidates == 0
        end
        while candidates != 0
          lowest = candidates & -candidates
          res = lowest.bit_length - 1 + offset - from0
          return res unless used_res[res]
          candidates ^= lowest
        end
        offset += window
        window *= 2
      end
    end

    def compute_packed_table
      # yypact and yypgoto
      @base = Array.new(vectors_count, BaseMin)
      # yytable
      @table = []
      # yycheck
      @check = []
      # Key is froms_and_tos, value is index position
      pushed = {}
      used_res = {}
      lowzero = 0
      high = 0
      # Occupied slots of @table as a bitset. ~occupied has infinite ones past the end.
      occupied = 0

      @sorted_actions.each do |state_id, froms_and_tos, _, _|
        if (res = pushed[froms_and_tos])
          @base[state_id] = res
          next
        end

        res = find_table_offset(occupied, used_res, lowzero, froms_and_tos)
        from0 = froms_and_tos.first[0]
        pattern = 0
        froms_and_tos.each do |from, _|
          pattern |= 1 << (from - from0)
        end
        occupied |= pattern << (res + from0)

        loc = 0

        froms_and_tos.each do |from, to|
          loc = res + from

          @table[loc] = to
          @check[loc] = from
        end

        while (@table[lowzero]) do
          lowzero += 1
        end

        high = loc if high < loc

        @base[state_id] = res
        pushed[froms_and_tos] = res
        used_res[res] = true
      end

      @yylast = high

      # replace_ninf
      @yypact_ninf = (@base.reject {|i| i == BaseMin } + [0]).min - 1
      @base.map! do |i|
        case i
        when BaseMin
          @yypact_ninf
        else
          i
        end
      end

      @yytable_ninf = (@table.compact.reject {|i| i == ErrorActionNumber } + [0]).min - 1
      @table.map! do |i|
        case i
        when nil
          0
        when ErrorActionNumber
          @yytable_ninf
        else
          i
        end
      end

      @check.map! do |i|
        case i
        when nil
          -1
        else
          i
        end
      end
    end
  end
end
