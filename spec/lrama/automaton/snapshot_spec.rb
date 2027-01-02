# frozen_string_literal: true

require_relative "helper"
require "json"

RSpec.describe "Automaton::Snapshot" do
  include AutomatonSpecHelper

  let(:snapshot) { Lrama::Automaton::Snapshot }
  let(:path) { sample_path("calc.y") }
  let(:graph) { build_graph(path) }
  let(:data) { JSON.parse(snapshot.dump(graph)) }

  it "round trips each valid grammar fixture" do
    expect(graph_fixture_paths.size).to be >= 81
    graph_fixture_paths.each do |file|
      graph = build_graph(file)
      expect(snapshot.load(snapshot.dump(graph))).to eq(graph), file
    end
  end

  it "emits deterministic JSON and ignores additional fields" do
    expect(snapshot.dump(build_graph(path))).to eq(snapshot.dump(graph))
    data["future"] = true
    data["states"].first["future"] = {"key" => 1}
    data["symbols"].first["future"] = []
    expect(snapshot.load(JSON.generate(data))).to eq(graph)
  end

  it "compares set-valued fields independently of their order in JSON" do
    data["states"].reverse!
    data["symbols"].reverse!
    data["rules"].reverse!
    data["states"].each do |node|
      %w[kernel transitions reductions conflicts resolutions].each { |key| node.fetch(key).reverse! }
      node.fetch("reductions").each do |reduction|
        %w[lookahead selected].each { |key| reduction.fetch(key)&.reverse! }
      end
    end
    expect(snapshot.load(JSON.generate(data))).to eq(graph)
  end

  it "stores structured rules with code digests, without the source code" do
    graph = build_graph("actions.y", text: "%left P\n%%\ns: 'x' %prec P { run_action(); };")
    json = snapshot.dump(graph)
    expect(json).not_to include("run_action")
    expect(JSON.parse(json)).to include("format_version" => 2)
    expect(snapshot.load(json).rule_info.last).to have_attributes(
      id: 1, key: "s: 'x'", lhs: "s", rhs: ["'x'"], action: /\A[0-9a-f]{64}\z/, prec: "P"
    )
  end

  it "reads v1 snapshots with unknown attributes and keeps their version on round trip" do
    data["format_version"] = 1
    data["rules"] = graph.rules
    data["symbols"].each { |s| s.delete_if { |k, _| %w[tag precedence printer destructor].include?(k) } }
    data["states"].each do |node|
      node.delete("report_id")
      node["transitions"].each { |edge| edge.delete("target") }
    end
    old = snapshot.load(JSON.generate(data))
    expect(old.rules).to eq(graph.rules)
    expect(old.rule_info).to be_nil
    expect(snapshot.load(snapshot.dump(old))).to eq(old)
  end

  it "rejects unknown transition symbols" do
    data["states"].first["transitions"].first["symbol"] = "unknown"
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /transition symbol unknown/)
  end

  it "rejects unknown generated targets and invalid rule records" do
    edge = data["states"].first["transitions"].first
    edge["target"] = 999
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /state 999/)
    edge["target"] = nil
    data["rules"].last["id"] = 0
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /rule ID/)
    data["rules"].last["rhs"] = [1]
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /rhs/)
  end

  it "rejects ambiguous rule and symbol references" do
    data["rules"].last["key"] = data["rules"].first["key"]
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /duplicate rule key/)
    data["rules"].last["key"] = graph.rule_info.last.key
    data["symbols"] << data["symbols"].first
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /duplicate symbol/)
  end

  it "rejects a default reduction that refers to an unknown rule" do
    data["states"].first["default_reduction"] = "unknown"
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /unknown rule in state 0/)
  end

  it "rejects missing names used in rules and reductions" do
    data["rules"].first["lhs"] = "unknown"
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /symbol/)
    data["rules"].first["lhs"] = "$accept"
    data["states"].first["reductions"].first["rule"] = "unknown"
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /rule/)
  end

  it "rejects a different format or version" do
    expect { snapshot.load(JSON.generate(data.merge("format" => "other"))) }.to raise_error(ArgumentError, /format/)
    expect { snapshot.load(JSON.generate(data.merge("format_version" => 999))) }.to raise_error(ArgumentError, /version.*999/)
  end

  %w[transitions reductions].each do |field|
    it "rejects ambiguous #{field} in a state" do
      actions = data.fetch("states").first.fetch(field)
      actions << actions.first.dup
      expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /duplicate.*state 0/)
    end
  end

  it "rejects duplicate state IDs and dangling transitions" do
    data["states"].last["id"] = 0
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /duplicate state/)
    data["states"].last["id"] = 17
    data["states"].first["transitions"].first["to"] = 99
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /state 99/)
  end

  it "rejects invalid field types and missing state zero" do
    data["states"].first["id"] = 100
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /state 0/)
    data["states"].first["id"] = 0
    data["states"].first["transitions"].first["selected"] = "false"
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /selected/)
  end

  it "requires an initial report row and distinct report IDs in v2" do
    data["states"].each { |node| node["report_id"] = nil }
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /report ID/)
    data["states"].first(2).each { |node| node["report_id"] = 0 }
    expect { snapshot.load(JSON.generate(data)) }.to raise_error(ArgumentError, /report ID/)
  end
end
