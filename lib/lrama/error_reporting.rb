# rbs_inline: enabled
# frozen_string_literal: true

require_relative "error_reporting/error"

module Lrama
  module ErrorReporting
    autoload :Command, File.expand_path("error_reporting/command", File.dirname(__FILE__))
    autoload :Coverage, File.expand_path("error_reporting/coverage", File.dirname(__FILE__))
    autoload :GrammarView, File.expand_path("error_reporting/grammar_view", File.dirname(__FILE__))
    autoload :ReportFormatter, File.expand_path("error_reporting/report_formatter", File.dirname(__FILE__))

    DEFAULT_TIMEOUT = 30

    # @rbs (String path, Grammar grammar, GrammarView view) -> Codegen::C
    def self.compile(path, grammar, view)
      spec, machine, program = prepare(path, grammar, view)
      Coverage.new(view).warn_uncovered(spec, machine, path)
      program
    end

    # @rbs (String? path, Grammar grammar, GrammarView view, timeout: Numeric) -> [Codegen::C?, Coverage::Report]
    def self.analyze(path, grammar, view, timeout:)
      spec, machine, program = prepare(path, grammar, view) if path
      [program, Coverage.new(view).analyze(spec, machine, timeout: timeout)]
    end

    # @rbs (String path, Grammar grammar, GrammarView view) -> [Syntax::Spec, Machine, Codegen::C]
    def self.prepare(path, grammar, view)
      require_relative "error_reporting/syntax/parser"
      require_relative "error_reporting/machine"
      require_relative "error_reporting/codegen/c"

      if grammar.define.key?("parse.error") && !grammar.parse_error_custom?
        raise Error, "#{path}: --error-messages requires parse.error custom"
      end

      spec = Syntax::Parser.parse(File.read(path, encoding: "UTF-8"), path)
      machine = Machine.new(view, spec, path)
      program = Codegen::C.new(spec, machine, view, grammar.locations, path)
      [spec, machine, program]
    rescue SystemCallError, ArgumentError => e
      raise Error, e.message
    end
    private_class_method :prepare
  end
end
