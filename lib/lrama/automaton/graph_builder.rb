# rbs_inline: enabled
# frozen_string_literal: true

require "digest"

module Lrama
  module Automaton
    class GraphBuilder
      # @rbs (States states, Grammar grammar, lr_type: Symbol, grammar_file: String, defines: Hash[String, String?]) -> Graph
      def self.build(states, grammar, lr_type:, grammar_file:, defines:)
        if [Encoding::BINARY, Encoding::US_ASCII].include?(grammar_file.encoding)
          grammar_file = grammar_file.dup.force_encoding(Encoding::UTF_8)
        else
          grammar_file = grammar_file.encode(Encoding::UTF_8)
        end
        raise ArgumentError, "grammar filename is not valid UTF-8" unless grammar_file.valid_encoding?

        meta = Meta.new(lrama_version: VERSION, lr_type: lr_type, grammar_file: grammar_file, defines: defines.sort.to_h)
        new(grammar).build(states, meta)
      end

      # @rbs (Grammar grammar) -> void
      def initialize(grammar)
        @grammar = grammar
        @keys = Normalizer.new(grammar)
        @shared = grammar.shared_midrules
      end

      # @rbs (States states, Meta meta) -> Graph
      def build(states, meta)
        original = states.states_in_creation_order
        @state_ids = original.each_with_index.to_h
        @unit_rules = states.eliminate_unit_rules? ? {} : nil #: Hash[Integer, Grammar::Rule?]?
        rules = @grammar.rules.map { |rule| rule_info(rule) }
        Graph.new(meta: meta, symbols: @grammar.symbols.map { |sym| symbol_info(sym) },
                  rules: rules.map(&:key), rule_info: rules,
                  states: original.map { |state| node(state, states.include?(state)) }).sort!
      end

      private

      # @rbs (String? text) -> String?
      def digest(text)
        return unless text

        # Inline expansion surrounds the inner action with generated source locations.
        text = text.gsub(/^#line [0-9]+$/, "#line") if text.include?("{ \n#line ")
        Digest::SHA256.hexdigest(text)
      end

      # @rbs (Grammar::Symbol sym) -> SymbolInfo
      def symbol_info(sym)
        prec = sym.precedence
        SymbolInfo.new(name: @keys.symbol_key(sym), kind: sym.term? ? :term : :nterm, display_name: sym.display_name,
                       parameterized: @grammar.parameterized_resolver.instantiations[sym.name]&.name,
                       tag: sym.tag&.s_value, precedence: prec && "#{prec.type} #{prec.precedence}",
                       printer: digest(sym.printer&.token_code&.s_value), destructor: digest(sym.destructor&.token_code&.s_value))
      end

      # @rbs (Grammar::Rule rule) -> RuleInfo
      def rule_info(rule)
        prec = rule.precedence_sym
        # Match the representation used by --only-preprocess for shared midrule actions.
        code = @shared.include?(rule.lhs) ? rule.translated_code(@grammar) : rule.normalized_code(@grammar)
        # --only-preprocess can add an empty action, which behaves like no action.
        code = nil if code && code.b.strip.empty?
        RuleInfo.new(id: rule.id, key: @keys.rule_key(rule), lhs: @keys.symbol_key(rule.lhs),
                     rhs: rule.rhs.map { |sym| @keys.symbol_key(sym) },
                     action: digest(code), prec: prec && @keys.symbol_key(prec))
      end

      # @rbs (State state, bool reported) -> Node
      def node(state, reported)
        unconditional = state.reduces.size == 1 && state.term_transitions.empty?
        default = state.default_reduction_rule
        resolutions = state.resolved_conflicts.map do |resolved|
          Resolution.new(symbol: @keys.symbol_key(resolved.symbol), rule: @keys.rule_key(resolved.reduce.rule),
                         which: resolved.which, by_precedence: resolved.resolved_by_precedence)
        end
        Node.new(
          id: @state_ids.fetch(state), report_id: reported ? state.id : nil,
          accessing_symbol: @keys.symbol_key(state.accessing_symbol),
          kernel: state.kernels.map { |item| @keys.item_key(item) },
          transitions: state.transitions.map { |action| transition(reported ? state : nil, action) },
          reductions: state.reduces.map { |action| reduction(action, unconditional) },
          default_reduction: default && @keys.rule_key(default),
          conflicts: state.conflicts.map { |c| conflict(c) },
          resolutions: resolutions,
          split_from: state.split_state? ? @state_ids.fetch(state.lalr_isocore) : nil
        )
      end

      # @rbs (State? state, State::transition action) -> Transition
      def transition(state, action)
        shift = action.is_a?(State::Action::Shift)
        selected = !(action.is_a?(State::Action::Shift) && action.not_selected)
        destination = Context.follow_eliminated_unit_rules(state, action.to_state, @unit_rules) if selected && @unit_rules && state
        target = @state_ids.fetch(destination) if destination && !destination.equal?(action.to_state)
        Transition.new(symbol: @keys.symbol_key(action.next_sym), kind: shift ? :shift : :goto,
                       to: @state_ids.fetch(action.to_state), target: target, selected: selected)
      end

      # @rbs (State::Action::Reduce action, bool unconditional) -> Reduction
      def reduction(action, unconditional)
        unless unconditional || action.rule.initial_rule?
          tokens = action.look_ahead || raise("Missing lookahead for rule #{action.rule.id}")
          lookahead = tokens.map { |sym| @keys.symbol_key(sym) }
          selected = action.selected_look_ahead.compact.map { |sym| @keys.symbol_key(sym) }
        end
        Reduction.new(rule: @keys.rule_key(action.rule), lookahead: lookahead, selected: selected)
      end

      # @rbs (State::conflict conflict) -> Conflict
      def conflict(conflict)
        rules = if conflict.is_a?(State::ShiftReduceConflict)
          [@keys.rule_key(conflict.reduce.rule)]
        else
          [conflict.reduce1.rule, conflict.reduce2.rule].sort_by(&:id).map { |rule| @keys.rule_key(rule) }
        end
        Conflict.new(type: conflict.type, symbols: conflict.symbols.map { |sym| @keys.symbol_key(sym) }, rules: rules)
      end
    end
  end
end
