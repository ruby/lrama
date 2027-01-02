# rbs_inline: enabled
# frozen_string_literal: true

require_relative "../../../erb"
require_relative "impact"

module Lrama
  module Automaton
    module Diff
      module Formatter
        class ImpactHtml < Impact
          # @rbs () -> String
          def html
            file = File.expand_path("../../../../../template/impact.html.erb", File.dirname(__FILE__))
            ERB.render(file, report: @report, sections: sections(include_states: false), states: @states,
                       groups: nonterminals, formatter: self)
          end
        end
      end
    end
  end
end
