# frozen_string_literal: true

RSpec.describe "Lrama::Pipeline" do
  it "computes the same states as the command reports" do
    path = sample_path("calc.y")
    Dir.mktmpdir do |dir|
      report = File.join(dir, "calc.output")
      Lrama::Command.new(["-o", File.join(dir, "calc.c"), "--report-file=#{report}", path]).run
      pipeline = Lrama::Pipeline.new
      grammar = pipeline.build_grammar(File.read(path), path)
      states = pipeline.compute_states(grammar)

      expect(File.read(report).scan(/^State (\d+)$/).flatten.map(&:to_i)).to eq(states.states.map(&:id))
    end
  end
end
