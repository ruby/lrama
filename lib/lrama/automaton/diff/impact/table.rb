# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      module Impact
        Row = Struct.new(
          :shifts,     #: Hash[String, Integer]
          :gotos,      #: Hash[String, Integer]
          :reductions, #: Hash[String, String]
          :errors,     #: Array[String]
          :default,    #: String?
          :accept,     #: bool
          keyword_init: true
        )

        class Row
          # @rbs (String token) -> (Symbol | Integer | String | nil)
          def action(token)
            return :accept if accept
            return if errors.include?(token)
            shifts[token] || reductions[token] || default
          end

          # @rbs () -> bool
          def reads?
            !accept && !(shifts.empty? && reductions.empty? && errors.empty?)
          end
        end

        class Table
          attr_reader :eof #: String
          attr_reader :graph #: Graph
          attr_reader :nodes #: Hash[Integer, Node]
          attr_reader :rules #: Hash[String, RuleInfo]
          attr_reader :rows #: Hash[Integer, Row]
          attr_reader :terms #: Array[String]
          attr_reader :nullable #: Set[String]
          attr_reader :first, :follow #: Hash[String, Set[String]]

          # @rbs (Graph graph) -> void
          def initialize(graph)
            @graph = graph
            @nodes = graph.states_by_id
            info = graph.rule_info || raise(ArgumentError, "impact requires a version 2 snapshot")
            start = info.find { |r| r.lhs == "$accept" }
            @eof = start&.rhs&.last || raise(ArgumentError, "missing start rule in snapshot")
            @rules = info.map { |r| [r.key, r] }.to_h
            @rows = nodes.transform_values { |node| row(node) }
            @terms = graph.symbols.select { |s| s.kind == :term }.map(&:name)
            @nullable = Set.new
            @first = graph.symbols.map { |s| [s.name, Set.new] }.to_h
            @follow = graph.symbols.map { |s| [s.name, Set.new] }.to_h
            terms.each { |t| first.fetch(t) << t }
            propagate { |rule| compute_first(rule) }
            propagate { |rule| compute_follow(rule) }
          end

          private

          # Mirror Context's precedence and rule-order choices before dropping default entries.
          # @rbs (Node node) -> Row
          def row(node)
            shifts, gotos = node.transitions.select(&:selected).partition { |t| t.kind == :shift }
            errors = node.resolutions.select { |r| r.which == :error }.map(&:symbol).uniq.sort
            reductions = {} #: Hash[String, String]
            node.reductions.sort_by { |r| rules.fetch(r.rule).id }.each do |r|
              r.selected&.each { |t| reductions[t] ||= r.rule }
            end
            (shifts.map(&:symbol) + errors).each { |token| reductions.delete(token) }
            default = node.default_reduction
            reductions.delete_if { |_, rule| rule == default }
            accept = node.reductions.any? { |r| rules.fetch(r.rule).lhs == "$accept" }
            Row.new(shifts: targets(shifts), gotos: targets(gotos), reductions: reductions,
                    errors: default ? errors : [], default: default, accept: accept)
          end

          # @rbs (Array[Transition] edges) -> Hash[String, Integer]
          def targets(edges)
            edges.map { |t| [t.symbol, t.table_target] }.to_h
          end

          # @rbs () { (RuleInfo) -> bool } -> void
          def propagate
            changed = true
            while changed
              changed = false
              rules.each_value { |rule| changed = true if yield rule }
            end
          end

          # @rbs (RuleInfo rule) -> bool
          def compute_first(rule)
            tokens = first.fetch(rule.lhs)
            size = tokens.size
            empty = rule.rhs.all? do |symbol|
              tokens.merge(first.fetch(symbol))
              nullable.include?(symbol)
            end
            added = empty && nullable.add?(rule.lhs)
            !!added || size != tokens.size
          end

          # @rbs (RuleInfo rule) -> bool
          def compute_follow(rule)
            suffix = follow.fetch(rule.lhs)
            changed = false
            rule.rhs.reverse_each do |symbol|
              tokens = follow.fetch(symbol)
              size = tokens.size
              tokens.merge(suffix)
              changed = true if size != tokens.size
              start = first.fetch(symbol)
              suffix = nullable.include?(symbol) ? start | suffix : start
            end
            changed
          end
        end
      end
    end
  end
end
