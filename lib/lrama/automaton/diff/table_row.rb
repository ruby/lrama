# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Automaton
    module Diff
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

      class TableRow
        attr_reader :rows #: Hash[Integer, Row]
        attr_reader :rules #: Hash[String, RuleInfo]

        # Impact reuses these rows. Ordinary comparisons only build the requested row.
        # @rbs (Graph graph, ?Hash[Integer, Node] nodes) -> void
        def initialize(graph, nodes = {})
          @rules = (graph.rule_info || raise(ArgumentError, "expected structured rules")).map { |r| [r.key, r] }.to_h
          @rows = nodes.transform_values { |node| build(node) }
        end

        # @rbs (Node node, ?Hash[Integer, Integer]? pairs) -> Row
        def row(node, pairs = nil)
          raw = rows.fetch(node.id) { build(node) }
          return raw unless pairs

          copy = rows.key?(node.id) ? raw.dup : raw
          copy.shifts = raw.shifts.transform_values { |id| pairs.fetch(id, -1) }
          copy.gotos = raw.gotos.transform_values { |id| pairs.fetch(id, -1) }
          copy
        end

        private

        # @rbs (Node node) -> Row
        def build(node)
          if node.reductions.any? { |r| rules.fetch(r.rule).lhs == "$accept" }
            return Row.new(accept: true, shifts: {}, gotos: {}, reductions: {}, errors: [])
          end

          shifts = {} #: Hash[String, Integer]
          gotos = {} #: Hash[String, Integer]
          node.transitions.each do |edge|
            targets = edge.kind == :shift ? shifts : gotos
            targets[edge.symbol] = edge.table_target if edge.selected
          end
          errors = node.resolutions.select { |r| r.which == :error }.map(&:symbol).uniq.sort
          reductions = {} #: Hash[String, String]
          # Context gives shifts and explicit errors precedence over the first reduction.
          node.reductions.sort_by { |r| rules.fetch(r.rule).id }.each do |r|
            r.selected&.each { |token| reductions[token] ||= r.rule }
          end
          default = node.default_reduction
          reductions.delete_if { |token, rule| rule == default || shifts.key?(token) || errors.include?(token) }
          Row.new(shifts: shifts, gotos: gotos, reductions: reductions,
                  errors: default ? errors : [], default: default, accept: false)
        end
      end
    end
  end
end
