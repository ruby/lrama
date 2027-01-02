# frozen_string_literal: true

require_relative "helper"
require "lrama/automaton/diff/formatter/impact_html"

RSpec.describe Lrama::Automaton::Diff::Formatter::ImpactHtml do
  include AutomatonSpecHelper

  it "escapes the grammar and links changed transitions to filterable state rows" do
    old = build_graph("<old>.y", text: "%%\ns: 'a' | 'b';")
    current = build_graph("new.y", text: "%%\ns: 'a' | '<';")
    report = Lrama::Automaton::Diff::Impact.compare(old, current)
    html = described_class.new(report, old, current).html
    expect(html).to include("&lt;old&gt;.y", "&lt;", "Outside scope", "Table row changed", "Annotation only",
                            "Nonterminal view", "(removed)", "(added)")
    expect(html).not_to include("<old>.y", "s: '<'", "<script src=")
    anchors = html.scan(/href="#(state-\d+)"/).flatten
    expect(anchors.uniq.size).to eq(3)
    anchors.each { |id| expect(html).to include(%(id="#{id}")) }
  end

  it "identifies where lookaheads came from" do
    old = build_graph("old.y", text: "%%\ns: a 'b'; a: x; x: 'x';")
    current = build_graph("new.y", text: "%%\ns: a 'b' | a 'c'; a: x; x: 'x';")
    report = Lrama::Automaton::Diff::Impact.compare(old, current, explain: 5)
    html = described_class.new(report, old, current).html
    expect(html).to include("Lookahead propagation", "via a", "via x", "NEW state 0")
  end
end
