# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module Impact
    # @rbs!
    #   type report = Hash[Symbol, untyped]
  end
end

require_relative "impact/analysis"
require_relative "impact/trials"
require_relative "impact/command"
