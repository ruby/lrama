# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "tmpdir"
require_relative "../lib/pslr_conformance/model"
require_relative "../lib/pslr_conformance/process_runner"

module PslrConformance
  module Adapters
    # Any generator, through a program which translates. For each grammar it is called as
    #
    #   PROGRAM grammar.json OUTPUT_DIRECTORY [--canonical]
    #
    # and must write OUTPUT_DIRECTORY/result.json:
    #
    #   status          "ok", "rejected" or "crashed"
    #   messages        optional: what the generator printed
    #   conflicts       optional: [[shorter tokens, tokens at the end, parser state, best
    #                   shorter token, an input in hexadecimal]], the last three optional
    #   useless         optional: [[left, operator, right]]
    #   tie_candidates  optional: [[a, b]]
    #   tables          optional: see lib/pslr_conformance/tables.rb
    #   parser          optional: the command line of a parser for ProcessRunner, as a list
    #
    # A check whose data is missing is reported as unknown, never as passed. --canonical asks
    # for tables without merging. A program which can not do that exits with status 3.
    # See examples/ for a program which does all of this.
    class Command
      TIMEOUT = 60

      def initialize(program, keep: nil)
        @program = program
        @keep = keep
        @directory = keep || Dir.mktmpdir("pslr-command-")
        at_exit { FileUtils.rm_rf(@directory) } unless keep
        @count = 0
      end

      def name
        @program.join(" ")
      end

      def canonical?
        return @canonical unless @canonical.nil?
        spec = Spec.new("%token-pattern A /a/\n%%\ns: A;\n", name: "canonical")
        @canonical = run(spec, ["--canonical"])[1] != 3
      end

      def generate(spec, canonical: false)
        directory, status, output = run(spec, canonical ? ["--canonical"] : [])
        path = File.join(directory, "result.json")
        return Product.new(:crashed, status.nil? ? "timeout" : output) unless status&.zero? && File.file?(path)
        result = JSON.parse(File.read(path, encoding: "UTF-8"))
        diagnostics = %w[conflicts useless tie_candidates].select { |k| result.key?(k) }.map { |k| [k.to_sym, result[k]] }.to_h
        diagnostics[:conflicts]&.each { |c| c[4] = [c[4]].pack("H*") if c[4] }
        tables = result["tables"] && Tables.new(spec, result["tables"])
        runner = result["parser"] && ProcessRunner.new(result["parser"], spec.terminals)
        Product.new(result.fetch("status").to_sym, result["messages"].to_s, diagnostics, tables, runner)
      end

      private

      def run(spec, options)
        directory = File.join(@directory, format("%05d-%s", @count += 1, spec.name.gsub(/[^\w-]/, "_")))
        FileUtils.mkdir_p(directory)
        grammar = File.join(directory, "grammar.json")
        File.write(grammar, JSON.pretty_generate(spec.to_h))
        output = "".dup
        status = nil
        Open3.popen2e(*@program, grammar, directory, *options) do |stdin, stdout, thread|
          stdin.close
          reader = Thread.new { stdout.read }
          if thread.join(TIMEOUT)
            status = thread.value.exitstatus
          else
            Process.kill("KILL", thread.pid)
          end
          output = reader.value
        end
        File.binwrite(File.join(directory, "output.txt"), output)
        [directory, status, output]
      end
    end
  end
end
