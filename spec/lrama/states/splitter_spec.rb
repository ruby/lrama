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
end
