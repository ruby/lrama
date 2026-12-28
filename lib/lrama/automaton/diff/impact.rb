# rbs_inline: enabled
# frozen_string_literal: true

require_relative "impact/simulation"
require_relative "impact/lookaheads"
require_relative "impact/examples"
require_relative "impact/analysis"

module Lrama
  module Automaton
    module Diff
      module Impact
        # @rbs (Graph old, Graph current, ?result: Result?, ?scope: Array[String]?, ?mode: Symbol, ?explain: Integer, ?examples: bool, ?lookaheads: bool) -> change
        def self.compare(old, current, result: nil, scope: nil, mode: :named, explain: 0, examples: false, lookaheads: true)
          unless result
            matching = Matcher.new(old, current).match
            result = Comparator.new(old, current, matching, lookaheads: lookaheads).compare
          end
          Analysis.new(old, current, result, scope, explain).report(mode, examples, lookaheads)
        end
      end
    end
  end
end
