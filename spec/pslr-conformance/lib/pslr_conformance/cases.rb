# frozen_string_literal: true

require "json"
require_relative "checker"

module PslrConformance
  # The fixed grammars in cases/. The `//!` lines at the top say what each of them is for
  # and what must happen. `golden` lines are written by hand from the dissertation, so that
  # they also check the reference:
  #
  #   //! golden: "a>>b;" => ID RSHIFT ID SEMI | ok
  #   //! golden: "n<"    => N LT | error@2
  class Cases
    DIRECTORY = File.expand_path("../../cases", __dir__)
    Case = Struct.new(:name, :spec, :requirements, :verdict, :states, :golden)

    def self.all(paths = Dir[File.join(DIRECTORY, "*.y")].sort)
      paths.map { |path| load(path) }
    end

    def self.load(path)
      name = File.basename(path, ".y")
      spec = Spec.new(File.read(path, encoding: "UTF-8"), name: name)
      notes = spec.notes
      golden = notes.fetch("golden", []).map do |line|
        text, result = line.match(/\A("(?:\\.|[^"\\])*")\s*=>\s*(.*)\z/).captures
        [JSON.parse("[#{text}]")[0].b, result]
      end
      Case.new(name, spec, notes.fetch("requirements", []).flat_map(&:split), notes.fetch("verdict", ["accept"])[0].to_sym,
               notes["states"] && Integer(notes["states"][0]), golden)
    end

    # The differences between the reference and what is written in the case
    def self.verify_reference(one)
      canonical = Canonical.new(one.spec)
      errors = []
      checker = Checker.new(one.spec, Product.new(:crashed, ""), canonical: canonical)
      errors << "the verdict is #{checker.expected_verdict} instead of #{one.verdict}" unless checker.expected_verdict == one.verdict
      { "lalr-states" => canonical.lalr_size, "canonical-states" => canonical.states.size }.each do |key, size|
        wanted = one.spec.notes[key]
        errors << "#{key} is #{size} instead of #{wanted[0]}" if wanted && Integer(wanted[0]) != size
      end
      machine = ReferenceMachine.new(canonical)
      one.golden.each do |input, result|
        actual = summary(machine.run(input))
        errors << "#{input.inspect} gives \"#{actual}\" instead of \"#{result}\"" unless actual == result
      end
      errors
    end

    def self.summary(events)
      tokens = events.select { |e| e[0] == "T" && e[1] != Spec::END_TOKEN || e[0] == "T" && events.last[0] == "E" }.map { |e| e[1] }
      last = events.last
      "#{tokens.join(' ')} | #{last[0] == 'A' ? 'ok' : "error@#{last[1]}"}"
    end
  end
end
