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
end
