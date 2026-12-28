# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Grammar
    class Parameterized
      class Rhs
        attr_accessor :location #: Lexer::Location?
        attr_accessor :explicit_empty #: bool
        attr_reader :rhs #: Array[Node::RuleRhs::value | Node::RuleRhs::Action]
        attr_accessor :action #: Node::RuleRhs::Action?
        attr_accessor :precedence_sym #: Grammar::Symbol?

        # @rbs () -> void
        def initialize
          @rhs = []
          @action = nil
          @precedence_sym = nil
          @explicit_empty = false
        end

        # @rbs () -> Array[Node::RuleRhs::value]
        def symbols
          rhs.map { |node| node unless node.is_a?(Node::RuleRhs::Action) }.compact
        end

        # Position and symbol whose value the action only passes on, as in `{ $$ = $2; }`.
        #
        # @rbs (String rule_name) -> [Integer, Node::RuleRhs::value]?
        def forwarded_value(rule_name)
          source = forwarding_reference(rule_name)
          return unless source

          position = source_position(source, rule_name)
          return unless position && position.between?(1, rhs.size)

          symbol = rhs.fetch(position - 1)
          [position, symbol] unless symbol.is_a?(Node::RuleRhs::Action)
        end

        # Arguments can share a name, as in `pair(A, A)`, so find what a name refers to
        # while the parameters still tell the symbols apart.
        #
        # @rbs (Grammar::Binding bindings, Node::RuleRhs::Action action) -> Node::RuleRhs::Action
        def resolve_action(bindings, action)
          resolved_code = Lexer::Token::UserCode.new(s_value: action.code.s_value, location: action.code.location)
          var_to_arg = symbols.map { |symbol| [symbol.name, bindings.resolve_symbol(symbol).name] }.to_h
          resolved_code.references.each do |ref|
            position = source_position(ref, "$")
            ref.number = position if position
            ref.name = var_to_arg.fetch(ref.name, ref.name) if ref.name
          end

          Node::RuleRhs::Action.new(
            code: resolved_code,
            alias_name: action.alias_name,
            tag: action.tag,
            location: action.location
          )
        end

        private

        # @rbs (String rule_name) -> Reference?
        def forwarding_reference(rule_name)
          code = action&.code
          return unless code && code.references.size == 2
          return unless code.references.all? { |ref| ref.type == :dollar && !ref.ex_tag }
          return unless ["$", rule_name].include?(code.references.fetch(0).name)
          return unless code.replace_references { "VALUE" }.match?(/\A\s*VALUE\s*=\s*VALUE\s*;?\s*\z/)

          code.references.fetch(1)
        end

        # @rbs (Reference source, String rule_name) -> Integer?
        def source_position(source, rule_name)
          position = source.number
          name = source.name
          return position unless name
          return if ["$", rule_name].include?(name)

          rhs.each_with_index do |node, index|
            next unless node.alias_name == name || (!node.is_a?(Node::RuleRhs::Action) && node.name == name)
            return if position

            position = index + 1
          end
          position
        end
      end
    end
  end
end
