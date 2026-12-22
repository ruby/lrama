# frozen_string_literal: true

RSpec.describe Lrama::States::Splitter do
  def compute_states(path, ielr: true)
    text = File.read(path)
    grammar = Lrama::Pipeline.new(define: ielr ? { "lr.type" => "ielr" } : {}).build_grammar(text, path)
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute(ielr: ielr)
    states
  end

  def dump(states)
    states.states.map do |state|
      [
        state.id,
        state.kernels.map(&:display_name),
        state.transitions.map { |transition| [transition.next_sym.name, transition.to_state.id] },
        state.reduces.map { |reduce| [reduce.rule.id, reduce.look_ahead&.map(&:name)] },
      ]
    end
  end

  grammars = Dir[File.expand_path("../../fixtures/ielr/*.y", __dir__)].sort +
             [File.expand_path("../../fixtures/integration/ielr.y", __dir__)]

  grammars.each do |path|
    name = path.split("/").last(2).join("/")

    it "preserves the automaton when loading annotations for #{name}" do
      states = compute_states(path)
      before = dump(states)
      states.states_in_creation_order.each do |state|
        expect(state.item_lookahead_set.keys).to match_array(state.kernels)
      end
      expect(dump(states)).to eq(before)
    end
  end

  it "does not repeat the split check when generating or inspecting a split automaton" do
    allow(Lrama::States::SplitCheck).to receive(:new).and_raise("redundant split check")
    states = compute_states(fixture_path("ielr/merged_lookaheads.y"))
    expect(states.states.flat_map(&:annotation_list)).not_to be_empty
  end

  it "preserves the resolved actions for a conflict that never needs a split" do
    source = "%right op\n%%\nexpr: expr op expr | 'n';\n"
    pipeline = Lrama::Pipeline.new
    states = pipeline.compute_states(pipeline.build_grammar(source, "right.y"), ielr: true)
    state = states.states.find { |s| s.resolved_conflicts? }

    expect(state.inadequacy_list.values.first.last.selected_look_ahead.map(&:name)).to eq(["YYEOF"])
  end

  it "keeps the original conflict and each isocore's filtered lookaheads" do
    states = compute_states(fixture_path("ielr/merged_lookaheads.y"))
    original = states.states.find { |state| state.ielr_isocores.size > 1 }

    expect(original.inadequacy_list.keys.map(&:name)).to eq(["'e'"])
    expect(original.annotation_list.first.contribution_matrix.values).to eq([1, 2])
    lookaheads = original.ielr_isocores.map do |state|
      state.item_lookahead_set.values.map { |bits| states.terms_of_bitmap(bits).map(&:name) }
    end
    expect(lookaheads).to eq([[["'e'"], []], [[], ["'e'"]]])
  end

  it "numbers compact LR(0) states by first discovery and records the first predecessor" do
    expect(described_class).to receive(:new).and_wrap_original do |constructor, states, lookaheads, grammar, creators, closure|
      first = [0]
      states.each_with_index do |state, id|
        expect(state.id).to eq(id)
        state.transitions.each { |transition| first[transition.to_state.id] ||= id }
      end
      expect(creators).to eq(first)
      constructor.call(states, lookaheads, grammar, creators, closure)
    end
    compute_states(fixture_path("ielr/phase_3_orphans.y"))
  end

  def capture(name, klass = described_class)
    instance = nil
    allow(klass).to receive(:new).and_wrap_original do |constructor, *args|
      instance = constructor.call(*args)
    end
    states = compute_states(fixture_path("ielr/#{name}.y"))
    [instance, states]
  end

  it "uses a lane for one conditional contribution and a matrix for two" do
    single, = capture("unconditional_empty_reduction", described_class::AnnotationLists)
    expect { |b| single.lanes.each(&b) }.to yield_successive_args([2, 1, 1 << 4])
    expect(single.annotation_lists).to be_empty

    multiple, = capture("merged_lookaheads", described_class::AnnotationLists)
    expect { |b| multiple.lanes.each(&b) }.not_to yield_control
    expect(multiple.annotation_lists.fetch(5).map(&:last)).to eq([[1, 2]])
  end

  it "queues only newly reached lane tokens, including those added during propagation" do
    annotations, = capture("merged_lookaheads", described_class::AnnotationLists)
    lanes = annotations.lanes
    lanes.add_tokens(5, 3, 1)
    lanes.add_tokens(5, 3, 3)

    visits = []
    lanes.each_pending do |id, items, tokens|
      visits << [id, items, tokens]
      lanes.add_tokens(id, items, 6) if visits.size == 1
    end

    expect(visits).to eq([[5, 3, 3], [5, 3, 4]])
    expect { |b| lanes.each(&b) }.to yield_successive_args([5, 3, 7])
  end

  it "keeps the destinations inherited by a copy independent of later redirects" do
    transitions, = capture("merged_lookaheads", described_class::Transitions)
    transitions.copy(3, 20)
    transitions.redirect(3, 0, 5)

    expect(transitions.destination(3, 0)).to eq(5)
    expect(transitions.destination(20, 0)).to eq(19)
  end

  it "restores constant lookaheads excluded from the slots used for propagation" do
    splitter, states = capture("distinct_annotation_contributions")
    filters, values = splitter.phase_3_lookaheads.fetch(12)

    expect(states.terms_of_bitmap(filters.first).map(&:name)).to eq(["YYEOF", "'b'"])
    expect(states.terms_of_bitmap(values.first).map(&:name)).to eq(["'c'"])
  end

  it "propagates the constant token from state 12 even when its slot is empty" do
    filters, states = capture("distinct_annotation_contributions", described_class::LookaheadSetFilters)
    incoming = []
    filters.propagate_lookaheads([0], 12, 6, incoming)

    expect(states.terms_of_bitmap(incoming.fetch(0)).map(&:name)).to eq(["'c'"])
  end

  it "only solves Phase 4 reduction lookaheads for states with isocores" do
    splitter, states = capture("multiple_predecessor_lookaheads")
    split = states.states_in_creation_order.select { |state| state.ielr_isocores.size > 1 }

    expect(split.map(&:id)).to eq([4, 10, 15, 16])
    expect(splitter.look_aheads.keys).to eq([10, 16])
  end

  it "retains phase 3 orphans in the original isocore after a redirect" do
    states = compute_states(fixture_path("ielr/phase_3_orphans.y"))
    report = StringIO.new
    Lrama::Reporter::Ielr.new(ielr: true).report(report, states)

    expect(report.string).to include("state 3 -- n4 --> state 49 [IELR split]")
    expect(report.string).to include(<<~REPORT.chomp)
      n4 • n1 n3 n1  (rule 25)
                state 23 [LALR core]: [t0, t3]
                state 49 [IELR split]: [t0]
    REPORT
  end

  it "recomputes tokens which Phase 3 tracks for an item but not for its predecessor item" do
    states = compute_states(fixture_path("ielr/phase_4_goto_follows.y"))
    report = StringIO.new
    Lrama::Reporter::Ielr.new(ielr: true).report(report, states)

    expect(report.string).to include(<<~REPORT.chomp)
      t0 n1 n0 • t2 n1  (rule 14)
                state 17 [LALR core]: [t0]
                state 49 [IELR split]: [t0, t1]
    REPORT
  end

  it "does not propagate a later merge past an unrecomputed transition in a cycle" do
    states = compute_states(fixture_path("ielr/recursive_merge.y"))
    core = states.states.fetch(11)

    expect(core.ielr_isocores.map(&:id)).to eq([11, 50, 52])
    lookaheads = core.ielr_isocores.map do |state|
      states.terms_of_bitmap(state.item_lookahead_set.fetch(core.kernels.first)).map(&:name)
    end
    expect(lookaheads).to eq([%w[YYEOF t2], %w[YYEOF t2 t3], %w[YYEOF t2 t3]])
  end

  {
    "redirect_order.y" => %w[t0 t1 t1 t1 t0],
    "recursive_merge.y" => %w[t0 t0 t2 t1 t3 t1 t2],
  }.each do |name, sentence|
    it "accepts a sentence that canonical LR(1) accepts when a merge propagates back to its transition in #{name}" do
      interpreter = Lrama::Interpreter.load(fixture_path("ielr/#{name}"))

      expect(interpreter.parse(sentence).outcome).to eq(:accept)
    end
  end

  {
    # A kernel item overrides a transition shared by the closure.
    "overridden_transition.y" => [20, %w[t0 t1 t0 t1 t0 t1 t0 t1]],
    # Two kernel items contribute to one reduction.
    "multiple_lane_items.y" => [15, %w[b b id t0]],
  }.each do |name, (size, sentence)|
    it "splits #{name} into as many states as Bison and accepts what canonical LR(1) accepts" do
      path = fixture_path("ielr/#{name}")

      expect(compute_states(path).states.size).to eq(size)
      expect(Lrama::Interpreter.load(path).parse(sentence).outcome).to eq(:accept)
    end
  end

  it "splits states whose kernels have equal rules" do
    interpreter = Lrama::Interpreter.load(fixture_path("ielr/equal_rules.y"))

    [%w['a' 'd'], %w['b' 'd'], %w['a' 'e'], %w['b' 'e']].each do |first, last|
      expect(interpreter.parse([first, "'c'", "'f'", last]).outcome).to eq(:accept)
    end
  end

  it "removes a state that loses its last incoming transition to an isocore" do
    states = compute_states(fixture_path("ielr/unreachable_core.y")).states
    destinations = states.flat_map { |state| state.transitions.map(&:to_state) }.uniq

    # Bison also generates 25 states.
    expect(states.size).to eq(25)
    expect(states.drop(1) - destinations).to be_empty
  end

  it "filters lookaheads at each transition through a recursive rule" do
    grammar = <<~GRAMMAR
      %%
      start: expr;
      expr: 'a' | left | 'a' right;
      left: 'a' | expr 'b';
      right: expr 'b';
    GRAMMAR
    pipeline = Lrama::Pipeline.new
    states = pipeline.compute_states(pipeline.build_grammar(grammar, "recursive.y"), ielr: true)
    state = states.states.fetch(5)

    expect(state.lookahead_set_filters.values.uniq.size).to eq(1)
    expect(state.item_lookahead_set.values.map { |bits| states.terms_of_bitmap(bits).map(&:name) }).to eq([["'b'"], []])
  end

  it "keeps the actions from before precedence resolved a conflict in an unsplit state" do
    grammar = <<~GRAMMAR
      %right op
      %%
      s: expr | 'a' x 'd' | 'b' y 'd' | 'a' y 'e' | 'b' x 'e';
      expr: expr op expr | 'n';
      x: 'c';
      y: 'c';
    GRAMMAR
    pipeline = Lrama::Pipeline.new
    states = pipeline.compute_states(pipeline.build_grammar(grammar, "precedence.y"), ielr: true)
    state = states.states.fetch(17)

    expect(state.reduces.first.selected_look_ahead.map(&:name)).to eq(["YYEOF"])
    expect(state.inadequacy_list.values.first.last.selected_look_ahead.map(&:name)).to eq(["YYEOF", "op"])
  end

  it "keeps the LALR destinations in goto_follows in symbol order after a redirect" do
    states = compute_states(fixture_path("ielr/initial_item_lookaheads.y"))
    state = states.states.fetch(5)

    expect(state.nterm_transitions.map { |goto| goto.to_state.id }).to eq([16, 5, 6])
    expect(state.goto_follows.keys.map { |goto| goto.to_state.id }).to eq([10, 5, 6])
  end

  it "records redirects back to the LALR isocore in predecessor order" do
    states = compute_states(fixture_path("ielr/distinct_annotation_contributions.y"))
    expect(states.states.fetch(6).predecessors.map(&:id)).to eq([2, 18, 16])
  end

  it "splits a state whose conflict depends on the context" do
    lalr = compute_states(fixture_path("integration/ielr.y"), ielr: false)
    ielr = compute_states(fixture_path("integration/ielr.y"))

    expect(ielr.states.size).to be > lalr.states.size
    expect(ielr.states.any?(&:split_state?)).to be true
    expect(lalr.states.any?(&:split_state?)).to be false
  end
end
