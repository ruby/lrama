# frozen_string_literal: true

RSpec.describe Lrama::States::PslrSplitter do
  # Definitions 3.43-3.47 of the PSLR dissertation without any shortcut: every visit of a
  # transition propagates all lookaheads and compares them with the isocores again.
  class ReferenceSplitter
    Isocore = Struct.new(:original, :lookaheads, :recomputed, :targets)

    attr_reader :isocores

    def initialize(states, compatibility, canonical)
      @states = states
      @compatibility = compatibility
      @canonical = canonical
      @isocores = states.map { |state| Isocore.new(state, state.item_lookahead_set, false, nil) }
      index = states.zip(@isocores).to_h.compare_by_identity
      @isocores.each { |isocore| isocore.targets = isocore.original.transitions.map { |transition| index[transition.to_state] } }
    end

    def split
      @isocores.each { |isocore| isocore.targets.each_index { |i| compute_state(isocore, i) } }
      self
    end

    private

    def compute_state(isocore, position)
      original = isocore.targets[position].original
      incoming = isocore.original.propagate_lookaheads(original, nil, lookaheads: isocore.lookaheads)
      target = @isocores.find { |candidate| candidate.original.equal?(original) && compatible?(candidate, incoming) }
      if target.nil?
        first = @isocores.find { |candidate| candidate.original.equal?(original) }
        target = Isocore.new(original, incoming, true, first.targets.dup)
        @isocores << target
      elsif !target.recomputed
        target.recomputed = true
        target.lookaheads = incoming
      else
        merge_lookaheads(target, incoming)
      end
      isocore.targets[position] = target
    end

    def merge_lookaheads(isocore, incoming)
      merged = isocore.lookaheads.merge(incoming) { |_, a, b| a | b }
      return if merged == isocore.lookaheads

      isocore.lookaheads = merged
      isocore.targets.each_index do |i|
        break unless isocore.targets[i].recomputed

        compute_state(isocore, i)
      end
    end

    def compatible?(isocore, incoming)
      return true unless isocore.recomputed
      return isocore.lookaheads == incoming if @canonical

      state = isocore.original
      state.annotation_list.all? do |annotation|
        a, b = [isocore.lookaheads, incoming].map { |lookaheads| annotation.dominant_contribution(lookaheads, state.kernels) }
        a.nil? || b.nil? || a == b
      end && @compatibility.compatible?(state, isocore.lookaheads, incoming)
    end
  end

  def states_before_split(text)
    grammar = Lrama::Parser.new(text, "states/pslr_splitter.y").parse
    grammar.prepare
    grammar.validate!
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute
    states.send(:restore_original_states)
    states.send(:compute_predecessors)
    states.send(:compute_goto_tables, states.send(:lalr_lookaheads))
    states.send(:build_scanner_fsa)
    states.send(:build_length_precedences)
    states.send(:compute_inadequacy_annotations)
    states.send(:build_pslr_compatibility)
    states
  end

  def compatibility(states)
    states.instance_variable_get(:@pslr_compatibility)
  end

  # For each state, the number of its LALR(1) state, its lookahead sets and its successors.
  def split(states)
    lalr_states = states.states.dup
    states.send(:split_states)
    ids = states.states.each_with_index.to_h.compare_by_identity
    states.states.map do |state|
      [
        lalr_states.index { |original| original.equal?(state.lalr_isocore) },
        state.item_lookahead_set.values,
        state.transitions.map { |transition| ids.fetch(transition.to_state) }
      ]
    end
  end

  def reference(states, canonical: false)
    lalr_states = states.states.dup
    isocores = ReferenceSplitter.new(lalr_states, compatibility(states), canonical).split.isocores
    isocores.map do |isocore|
      [
        lalr_states.index { |original| original.equal?(isocore.original) },
        isocore.lookaheads.values,
        isocore.targets.map { |target| isocores.index { |other| other.equal?(target) } }
      ]
    end
  end

  # Tokens match the same inputs, and nonterminals are shared between contexts.
  def random_grammar(random)
    tokens = %w[A B C D E F]
    nterms = %w[n0 n1 n2]
    rules = nterms.each_with_index.map do |nterm, i|
      rhs = Array.new(1 + random.rand(3)) { Array.new(random.rand(4)) { (tokens + nterms.drop(i)).sample(random: random) } }
      "#{nterm}: #{([tokens.sample(1, random: random)] + rhs).map { |symbols| symbols.empty? ? "%empty" : symbols.join(" ") }.uniq.join(" | ")};"
    end
    starts = Array.new(5) { [tokens, nterms, tokens].map { |symbols| symbols.sample(random: random) }.join(" ") }
    <<~GRAMMAR
      %define lr.type pslr
      %token-pattern A /a/
      %token-pattern B /a|b/
      %token-pattern C /ab/
      %token-pattern D /a+/
      %token-pattern E /e/
      %token-pattern F /f/
      %nonassoc E
      %left F
      %lex-prec A -s C
      %lex-prec A <- D
      %lex-no-tie yyall yyall
      %%
      s: #{(starts + nterms).uniq.join(" | ")};
      #{rules.join("\n")}
    GRAMMAR
  end

  it "builds the same states in the same order as the definitions" do
    random = Random.new(1)
    grown = 0
    40.times do
      text = random_grammar(random)
      states = states_before_split(text)
      expected = reference(states)
      original_count = states.states.size

      expect(split(states)).to eq(expected), text
      grown += 1 if states.states.size > original_count + 1
    end
    expect(grown).to be > 10
  end

  it "builds canonical LR(1) states in the order of the definitions" do
    random = Random.new(2)
    10.times do
      text = random_grammar(random).sub("%nonassoc", "%define pslr.tables canonical-lr\n%nonassoc")
      states = states_before_split(text)
      expected = reference(states, canonical: true)

      expect(split(states)).to eq(expected), text
    end
  end

  describe "the final check of the scanner" do
    def outgoing_transitions(states)
      states.states.map { |state| [state, state.transitions] }.to_h.compare_by_identity
    end

    it "accepts all states made by the splitter" do
      random = Random.new(3)
      checked = 0
      30.times do
        states = states_before_split(random_grammar(random))
        states.send(:split_states)
        transitions = outgoing_transitions(states)
        checked += transitions.values.sum(&:size)

        expect(states.send(:scanner_changing_transitions, transitions)).to be_empty
      end
      expect(checked).to be > 500
    end

    # LALR(1) states merge all contexts, so some of them select wrong tokens.
    it "finds the same transitions as the comparison of complete accept sets" do
      random = Random.new(4)
      found = 0
      30.times do
        states = states_before_split(random_grammar(random))
        transitions = outgoing_transitions(states)
        expected = transitions.flat_map { |state, outgoing| outgoing.map { |transition| [state, transition] } }
          .reject { |pair| states.send(:detect_pslr_inadequacies, [pair]).empty? }
        found += expected.size

        expect(states.send(:scanner_changing_transitions, transitions)).to eq(expected)
      end
      expect(found).to be > 10
    end
  end
end
