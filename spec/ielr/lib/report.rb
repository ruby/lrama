# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../worker"
require_relative "isomorphism"
require_relative "simulator"

module IELRVerify
  # What is known about one grammar. `base` and `target` are numbers of states.
  Entry = Struct.new(:name, :verdict, :base, :target, :canonical, :bison, :witness, :reason, :detail)

  # The results of all grammars as lines for the terminal, Markdown and JSON.
  class Report
    FORMAT_VERSION = 1
    # Details for each verdict. Larger reports do not fit in a job summary of GitHub Actions.
    DETAILS = 10

    attr_reader :entries

    # `format` names the JSON. `context` is a hash of what was compared.
    def initialize(format, context, order)
      @format = format
      @context = context
      @order = order
      @entries = []
      @omitted = Hash.new(0)
    end

    # The block makes the detail for Markdown.
    def add(entry)
      if block_given?
        if @entries.count { |e| e.detail && e.verdict == entry.verdict } < DETAILS
          entry.detail = yield
        else
          @omitted[entry.verdict] += 1
        end
      end
      @entries << entry
      entry
    end

    def counts
      tally = @entries.group_by(&:verdict)
      @order.select { |verdict| tally.key?(verdict) }.map { |verdict| [verdict, tally[verdict].size] }.to_h
    end

    def summary
      counts.map { |verdict, count| "#{verdict} #{count}" }.join(", ")
    end

    def self.line(entry)
      states = [entry.base, entry.target].compact.join("->")
      line = "#{entry.verdict.ljust(16)} #{entry.name.ljust(28)}"
      line += " states=#{states}" unless states.empty?
      line += " canonical=#{entry.canonical}" if entry.canonical
      line += " bison=#{entry.bison}" if entry.bison
      "#{line} #{entry.reason}".rstrip
    end

    def markdown
      lines = ["# IELR verification", ""]
      @context.each { |name, value| lines << "- #{name}: `#{value}`" }
      lines << "" << "| Verdict | Grammars |" << "|---|---:|"
      counts.each { |verdict, count| lines << "| #{verdict} | #{count} |" }
      details = @entries.select(&:detail).sort_by { |entry| @order.index(entry.verdict) }
      lines << "" << "## Details" unless details.empty?
      details.each { |entry| lines << "" << "### #{entry.verdict}: #{entry.name}" << "" << entry.detail }
      @omitted.each { |verdict, count| lines << "" << "#{count} more #{verdict} grammars are only in the JSON report." }
      lines.join("\n") + "\n"
    end

    def write(markdown_path, json_path)
      File.binwrite(markdown_path, markdown) if markdown_path
      File.binwrite(json_path, json) if json_path
    end

    def json
      grammars = @entries.map do |entry|
        { name: entry.name, verdict: entry.verdict, states: { base: entry.base, target: entry.target, canonical: entry.canonical },
          witness: entry.witness, reason: entry.reason }
      end
      JSON.pretty_generate({ format: @format, format_version: FORMAT_VERSION, context: @context, counts: counts, grammars: grammars }) + "\n"
    end
  end

  # The Markdown on one grammar. `sides` are [name, checkout, Side], first the base if there is one.
  class Detail
    def initialize(input, reference, sides, difference, command)
      @input = input
      @reference = reference
      @sides = sides
      @difference = difference
      @command = command
    end

    def to_s
      lines = @sides.map { |name, _, side| "- #{name}: #{side.status}, #{side.tables ? "#{side.tables.state_count} states" : 'no tables'}#{", #{side.reason}" if side.reason}" }
      lines << "- canonical LR(1): #{@reference.is_a?(String) ? @reference : "#{@reference.states.size} states"}"
      lines << "- reproduce: `#{@command}`"
      lines.concat(first_difference).concat(violations).concat(traces).concat(automaton_diff)
      lines.join("\n")
    end

    private

    def first_difference
      tables = @sides.map { |_, _, side| side.tables }
      return [] unless @input.grammar && tables.size == 2 && tables.all?
      difference = @difference || Isomorphism.new(@input.grammar, *tables).difference
      return [] unless difference
      ["- first difference after #{symbols(difference.path)}, on `#{difference.symbol}`: " \
       "#{@sides[0][0]} #{action(difference.left)}, #{@sides[1][0]} #{action(difference.right)}"]
    end

    def violations
      @sides.select { |_, _, side| side.violation }.map do |name, _, side|
        v = side.violation
        "- violation of #{name} after #{symbols(v.path)}, on `#{v.term}`: canonical LR(1) #{action(v.expected)}, #{name} #{action(v.actual)}"
      end
    end

    # How each version parses the witness.
    def traces
      witness = @sides.map { |_, _, side| side.witness }.compact.first
      return [] unless witness
      lines = ["", "Parsing `#{witness.join(' ')}`:", ""]
      machines = @sides.map { |name, _, side| [name, side.tables] } + [["canonical LR(1)", ReferenceMachine.new(@reference)]]
      machines.each do |name, machine|
        next unless machine
        result = Simulator.new(machine, @input.grammar).parse(witness)
        steps = result.trace.map { |step| step.is_a?(Integer) ? "reduce `#{@input.grammar.rules[step].key}`" : "shift `#{step}`" }
        lines << "- #{name}: #{(steps + ["**#{result.outcome}**"]).join(', ')}"
      end
      lines
    end

    # Older versions can not write snapshots.
    def automaton_diff
      return [] unless @sides.size == 2
      Dir.mktmpdir("ielr-diff-") do |directory|
        File.binwrite(File.join(directory, "grammar.y"), @input.text)
        snapshots = @sides.map.with_index do |(_, checkout, _), index|
          lrama(checkout, directory, "-o", "parser.c", "--graph-snapshot=#{index}.json", "grammar.y")
          "#{index}.json"
        end
        return [] unless snapshots.all? { |name| File.exist?(File.join(directory, name)) }
        output = lrama(File.expand_path("../../..", __dir__), directory, "diff", "--no-color", *snapshots)
        return [] if output.empty?
        head = output.lines.first(40)
        head << "...\n" if head.size == 40
        ["", "`lrama diff`:", "", "```", head.join.chomp, "```"]
      end
    end

    def lrama(checkout, directory, *arguments)
      output, = Open3.capture3(IELRWorker::ENVIRONMENT, RbConfig.ruby, File.join(checkout, "exe/lrama"), *arguments, chdir: directory)
      output
    end

    def symbols(path)
      path.empty? ? "the start" : "`#{path.join(' ')}`"
    end

    def action(value)
      kind, argument = value
      case kind
      when :shift then "shifts to state #{argument}"
      when :goto then "goes to state #{argument.inspect}"
      when :reduce then "reduces by `#{@input.grammar.rules[argument].key}`"
      when Integer then "goes to state #{kind}"
      when :error, :none, nil then "reports an error"
      else "is #{kind}"
      end
    end
  end
end
