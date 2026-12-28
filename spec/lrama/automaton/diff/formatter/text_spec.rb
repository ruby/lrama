# frozen_string_literal: true

require_relative "helper"

RSpec.describe Lrama::Automaton::Diff::Formatter::Text do
  include_context "calc graph diff"

  it "reports state matches, transitions and lookaheads in state order" do
    check_golden("txt", described_class.new(result, old_graph, new_graph, color: false).render)
  end

  it "applies color without changing the report text" do
    colored = described_class.new(result, old_graph, new_graph, color: true).render
    plain = described_class.new(result, old_graph, new_graph, color: false).render
    expect(colored).to include("\e[32m", "\e[33m")
    expect(colored.gsub(/\e\[\d+m/, "")).to eq(plain)
  end

  it "shows changes to emitted targets and their actions" do
    text = "%define lr.eliminate-unit-rules true\n%%\ns: t; t: 'x';"
    old = build_graph("old.y", text: text)
    current = build_graph("new.y", text: text.sub("'x'", "'x' { log(); }"))
    output = described_class.new(compare_graphs(old, current), old, current, color: false).render
    expect(output).to include("action      changed 1", "~ t: 'x'", "table target 2 -> 1")
  end

  it "omits unchanged states from the details" do
    same = compare_graphs(old_graph, old_graph)
    output = described_class.new(same, old_graph, old_graph, color: false).render
    expect(output).to include("unchanged 18")
    expect(output).not_to match(/^State /)
  end

  it "shows the conflict token and rule under both added and removed states" do
    old = build_graph("old.y", text: "%%\ns: 'x';")
    new = build_graph("new.y", text: "%%\ns: 'x' | e; e: e '+' e | 'n';")
    id = new.states.find { |node| !node.conflicts.empty? }.id
    [[old, new, "- -> #{id}  [added]", "+"], [new, old, "#{id} -> -  [removed]", "-"]].each do |before, after, heading, mark|
      output = described_class.new(compare_graphs(before, after), before, after, color: false).render
      state = output.split(/^State /).find { |section| section.start_with?(heading) }
      expect(state).to include("  conflicts\n    #{mark} shift_reduce on '+' (e: e '+' e)")
    end
  end
end
