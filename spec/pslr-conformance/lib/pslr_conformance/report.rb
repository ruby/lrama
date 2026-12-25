# frozen_string_literal: true

require_relative "suite"

module PslrConformance
  # A Markdown report about one run of the suite
  class Report
    STATUS = { pass: "pass", fail: "fail", unknown: "unknown", excluded: "excluded" }.freeze

    def initialize(suite, title:, notes: {})
      @suite = suite
      @title = title
      @notes = notes
    end

    def to_s
      verdicts = @suite.verdicts
      lines = ["# PSLR(1) conformance: #{@title}", ""]
      lines << (@suite.conforms? && verdicts.all? { |v| v.status == :pass } ? "All requirements hold." : summary(verdicts))
      lines += ["", *@notes.map { |k, v| "- #{k}: #{v}" }, ""]
      lines += ["## Requirements", "", "| Requirement | Result | Text | Grammars |", "| --- | --- | --- | --- |"]
      verdicts.each do |v|
        text = @suite.catalog.requirements[v.requirement]["text"]
        text += "<br>#{escape(v.reason)}" unless v.status == :pass
        lines << "| #{v.requirement} | #{STATUS[v.status]} | #{escape(text)} | #{v.grammars.join(', ')} |"
      end
      (lines + failures).join("\n") + "\n"
    end

    private

    def summary(verdicts)
      counts = verdicts.group_by(&:status).transform_values(&:size)
      extra = @suite.failures(@suite.entries.select { |e| e.requirements.empty? }).size
      text = "#{verdicts.size} requirements: #{STATUS.reject { |k, _| k == :excluded && !counts[k] }.map { |k, name| "#{name} #{counts.fetch(k, 0)}" }.join(', ')}."
      extra.zero? ? text : "#{text} Random grammars differ #{extra} times."
    end

    def failures
      failed = @suite.entries.select { |e| @suite.failures([e]).any? }
      return [] if failed.empty?
      failed.first(30).reduce(["", "## Differences"]) do |lines, entry|
        lines + ["", "### #{entry.name}", "", *@suite.failures([entry]).map { |f| "- #{f.check}: #{f.message}" }, "", "```yacc", entry.spec.text.strip, "```"]
      end
    end

    def escape(text)
      text.gsub("|", "\\|")
    end
  end
end
