# frozen_string_literal: true

require_relative "../../helper"

RSpec.describe Lrama::Automaton::Diff::Impact::Table do
  include AutomatonSpecHelper

  def table(source)
    described_class.new(build_graph("input.y", text: source))
  end

  it "propagates FIRST and FOLLOW through nullable suffixes" do
    t = table("%%\ns: a b 'c'; a: %empty | 'a'; b: %empty | 'b';")
    expect(t.nullable).to contain_exactly("a", "b")
    expect(t.first["s"]).to contain_exactly("'a'", "'b'", "'c'")
    expect(t.follow["a"]).to contain_exactly("'b'", "'c'")
    expect(t.follow["b"]).to contain_exactly("'c'")
    expect(t.follow["s"]).to contain_exactly("YYEOF")
    expect(t.rows[0].action("'c'")).to eq("a: ε")
    expect(t.rows[0].action("'a'")).to be_an(Integer)
    expect(t.rows.values.count(&:accept)).to eq(1)
  end

  it "accepts at the final state even when an explicit EOF rule wins the default reduction" do
    t = table("%%\nstart: start YYEOF | 'a';")
    final = t.rows.fetch(t.rows.fetch(t.rows.fetch(0).gotos.fetch("start")).shifts.fetch("YYEOF"))
    expect(final.action("YYEOF")).to eq(:accept)
    expect(final.reads?).to be(false)
  end

  it "honors nonassociative errors even when the state has a default reduction" do
    t = table("%nonassoc '<'\n%%\ns: s '<' s | 'n';")
    row = t.rows.values.find { |r| r.default == "s: s '<' s" }
    expect(row.action("'<'")).to be_nil
    expect(row.action("YYEOF")).to eq(row.default)
    expect(row.reads?).to be(true)
  end
end
