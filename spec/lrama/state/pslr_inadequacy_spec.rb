# frozen_string_literal: true

RSpec.describe Lrama::State::PslrInadequacy do
  let(:mock_state) do
    instance_double(Lrama::State, id: 0)
  end

  let(:mock_conflicting_states) do
    [
      instance_double(Lrama::State, id: 1),
      instance_double(Lrama::State, id: 2)
    ]
  end

  describe "#initialize" do
    it "creates an LR-relative inadequacy" do
      inadequacy = Lrama::State::PslrInadequacy.new(
        type: Lrama::State::PslrInadequacy::LR_RELATIVE,
        state: mock_state,
        conflicting_states: mock_conflicting_states,
        details: { reason: "test" }
      )

      expect(inadequacy.type).to eq(:lr_relative)
      expect(inadequacy.state).to eq(mock_state)
      expect(inadequacy.conflicting_states).to eq(mock_conflicting_states)
      expect(inadequacy.details[:reason]).to eq("test")
    end

    it "creates a PSLR-relative inadequacy" do
      inadequacy = Lrama::State::PslrInadequacy.new(
        type: Lrama::State::PslrInadequacy::PSLR_RELATIVE,
        state: mock_state,
        conflicting_states: mock_conflicting_states,
        details: {}
      )

      expect(inadequacy.type).to eq(:pslr_relative)
    end
  end

  describe "#to_s" do
    it "returns a human-readable description" do
      inadequacy = Lrama::State::PslrInadequacy.new(
        type: Lrama::State::PslrInadequacy::PSLR_RELATIVE,
        state: mock_state,
        conflicting_states: mock_conflicting_states,
        details: {}
      )

      expect(inadequacy.to_s).to include("PSLR Inadequacy")
      expect(inadequacy.to_s).to include("pslr_relative")
      expect(inadequacy.to_s).to include("state 0")
      expect(inadequacy.to_s).to include("1, 2")
    end
  end

  describe "constants" do
    it "defines LR_RELATIVE constant" do
      expect(Lrama::State::PslrInadequacy::LR_RELATIVE).to eq(:lr_relative)
    end

    it "defines PSLR_RELATIVE constant" do
      expect(Lrama::State::PslrInadequacy::PSLR_RELATIVE).to eq(:pslr_relative)
    end
  end
end
