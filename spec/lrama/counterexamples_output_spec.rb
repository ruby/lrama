# frozen_string_literal: true

require "stringio"

RSpec.describe "counterexamples output" do
  let(:grammar_source) do
    <<~Y
      %token ID ','

      %%

      s: a ID
       ;

      a: expr
       ;

      expr: %empty
          | expr ID ','
          ;
    Y
  end

  let(:pipeline) { Lrama::Pipeline.new }
  let(:grammar) { pipeline.build_grammar(grammar_source, "ids.y") }
  let(:states) { pipeline.compute_states(grammar) }

  context "when lookaheads share both derivations" do
    let(:grammar_source) do
      <<~Y
        %token X Y
        %%
        s: p opt q;
        p: a | b;
        a: %empty;
        b: %empty;
        opt: %empty;
        q: X | Y;
      Y
    end

    it "lists both tokens on a single counterexample" do
      examples = states.counterexamples_for(states.states.find(&:has_conflicts?))
      expect(examples.map(&:conflict_label)).to eq(["tokens X, Y"])
      expect(examples.first.example1).to eq("• opt q $end")
    end
  end

  context "when lookaheads reach the same reductions along different paths" do
    let(:grammar_source) do
      <<~Y
        %token A B X Y Z
        %%
        s: A p X | A q Y | B p Y | B q X | B p Z | B q Z;
        p: 'x';
        q: 'x';
      Y
    end

    it "keeps the shortest path for each token in one search per reduction" do
      cex = Lrama::Counterexamples.new(states)
      allow(cex).to receive(:reachable_state_items).and_call_original
      examples = cex.compute(states.states.find(&:has_conflicts?))

      expect(examples.map { |e| [e.example1, e.example2] }).to eq([
        ["A 'x' • X $end", "B 'x' • X $end"],
        ["B 'x' • Y $end", "A 'x' • Y $end"],
        ["B 'x' • Z $end", "B 'x' • Z $end"]
      ])
      expect(cex).to have_received(:reachable_state_items).twice
    end
  end

  context "with a nullable lookahead" do
    let(:grammar_source) do
      <<~Y
        %token X
        %%
        s: a q | b q;
        a: %empty;
        b: %empty;
        q: %empty | z;
        z: X;
      Y
    end

    let(:cex) { Lrama::Counterexamples.new(states) }
    let(:state) { states.states.find(&:has_conflicts?) }

    it "finds both EOF and X even when a search reaches the end of a rule" do
      expect(cex.compute(state).map(&:conflict_label)).to eq(["token $end", "token X"])
    end

    it "finishes the current example and skips later lookaheads at the cumulative limit" do
      stub_const("Lrama::Counterexamples::CumulativeTimeLimit", -1)
      expect { expect(cex.compute(state).map(&:conflict_label)).to eq(["token $end"]) }
        .to output(/CumulativeTimeLimit/).to_stderr_from_any_process
    end

    def simulate_path_durations(*durations)
      now = 0
      stub_const("Lrama::Counterexamples::PathSearchTimeLimit", 10)
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
      allow(cex).to receive(:start_search).and_wrap_original do |search, target|
        now += durations.shift || 0
        search.call(target)
      end
      allow(Timeout).to receive(:timeout) do |limit, error, message, &block|
        deadline = now + limit
        result = block.call
        if now > deadline
          now = deadline
          raise error, message
        end
        result
      end
    end

    it "gives each reduction its own timeout even when their combined duration exceeds it" do
      simulate_path_durations(6, 6)
      expect(cex.compute(state).map(&:conflict_label)).to eq(["token $end", "token X"])
    end

    it "continues with the next lookahead when only the second reduction times out" do
      simulate_path_durations(2, 11)
      stub_const("Lrama::Counterexamples::CumulativeTimeLimit", 13)
      expect { expect(cex.compute(state).map(&:conflict_label)).to eq(["token X"]) }
        .to output(/#shortest_path: timeout/).to_stderr_from_any_process
    end

    it "counts a timed out search towards the cumulative limit" do
      simulate_path_durations(2, 11)
      stub_const("Lrama::Counterexamples::CumulativeTimeLimit", 11)
      expect { expect(cex.compute(state)).to be_empty }
        .to output(/CumulativeTimeLimit/).to_stderr_from_any_process
    end

    it "keeps completed examples if a later search times out" do
      allow(cex).to receive(:shortest_path).and_call_original
      allow(cex).to receive(:shortest_path).with(state, anything, have_attributes(display_name: "X"))
        .and_raise(Timeout::Error)
      expect { expect(cex.compute(state).map(&:conflict_label)).to eq(["token $end"]) }
        .to output(/Counterexamples calculation/).to_stderr_from_any_process
    end
  end

  context "when a nullable prefix can also produce the lookahead" do
    let(:grammar_source) do
      <<~Y
        %token X Y
        %right X
        %%
        s: a q | b q;
        a: %empty;
        b: %empty;
        q: opt X;
        opt: %empty %prec X | z;
        z: X Y;
      Y
    end

    it "advances within the rule without duplicating its suffix" do
      io = StringIO.new
      Lrama::Reporter.new(counterexamples: true).report(io, states)
      expect(io.string).to include("Example: • X $end\n")
    end
  end

  describe "warning output" do
    it "suggests rerunning with -Wcounterexamples when conflicts exist" do
      io = StringIO.new
      logger = Lrama::Logger.new(io)

      Lrama::Warnings.new(logger, true, {}).warn(grammar, states)

      expect(io.string).to include("warning: shift/reduce conflicts: 1 found\n")
      expect(io.string).to include("note: rerun with option '-Wcounterexamples' to generate conflict counterexamples\n")
    end

    it "renders nonunifying counterexamples with first and second examples" do
      io = StringIO.new
      logger = Lrama::Logger.new(io)

      Lrama::Warnings.new(logger, true, { counterexamples: true }).warn(grammar, states)

      expect(io.string).to include("warning: shift/reduce conflict on token ID [-Wcounterexamples]\n")
      expect(io.string).to include("  First example: expr • ID ',' ID $end\n")
      expect(io.string).to include("  Second example: expr • ID $end\n")
      expect(io.string).to include("  Shift derivation\n")
      expect(io.string).to include("  Reduce derivation\n")
    end

    it "can enable counterexamples while other warnings are disabled" do
      io = StringIO.new
      logger = Lrama::Logger.new(io)

      Lrama::Warnings.new(logger, false, { none: true, counterexamples: true }).warn(grammar, states)

      expect(io.string).to include("shift/reduce conflict on token ID [-Wcounterexamples]")
      expect(io.string).not_to include("shift/reduce conflicts: 1 found")
    end
  end

  describe "report output" do
    def report_for(source)
      grammar = pipeline.build_grammar(source, "example.y")
      io = StringIO.new
      Lrama::Reporter.new(states: true, counterexamples: true).report(io, pipeline.compute_states(grammar))
      io.string
    end

    it "renders counterexample lines inside the state report" do
      report = report_for(grammar_source)

      expect(report).to include("shift/reduce conflict on token ID:\n")
      expect(report).to include("      First example: expr • ID ',' ID $end\n")
      expect(report).to include("      Second example: expr • ID $end\n")
      expect(report).to include("      Shift derivation\n")
      expect(report).to include("      Reduce derivation\n")
    end

    it "collapses ambiguous arithmetic conflicts to a shared example" do
      report = report_for(<<~Y)
        %token NUM
        %%
        exp:
          exp '+' exp
        | exp '-' exp
        | exp '*' exp
        | exp '/' exp
        | NUM
        ;
      Y

      expect(report).to include("shift/reduce conflict on token '/':\n")
      expect(report.lines.count("      Example: exp '+' exp • '/' exp\n")).to eq(1)
      expect(report).not_to include("      First example: exp '+' exp • '/' exp\n")
      expect(report).not_to include("      Second example: exp '+' exp • '/' exp\n")
    end

    it "preserves different suffixes after a shared prefix in nonunifying examples" do
      report = report_for(<<~Y)
        %token ID A B
        %%
        s: a ID A | b ID B;
        a: expr;
        b: expr ID;
        expr: %empty;
      Y

      expect(report).to include("      First example: expr • ID ID B $end\n")
      expect(report).to include("      Second example: expr • ID A $end\n")
      expect(report).not_to include("      Example: expr • ID\n")
    end

    it "keeps separate reduce/reduce counterexamples when the lookahead changes the witness" do
      report = report_for(<<~Y)
        %token X Y
        %%
        s: p q ;
        p: a | b ;
        a: %empty ;
        b: %empty ;
        q: x | y ;
        x: X ;
        y: Y ;
      Y

      expect(report).to include("    reduce/reduce conflict on token X:\n")
      expect(report).to include("      Example: • X $end\n")
      expect(report).to include("    reduce/reduce conflict on token Y:\n")
      expect(report).to include("      Example: • Y $end\n")
      expect(report).not_to include("    reduce/reduce conflict on tokens X, Y:\n")
    end
  end
end
