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

  it "keeps grammar directives local to each input" do
    defines = {}.freeze
    pipeline = Lrama::Pipeline.new(define: defines)
    ielr = pipeline.build_grammar("%define lr.type ielr\n%%\nstart: %empty;", "ielr.y")
    lalr = pipeline.build_grammar("%%\nstart: %empty;", "lalr.y")
    expect(ielr).to be_ielr_defined
    expect(lalr).not_to be_ielr_defined
  end
end
