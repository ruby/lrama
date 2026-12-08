# frozen_string_literal: true

module AutomatonSpecHelper
  def graph_fixture_paths
    invalid = %w[
      common/unexpected_token.y
      inlining/recursive_direct.y
      inlining/recursive_mutual.y
      parameterized/error/invalid_argument_number.y
      parameterized/error/invalid_rule_name.y
    ]
    Dir[fixture_path("**/*.y")] - invalid.map { |path| fixture_path(path) }
  end

  def build_graph(path, ielr: nil, defines: {}, text: File.read(path))
    pipeline = Lrama::Pipeline.new(define: defines)
    grammar = pipeline.build_grammar(text, path)
    ielr = grammar.ielr_defined? if ielr.nil?
    states = pipeline.compute_states(grammar, ielr: ielr)
    Lrama::Automaton::GraphBuilder.build(states, grammar, lr_type: ielr ? :ielr : :lalr, grammar_file: path, defines: defines)
  end
end
