# frozen_string_literal: true

require "yaml"
require_relative "../worker"
require_relative "inputs"
require_relative "verdict"

module IELRVerify
  # What is expected of the grammars in the corpus. See spec/fixtures/ielr/corpus.
  module Corpus
    PATH = File.join(Inputs::CORPUS, "corpus.yml")

    def self.load
      YAML.safe_load(File.read(PATH))
    end

    # Generates the parsers of both types.
    # => { name => { "purpose" =>, "states" =>, "witness" =>, statuses: { "lalr" =>, "ielr" => } } }
    def self.measure(checkout, limit: 20_000, timeout: 30)
      results = Hash.new { |hash, name| hash[name] = { "purpose" => nil, "states" => {}, :statuses => {} } }
      %w[lalr ielr].each do |type|
        inputs = Inputs.sources(Inputs.corpus_paths, 0, 0).map { |source| Inputs.prepare(source, type) }
        Dir.mktmpdir("ielr-corpus-") do |directory|
          directories = inputs.map { |input| File.join(directory, input.name) }
          Inputs.write(inputs, directories)
          artifacts = IELRWorker.generate(checkout, directories, timeout: timeout).values
          inputs.zip(artifacts) { |input, files| add(results[input.name], input, type, files, limit) }
        end
      end
      results
    end

    def self.add(result, input, type, artifacts, limit)
      reference = Verdict.reference(input, limit)
      side = Verdict.judge(input, reference, artifacts)
      result["purpose"] = File.open(File.join(Inputs::ROOT, input.path), &:gets)[%r{\A/\* (.*) \*/$}, 1]
      result["states"][type] = side.tables && side.tables.state_count
      result["states"]["canonical"] = reference.states.size unless reference.is_a?(String)
      result["witness"] = side.witness.join(" ") if type == "lalr" && side.witness
      result[:statuses][type] = side.status
    end
    private_class_method :add

    def self.to_yaml(results)
      results.map do |name, result|
        states = %w[lalr ielr canonical].map { |type| "#{type}: #{result['states'][type]}" if result["states"][type] }.compact.join(", ")
        lines = ["#{name}:", "  purpose: #{scalar(result['purpose'])}", "  states: { #{states} }"]
        lines << "  witness: #{scalar(result['witness'])}" if result["witness"]
        lines.join("\n") + "\n"
      end.join("\n")
    end

    def self.scalar(text)
      YAML.dump(text).sub(/\A--- /, "").sub(/\n(\.\.\.\n)?\z/, "")
    end
    private_class_method :scalar
  end
end
