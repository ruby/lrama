# frozen_string_literal: true

require_relative "../helper"
require "json"

RSpec.describe Lrama::Automaton::Diff::Command do
  include AutomatonSpecHelper

  let(:before) { "s: a; a: 'a';" }
  let(:after) { "s: a; a: 'a' | 'b';" }

  def diff(*args, snapshots: false)
    Dir.mktmpdir do |dir|
      paths = [before, after].each_with_index.map do |rules, i|
        source = rules.include?("%%") ? rules : "%%\n#{rules}"
        path = File.join(dir, "#{i}.#{snapshots ? 'json' : 'y'}")
        File.write(path, snapshots ? Lrama::Automaton::Snapshot.dump(build_graph(path, text: source)) : source)
        path
      end
      output = File.join(dir, "report")
      status = 0
      begin
        described_class.new([*args, "-o", output, *paths]).run
      rescue SystemExit => e
        status = e.status
      end
      [File.exist?(output) && File.read(output), status]
    end
  end

  it "reports edited nonterminals by default and checks them on request" do
    out, status = diff("--impact")
    expect(status).to eq(0)
    expect(out).to include("Impact", "edited", "outside scope", "Changed states by nonterminal")
    expect(diff("--scope").last).to eq(0)
    expect(diff("--scope=s").last).to eq(1)
    expect(diff("--scope=a", "--exit-code").last).to eq(1)
    expect(diff("--scope=a,s").last).to eq(0)
    expect { expect(diff("--scope=absent").last).to eq(2) }.to output(/unknown nonterminal/).to_stderr
    expect { expect(diff("--scope=a,").last).to eq(2) }.to output(/invalid argument/).to_stderr
  end

  context "with an edit outside a declared scope that includes every changed row" do
    let(:before) { "s: a; a: 'a';" }
    let(:after) { "s: a; a: 'a' | %empty;" }

    it "fails for an undeclared edit even if state kernels overlap" do
      report, status = diff("--scope=s", "-f", "json")
      expect(JSON.parse(report).fetch("scope")).to include("edited_outside" => ["a"], "outside" => 0, "ok" => false)
      expect(status).to eq(1)
    end
  end

  context "when adding a production changes the kernel" do
    let(:before) { "s: p 'z'; p: 'a';" }
    let(:after) { "s: p 'z' | 'a' 'x'; p: 'a';" }

    it "reports the affected states and preserves graph IDs in JSON" do
      text, status = diff("--impact")
      expect(status).to eq(0)
      expect(text).to include("edited", "s")
      report, = diff("--scope", "-f", "json", snapshots: true)
      data = JSON.parse(report)
      expect(data["grammar"]["edited"]).to eq(["s"])
      expect(data["states"]).to include(include("status" => "added", "in_scope" => true))
      expect(data["scope"]["total"]).to be > 0
    end
  end

  context "when one definition produces multiple nonterminals" do
    let(:before) { "%rule wrap(X): X;\n%%\ns: wrap('a') | wrap('b');" }
    let(:after) { before.sub(": X;", ": X | X X;") }

    it "accepts the definition name and groups its instantiations, including snapshots" do
      [true, false].each do |snapshots|
        report, status = diff("--scope=wrap", "-f", "json", snapshots: snapshots)
        expect(status).to eq(0)
        expect(JSON.parse(report)["grammar"]["edited"]).to eq(["wrap"])
      end
    end
  end

  context "when only the nonterminal name changes" do
    let(:after) { "s: item; item: 'a';" }

    it "shows a rename map instead of listing states" do
      out, = diff("--impact")
      expect(out).to include("renamed", "a -> item")
      expect(out).not_to include("Changed states by nonterminal")
      expect(JSON.parse(diff("--impact", "-f", "json").first)["language"]["renames"]).to eq("a" => "item")
    end
  end

  it "accepts stronger verdicts and distinguishes extension from restriction" do
    expect(diff("--allow=extension").last).to eq(0)
    expect(diff("--allow=equivalent").last).to eq(1)
    expect(diff("--allow=restriction").last).to eq(1)
    expect(diff("--allow=extension", "--scope=s").last).to eq(1)
    expect { expect(diff("--allow=equivalent,extension").last).to eq(2) }.to output(/invalid argument/).to_stderr
    expect { expect(diff("--allow=ext").last).to eq(2) }.to output(/invalid argument/).to_stderr
    expect(diff("--impact").first).to include("extension", "OLD to NEW", "NEW to OLD")
  end

  context "with an action-only edit" do
    let(:after) { "s: a; a: 'a' { run(); };" }

    it "keeps table guarantees separate from action changes" do
      out, status = diff("--allow=extension")
      expect(status).to eq(0)
      expect(out).to include("identical", "action changed")
      expect(diff("--allow=identical", "--exit-code").last).to eq(1)
      expect(diff("--allow=identical", "--exit-code", "--no-actions").last).to eq(0)
    end
  end

  context "with a restriction" do
    let(:before) { "s: 'a' | 'b';" }
    let(:after) { "s: 'a';" }

    it "checks the direction of preservation" do
      expect(diff("--allow=extension").last).to eq(1)
      expect(diff("--allow=restriction").last).to eq(0)
    end
  end

  it "replays examples by default and can skip the search" do
    expect(diff("--impact").first).to include("example: 'b'", "OLD: error", "NEW: shift 'b'")
    out, = diff("--no-examples", "-f", "json")
    expect(JSON.parse(out)["language"]).not_to have_key("examples")
    expect { expect(diff("--explain=-1").last).to eq(2) }.to output(/invalid argument/).to_stderr
  end

  context "when a midrule action is added to an edited rule" do
    let(:before) { "s: 'a' ',' 'x' | p; p: 'b';" }
    let(:after) { "s: 'a' ',' { f(); } 'x' | p; p: 'b';" }

    it "treats the generated nonterminal as part of the rule" do
      [true, false].each do |snapshots|
        report, status = diff("--scope=s", "-f", "json", snapshots: snapshots)
        expect(status).to eq(0)
        expect(JSON.parse(report)["grammar"]["edited"]).to eq(["s"])
      end
      expect(diff("--scope").last).to eq(0)
      expect(diff("--scope=p").last).to eq(1)
    end
  end

  context "with an unconditional reduction outside the edited rules" do
    let(:before) { "s: a 'b'; a: x; x: 'x';" }
    let(:after) { "s: a 'b' | a 'c'; a: x; x: 'x';" }

    it "explains lookaheads by default and never fails scope on annotations alone" do
      out, status = diff("--scope")
      expect(status).to eq(0)
      expect(out).to include("annotation only 2", "lookback", "includes", "shifts 'c'")
      expect(out.scan("why: NEW").size).to eq(2)
      expect(diff("--explain=1").first.scan("why: NEW").size).to eq(1)
      expect(diff("--explain=0").first).not_to include("why:")
      expect(diff("--impact", "--no-lookaheads").first).to include("annotation only 0")
    end
  end

  context "when factoring out an alternative" do
    let(:before) { "s: 'a' 'b' | 'c';" }
    let(:after) { "s: x | 'c'; x: 'a' 'b';" }

    it "offers structural equivalence as a reference without changing --allow" do
      out, status = diff("--allow=equivalent")
      expect(status).to eq(1)
      expect(out).to include("verdict        changed", "Structural comparison", "equivalent", "ignored in NEW: s: x")
      expect(out).to include("s: 'a' 'b' -> x: 'a' 'b'")
      expect { expect(diff("--structural").last).to eq(2) }.to output(/invalid option/).to_stderr
    end
  end

  it "selects the interactive report with -f html and draws only changed states in impact DOT" do
    html, status = diff("-f", "html")
    expect(status).to eq(0)
    expect(html).to include("<!doctype html>", "extension", "example: &#39;b&#39;", "Changed transitions")
    expect(diff("--impact", "-f", "dot").first).to include("digraph impact", "inside scope")
    expect(diff("-f", "dot").first).to eq(diff("-f", "dot", "--context=0").first)
    expect(diff("-f", "dot").first).not_to eq(diff("-f", "dot", "--context=1").first)
  end

  context "when the selected reduction changes outside the edited rule" do
    let(:before) { "%token A W X Y Z\n%%\ns: p X | p W | q Y; p: A; q: A;" }
    let(:after) { before.sub("q Y", "q Y | q Z") }

    it "shows why the manual's extension passes preservation but fails scope" do
      report, status = diff("--allow=extension")
      expect(status).to eq(0)
      expect(report).to include("OLD to NEW: proved on the tables", "state 1 / 1 on Z: reduce q: A / reduce p: A",
                                "State 1 -> 1 [changed, table changed, lookahead]", "lookahead of q: A: +Z", "example: A Z")
      expect(diff("--scope=s,p,q").last).to eq(0)
      expect(diff("--scope=p").first).to include("edited outside scope: s", "Z: added - -> 9", "State - -> 9")
    end

    it "identifies the affected kernel and the added transition in DOT" do
      dot, = diff("--impact", "-f", "dot")
      expect(dot).to include("1 -> 1  [changed, outside scope, table changed]", "p: A •", "q: A •",
                             "- -> 9  [added, inside scope, table changed]", "Z (added)")
      expect(dot).not_to include("states, e.g.", "...")
    end

    it "checks table rows even when lookahead details are hidden" do
      expect(diff("--scope").last).to eq(1)
      report, status = diff("--scope", "--no-lookaheads", "-f", "json")
      data = JSON.parse(report)
      expect(data).to include("format" => "lrama-impact", "format_version" => 1)
      expect(data["scope"]).to include("outside" => 1, "inside" => 2, "total" => 7)
      expect(data["summary"]["by_status"]).to include("unchanged" => 7)
      expect(status).to eq(1)
    end
  end

  context "when a shift delays a semantic action" do
    let(:before) { "s: 'a' { x(); };" }
    let(:after) { "s: 'a' { x(); } | 'a' 'b';" }

    it "locates the reduction that now reads a token first" do
      report, = diff("--impact")
      expect(report).to include("lookahead timing changes: 1", "State 1 -> 1: NEW reads before reducing s: 'a' [has action]")
    end
  end

  context "when a nonterminal loses every reduce/reduce conflict" do
    let(:before) { "%token A W X\n%%\ns: p X | p W | q X; p: A; q: A;" }
    let(:after) { before.sub("q X", "q W") }

    it "checks the emitted rows reached by its goto" do
      expect(diff("--allow=identical").last).to eq(1)
    end
  end

  context "when a rename also changes an action" do
    let(:before) { "%token A\n%%\ns: p; p: A { print_1(); };" }
    let(:after) { "%token A\n%%\ns: q; q: A { print_2(); };" }

    it "reports the new rule name unless actions are excluded" do
      expect(diff("--impact").first).to include("renamed", "action changed: q: A")
      expect(diff("--impact", "--no-actions").first).not_to include("action changed")
    end
  end
end
