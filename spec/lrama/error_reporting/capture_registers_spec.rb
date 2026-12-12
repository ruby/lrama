# frozen_string_literal: true

require "lrama/error_reporting/codegen/capture_registers"

RSpec.describe Lrama::ErrorReporting::Codegen::CaptureRegisters do
  it "retains only values read by the winning thread" do
    # The third thread's end position is the only value read on the next edge.
    transitions = [[1, [[0, {}], [0, {}], [0, {1 => -1}]], nil], [-2, [], [2, {0 => -2}]]]
    registers = described_class.new(1, transitions, [[0], [1]], 2)
    expect(registers.slots).to eq(1)
    expect(registers.program(0, 0)).to eq([1, 0])
    expect(registers.program(1, 1)).to eq([1, 2, 0])
  end
end
