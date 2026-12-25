# frozen_string_literal: true

require_relative "cases"
require_relative "catalog"
require_relative "coverage"

module PslrConformance
  # The ledgers as Markdown
  class Listing
    KINDS = { "require" => "requirement", "term" => "term", "means" => "means", "related" => "related work", "future" => "future work",
              "excluded" => "ruled out", "manual" => "not checked" }.freeze
    VERDICTS = { accept: "accept", reject: "reject" }.freeze
    TABLES = %w[requirements checks clauses grammars coverage mutants].freeze

    def initialize
      @catalog = Catalog.new
      @cases = Cases.all
    end

    def table(name)
      raise ArgumentError, "the lists are #{TABLES.join(', ')}" unless TABLES.include?(name)
      send(name)
    end

    private

    def rows(titles, list)
      line = ->(cells) { "| #{cells.map { |c| c.to_s.gsub('|', '\\|') }.join(' | ')} |" }
      [line.call(titles), line.call(titles.map { "---" }), *list.map(&line)].join("\n")
    end

    def requirements
      @catalog.requirements.group_by { |id, _| id[/\A[A-Z]+/] }.map do |group, list|
        lines = list.map do |id, requirement|
          grammars = @cases.select { |c| c.requirements.include?(id) }.map(&:name)
          [id, requirement["text"], @catalog.clauses_of(id).join(", "), requirement["checks"].join(", "), grammars.join(", ")]
        end
        "### #{group}: #{@catalog.groups.fetch(group)}\n\n#{rows(%w[Requirement Text Clauses Checks Grammars], lines)}"
      end.join("\n\n")
    end

    def checks
      rows(%w[Check Name Inputs Method], @catalog.checks.map { |id, c| [id, *c.values_at("name", "inputs", "method")] })
    end

    def clauses
      rows(%w[Clause Text Kind Requirements], @catalog.clauses.map { |id, c| [id, c["title"], KINDS.fetch(c["kind"]), c.fetch("requirements", ["-"]).join(", ")] })
    end

    def grammars
      rows(%w[Grammar Purpose Verdict Requirements], @cases.map { |c| [c.name, c.spec.notes["purpose"][0], VERDICTS.fetch(c.verdict), c.requirements.join(", ")] })
    end

    # Every case of the definitions with the grammars which reach it
    def coverage
      found = Coverage.new(@cases).found
      rows(%w[Group Case Grammars], Coverage::ALL.flat_map { |group, points| points.map { |p| [group, p, found[p].join(", ")] } })
    end

    def mutants
      rows(%w[Mutant Mistake Requirements], @catalog.mutants.map { |id, m| [id, m["text"], m["requirements"].join(", ")] })
    end
  end
end
