# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Grammar
    class Binding
      # @rbs @actual_args: Array[Node::RuleRhs::value]
      # @rbs @resolver: Parameterized::Resolver
      # @rbs @param_to_arg: Hash[String, Node::RuleRhs::value?]

      # @rbs (Array[Lexer::Token::Base] params, Array[Node::RuleRhs::value] actual_args, Parameterized::Resolver resolver) -> void
      def initialize(params, actual_args, resolver)
        @actual_args = actual_args
        @resolver = resolver
        @param_to_arg = build_param_to_arg(params, @actual_args)
      end

      # @rbs (Node::RuleRhs::value sym) -> Node::RuleRhs::value
      def resolve_symbol(sym)
        case sym
        when Node::RuleRhs::InstantiateRule
          create_instantiate_rule(sym)
        when Node::RuleRhs::Symbol
          find_arg_for_param(sym)
        else
          raise "Unknown parameterized rule symbol: #{sym}"
        end
      end

      # @rbs (Node::RuleRhs::InstantiateRule instantiate_rule) -> String
      def concatenated_args_str(instantiate_rule)
        "#{instantiate_rule.name}_#{format_args(instantiate_rule)}"
      end

      private

      # @rbs (Node::RuleRhs::InstantiateRule sym) -> Node::RuleRhs::InstantiateRule
      def create_instantiate_rule(sym)
        Node::RuleRhs::InstantiateRule.new(
          name: resolve_rule_name(sym),
          alias_name: sym.alias_name,
          location: sym.location,
          args: resolve_args(sym.args),
          lhs_tag: sym.lhs_tag
        )
      end

      # A parameter may stand for a rule and be applied: `F(X)`. One which stands for a symbol
      # does not hide a rule of the same name, which a suffix such as `X*` may also call.
      #
      # @rbs (Node::RuleRhs::InstantiateRule sym) -> String
      def resolve_rule_name(sym)
        arg = @param_to_arg[sym.name]
        return sym.name unless arg
        if arg.is_a?(Node::RuleRhs::Symbol) && @resolver.applicable?(arg.name)
          count = sym.args.count
          return arg.name if @resolver.accepts?(arg.name, count)

          raise arg.location.generate_error_message("The argument for '#{sym.name}' is called with #{count} argument#{"s" unless count == 1}. #{@resolver.arity_message(arg.name, count)}")
        end
        return sym.name if @resolver.applicable?(sym.name)

        raise arg.location.generate_error_message("The argument for '#{sym.name}' must be the name of a parameterized rule.")
      end

      # @rbs (Array[Node::RuleRhs::value]) -> Array[Node::RuleRhs::value]
      def resolve_args(args)
        args.map { |arg| resolve_symbol(arg) }
      end

      # @rbs (Node::RuleRhs::Symbol sym) -> Node::RuleRhs::value
      def find_arg_for_param(sym)
        if (arg = @param_to_arg[sym.name])
          case arg
          when Node::RuleRhs::InstantiateRule
            Node::RuleRhs::InstantiateRule.new(
              name: arg.name,
              alias_name: sym.alias_name,
              location: arg.location,
              args: arg.args,
              lhs_tag: arg.lhs_tag
            )
          when Node::RuleRhs::Symbol
            Node::RuleRhs::Symbol.new(
              token: arg.token,
              alias_name: sym.alias_name,
              location: arg.location
            )
          else
            raise "Unknown parameterized rule argument: #{arg}"
          end
        else
          sym
        end
      end

      # @rbs (Array[Lexer::Token::Base] params, Array[Node::RuleRhs::value] actual_args) -> Hash[String, Node::RuleRhs::value?]
      def build_param_to_arg(params, actual_args)
        params.zip(actual_args).map do |param, arg|
          [param.s_value, arg]
        end.to_h
      end

      # @rbs (Node::RuleRhs::InstantiateRule instantiate_rule) -> String
      def format_args(instantiate_rule)
        instantiate_rule_arg_names(instantiate_rule).join('_')
      end

      # @rbs (Node::RuleRhs::InstantiateRule instantiate_rule) -> Array[String]
      def instantiate_rule_arg_names(instantiate_rule)
        # The arguments belong to the caller, so this rule's parameters do not apply to them.
        instantiate_rule.args.flat_map do |arg|
          arg.is_a?(Node::RuleRhs::InstantiateRule) ? [arg.name] + arg.args.map(&:name) : [arg.name]
        end
      end
    end
  end
end
