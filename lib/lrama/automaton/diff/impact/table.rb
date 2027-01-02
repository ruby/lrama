# rbs_inline: enabled
# frozen_string_literal: true

require_relative "../table_row"

module Lrama
  module Automaton
    module Diff
      module Impact
        class Table < TableRow
          attr_reader :eof #: String
          attr_reader :graph #: Graph
          attr_reader :nodes #: Hash[Integer, Node]
          attr_reader :terms #: Array[String]
          attr_reader :reported #: Hash[Integer, Node]
          attr_reader :rules_by_lhs #: Hash[String, Array[RuleInfo]]
          attr_reader :nullable #: Set[String]

          # @rbs () -> Hash[Integer, Integer]
          def direct_reads
            return @direct_reads if @direct_reads

            indexes = terms.each_with_index.to_h
            @direct_reads = nodes.transform_values do |node|
              node.transitions.reduce(0) do |bits, edge|
                edge.kind == :shift ? bits | (1 << indexes.fetch(edge.symbol)) : bits
              end
            end
          end

          # @rbs () -> bool
          def optimized?
            nodes.each_value.any? { |node| node.transitions.any?(&:target) }
          end

          # @rbs (Graph graph) -> void
          def initialize(graph)
            @graph = graph
            @nodes = graph.states_by_id
            super(graph, @nodes)
            @reported = nodes.select { |_, node| node.report_id }
            @rules_by_lhs = rules.values.group_by(&:lhs)
            start = rules_by_lhs["$accept"]&.first
            @eof = start&.rhs&.last || raise(ArgumentError, "missing start rule in snapshot")
            @terms = graph.symbols.select { |s| s.kind == :term }.map(&:name)
            @nullable = Set.new
            loop do
              size = nullable.size
              rules.each_value { |rule| nullable << rule.lhs if rule.rhs.all? { |sym| nullable.include?(sym) } }
              break if nullable.size == size
            end
          end
        end
      end
    end
  end
end
