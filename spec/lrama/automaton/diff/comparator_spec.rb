# frozen_string_literal: true

require_relative "../helper"

RSpec.describe Lrama::Automaton::Diff::Comparator do
  include AutomatonSpecHelper

  let(:base) { build_graph(fixture_path("automaton/calc_base.y")) }
  let(:modified) { build_graph(fixture_path("automaton/calc_mod.y")) }

  def compare(old, new_graph, **options)
    matching = Lrama::Automaton::Diff::Matcher.new(old, new_graph).match
    described_class.new(old, new_graph, matching, **options).compare
  end

  it "has an empty diff against itself and its snapshot for every valid grammar fixture" do
    graph_fixture_paths.each do |path|
      graph = build_graph(path)
      snapshot = Lrama::Automaton::Snapshot.load(Lrama::Automaton::Snapshot.dump(graph))
      expect(compare(graph, graph)).not_to be_differs, path
      expect(compare(graph, snapshot)).not_to be_differs, path
    end
  end

  it "distinguishes rule actions and precedence from symbol attributes" do
    grammar = <<~GRAMMAR
      %token <int> T
      %left P
      %printer { show($$); } T
      %destructor { drop($$); } T
      %%
      s: T %prec P { use($1); };
    GRAMMAR
    before = build_graph("base.y", text: grammar)
    after = build_graph("new.y", text: grammar.sub("use", "copy").sub("%prec P", "").sub("<int>", "<long>")
      .sub("%left", "%right").sub("show", "print").sub("drop", "free"))
    result = compare(before, after)
    expect(result).to be_differs
    expect(result.attributes).to eq(action: ["s: T"], prec: ["s: T"], tag: ["T"], precedence: ["P"],
                                    printer: ["T"], destructor: ["T"])
    expect(result.states.map(&:status).uniq).to eq([:unchanged])
  end

  it "can exclude action-only changes while still detecting eliminated transitions" do
    [false, true].each do |eliminate|
      text = "%define lr.eliminate-unit-rules #{eliminate}\n%%\ns: t; t: 'x';"
      before = build_graph("before.y", text: text)
      after = build_graph("after.y", text: text.sub("'x'", "'x' { f(); }"))
      expect(compare(before, after)).to be_differs
      result = compare(before, after, actions: false)
      expect(result.attributes).to be_empty
      expect(result.differs?).to eq(eliminate)
      next unless eliminate

      edge = before.states.first.transitions.find { |t| t.kind == :shift }
      expect(result.states.first.changes[:transitions]).to include(
        include(symbol: "'x'", old_target: edge.target, new_target: edge.to)
      )
    end
  end

  it "ignores generated line numbers when inline actions move" do
    expect(compare(base, modified).attributes).to be_empty
  end

  it "finds no LALR/IELR changes in the unsplit sample grammars" do
    %w[calc.y json.y parse.y sql.y].each do |name|
      path = sample_path(name)
      expect(compare(build_graph(path, ielr: false), build_graph(path, ielr: true))).not_to be_differs, path
    end
  end

  it "compares state targets after matching even when every noninitial state is renumbered" do
    renumbered = Marshal.load(Marshal.dump(base))
    renumbered.states.each do |node|
      node.id += 100 unless node.id.zero?
      node.transitions.each { |transition| transition.to += 100 unless transition.to.zero? }
    end
    result = compare(base, renumbered)
    expect(result).not_to be_differs
    expect(result.summary.by_status).to eq(unchanged: 18)
    expect(result.states.map(&:changes).uniq).to eq([{}])
  end

  it "reports added items, rules and symbols and reverses additions into removals" do
    forward = compare(base, modified)
    reverse = compare(modified, base)
    expect(forward).to be_differs
    expect(forward.symbols).to eq(added: ["'%'"], removed: [])
    expect(forward.rules[:added]).to contain_exactly("expr: expr '%' expr", "expr: '-' expr")
    expect(forward.states.count { |state| state.changes.key?(:kernel) }).to eq(6)
    added = forward.states.select { |state| state.status == :added }.map(&:new_id)
    removed = reverse.states.select { |state| state.status == :removed }.map(&:old_id)
    expect(added.size).to eq(4)
    expect(added).to eq(removed)
  end

  it "distinguishes changed rows from lookaheads absorbed by the default reduction" do
    source = "%%\ns: a 'x' | 'z'; a: %empty;"
    old = build_graph("old.y", text: source)
    current = build_graph("new.y", text: source.sub("'x'", "'y'"))
    result = compare(old, current)
    expect(result.states.first).to have_attributes(status: :changed, table_row: :unchanged)
    expect(result.summary.by_table_row).to include(unchanged: 1, changed: 1)
    current.rule_info = nil
    expect(compare(old, current).states.first.table_row).to eq(:unknown)
  end

  it "reports rows that appear or disappear when precedence changes reachability" do
    source = "%left 'x'\n%%\ns: 'a' t 'x' | 'a' 'x' u; t: %empty %prec 'x'; u: 'b' | v; v: 'b';"
    old = build_graph("old.y", text: source)
    current = build_graph("new.y", text: source.sub("left", "right"))
    expect(compare(old, current).summary.by_table_row).to include(added: 4)
    expect(compare(current, old).summary.by_table_row).to include(removed: 4)
  end

  it "compares lookahead and selected tokens only when requested" do
    changed = Marshal.load(Marshal.dump(base))
    reduce = changed.states.flat_map(&:reductions).find { |r| r.lookahead && !r.lookahead.empty? }
    reduce.lookahead << "TOKEN"
    reduce.selected << "TOKEN"
    states = compare(base, changed).states.select { |state| state.status == :changed }
    expect(states.one?).to be(true)
    delta = { added: ["TOKEN"], removed: [] }
    expect(states.first.changes[:reductions]).to eq([{ rule: reduce.rule, change: :changed, lookahead: delta, selected: delta }])
    expect(compare(base, changed, lookaheads: false)).not_to be_differs
  end

  it "does not treat an unconditional reduction as having an empty lookahead set" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lookahead.y")
      File.write(path, "%%\nstart: prefix 'z' ; prefix: 'a' ;")
      old = build_graph(path)
      File.write(path, "%%\nstart: prefix 'z' | 'a' 'x' ; prefix: 'a' ;")
      new_graph = build_graph(path)
      result = compare(old, new_graph)
      changed = result.states.find { |state| state.changes.fetch(:transitions, []).any? { |t| t[:symbol] == "'x'" } }
      expect(changed.changes).not_to have_key(:reductions)
    end
  end

  it "distinguishes a shift from a goto on a symbol with the same name" do
    old = build_graph("old.y", text: "%token A\n%%\ns: A;")
    current = build_graph("new.y", text: "%%\ns: A; A: 'x';")
    changes = compare(old, current).states.first.changes[:transitions]
    expect(changes).to include(include(symbol: "A", old_kind: :shift, new_kind: :goto))
  end

  it "detects selection changes when the target stays the same" do
    source = "%left '+'\n%%\ns: s '+' s | 'n';"
    old = build_graph("old.y", text: source)
    current = build_graph("new.y", text: source.sub("left", "right"))
    changes = compare(old, current).states.flat_map { |s| s.changes.fetch(:transitions, []) }
    expect(changes).to include(include(change: :selection_changed, old_selected: false, new_selected: true))
  end

  it "exposes selection changes alongside a retargeted transition" do
    changed = Marshal.load(Marshal.dump(base))
    transition = changed.states.first.transitions.first
    old_to = transition.to
    transition.to = 0
    transition.selected = false
    expect(compare(base, changed).states.first.changes[:transitions]).to include(
      { symbol: transition.symbol, change: :retargeted, old_to: old_to, new_to: 0, old_selected: true, new_selected: false }
    )
  end

  it "reports the conflict or resolution created by a grammar precedence change" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "precedence.y")
      grammar = "%left '+'\n%%\nexpr: 'n' | expr '+' expr ;"
      File.write(path, grammar)
      left = build_graph(path)
      File.write(path, grammar.sub("%left", "%right"))
      right = build_graph(path)
      File.write(path, grammar.lines.drop(1).join)
      ambiguous = build_graph(path)
      resolution = compare(left, right).states.map { |s| s.changes[:resolutions] }.compact.fetch(0)
      expect(resolution[:removed].first[:which]).to eq(:reduce)
      expect(resolution[:added].first[:which]).to eq(:shift)
      result = compare(left, ambiguous)
      expect(result.summary.new_conflicts).to eq(shift_reduce: 1, reduce_reduce: 0)
      conflict = result.states.map { |s| s.changes[:conflicts] }.compact.fetch(0)
      expect(conflict[:added]).to eq([{ type: :shift_reduce, symbol: "'+'", rules: ["expr: expr '+' expr"] }])
    end
  end

  it "counts conflicts per token and reduction and compares resolutions" do
    graph = Marshal.load(Marshal.dump(base))
    state = graph.states.first
    conflict = Lrama::Automaton::Conflict
    state.conflicts = [
      conflict.new(type: :shift_reduce, symbols: %w[A B], rules: %w[r1]),
      conflict.new(type: :shift_reduce, symbols: %w[A], rules: %w[r2]),
      conflict.new(type: :reduce_reduce, symbols: %w[A B], rules: %w[r1 r2]),
      conflict.new(type: :reduce_reduce, symbols: %w[A], rules: %w[r1 r3]),
      conflict.new(type: :reduce_reduce, symbols: %w[A], rules: %w[r2 r3]),
    ]
    resolution = graph.states.flat_map(&:resolutions).first
    resolution.which = :error
    result = compare(base, graph)
    expect(result.summary.new_conflicts).to eq(shift_reduce: 2, reduce_reduce: 3)
    expect(result.states.first.changes[:conflicts][:added].size).to eq(7)
    expect(result.states.map { |s| s.changes[:resolutions] }.compact.first[:added]).to include(resolution.to_h)
  end
end
