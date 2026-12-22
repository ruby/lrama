# rbs_inline: enabled
# frozen_string_literal: true

require_relative "error_reporting/error"

module Lrama
  module ErrorReporting
    autoload :Command, File.expand_path("error_reporting/command", File.dirname(__FILE__))
    autoload :GrammarView, File.expand_path("error_reporting/grammar_view", File.dirname(__FILE__))

    # @rbs (String path, Grammar grammar, GrammarView view, ?warnings: bool) -> Codegen::C
    def self.compile(path, grammar, view, warnings: true)
      require_relative "error_reporting/syntax/parser"
      require_relative "error_reporting/machine"
      require_relative "error_reporting/codegen/c"
      require_relative "error_reporting/coverage"

      if grammar.define.key?("parse.error") && !grammar.parse_error_custom?
        raise Error, "#{path}: --error-messages requires parse.error custom"
      end

      source = File.read(path, encoding: "UTF-8")
      raise Error, "#{path}: invalid UTF-8" unless source.valid_encoding?

      spec = Syntax::Parser.parse(source, path, warnings: warnings)
      machine = Machine.new(view, spec, path, warnings: warnings)
      program = Codegen::C.new(spec, machine, view, grammar.locations, path)
      Coverage.new(view).warn_uncovered(spec, machine, path) if warnings
      program
    rescue SystemCallError => e
      raise Error, e.message
    end
  end
end
