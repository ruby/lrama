# frozen_string_literal: true

RSpec.describe Lrama::Grammar::Parameterized::Resolver do
  it "uses the last matching inline definition after adding or replacing rules" do
    resolver = described_class.new
    node = Lrama::Grammar::Node::RuleRhs::InstantiateRule.new(name: "opt", args: [], location: nil)
    first, second = Array.new(2) { Lrama::Grammar::Parameterized::Rule.new("opt", [], [], is_inline: true) }

    resolver.add_rule(first)
    expect(resolver.find_inline(node)).to equal(first)
    resolver.add_rule(second)
    expect(resolver.find_inline(node)).to equal(second)
    resolver.rules = [second, first]
    expect(resolver.find_inline(node)).to equal(first)
  end
end
