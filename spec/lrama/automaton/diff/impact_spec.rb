# frozen_string_literal: true

require_relative "../helper"

RSpec.describe Lrama::Automaton::Diff::Impact do
  include AutomatonSpecHelper

  def compare(before, after, **opts)
    old = build_graph("old.y", text: "%%\n" + before)
    current = build_graph("new.y", text: "%%\n" + after)
    described_class.compare(old, current, **opts)
  end

  it "separates changes absorbed by a default reduction and explains their origin" do
    old = "s: a 'b'; a: x; x: 'x';"
    current = "s: a 'b' | a 'c'; a: x; x: 'x';"
    report = compare(old, current, explain: 1)
    expect(report[:scope]).to include(declared: ["s"], outside: 0, ok: true)
    expect(report[:grammar][:follow_changed]).to contain_exactly("a", "x")
    expect(report[:language][:verdict]).to eq("extension")
    changes = report[:states].reject { |s| s[:in_scope] }
    expect(changes.size).to eq(2)
    expect(changes).to all(include(table: :same, class: :lookahead))
    expect(changes.map { |s| s[:explanation] }.compact).to match([include("lookback", "'c'", "shifts")])
  end

  it "fails an explicit scope only for changed table rows outside it" do
    report = compare("s: a; a: 'a';", "s: a; a: 'a' | 'b';", scope: ["s"])
    expect(report[:scope]).to include(outside: 1, ok: false)
    expect(report[:states]).to include(include(status: :added, in_scope: false, table: :changed))
    expect { compare("s: 'a';", "s: 'a';", scope: ["missing"]) }.to raise_error(ArgumentError, /missing/)
  end

  it "counts only retained rows and reports newly reachable conflicts outside the scope" do
    source = "%left 'x'\n%%\ns: 'a' t 'x' | 'a' 'x' u; t: %empty %prec 'x'; u: 'b' | v; v: 'b';"
    old = build_graph("old.y", text: source)
    current = build_graph("new.y", text: source.sub("left", "right"))
    report = described_class.compare(old, current, scope: ["s"])
    expect(report[:summary]).to include(old_states: 6, new_states: 10, old_conflicts: include(reduce_reduce: 0),
                                       new_conflicts: include(reduce_reduce: 1))
    expect(report[:scope]).to include(ok: false, outside: 2)
    expect(report[:states].count { |s| s[:status] == :added }).to eq(4)
    reverse = described_class.compare(current, old, scope: ["s"])
    expect(reverse[:states].count { |s| s[:status] == :removed }).to eq(4)
    expect(reverse[:scope]).to include(ok: false, outside: 2)
  end

  it "limits examples across both directions" do
    report = compare("s: 'a' | 'b' | 'c' | 'd' | 'e' | 'f' | 'g';", "s: 'h';", examples: true)
    examples = report[:language][:examples]
    expect(examples.size).to eq(6)
    expect(examples.uniq.size).to eq(6)
    expect(examples).to all(include(old: :accept, new: :reject, first_difference: 1))
  end

  it "reports changes in nullability and FIRST independently of scope" do
    report = compare("s: a; a: 'x';", "s: a; a: %empty;", scope: ["s"])
    expect(report[:grammar]).to include(nullable_changed: %w[a s], first_changed: %w[$accept a s])
    expect(report[:scope][:edited_outside]).to eq(["a"])
    expect(report[:format_version]).to eq(1)
  end

  it "checks token examples against both tables" do
    old = build_graph("old.y", text: "%token END_OF_INPUT 0\n%%\ns: 'a';")
    current = build_graph("new.y", text: "%token END_OF_INPUT 0\n%%\ns: 'a' | 'b';")
    report = described_class.compare(old, current, examples: true)
    expect(report[:language][:examples]).to include(include(tokens: ["'b'"], old: :reject, new: :accept))
  end
end
