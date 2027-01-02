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

  context "when the selected reduction changes outside the edited rule" do
    let(:before) { "%token A W X Y Z\n%%\ns: p X | p W | q Y; p: A; q: A;" }
    let(:after) { before.sub("q Y", "q Y | q Z") }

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
end
