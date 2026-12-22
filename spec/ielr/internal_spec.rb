# frozen_string_literal: true

require_relative "lib/inputs"

# The generated parser can be correct while redundant computations inside of IELR
# disagree. These checks replace one computation with the one which it is derived from,
# and use private names of Lrama::States. Rewrite them when the names change.
RSpec.describe "IELR internals" do
  fixtures = IELRVerify::Inputs.sources(IELRVerify::Inputs.default_paths, 0, 0)
  random = IELRVerify::Inputs.sources([], 300, 0).select { |source| source.name.start_with?("random-") }
  sources = fixtures + random
  graphs = {}

  def compute(source, states_class = Lrama::States)
    grammar = Lrama::Pipeline.new(define: { "lr.type" => "ielr" }).build_grammar(source.text.dup.force_encoding("UTF-8"), source.name)
    states = states_class.new(grammar, Lrama::Tracer.new(StringIO.new))
    states.compute(ielr: true)
    [states, grammar]
  end

  # The snapshot has no lookahead sets of reductions which are always taken.
  def snapshot(states, grammar)
    graph = Lrama::Automaton::GraphBuilder.build(states, grammar, lr_type: :ielr, grammar_file: "grammar.y", defines: {})
    [Lrama::Automaton::Snapshot.dump(graph), states.states.map { |state| state.reduces.map(&:look_ahead_bits) }]
  end

  define_method(:expect_same) do |states_class|
    differing = sources.reject do |source|
      graphs[source.name] ||= snapshot(*compute(source))
      graphs[source.name] == snapshot(*compute(source, states_class))
    end
    expect(differing.map(&:name)).to eq([])
  end

  # Phase 4 solves only the states which have isocores.
  it "computes the same lookahead sets for the whole automaton after splitting" do
    expect_same(Class.new(Lrama::States) do
      private

      def compute_look_ahead_sets
        @split_look_aheads = nil
        super
      end
    end)
  end

  it "computes the same lookahead sets with the relations of DeRemer and Pennello" do
    expect_same(Class.new(Lrama::States) do
      private

      def compute_look_ahead_sets
        @split_look_aheads = nil
        super
      end

      def compact_states?
        false
      end
    end)
  end

  # Tokens which are in every context end a lane, because they can not cause a split.
  it "splits the same states when annotations of constant lookaheads are kept" do
    snapshots = sources.map { |source| [source.name, graphs[source.name] ||= snapshot(*compute(source))] }.to_h
    stub_const("Lrama::States::Splitter::AlwaysLookaheads", Class.new(Lrama::States::Splitter::AlwaysLookaheads) do
      def variable_tokens(_state_id, _index, tokens)
        tokens
      end
    end)

    differing = sources.reject { |source| snapshots[source.name] == snapshot(*compute(source)) }
    expect(differing.map(&:name)).to eq([])
  end

  it "keeps the automaton when the tables for reports are computed" do
    differing = sources.reject do |source|
      states, grammar = compute(source)
      before = snapshot(states, grammar)
      states.resolve_ielr_tables
      before == snapshot(states, grammar)
    end
    expect(differing.map(&:name)).to eq([])
  end

  # Reports compute only the lookaheads which Phase 3 did not compute in full.
  it "knows which lookaheads Phase 3 computes in full" do
    wrong = []
    stub_const("Lrama::States::Splitter::LookaheadSetFilters", Class.new(Lrama::States::Splitter::LookaheadSetFilters) do
      define_method(:compute) do |annotations|
        super(annotations).tap { |found| verify_complete_filters if found }
      end

      define_method(:verify_complete_filters) do
        complete = complete_lookahead_set_filters
        partial = @partial_lookaheads
        @partial_lookaheads = true
        wrong << "partial_lookaheads" if complete != complete_lookahead_set_filters
        @partial_lookaheads = partial
        complete.each_with_index do |filters, id|
          @states[id].kernels.each_with_index do |kernel, index|
            next if filters.nil? || filters[index] == 0
            wrong << kernel.to_s if complete_incoming_tokens(complete, id, kernel, filters[index]) != filters[index]
          end
        end
      end
    end)
    sources.each { |source| compute(source) }
    expect(wrong).to eq([])
  end

  # A redirected transition can keep its isocore while the lookaheads stay the same,
  # because no earlier isocore can become compatible.
  it "splits only states which disagree on an annotation" do
    agreeing = []
    stub_const("Lrama::States::Splitter::Isocores", Class.new(Lrama::States::Splitter::Isocores) do
      define_method(:apply) do
        @isocore_ids.each_with_index do |ids, lalr_isocore|
          (ids || []).combination(2) do |pair|
            sets = pair.map { |id| @item_lookahead_sets[id] }
            agreeing << lalr_isocore if sets.all? && @filters.is_compatible?(sets[0], lalr_isocore, sets[1])
          end
        end
        super()
      end
    end)
    sources.each { |source| compute(source) }
    expect(agreeing).to eq([])
  end

  it "has tables for reports which follow the definitions" do
    sources.each do |source|
      states, = compute(source)
      2.times { states.resolve_ielr_tables }
      states.states_in_creation_order.each do |state|
        targets = state.transitions.map(&:to_state)
        annotated = targets.reject { |target| target.lalr_isocore.annotation_list.empty? }
        # Definition 3.40 (propagate_lookaheads)
        missing = annotated.select do |target|
          state.propagate_lookaheads(target).any? { |item, bits| bits & ~target.item_lookahead_set[item] != 0 }
        end
        expect(missing).to eq([])
        # The gotos of the LALR automaton stay, although the transitions were redirected.
        expect(state.goto_follows.keys.map(&:to_state).select(&:split_state?)).to eq([]) unless state.split_state?
        shifts = state.inadequacy_list.values.flatten.grep(Lrama::State::Action::Shift).map(&:to_state)
        expect(shifts - (state.split_state? ? targets : targets.map(&:lalr_isocore))).to eq([])
        state.annotation_list.each do |annotation|
          contributed = annotation.contribution_matrix.values.compact.reduce(0, :|)
          expect(state.kernels.each_index.map { |index| annotation.contributed?(index) }).to eq(state.kernels.each_index.map { |index| contributed[index] == 1 })
        end
        expect(state.reduces.select(&:default_reduction).map(&:rule)).to eq([state.default_reduction_rule].compact)
      end
    end
  end

  it "describes annotations" do
    states, = compute(sources.find { |source| source.name == "random_34519" })
    states.resolve_ielr_tables
    shift = "Lrama::State::Action::Shift"
    reduce = "Lrama::State::Action::Reduce: (n0: c n0 \u2022  (rule 3))"

    expect(states.states_in_creation_order.flat_map(&:annotation_list).map(&:to_s)).to include(
      "State: 4, Token: b, Actions: [#{shift}, #{reduce}], Contributions: [#{shift}: always, #{reduce}: [1]]"
    )
  end

  it "fails when the number of conflicts is not the expected one" do
    source = Struct.new(:name, :text).new("expect", "%expect 1\n%%\ns: 'a';\n")
    states, = compute(source)

    expect { states.validate!(Lrama::Logger.new(StringIO.new)) }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
  end

  it "traces every state" do
    output = StringIO.new
    grammar = Lrama::Pipeline.new.build_grammar("%%\ns: 'a';\n", "trace")
    states = Lrama::States.new(grammar, Lrama::Tracer.new(output, automaton: true))
    states.compute(ielr: true)

    expect(output.string.scan(/^Processing state (\d+)/).flatten.map(&:to_i)).to eq(states.states.map(&:id))
  end

  # Without this shortcut the parser is the same and only the generation is slower.
  it "sees that no state needs a split before Phase 3 as often as before" do
    unsplit = 0
    stub_const("Lrama::States::Splitter", Class.new(Lrama::States::Splitter) do
      define_method(:split) do
        super().tap { unsplit += 1 unless @isocores }
      end
    end)
    sources.each { |source| compute(source) }

    # Raise the number when more grammars are recognized or added.
    expect(unsplit).to be >= 185
  end
end
