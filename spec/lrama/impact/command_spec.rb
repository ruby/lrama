# frozen_string_literal: true

require "json"
require "stringio"
require "tempfile"
require "spec_helper"

RSpec.describe Lrama::Impact::Command do
  let(:grammar) do
    <<~YACC
      %token A B C D
      %%
      root: A item B { use($2); } | B item C;
      item: A | %empty;
      %%
      /* trailer */
    YACC
  end

  def run_impact(*args)
    Tempfile.create(["impact", ".y"]) do |file|
      file.write(grammar)
      file.flush
      out, err = $stdout, $stderr
      $stdout, $stderr = StringIO.new, StringIO.new
      status = described_class.new([file.path, *args]).run
      [status, $stdout.string, $stderr.string]
    ensure
      $stdout, $stderr = out, err
    end
  end

  it "distinguishes the LR(0) bound from context-specific follow sets" do
    status, out, err = run_impact("item", "root", "-f", "json")
    expect([status, err]).to eq([0, ""])
    item, root = JSON.parse(out)
    expect(item).to include("symbol" => "item", "states" => 10, "rules" => ["item: A", "item: ε"],
                            "first" => ["A"], "nullable" => true, "used_by" => ["root: A item B", "root: B item C"])
    expect(item.fetch("regions")).to eq("host" => [1, 2], "inner" => [4], "after" => [5, 6])
    expect(item.fetch("lr0_guarantee")).to include("unchanged_states" => 3, "may_change_states" => 7)
    expect(item.fetch("contexts")).to eq([
      {"state" => 1, "to" => 5, "kernel" => ["root: A • item B"], "follow" => ["B"]},
      {"state" => 2, "to" => 6, "kernel" => ["root: B • item C"], "follow" => ["C"]}
    ])
    expect(root.fetch("lr0_guarantee")).to include("unchanged_states" => 0, "may_change_states" => 10)
    expect(root.fetch("nullable")).to be(false)
  end

  it "shows the guarantee's assumptions, direct uses and action locations" do
    status, out, err = run_impact("item")
    expect([status, err]).to eq([0, ""])
    expect(out).to include("Nonterminal item", "Rules (2)", "item: ε", "nullable: true", "FIRST: A", "root: B item C",
                           "Used directly by 2 rules", "line 3", "$2", "States (LALR)", "host: 2", "inner: 1", "after: 2", "LR(0)", "productive",
                           "3 of 10", "Contexts (2)", "lookaheads and conflicts", "root: A • item B", "followed by: B")
  end

  context "with midrule and named references" do
    let(:grammar) do
      <<~YACC
        %token A B
        %%
        root: item[value] { use($value); } B {
          $$ = $1; /* $1 */ use(@1, $3, $0);
        };
        item: A;
      YACC
    end

    it "uses resolved positions and excludes locations, comments and unrelated values" do
      status, out, err = run_impact("item", "-f", "json")
      expect([status, err]).to eq([0, ""])
      references = JSON.parse(out).first.fetch("references")
      expect(references).to match([include("line" => 3, "reference" => "$value"), include("line" => 4, "reference" => "$1")])
    end
  end

  it "shows usage without opening a grammar" do
    expect do
      expect { described_class.new(["--help"]).run }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
    end.to output(/Usage: lrama impact .*GRAMMAR SYMBOL.*--what-if.*--add=RHS/m).to_stdout
  end

  context "with a conflict that disables a shift" do
    let(:grammar) do
      <<~YACC
        %token IF THEN ELSE OTHER E
        %nonassoc ELSE
        %nonassoc LOWER
        %%
        prog: stmt;
        stmt: IF E THEN stmt %prec LOWER | IF E THEN stmt ELSE stmt | OTHER;
      YACC
    end

    it "includes all LR(0) states and distinguishes the ones missing from the parser" do
      status, out, err = run_impact("stmt")
      expect([status, err]).to eq([0, ""])
      expect(out).to include("omitted from parser: 9, 10", "0 of 11", "state 9  stmt: IF E THEN stmt ELSE • stmt")
    end
  end

  context "with an IELR grammar that splits states" do
    let(:grammar) do
      <<~YACC
        %token a b c d e
        %define lr.type ielr
        %%
        root: a x d | b x e | a y e | b y d;
        x: c; y: c;
      YACC
    end

    it "measures the LR(0) guarantee before IELR splitting" do
      status, out, err = run_impact("x", "-f", "json")
      expect([status, err]).to eq([0, ""])
      expect(JSON.parse(out).first.fetch("states")).to eq(14)
    end
  end

  it "rejects missing, unknown and terminal symbols without printing a partial report" do
    [
      [[], "Usage: lrama impact"],
      [%w[item unknown], "unknown symbol unknown"],
      [%w[A], "A is not a nonterminal"],
      [["$accept"], "$accept is not a nonterminal"]
    ].each do |args, message|
      status, out, err = run_impact(*args)
      expect([status, out]).to eq([2, ""])
      expect(err).to include("lrama impact:", message)
    end
  end

  it "rebuilds each deletion independently and compares it with the same grammar" do
    status, out, err = run_impact("item", "--what-if", "-f", "json")
    expect([status, err]).to eq([0, ""])
    changes = JSON.parse(out).first.fetch("what_if")
    expect(changes.map { |c| c.fetch("rule") }).to eq(["item: A", "item: ε"])
    expect(changes).to all(include("verdict" => "restriction", "changed_states" => a_value > 0,
                                   "shift_reduce" => [0, 0], "reduce_reduce" => [0, 0]))
  end

  it "reports the effect of adding one alternative before the epilogue" do
    status, out, err = run_impact("item", "--add=D")
    expect([status, err]).to eq([0, ""])
    expect(out).to include("+ item: D", "verdict: extension", "changed states: 3", "outside scope: 0",
                           "table changed: 3", "annotation only: 0", "S/R 0 -> 0", "R/R 0 -> 0", "(reject -> accept)")
  end

  it "finds the shift/reduce conflict and rejected input caused by another alternative" do
    status, out, err = run_impact("item", "--add=C", "-f", "json")
    expect([status, err]).to eq([0, ""])
    trial = JSON.parse(out).first.fetch("what_if").first
    expect(trial).to include("rule" => "item: C", "shift_reduce" => [0, 1], "verdict" => "changed")
    expect(trial.fetch("example")).to include("tokens" => %w[B C], "old" => "accept", "new" => "reject")
  end

  it "rejects ambiguous additions" do
    status, out, err = run_impact("item", "root", "--add=D")
    expect([status, out]).to eq([2, ""])
    expect(err).to include("--add requires exactly one symbol")
    status, out, err = run_impact("item", "--add=A | B")
    expect([status, out]).to eq([2, ""])
    expect(err).to include("one alternative")
  end

  context "with no alternative left after deletion" do
    let(:grammar) { "%%\nroot: item; item: 'x';" }

    it "explains the invalid change" do
      status, out, err = run_impact("item", "--what-if")
      expect([status, err]).to eq([0, ""])
      expect(out).to include("- item: 'x'", "error:", "only rule")
    end
  end
end
