# frozen_string_literal: true

require_relative "lib/corpus"

# Every grammar in the corpus needs IELR, except the controls (c00) and the ones for
# settings (c15).
RSpec.describe IELRVerify::Corpus do
  expected = described_class.load
  measured = nil
  define_method(:results) { measured ||= described_class.measure(IELRVerify::Inputs::ROOT) }

  it "has the same grammars as corpus.yml, each with its own purpose" do
    expect(expected.keys).to match_array(results.keys)
    purposes = results.values.map { |result| result["purpose"] }
    expect(purposes).to all(match(/\S/))
    expect(purposes.uniq).to eq(purposes)
  end

  expected.each_key do |name|
    describe name do
      let(:result) { results.fetch(name) }

      it "has the recorded purpose, numbers of states and witness" do
        expect(result.reject { |key, _| key == :statuses }).to eq(expected.fetch(name))
      end

      # Proved also means that there is no cycle and no hidden left recursion.
      it "is correct with IELR" do
        expect(result[:statuses]["ielr"]).to eq(name == "c15_unit_rules" ? :unproved : :proved)
      end

      unless name.start_with?("c00", "c15")
        it "is wrong with LALR for a sentence" do
          expect(result[:statuses]["lalr"]).to eq(:violated)
          expect(result["witness"]).not_to be_nil
        end
      end
    end
  end
end
