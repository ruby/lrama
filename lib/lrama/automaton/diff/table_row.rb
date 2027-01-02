# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
      class TableRow
        # @rbs!
        #   @rules: Hash[String, RuleInfo]
        #   type actions = Hash[String, Integer | String | :error]
        #   type row = :accept | [String?, actions, Hash[String, Integer]]

        # @rbs (Graph graph) -> void
        def initialize(graph)
          @rules = (graph.rule_info || raise(ArgumentError, "expected structured rules")).map { |r| [r.key, r] }.to_h
        end

        # @rbs (Node node, ?Hash[Integer, Integer]? pairs) -> row
        def row(node, pairs = nil)
          return :accept if node.reductions.any? { |r| @rules.fetch(r.rule).lhs == "$accept" }

          actions = {} #: actions
          gotos = {} #: Hash[String, Integer]
          node.transitions.each do |edge|
            next unless edge.selected
            target = edge.table_target
            entries = edge.kind == :shift ? actions : gotos
            entries[edge.symbol] = pairs ? pairs.fetch(target, -1) : target
          end
          node.resolutions.each { |r| actions[r.symbol] = :error if r.which == :error }

          # As in Context, shifts and errors take precedence, then the first reduction wins.
          node.reductions.sort_by { |r| @rules.fetch(r.rule).id }.each do |reduction|
            reduction.selected&.each { |token| actions[token] ||= reduction.rule }
          end
          default = node.default_reduction
          actions.delete_if { |_, action| action == (default || :error) }
          [default, actions, gotos]
        end
      end
    end
  end
end
