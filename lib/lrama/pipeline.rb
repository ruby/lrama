# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  # Builds the grammar and automaton shared by command-line tools.
  class Pipeline
    STDLIB_FILE_PATH = File.expand_path("grammar/stdlib.y", File.dirname(__FILE__)) #: String

    # @rbs (?debug: bool, ?locations: bool, ?define: Hash[String, String?], ?tracer: Tracer) -> void
    def initialize(debug: false, locations: false, define: {}, tracer: Tracer.new(STDERR))
      @debug = debug
      @locations = locations
      @define = define
      @tracer = tracer
    end

    # @rbs (String text, String path) -> Grammar
    def build_grammar(text, path)
      grammar = parse(text, path)
      unless grammar.no_stdlib
        stdlib = parse(File.read(STDLIB_FILE_PATH), STDLIB_FILE_PATH)
        grammar.prepend_parameterized_rules(stdlib.parameterized_rules)
      end
      grammar.prepare
      grammar.validate!
      grammar
    end

    # @rbs (Grammar grammar, ?ielr: bool) -> States
    def compute_states(grammar, ielr: grammar.ielr_defined?)
      states = States.new(grammar, @tracer)
      states.compute
      states.compute_ielr if ielr
      states
    end

    private

    # @rbs (String text, String path) -> Grammar
    def parse(text, path)
      Parser.new(text, path, @debug, @locations, @define).parse
    end
  end
end
