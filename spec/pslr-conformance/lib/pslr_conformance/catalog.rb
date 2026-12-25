# frozen_string_literal: true

require "yaml"

module PslrConformance
  # The ledgers in catalog/. They are the only place where requirements, checks and mutants
  # are written down, and the documents are made from them.
  class Catalog
    DIRECTORY = File.expand_path("../../catalog", __dir__)

    # Every numbered definition, theorem and observation of the dissertation
    NUMBERS = { "2.2" => 1..12, "3.1" => 1..1, "3.2" => 1..20, "3.3" => 1..3, "3.4" => 1..3, "5.1" => 1..1, "5.2" => 1..3 }
              .flat_map { |section, range| range.map { |n| "#{section}.#{n}" } }.freeze

    attr_reader :clauses, :requirements, :checks, :mutants, :groups

    def initialize(directory = DIRECTORY)
      @clauses, @requirements, @checks, @mutants, @groups = %w[clauses requirements checks mutants groups].map do |name|
        YAML.safe_load(File.read(File.join(directory, "#{name}.yml"), encoding: "UTF-8"))
      end
    end

    def checks_of(requirement)
      @requirements.fetch(requirement)["checks"].map(&:to_sym)
    end

    def clauses_of(requirement)
      @clauses.select { |_, c| c.fetch("requirements", []).include?(requirement) }.keys
    end

    def mutants_of(requirement)
      @mutants.select { |_, m| m["requirements"].include?(requirement) }.keys
    end

    # What is missing or does not fit together. An empty list means that every clause leads
    # to a requirement, and every requirement to a check, a grammar and a mutant.
    def gaps(cases, known_mutations)
      list = []
      list.concat((NUMBERS - @clauses.keys).map { |n| "clause #{n} is not in the catalog" })
      @clauses.each do |id, clause|
        named = clause.fetch("requirements", [])
        outside = %w[future excluded manual related].include?(clause["kind"])
        list << "clause #{id} has no requirement" if named.empty? && !outside
        list << "clause #{id} is out of scope but has a requirement" if named.any? && outside
        (named - @requirements.keys).each { |r| list << "requirement #{r} of clause #{id} does not exist" }
      end
      @requirements.each do |id, requirement|
        list << "requirement #{id} has no clause" if clauses_of(id).empty?
        list << "the group of requirement #{id} is not in groups.yml" unless @groups.key?(id[/\A[A-Z]+/])
        list << "requirement #{id} has no check" if requirement["checks"].empty?
        (requirement["checks"] - @checks.keys).each { |c| list << "check #{c} of requirement #{id} does not exist" }
        list << "requirement #{id} has no grammar" if cases.none? { |c| c.requirements.include?(id) }
        list << "requirement #{id} has no mutant" if mutants_of(id).empty?
      end
      cases.each { |c| (c.requirements - @requirements.keys).each { |r| list << "requirement #{r} of grammar #{c.name} does not exist" } }
      cases.each { |c| list << "grammar #{c.name} names no requirement" if c.requirements.empty? }
      @mutants.each { |id, m| (m["requirements"] - @requirements.keys).each { |r| list << "requirement #{r} of mutant #{id} does not exist" } }
      (@checks.keys - @requirements.values.flat_map { |r| r["checks"] }).each { |c| list << "no requirement uses check #{c}" }
      (known_mutations - @mutants.keys).each { |m| list << "mutant #{m} of the model is not in the catalog" }
      (@mutants.keys - known_mutations).each { |m| list << "mutant #{m} of the catalog is not in the model" }
      list
    end
  end
end
