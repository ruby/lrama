# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorSpec
    class Error < StandardError; end

    autoload :Command, File.expand_path("error_spec/command", File.dirname(__FILE__))
    autoload :GrammarView, File.expand_path("error_spec/grammar_view", File.dirname(__FILE__))

    # @rbs (String path, Grammar grammar, GrammarView view) -> Codegen::C
    def self.compile(path, grammar, view)
      require_relative "error_spec/syntax/parser"
      require_relative "error_spec/machine"
      require_relative "error_spec/codegen/c"
      require_relative "error_spec/coverage"

      if grammar.define.key?("parse.error") && !grammar.parse_error_custom?
        raise Error, "#{path}: --error-spec requires parse.error custom"
      end

      spec = Syntax::Parser.parse(File.read(path), path)
      machine = Machine.new(view, spec, path)
      program = Codegen::C.new(spec, machine, view, grammar.locations, path)
      Coverage.new(view).warn_uncovered(spec, machine, path)
      program
    rescue SystemCallError, ArgumentError => e
      raise Error, e.message
    end
  end
end
