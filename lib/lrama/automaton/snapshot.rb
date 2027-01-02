# rbs_inline: enabled
# frozen_string_literal: true

require "json"

module Lrama
  module Automaton
    module Snapshot
      FORMAT = "lrama-graph"
      VERSION = 2

      # @rbs (Graph graph) -> String
      def self.dump(graph)
        data = to_h(graph)
        data[:rules] = data.delete(:rule_info) || graph.rules
        JSON.pretty_generate({format: FORMAT, format_version: graph.rule_info ? VERSION : 1}.merge(data))
      end

      # @rbs (Struct[untyped] record) -> Hash[Symbol, untyped]
      def self.to_h(record)
        record.to_h.transform_values do |value|
          case value
          when Struct
            to_h(value)
          when Array
            value.map { |item| item.is_a?(Struct) ? to_h(item) : item }
          else
            value
          end
        end
      end

      # @rbs (String text) -> Graph
      def self.load(text)
        root = JSON.parse(text)
        raise ArgumentError, "expected snapshot format #{FORMAT}" unless root.is_a?(Hash) && root["format"] == FORMAT
        version = root["format_version"]
        unless VERSION.eql?(version) || 1.eql?(version)
          raise ArgumentError, "unsupported snapshot version #{version.inspect} (expected 1 or #{VERSION})"
        end
        legacy = version == 1

        meta = field(root, "meta", Hash)
        defines = field(meta, "defines", Hash)
        unless defines.values.all? { |v| v.nil? || v.is_a?(String) }
          raise ArgumentError, "invalid snapshot defines"
        end
        rules = rule_info(root) unless legacy
        graph = Graph.new(
          meta: Meta.new(lrama_version: field(meta, "lrama_version", String), grammar_file: field(meta, "grammar_file", String),
                         lr_type: enum(meta, "lr_type", %w[lalr ielr]), defines: defines.sort.to_h),
          symbols: records(root, "symbols") { |s| symbol_info(s, legacy) },
          rules: rules ? rules.map(&:key) : strings(root, "rules"),
          rule_info: rules,
          states: records(root, "states") { |s| node(s, legacy) }
        )
        validate_states(graph.states)
        validate_rules(graph, rules) if rules
        graph.sort!
      end

      # @rbs (Hash[String, untyped] root) -> Array[RuleInfo]
      def self.rule_info(root)
        rules = records(root, "rules") do |r|
          RuleInfo.new(id: field(r, "id", Integer), key: field(r, "key", String), lhs: field(r, "lhs", String),
                       rhs: strings(r, "rhs"), action: field(r, "action", String, NilClass), prec: field(r, "prec", String, NilClass))
        end
        raise ArgumentError, "invalid rule IDs in snapshot" unless rules.map(&:id).sort == (0...rules.size).to_a
        raise ArgumentError, "duplicate rule key in snapshot" unless rules.uniq(&:key).size == rules.size
        rules
      end

      # @rbs (Graph graph, Array[RuleInfo] rules) -> void
      def self.validate_rules(graph, rules)
        ids = graph.states.map(&:report_id).compact
        unless graph.states_by_id.fetch(0).report_id == 0 && ids.uniq.size == ids.size && ids.min == 0
          raise ArgumentError, "invalid report IDs in snapshot"
        end
        symbols = graph.symbols.map { |s| [s.name, s.kind] }.to_h
        raise ArgumentError, "duplicate symbol in snapshot" if symbols.size != graph.symbols.size
        rules.each do |rule|
          unless symbols[rule.lhs] == :nterm && rule.rhs.all? { |sym| symbols.key?(sym) }
            raise ArgumentError, "unknown symbol in rule #{rule.id}"
          end
        end
        keys = graph.rules.to_set
        graph.states.each do |state|
          state.transitions.each do |edge|
            expected = edge.kind == :shift ? :term : :nterm
            raise ArgumentError, "invalid transition symbol #{edge.symbol}" unless symbols[edge.symbol] == expected
          end
          names = state.reductions.map(&:rule)
          names << state.default_reduction if state.default_reduction
          raise ArgumentError, "unknown rule in state #{state.id}" unless names.all? { |key| keys.include?(key) }
        end
      end

      # @rbs (Hash[String, untyped] data, bool legacy) -> SymbolInfo
      def self.symbol_info(data, legacy)
        symbol = SymbolInfo.new(name: field(data, "name", String), kind: enum(data, "kind", %w[term nterm]),
                                display_name: field(data, "display_name", String))
        return symbol if legacy

        symbol.parameterized = field(data, "parameterized", String, NilClass) if data.key?("parameterized")
        symbol.tag = field(data, "tag", String, NilClass)
        symbol.precedence = field(data, "precedence", String, NilClass)
        symbol.printer = field(data, "printer", String, NilClass)
        symbol.destructor = field(data, "destructor", String, NilClass)
        symbol
      end

      # @rbs (Hash[String, untyped] data, bool legacy) -> Node
      def self.node(data, legacy)
        Node.new(
          id: field(data, "id", Integer),
          report_id: legacy ? nil : field(data, "report_id", Integer, NilClass),
          accessing_symbol: field(data, "accessing_symbol", String),
          kernel: strings(data, "kernel"),
          transitions: records(data, "transitions") do |t|
            Transition.new(symbol: field(t, "symbol", String), kind: enum(t, "kind", %w[shift goto]),
                           target: legacy ? nil : field(t, "target", Integer, NilClass),
                           to: field(t, "to", Integer), selected: field(t, "selected", TrueClass, FalseClass))
          end,
          reductions: records(data, "reductions") do |r|
            Reduction.new(rule: field(r, "rule", String), lookahead: strings(r, "lookahead", nullable: true),
                          selected: strings(r, "selected", nullable: true))
          end,
          default_reduction: field(data, "default_reduction", String, NilClass),
          conflicts: records(data, "conflicts") do |c|
            type = enum(c, "type", %w[shift_reduce reduce_reduce])
            rules = strings(c, "rules")
            raise ArgumentError, "invalid rules for #{type} conflict" unless rules.size == (type == :shift_reduce ? 1 : 2)
            Conflict.new(type: type, symbols: strings(c, "symbols"), rules: rules)
          end,
          resolutions: records(data, "resolutions") do |r|
            Resolution.new(symbol: field(r, "symbol", String), rule: field(r, "rule", String),
                           which: enum(r, "which", %w[shift reduce error]), by_precedence: field(r, "by_precedence", TrueClass, FalseClass))
          end,
          split_from: field(data, "split_from", Integer, NilClass)
        )
      end

      # @rbs (Array[Node] states) -> void
      def self.validate_states(states)
        ids = states.map(&:id).to_set
        raise ArgumentError, "snapshot has no initial state 0" unless ids.include?(0)
        raise ArgumentError, "duplicate state ID in snapshot" if ids.size != states.size

        states.each do |state|
          raise ArgumentError, "invalid state ID #{state.id}" if state.id.negative?
          if state.transitions.uniq(&:symbol).size != state.transitions.size
            raise ArgumentError, "duplicate transition symbol in state #{state.id}"
          end
          if state.reductions.uniq(&:rule).size != state.reductions.size
            raise ArgumentError, "duplicate reduction rule in state #{state.id}"
          end
          targets = state.transitions.map(&:to) + state.transitions.map(&:target).compact
          targets << state.split_from if state.split_from
          targets.each do |id|
            raise ArgumentError, "unknown state #{id} referenced by state #{state.id}" unless ids.include?(id)
          end
        end
      end

      # @rbs (Hash[String, untyped] data, String key, *Class types) -> untyped
      def self.field(data, key, *types)
        value = data.fetch(key) { raise ArgumentError, "missing snapshot field #{key}" }
        raise ArgumentError, "invalid snapshot field #{key}" unless types.any? { |type| value.is_a?(type) }
        value
      end

      # @rbs [T] (Hash[String, untyped] data, String key) { (Hash[String, untyped]) -> T } -> Array[T]
      def self.records(data, key)
        field(data, key, Array).map do |entry|
          raise ArgumentError, "expected an object in #{key}" unless entry.is_a?(Hash)
          yield entry
        end
      end

      # @rbs (Hash[String, untyped] data, String key) -> Array[String]
      #    | (Hash[String, untyped] data, String key, nullable: bool) -> Array[String]?
      def self.strings(data, key, nullable: false)
        return if nullable && data.fetch(key).nil?
        values = field(data, key, Array)
        raise ArgumentError, "expected strings in #{key}" unless values.all? { |v| v.is_a?(String) }
        values
      end

      # @rbs (Hash[String, untyped] data, String key, Array[String] allowed) -> Symbol
      def self.enum(data, key, allowed)
        value = field(data, key, String)
        raise ArgumentError, "invalid snapshot #{key}: #{value.inspect}" unless allowed.include?(value)
        value.to_sym
      end

      private_class_method :rule_info, :validate_rules, :symbol_info, :node, :validate_states, :field, :records, :strings, :enum
    end
  end
end
