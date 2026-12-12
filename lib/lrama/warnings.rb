# rbs_inline: enabled
# frozen_string_literal: true

require_relative 'warnings/conflicts'
require_relative 'warnings/implicit_empty'
require_relative 'warnings/mixed_references'
require_relative 'warnings/name_conflicts'
require_relative 'warnings/parse_error'
require_relative 'warnings/redefined_rules'
require_relative 'warnings/required'
require_relative 'warnings/token_redeclarations'
require_relative 'warnings/useless_precedence'

module Lrama
  class Warnings
    # @rbs (Logger logger, bool warnings) -> void
    def initialize(logger, warnings)
      @logger = logger
      @warnings = warnings
      @conflicts = Conflicts.new(logger, warnings)
      @implicit_empty = ImplicitEmpty.new(logger, warnings)
      @mixed_references = MixedReferences.new(logger, warnings)
      @name_conflicts = NameConflicts.new(logger, warnings)
      @parse_error = ParseError.new(logger)
      @redefined_rules = RedefinedRules.new(logger, warnings)
      @required = Required.new(logger, warnings)
      @token_redeclarations = TokenRedeclarations.new(logger)
      @useless_precedence = UselessPrecedence.new(logger, warnings)
    end

    # @rbs (Lrama::Grammar grammar, Lrama::States states) -> void
    def warn(grammar, states)
      @token_redeclarations.warn(grammar)
      @conflicts.warn(states)
      @implicit_empty.warn(grammar)
      @mixed_references.warn(grammar)
      @name_conflicts.warn(grammar)
      @parse_error.warn(grammar)
      @redefined_rules.warn(grammar)
      @required.warn(grammar)
      @useless_precedence.warn(grammar, states)
    end

    # @rbs (Lrama::Grammar grammar) -> void
    def warn_inline_midrules(grammar)
      return unless @warnings

      grammar.parameterized_resolver.inline_midrules.each do |location, name|
        message = "inline rule '#{name}' uses an additional reduction to provide a value or location to a midrule action"
        @logger.warn(location.generate_error_message(message).chomp)
      end
    end
  end
end
