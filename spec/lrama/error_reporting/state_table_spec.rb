# frozen_string_literal: true

require "lrama/error_reporting/codegen/state_table"

RSpec.describe Lrama::ErrorReporting::Codegen::StateTable do
  it "shares compatible rows and columns while preserving destination and capture writes" do
    # Row 1 and row 2 have disjoint domains and the same accepting transfer.
    # Row 3 accepts with a different capture register.
    rows = [{0 => [1, 0], 1 => [2, 0], 2 => [3, 0]},
            {1 => [-2, 1]}, {0 => [-2, 1]}, {0 => [-2, 3]}]
    table = described_class.new([rows], 3)
    states, = table.minimize(rows)
    expect(states[1]).to eq(states[2])
    expect(states[1]).not_to eq(states[3])
    rows.each_with_index do |row, from|
      row.each do |state, (dest, action)|
        expected = [dest < 0 ? dest : states.fetch(dest), action]
        packed = table.rows.fetch(table.logical_rows.fetch(states.fetch(from)))
        expect(packed.fetch(table.alphabet.fetch(state))).to eq(expected)
      end
    end
  end
end
