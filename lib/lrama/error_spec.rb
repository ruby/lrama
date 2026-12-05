# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorSpec
    class Error < StandardError; end

    autoload :Command, File.expand_path("error_spec/command", File.dirname(__FILE__))
    autoload :Coverage, File.expand_path("error_spec/coverage", File.dirname(__FILE__))
    autoload :GrammarView, File.expand_path("error_spec/grammar_view", File.dirname(__FILE__))
    autoload :ReportFormatter, File.expand_path("error_spec/report_formatter", File.dirname(__FILE__))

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

    # @rbs (String path, Grammar grammar, GrammarView view) -> [Syntax::Parser::Spec, Machine, Codegen::C]
    def self.prepare(path, grammar, view)
      require_relative "error_spec/syntax/parser"
      require_relative "error_spec/machine"
      require_relative "error_spec/codegen/c"

      if grammar.define.key?("parse.error") && !grammar.parse_error_custom?
        raise Error, "#{path}: --error-spec requires parse.error custom"
      end

      spec = Syntax::Parser.parse(File.read(path), path)
      machine = Machine.new(view, spec, path)
      program = Codegen::C.new(spec, machine, view, grammar.locations, path)
      [spec, machine, program]
    rescue SystemCallError, ArgumentError => e
      raise Error, e.message
    end
    private_class_method :prepare
  end
end
