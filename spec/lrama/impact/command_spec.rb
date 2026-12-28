# frozen_string_literal: true

require "json"
require "stringio"
require "tempfile"
require "spec_helper"

RSpec.describe Lrama::Impact::Command do
  let(:grammar) do
    <<~YACC
      %token A B C
      %%
      root: A item B { use($2); } | B item C;
      item: A | %empty;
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
    expect(out).to include("Nonterminal item", "item: ε", "nullable: true", "FIRST: A", "root: B item C",
                           "line 3", "$2", "host: 2", "inner: 1", "after: 2", "LR(0)", "productive",
                           "3 of 10", "lookaheads and conflicts", "root: A • item B", "followed by: B")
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

  it "rejects missing, unknown and terminal symbols without printing a partial report" do
    [ [[], "Usage:"], [%w[item unknown], "unknown symbol unknown"], [%w[A], "A is not a nonterminal"] ].each do |args, message|
      status, out, err = run_impact(*args)
      expect([status, out]).to eq([2, ""])
      expect(err).to include("lrama impact:", message)
    end
  end
end
