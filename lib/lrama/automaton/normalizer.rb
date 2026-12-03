# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    class Normalizer
      # @rbs (Grammar grammar) -> void
      def initialize(grammar)
        @midrule_keys = {} #: Hash[Integer, String]
        @rule_keys = {} #: Hash[Integer, String]
        @duplicate_suffixes = {} #: Hash[Integer, String]
        symbols = Hash.new(0) #: Hash[String, Integer]
        rules = Hash.new(0) #: Hash[String, Integer]

        # Earlier midrule actions in the same production already have a normalized name.
        grammar.rules.sort_by(&:id).each do |rule|
          if rule.lhs.midrule?
            parent = rule.original_rule
            prefix = parent.rhs.take(rule.position_in_original_rule_rhs).map { |sym| symbol_key(sym) }
            marker = rule.lhs.name.start_with?("$@") ? "$@" : "@"
            key = "#{marker}{#{["#{symbol_key(parent.lhs)}:", *prefix].join(' ')}}"
            symbols[key] += 1
            @midrule_keys[rule.lhs.number] = symbols[key] == 1 ? key : "#{key}##{symbols[key]}"
          end

          rhs = rule.empty_rule? ? "ε" : rule.rhs.map { |sym| symbol_key(sym) }.join(" ")
          base = "#{symbol_key(rule.lhs)}: #{rhs}"
          rules[base] += 1
          @duplicate_suffixes[rule.id] = "##{rules[base]}" if rules[base] > 1
          @rule_keys[rule.id] = "#{base}#{@duplicate_suffixes[rule.id]}"
        end
      end

      # @rbs (Grammar::Symbol symbol) -> String
      def symbol_key(symbol)
        @midrule_keys[symbol.number] || symbol.name
      end

      # @rbs (Grammar::Rule rule) -> String
      def rule_key(rule)
        @rule_keys.fetch(rule.id)
      end

      # @rbs (State::Item item) -> String
      def item_key(item)
        dotted = if item.empty_rule?
          "ε •"
        else
          item.rhs.map { |sym| symbol_key(sym) }.insert(item.position, "•").join(" ")
        end
        "#{symbol_key(item.lhs)}: #{dotted}#{@duplicate_suffixes[item.rule_id]}"
      end
    end
  end
end
