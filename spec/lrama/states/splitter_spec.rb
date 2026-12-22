# frozen_string_literal: true

RSpec.describe "IELR state splitting" do
  {
    "redirect_order.y" => %w[t0 t1 t1 t1 t0],
    "recursive_merge.y" => %w[t0 t0 t2 t1 t3 t1 t2],
  }.each do |name, sentence|
    it "accepts a sentence that canonical LR(1) accepts when a merge propagates back to its transition in #{name}" do
      interpreter = Lrama::Interpreter.load(fixture_path("ielr/#{name}"))

      expect(interpreter.parse(sentence).outcome).to eq(:accept)
    end
  end

  it "removes a state that loses its last incoming transition to an isocore" do
    path = fixture_path("ielr/unreachable_core.y")
    states = Lrama::Pipeline.new.then { |pipeline| pipeline.compute_states(pipeline.build_grammar(File.read(path), path)) }.states
    destinations = states.flat_map { |state| state.transitions.map(&:to_state) }.uniq

    # Bison also generates 25 states.
    expect(states.size).to eq(25)
    expect(states.drop(1) - destinations).to be_empty
  end
end
