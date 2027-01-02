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

  it "uses report numbers for headings and transition targets when states are omitted" do
    source = "%left 'a'\n%%\ns: 'b' t 'a' | 'b' 'a' u | 'c' v; t: %empty %prec 'a'; u: 'b' | 'd'; v: 'd' | 'd' 'e';"
    old = build_graph("old.y", text: source)
    current = build_graph("new.y", text: source.sub("'c' v;", "'c' v | 'd' v 'a';").sub("'d' 'e';", "'d' 'e' | 'd' 'e' 'f';"))
    result = compare_graphs(old, current)
    output = described_class.new(result, old, current, color: false).render
    expect(output).to include("State 9 -> 11 ", "State - -> 8 ", "v -> 8", "table row changed")
    json = JSON.parse(Lrama::Automaton::Diff::Formatter::Json.new(result, old, current).render)
    expect(json["states"]).to include(include("old_id" => 13, "old_report_id" => 9, "new_id" => 15, "new_report_id" => 11))
  end

  it "marks unavailable attributes and table rows when reading a v1 snapshot" do
    old_graph.rule_info = nil
    diff = compare_graphs(old_graph, new_graph)
    output = described_class.new(diff, old_graph, new_graph, color: false).render
    expect(output).to include("attributes  unknown (v1 snapshot)", "table row unknown")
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
