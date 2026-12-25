# frozen_string_literal: true

# Changes one operator or condition of Lrama at a time and shows whether the checks notice.
# The selftest measures the checks with mistakes in the sample generator. This measures them
# with mistakes in the real one.
#
#   ruby tools/mutate_lrama.rb --lrama=DIR [--jobs=N] [--list] FILE[:FIRST-LAST]... > result.tsv
#   ruby tools/mutate_lrama.rb --lrama=DIR --again=result.tsv [FILE[:FIRST-LAST]...]
#
# --again tries the changes which were not noticed before, for example after a grammar was
# added.
#
# A line is: stage, file:line, change, number of the place in the line, code. The stage is
# where the change was noticed first: tables, parser, random or none. A change which is not
# noticed either can not alter a result or shows that a grammar is missing. Read each one.
require "fileutils"
require "optparse"
require "ripper"
require "tmpdir"
require_relative "../adapters/lrama"
require_relative "../lib/pslr_conformance/suite"

Encoding.default_external = Encoding::UTF_8

module PslrConformance
  module MutateLrama
    SWAPS = [%w[& |], %w[== !=], %w[&& ||], %w[< <=], %w[> >=], %w[if unless], %w[any? all?], %w[true false]]
            .flat_map { |a, b| [[a, b], [b, a]] }.to_h.freeze
    Mutant = Struct.new(:path, :line, :change, :place, :code, :source)

    def self.mutants(root, argument)
      path, range = argument.split(":")
      first, last = (range || "1-999999").split("-").map(&:to_i)
      source = File.read(File.join(root, path))
      lines = source.lines
      changes = []
      parameters = false
      previous = nil
      Ripper.lex(source).each do |(number, column), type, token|
        next if type == :on_sp
        if token == "|" && (parameters || ["{", "do"].include?(previous)) # around block parameters
          parameters = !parameters
        elsif SWAPS.key?(token) && %i[on_op on_kw on_ident].include?(type)
          code = lines[number - 1]
          changes << [number, "#{token} -> #{SWAPS[token]}", code.byteslice(0, column) + SWAPS[token] + code.byteslice((column + token.bytesize)..-1)]
        end
        previous = token
      end
      lines.each_with_index { |code, i| changes << [i + 1, "delete", "\n"] if code =~ /^\s*(next|break|return)\b.* (if|unless) / }
      seen = Hash.new(0)
      changes.select { |number, *| number.between?(first, last) }.map do |number, change, code|
        text = (lines[0...(number - 1)] + [code] + lines[number..-1]).join
        next unless Ripper.sexp(text)
        Mutant.new(path, number, change, (seen[[number, change]] += 1) - 1, lines[number - 1].strip, text)
      end.compact
    end

    # The first stage which notices the change
    def self.stage(root, mutant, cases, random)
      Dir.mktmpdir("pslr-mutant-") do |directory|
        FileUtils.cp_r(File.join(root, "lib"), directory)
        FileUtils.ln_s(File.join(root, "template"), directory)
        File.write(File.join(directory, mutant.path), mutant.source)
        [["tables", false, cases], ["parser", true, cases], ["random", true, random]].each do |name, run, list|
          begin
            adapter = Adapters::Lrama.new(root: directory, run: run, timeout: 5)
          rescue RuntimeError
            return name # Lrama does not even start.
          end
          noticed = list.any? { |one| fails?(adapter, one) }
          adapter.close
          return name if noticed
        end
        "none"
      end
    end

    def self.fails?(adapter, one)
      suite = Suite.new(adapter, limit: 200)
      # Tables without merging take a second run, so that they are only checked where a
      # requirement asks for them.
      return suite.failures([suite.add(one)]).any? if one.requirements.include?("LR-08")
      Checker.new(one.spec, adapter.generate(one.spec), states: one.states, limit: 200).failures.any?
    rescue StandardError
      true # The output can not be read.
    end

    def self.main(argv)
      jobs = 2
      root = nil
      list = false
      again = nil
      files = OptionParser.new do |o|
        o.on("--lrama=DIR") { |v| root = File.expand_path(v) }
        o.on("--jobs=N", Integer) { |v| jobs = v }
        o.on("--list") { list = true }
        o.on("--again=FILE") { |v| again = File.readlines(v, chomp: true).map { |l| l.split("\t") }.select { |l| l[0] == "none" } }
      end.parse(argv)
      files = again.map { |l| l[1].split(":")[0] }.uniq if again && files.empty?
      all = files.flat_map { |f| mutants(root, f) }
      all = all.select { |m| again.any? { |l| l[1..3] == ["#{m.path}:#{m.line}", m.change, m.place.to_s] } } if again
      return all.each { |m| puts ["", "#{m.path}:#{m.line}", m.change, m.place, m.code].join("\t") } if list
      cases = Cases.all
      random = (0...40).map { |i| RandomGrammar.generate(i) }.map { |s| Cases::Case.new(s.name, s, [], nil, nil, []) }
      # A grammar which fails without any change would hide all changes.
      adapter = Adapters::Lrama.new(root: root)
      failing, cases = cases.partition { |one| fails?(adapter, one) }
      adapter.close
      warn "left out, because they fail without a change: #{failing.map(&:name).join(', ')}" if failing.any?
      queue, writer = IO.pipe
      all.each_index { |i| writer.write([i].pack("N")) }
      writer.close
      $stdout.sync = true
      children = Array.new([jobs, all.size].min) do
        fork do
          while (index = queue.read(4))
            m = all[index.unpack1("N")]
            $stdout.write([stage(root, m, cases, random), "#{m.path}:#{m.line}", m.change, m.place, m.code].join("\t") + "\n")
          end
          exit!(0)
        end
      end
      children.each { |pid| Process.wait(pid) }
    end
  end
end

PslrConformance::MutateLrama.main(ARGV) if $PROGRAM_NAME == __FILE__
