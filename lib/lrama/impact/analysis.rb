# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Impact
    class Analysis
      # @rbs (Grammar grammar, States states) -> void
      def initialize(grammar, states)
        @grammar = grammar
        @keys = Automaton::Normalizer.new(grammar)
        @states = states.states_in_creation_order
        @omitted = @states.reject { |state| states.include?(state) }.map(&:id)
        @follow = states.follow_sets
      end

      # @rbs (String name) -> Grammar::Symbol
      def nonterminal(name)
        symbol = @grammar.symbols.find { |sym| @keys.symbol_key(sym) == name }
        raise ArgumentError, "unknown symbol #{name}" unless symbol
        raise ArgumentError, "#{name} is not a nonterminal" if symbol.term? || symbol.accept_symbol?
        symbol
      end

      # @rbs (Grammar::Symbol symbol) -> report
      def analyze(symbol)
        users = @grammar.rules.reject(&:initial_rule?).select { |rule| rule.rhs.include?(symbol) }
        host = @states.select { |s| s.closure.any? { |i| i.lhs == symbol } }.map(&:id)
        inner = @states.select { |s| s.kernels.any? { |i| i.lhs == symbol } }.map(&:id)
        after = @states.select { |s| s.accessing_symbol == symbol }.map(&:id)
        {
          symbol: @keys.symbol_key(symbol), states: @states.size, omitted_states: @omitted,
          rules: @grammar.find_rules_by_symbol!(symbol).map { |rule| @keys.rule_key(rule) },
          nullable: symbol.nullable, first: symbol.first_set.map { |s| @keys.symbol_key(s) }.sort,
          used_by: users.map { |rule| @keys.rule_key(rule) }, references: references(symbol),
          regions: { host: host, inner: inner, after: after },
          lr0_guarantee: guarantee(host.to_set), contexts: contexts(symbol)
        }
      end

      private

      # @rbs (Grammar::Symbol symbol) -> Array[report]
      def references(symbol)
        result = [] #: Array[report]
        @grammar.rules.each do |rule|
          next unless (code = rule.token_code)
          parent = rule.original_rule || rule
          code.references.each do |ref|
            next unless ref.type == :dollar && ref.index.to_i > 0 && parent.rhs[ref.index - 1] == symbol

            result << {
              rule: @keys.rule_key(parent), line: code.line + code.s_value[0...ref.first_column].to_s.count("\n"),
              reference: code.s_value[ref.first_column...ref.last_column]
            }
          end
        end
        result
      end

      # Every path into an inner state passes through a host, so blocking hosts suffices.
      # @rbs (Set[Integer] blocked) -> report
      def guarantee(blocked)
        seen = Set.new #: Set[Integer]
        queue = [@states.fetch(0)]
        queue.each do |state|
          next if blocked.include?(state.id) || !seen.add?(state.id)
          state.transitions.each { |t| queue << t.to_state }
        end
        {
          unchanged_states: seen.size, may_change_states: @states.size - seen.size,
          assumption: "no rule becomes productive or unproductive",
          limitation: "no static bound on lookaheads and conflicts; rebuild and compare with lrama diff"
        }
      end

      # @rbs (Grammar::Symbol symbol) -> Array[report]
      def contexts(symbol)
        @follow.select { |goto, _| goto.next_sym == symbol }.map do |goto, follow|
          {
            state: goto.from_state.id, to: goto.to_state.id,
            kernel: goto.from_state.kernels.map { |item| @keys.item_key(item) },
            follow: follow.map { |token| @keys.symbol_key(token) }.sort
          }
        end
      end
    end
  end
end
