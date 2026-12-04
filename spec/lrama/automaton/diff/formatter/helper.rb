# frozen_string_literal: true

require_relative "../../helper"

module AutomatonFormatterHelper
  include AutomatonSpecHelper

  def compare_graphs(old_graph, new_graph)
    matching = Lrama::Automaton::Diff::Matcher.new(old_graph, new_graph).match
    Lrama::Automaton::Diff::Comparator.new(old_graph, new_graph, matching).compare
  end

  def check_golden(extension, actual)
    path = fixture_path("automaton/expected/calc_mod.#{extension}")
    File.write(path, actual, encoding: "UTF-8") if ENV["UPDATE_GOLDEN"] == "1"
    expected = File.read(path, encoding: "UTF-8")
    if extension == "json"
      expect(JSON.parse(actual)).to eq(JSON.parse(expected))
    else
      expect(actual).to eq(expected)
    end
  end
end

RSpec.shared_context "calc graph diff" do
  include AutomatonFormatterHelper

  let(:old_graph) { build_graph("spec/fixtures/automaton/calc_base.y") }
  let(:new_graph) { build_graph("spec/fixtures/automaton/calc_mod.y") }
  let(:result) { compare_graphs(old_graph, new_graph) }
end
