# frozen_string_literal: true

require "spec_helper"

RSpec.describe "random sentences" do
  count = Integer(ENV.fetch("LRAMA_RANDOM_SENTENCE_COUNT", "20"))
  # Precedence makes the parser reduce E: %empty before 'a', which removes sentences from the language.
  narrowed = %w[ielr.y]
  paths = Dir[File.join(__dir__, "../../../sample/*.y")] + Dir[File.join(__dir__, "../../fixtures/integration/*.y")]

  paths.sort.each do |path|
    it "derives sentences of #{File.basename(path)} that the parser accepts" do
      pipeline = Lrama::Pipeline.new
      grammar = pipeline.build_grammar(File.read(path), path)
      machine = Lrama::Interpreter::Machine.new(Lrama::Context.new(pipeline.compute_states(grammar)), grammar)
      validator = Lrama::RandomSentence::Validator.new(machine)
      start = grammar.rules.fetch(0).rhs.fetch(0)

      5.times do |seed|
        generator = Lrama::RandomSentence::Generator.new(grammar, random: Random.new(seed))
        count.times do
          derivation = generator.derive(start, length: 20)
          form = derivation.rules.inject([start]) do |symbols, rule|
            index = symbols.index(&:nterm?)
            expect(symbols[index]).to eq(rule.lhs)
            symbols[0...index] + rule.rhs + symbols.drop(index + 1)
          end
          expect(form).to eq(derivation.tokens)
          validator.accept?(derivation.tokens)
        end
      end

      expect(validator.rejections).to be_empty unless narrowed.include?(File.basename(path))
    end
  end
end
