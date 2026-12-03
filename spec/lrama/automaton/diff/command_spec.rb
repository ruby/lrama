# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe "lrama diff" do
  let(:calc) { sample_path("calc.y") }
  let(:modified) { fixture_path("automaton/calc_mod.y") }

  def run_diff(*args)
    out, err, status = Open3.capture3(RbConfig.ruby, exe_path("lrama"), "diff", *args)
    [out, err, status.exitstatus]
  end

  it "returns success for identical automata and describes changes by default" do
    expect(run_diff("--exit-code", calc, calc)).to match([include("unchanged 18"), "", 0])
    expect(run_diff(calc, modified)).to match([include("added 4"), "", 0])
    expect(run_diff("--exit-code", calc, modified)).to match([include("changed"), "", 1])
  end

  it "reads a snapshot with either a JSON extension or a JSON object header" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "baseline")
      Lrama::Command.new(["--graph-snapshot=#{path}", "-o", File.join(dir, "calc.c"), calc]).run
      expect(run_diff("--exit-code", path, calc)).to match([include("unchanged 18"), "", 0])
      File.rename(path, path + ".json")
      expect(run_diff("--new-lr-type=ielr", calc, path + ".json")).to match([include("unchanged 18"), /NEW.*snapshot/, 0])
    end
  end

  it "applies each LR type independently of the grammar directive" do
    path = fixture_path("ielr/merged_lookaheads.y")
    expect(run_diff("--old-lr-type=lalr", "--new-lr-type=ielr", path, path)).to match([include("split 1"), "", 0])
  end

  it "writes the selected report to a file" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "diff.txt")
      expect(run_diff("-o", path, calc, calc)).to eq(["", "", 0])
      expect(File.read(path)).to include("unchanged 18")
    end
  end

  it "reports input errors with the side and exits with status 2" do
    expect(run_diff("missing.y", calc)).to match(["", /OLD.*missing.y/, 2])
    expect(run_diff(calc, fixture_path("common/unexpected_token.y"))).to match(["", /NEW.*unexpected_token/, 2])
  end

  it "validates arguments and prints diff-specific help" do
    expect(run_diff("--help")).to match([include("lrama diff [options] OLD NEW"), "", 0])
    expect(run_diff(calc)).to match(["", /OLD NEW/, 2])
    %w[--match=unknown --similarity=2 --old-lr-type=foo -fwrong].each do |option|
      expect(run_diff(option, calc, calc)).to match(["", /lrama diff:/, 2])
    end
  end

  it "passes common defines to both inputs and lets each side override them" do
    expect(run_diff("-Dlr.type=ielr", "--old-define=lr.type=lalr", calc, calc)).to match(
      [include("(lalr, 18 states)", "(ielr, 18 states)"), "", 0]
    )
  end
end
