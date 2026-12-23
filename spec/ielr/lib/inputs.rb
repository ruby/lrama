# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../grammar"
require_relative "../worker"
require_relative "grammar_reader"
require_relative "random_grammar"

module IELRVerify
  # A grammar from the file `path` or from the generators with `seed`. After Inputs.prepare,
  # `text` is what Lrama gets, and `grammar` is nil when GrammarReader can not read it.
  Input = Struct.new(:name, :path, :seed, :text, :grammar, :error)

  module Inputs
    ROOT = File.expand_path("../../..", __dir__)
    FIXTURES = File.join(ROOT, "spec/fixtures")
    CORPUS = File.join(FIXTURES, "ielr/corpus")

    def self.corpus_paths
      Dir[File.join(CORPUS, "*.y")].sort
    end

    def self.default_paths
      [File.join(FIXTURES, "integration/ielr.y")] + Dir[File.join(FIXTURES, "ielr/*.y")].sort + corpus_paths
    end

    def self.sources(paths, count, seed)
      names = Hash.new(0)
      files = paths.map do |path|
        name = File.basename(path, ".y")
        name = "#{name}-#{names[name]}" if (names[name] += 1) > 1
        Input.new(name, path.sub("#{ROOT}/", ""), nil, File.binread(path))
      end
      # One seed gives a grammar of each generator.
      files + (seed...(seed + count)).flat_map do |s|
        [Input.new("seed-#{s}", nil, s, IELRGrammar.generate(s)), Input.new("random-#{s}", nil, s, RandomGrammar.generate(s))]
      end
    end

    def self.prepare(source, type)
      text = with_type(source.text, type)
      grammar, error = read(text)
      if error && (expanded = expand(text))
        expanded = with_type(expanded, type)
        grammar, error = read(expanded)
        text = expanded if grammar
      end
      Input.new(source.name, source.path, source.seed, text, grammar, error)
    end

    # Puts each grammar where IELRWorker expects it.
    def self.write(inputs, directories)
      inputs.zip(directories) do |input, directory|
        FileUtils.mkdir_p(directory)
        File.binwrite(File.join(directory, "grammar.y"), input.text)
      end
    end

    # => [grammar, nil] or [nil, message]
    def self.read(text)
      [GrammarReader.read(text), nil]
    rescue ArgumentError, KeyError => error
      [nil, "unsupported grammar: #{error.message}"]
    end

    # -D does not override a definition in the grammar. Lrama 0.8.0 does not allow a
    # definition before the prologue, so that an existing one is replaced in its place.
    def self.with_type(text, type)
      definition = /^%define[ \t]+lr\.type\b.*$/
      line = "%define lr.type #{type}"
      return "#{line}\n" + text unless text =~ definition
      lines = [line]
      text.gsub(definition) { lines.shift.to_s }
    end

    # Expands parameterizing rules and %inline, which only Lrama can read.
    def self.expand(text)
      Dir.mktmpdir("ielr-expand-") do |directory|
        File.binwrite(File.join(directory, "grammar.y"), text)
        output, _, status = Open3.capture3(IELRWorker::ENVIRONMENT, RbConfig.ruby,
                                           File.join(ROOT, "exe/lrama"), "--only-preprocess", "grammar.y", chdir: directory, binmode: true)
        status.success? ? output : nil
      end
    end
  end
end
