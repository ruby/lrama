# frozen_string_literal: true

require "lrama/error_reporting"
require "tmpdir"

RSpec.describe "Syntax diagnostic coverage warnings" do
  let(:pipeline) { Lrama::Pipeline.new }
  let(:grammar) { pipeline.build_grammar(File.read(sample_path("calc.y")), "calc.y") }
  let(:view) do
    states = pipeline.compute_states(grammar)
    Lrama::ErrorReporting::GrammarView.new(grammar, states, Lrama::Context.new(states))
  end

  def compile(body)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "diagnostics.errors")
      File.write(path, "\nrule diagnose = parse error\n" + body)
      Lrama::ErrorReporting.compile(path, grammar, view)
    end
  end

  it "names an unproven stack top and lookahead at the declaration of the rule" do
    expect { compile("| _ {}") }.to output(
      /diagnostics\.errors:2: warning: rule diagnose may leave syntax errors uncovered.*state 0, lookahead YYEOF/
    ).to_stderr
  end

  it "combines a filter on the initial state with a wildcard on noninitial states" do
    expect { compile("| / list: . {}\n| _ {}") }.not_to output.to_stderr
  end

  it "combines guarded clauses whose lookaheads partition the terminals" do
    groups = grammar.terms.map(&:name).each_slice(4)
    clauses = groups.map { |tokens| "| @ #{tokens.join(', ')} {}" }
    expect { compile(clauses.join("\n")) }.not_to output.to_stderr
    expect { compile(clauses.drop(1).join("\n")) }.to output(/lookahead YYEOF/).to_stderr
  end

  it "does not require a clause for the scanner's error token" do
    tokens = grammar.terms.map(&:name) - ["YYerror"]
    expect { compile("| @ #{tokens.join(', ')} {}") }.not_to output.to_stderr
  end

  it "only requires coverage of stack tops that can follow a shift" do
    tops = grammar.terms.map(&:name).select { |name| view.symbol_states(view.symbol_number(name)).any? }
    expect { compile("| / list: . {}\n| #{tops.join(' | ')} {}") }.not_to output.to_stderr
  end

  it "rejects item filters without a dot" do
    ["/", "/ expr:", "/ expr: NUM"].each do |filter|
      expect { compile("| #{filter} {}") }.to raise_error(Lrama::ErrorReporting::Error, /diagnostics\.errors:3:.*dot/)
    end
  end

  it "does not report an internal argument error as a specification error" do
    allow(view).to receive(:symbol_number).and_raise(ArgumentError, "internal error")
    expect { compile("| NUM {}") }.to raise_error(ArgumentError, "internal error")
  end

  it "warns for filters that match no parser states, including filters inside reductions" do
    expect { compile("| / expr: . NUM NUM {}\n| {}") }.to output(/diagnostics\.errors:3: warning: item filter .* matches no parser states/).to_stderr
    expect { compile("| [expr / _* . NUM NUM] {}\n| {}") }.to output(/item filter \/ _\* \. NUM NUM matches no parser states/).to_stderr
    expect { compile("| / _* . _* {}\n| {}") }.not_to output.to_stderr
  end

  it "warns for a reduction pattern that includes a frame below the reduced symbols" do
    expect { compile("| ['('; expr] {}\n| {}") }.to output(/diagnostics\.errors:3: warning: reduction pattern matches no possible reduction/).to_stderr
    expect { compile("| '('; [expr] {}\n| {}") }.not_to output.to_stderr
  end

  it "does not rely on partial actions to cover possible errors" do
    expect { compile("| %partial { YYSYNTAX_DIAGNOSTIC_REJECT; }") }.to output(/may leave syntax errors uncovered/).to_stderr
    expect { compile("| %partial { YYSYNTAX_DIAGNOSTIC_REJECT; }\n| {}") }.not_to output.to_stderr
  end
end
