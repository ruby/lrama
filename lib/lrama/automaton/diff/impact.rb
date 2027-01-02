# rbs_inline: enabled
# frozen_string_literal: true

require_relative "impact/table"
require_relative "impact/cover"
require_relative "impact/lookaheads"
require_relative "impact/analysis"

module Lrama
  module Automaton
    module Diff
      module Impact
        # @rbs (Graph old, Graph current) -> [Table, Table]
        def self.tables(old, current)
          raise ArgumentError, "impact requires snapshots with structured rules" unless old.rule_info && current.rule_info
          [Table.new(old), Table.new(current)]
        end

        # @rbs (Graph old, Graph current, ?tables: [Table, Table]?, ?result: Result?, ?scope: Array[String]?, ?lookaheads: bool, ?actions: bool, ?explain: Integer?) -> change
        def self.compare(old, current, tables: nil, result: nil, scope: nil, lookaheads: true, actions: true, explain: nil)
          tables ||= self.tables(old, current)
          unless result
            matching = Matcher.new(old, current).match
            result = Comparator.new(old, current, matching, tables: tables, lookaheads: lookaheads, actions: actions).compare
          end
          Analysis.new(tables.fetch(0), tables.fetch(1), result, scope).report(lookaheads, explain)
        end
      end
    end
  end
end
