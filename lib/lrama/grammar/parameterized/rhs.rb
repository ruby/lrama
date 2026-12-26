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

        # Position of the symbol whose value the action only passes on, as in `{ $$ = $2; }`.
        #
        # @rbs (String rule_name) -> Integer?
        def forwarded_position(rule_name)
          code = action&.code
          return unless code

          target, source = code.references
          return unless target && source && code.references.size == 2
          return unless [target, source].all? { |ref| ref.type == :dollar && !ref.ex_tag } && ["$", rule_name].include?(target.name)
          return unless code.replace_references { |ref| ref.equal?(target) ? "TARGET" : "SOURCE" }.match?(/\A\s*TARGET\s*=\s*SOURCE\s*;?\s*\z/)

          position = source.number
          if (name = source.name)
            return if name == rule_name || name == "$"

            rhs.each_with_index do |node, index|
              next unless node.alias_name == name || (!node.is_a?(Node::RuleRhs::Action) && node.name == name)
              return if position

              position = index + 1
            end
          end
          position if position&.between?(1, rhs.size) && !rhs[position - 1].is_a?(Node::RuleRhs::Action)
        end

        # @rbs (String rule_name) -> Node::RuleRhs::value?
        def forwarded_symbol(rule_name)
          position = forwarded_position(rule_name)
          symbol = rhs[position - 1] if position
          symbol unless symbol.is_a?(Node::RuleRhs::Action)
        end

        # @rbs (Grammar::Binding bindings, Node::RuleRhs::Action action) -> Node::RuleRhs::Action
        def resolve_action(bindings, action)
          resolved_code = Lexer::Token::UserCode.new(s_value: action.code.s_value, location: action.code.location)
          var_to_arg = {} #: Hash[String, String]
          symbols.each do |sym|
            resolved_sym = bindings.resolve_symbol(sym)
            if resolved_sym != sym
              var_to_arg[sym.name] = resolved_sym.name
            end
          end

          var_to_arg.each do |var, arg|
            resolved_code.references.each do |ref|
              if ref.name == var
                ref.name = arg
              end
            end
          end

          Node::RuleRhs::Action.new(
            code: resolved_code,
            alias_name: action.alias_name,
            tag: action.tag,
            location: action.location
          )
        end
      end
    end
  end
end
