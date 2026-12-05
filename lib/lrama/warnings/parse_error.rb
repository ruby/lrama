# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Warnings
    class ParseError
      # @rbs (Lrama::Logger logger) -> void
      def initialize(logger)
        @logger = logger
      end

      # @rbs (Lrama::Grammar grammar) -> void
      def warn(grammar)
        return unless grammar.define.key?("parse.error")

        value = grammar.define["parse.error"]
        return if %w[simple detailed verbose custom].include?(value)

        @logger.warn("invalid value for parse.error: #{value.inspect}; expected simple, detailed, verbose or custom")
      end
    end
  end
end
