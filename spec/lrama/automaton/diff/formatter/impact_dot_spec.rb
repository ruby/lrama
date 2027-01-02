# frozen_string_literal: true

require_relative "helper"
require "lrama/automaton/diff/formatter/impact_dot"

RSpec.describe Lrama::Automaton::Diff::Formatter::ImpactDot do
  include AutomatonSpecHelper

  def draw(before, after, **options)
    old = build_graph("old.y", text: "%%\n#{before}")
    current = build_graph("new.y", text: "%%\n#{after}")
    report = Lrama::Automaton::Diff::Impact.compare(old, current, **options)
    described_class.new(report, old, current).render
  end

  it "shows only changed transitions and separates scope from transition type" do
    dot = draw("s: a; a: 'a' | 'b';", "s: a; a: 'a' | 'c';", scope: ["s"])
    expect(dot).to include('color="blue"', 'color="red"', "'b' (removed)", "'c' (added)")
    expect(dot).not_to include("'a'")
    expect(dot.scan(/s\d+ -> s\d+/).size).to eq(2)
  end

  it "draws dashed lookbacks from one shared origin to annotation-only states" do
    dot = draw("s: a 'b'; a: x; x: 'x';", "s: a 'b' | a 'c'; a: x; x: 'x';", explain: 5)
    expect(dot).to include('color="orange"', "via a", "via x")
    expect(dot.scan("NEW state 0").size).to eq(1)
    expect(dot.scan('style="dashed"').size).to eq(2)
  end

  it "escapes quoted symbols" do
    expect(draw("s: 'a';", %q(s: 'a' | '"';))).to include(%q('\"' (added)))
  end

  it "groups matching changes in large graphs" do
    source = "s: " + 64.times.map { |i| "T#{i} a" }.join(" | ") + "; a: 'x';"
    tokens = 64.times.map { |i| "T#{i}" }.join(" ")
    old = build_graph("old.y", text: "%token #{tokens}\n%%\n#{source}")
    current = build_graph("new.y", text: "%token #{tokens}\n%%\n#{source.sub("'x'", "'x' | 'y'")}")
    report = Lrama::Automaton::Diff::Impact.compare(old, current, examples: false)
    dot = described_class.new(report, old, current).render
    expect(dot).to include("64 states", "'y' (added)")
    expect(dot.scan("'y' (added)").size).to eq(1)
  end
end
