# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Grammar
    class Parameterized
      class Resolver
        # Bound growing recursive calls such as nest(list(X)) before they exhaust the Ruby stack.
        MAX_INSTANCE_SIZE = 200 #: Integer

        attr_reader :inline_counter #: Counter
        attr_accessor :locations #: bool
        attr_accessor :union_defined #: bool
        attr_accessor :declared_tags #: Hash[String, Lexer::Token::Tag?]
        attr_accessor :inline_tags #: Hash[String, Lexer::Token::Tag?]
        attr_reader :inline_midrules #: Hash[Lexer::Location, String]
        attr_reader :midrule_builders #: Hash[Node::RuleRhs::Action, RuleBuilder]
        attr_reader :rules #: Array[Rule]
        attr_reader :instantiations #: Hash[String, Node::RuleRhs::InstantiateRule]
        attr_reader :reserved_names #: Set[String]

        # @rbs!
        #   @created_lhs: Hash[String, [Grammar::Symbol::Id, Lexer::Token::Tag?]]
        #   @last_rules: Hash[String, Hash[Integer, Rule]]?

        # @rbs () -> void
        def initialize
          @inline_counter = Counter.new(1)
          @locations = false
          @union_defined = false
          @declared_tags = {}
          @inline_tags = {}
          @inline_midrules = {}
          @midrule_builders = Hash.new.compare_by_identity
          @rules = []
          @instantiations = {}
          @reserved_names = Set.new
          @created_lhs = {}
        end

        # @rbs (Rule rule) -> Array[Rule]
        def add_rule(rule)
          @last_rules = nil
          @rules << rule
        end

        # @rbs (Array[Rule] rules) -> Array[Rule]
        def rules=(rules)
          @last_rules = nil
          @rules = rules
        end

        # @rbs (Node::RuleRhs::InstantiateRule instantiate_rule) -> Rule?
        def find_rule(instantiate_rule)
          select_rules(@rules, instantiate_rule).last
        end

        # @rbs (Rule rule, Array[Node::RuleRhs::value] args) -> Binding
        def bind(rule, args)
          Binding.new(rule.parameters, args, self)
        end

        # @rbs (String name) -> bool
        def applicable?(name)
          @rules.any? { |rule| rule.name == name && !rule.parameters.empty? }
        end

        # @rbs (String name, Integer count) -> bool
        def accepts?(name, count)
          @rules.any? { |rule| rule.name == name && rule.required_parameters_count == count }
        end

        # @rbs (String name, Integer count) -> String
        def arity_message(name, count)
          counts = @rules.select { |rule| rule.name == name && !rule.parameters.empty? }.map(&:required_parameters_count).uniq.sort
          expected = [counts[0...-1].to_a.join(", "), counts.last.to_s].reject(&:empty?).join(" or ")
          "`#{name}` takes #{expected} argument#{"s" unless counts == [1]}, but #{count} #{count == 1 ? "is" : "are"} given"
        end

        # The last definition of a name and arity wins, so a grammar can replace
        # an inline rule of the standard library with an ordinary one.
        #
        # @rbs (Node::RuleRhs::value node) -> Rule?
        def find_inline(node)
          validate_size(node)
          arity = node.is_a?(Node::RuleRhs::InstantiateRule) ? node.args.length : 0
          find_inline_by_name(node.name, arity)
        end

        # @rbs (String name, Integer arity) -> Rule?
        def find_inline_by_name(name, arity)
          rule = last_rules.dig(name, arity)
          rule if rule&.inline?
        end

        # @rbs (Node::RuleRhs::value node, Rule rule) -> Lexer::Token::Tag?
        def explicit_tag(node, rule)
          tag = node.lhs_tag if node.is_a?(Node::RuleRhs::InstantiateRule)
          tag || rule.tag || (declared_tags[rule.name] if rule.parameters.empty?)
        end

        # The type of a symbol or of the use of a rule. Without a type of its own, a rule has
        # the type of the values which its alternatives only pass on, if they agree.
        #
        # @rbs (Node::RuleRhs::value node) -> Lexer::Token::Tag?
        def value_tag(node)
          common_tag(value_tags(node, Set.new))
        end

        # @rbs (Rule rule) -> Lexer::Token::Tag?
        def rule_tag(rule)
          rule.tag || declared_tags[rule.name] || common_tag(forwarded_tags(rule, [], Set.new))
        end

        # @rbs (Node::RuleRhs::InstantiateRule node) -> Grammar::Symbol::Id?
        def created_lhs(node)
          expression = node.expression
          lhs, previous_tag = @created_lhs[expression]
          tag = node.lhs_tag
          return lhs if !lhs || !tag || previous_tag == tag

          previous = @instantiations.fetch(lhs.name)
          message = node.location.generate_error_message("Conflicting tag #{tag.s_value} for parameterized rule instance `#{expression}`")
          note = previous_tag ? "previous instantiation has tag #{previous_tag.s_value}" : "previous instantiation has no tag"
          raise ParseError, "#{message}\n#{previous.location.generate_error_message(note)}"
        end

        # @rbs (Node::RuleRhs::InstantiateRule node, String base) -> [Grammar::Symbol::Id, Lexer::Token::Tag?]
        def create_lhs(node, base)
          name = base
          suffix = 2
          while @reserved_names.include?(name) || @instantiations.key?(name)
            name = "#{base}_#{suffix}"
            suffix += 1
          end
          tag = declared_tags[name]
          if tag && (explicit = node.lhs_tag) && explicit != tag
            message = node.location.generate_error_message("Conflicting tag #{explicit.s_value} for parameterized rule instance `#{node.expression}`")
            note = tag.location.generate_error_message("`#{name}` declared with tag #{tag.s_value}")
            raise ParseError, "#{message}\n#{note}"
          end

          lhs = Grammar::Symbol::Id.new(name: name, kind: :ident)
          tag ||= value_tag(node)
          @instantiations[name] = node
          @created_lhs[node.expression] = [lhs, tag]
        end

        # @rbs () -> Array[Rule]
        def redefined_rules
          @rules.select { |rule| @rules.count { |r| r.name == rule.name && r.required_parameters_count == rule.required_parameters_count } > 1 }
        end

        private

        # @rbs (Node::RuleRhs::value node) -> void
        def validate_size(node)
          return unless node.is_a?(Node::RuleRhs::InstantiateRule) && node.size > MAX_INSTANCE_SIZE

          raise node.location.generate_error_message("Expansion of parameterized rule `#{node.name}` exceeds #{MAX_INSTANCE_SIZE} symbols")
        end

        # @rbs (Array[Lexer::Token::Tag] tags) -> Lexer::Token::Tag?
        def common_tag(tags)
          tags.first if tags.uniq(&:member).one?
        end

        # Visit each use once, because alternatives can reach the same use on many paths.
        #
        # @rbs (Node::RuleRhs::value node, Set[String] visited) -> Array[Lexer::Token::Tag]
        def value_tags(node, visited)
          validate_size(node)
          args = (node.args if node.is_a?(Node::RuleRhs::InstantiateRule)).to_a
          rule = last_rules.dig(node.name, args.length)
          tag = rule ? explicit_tag(node, rule) : declared_tags[node.name]
          return [tag] if tag
          return [] unless rule && visited.add?(node.is_a?(Node::RuleRhs::InstantiateRule) ? node.expression : node.name)

          forwarded_tags(rule, args, visited)
        end

        # @rbs (Rule rule, Array[Node::RuleRhs::value] args, Set[String] visited) -> Array[Lexer::Token::Tag]
        def forwarded_tags(rule, args, visited)
          bindings = bind(rule, args)
          rule.rhs.flat_map do |rhs|
            symbol = rhs.forwarded_value(rule.name)&.last
            symbol ? value_tags(bindings.resolve_symbol(symbol), visited) : []
          end
        end

        # @rbs () -> Hash[String, Hash[Integer, Rule]]
        def last_rules
          @last_rules ||= begin
            by_name = {} #: Hash[String, Hash[Integer, Rule]]
            @rules.each { |rule| (by_name[rule.name] ||= {})[rule.required_parameters_count] = rule }
            by_name
          end
        end

        # @rbs (Array[Rule] rules, Node::RuleRhs::InstantiateRule instantiate_rule) -> Array[Rule]
        def select_rules(rules, instantiate_rule)
          name = instantiate_rule.name
          rules = rules.select { |rule| rule.name == name && !rule.parameters.empty? }
          raise instantiate_rule.location.generate_error_message("Parameterized rule does not exist. `#{name}`") if rules.empty?

          matched = rules.select { |rule| !rule.inline? && rule.required_parameters_count == instantiate_rule.args.count }
          return matched unless matched.empty?

          raise instantiate_rule.location.generate_error_message("Invalid number of arguments. #{arity_message(name, instantiate_rule.args.count)}")
        end
      end
    end
  end
end
