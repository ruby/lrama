# rbs_inline: enabled
# frozen_string_literal: true

require "json"

module Lrama
  module Automaton
    module Diff
      module Formatter
        class Json
          # @rbs (Result result) -> void
          def initialize(result)
            @result = result
          end

          # @rbs () -> String
          def render
            summary = @result.summary
            document = {
              format: "lrama-graph-diff",
              format_version: 1,
              old: { meta: @result.old_meta.to_h, states_count: summary.old_states },
              new: { meta: @result.new_meta.to_h, states_count: summary.new_states },
              summary: summary.to_h,
              rules: @result.rules,
              symbols: @result.symbols,
              states: @result.states.map(&:to_h),
            }
            JSON.pretty_generate(document) + "\n"
          end
        end
      end
    end
  end
end
