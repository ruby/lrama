# frozen_string_literal: true

# An example of a program for adapters/command.rb. The generator behind it is the sample of
# this kit. Replace `generate` and `parse` by calls of yours, in any language.
#
#   ruby bin/pslr-conformance check --command="ruby examples/adapter.rb"
#
# The mutation in the environment variable MUTATION shows what a report about a wrong
# generator looks like.
require "json"
require "rbconfig"
require_relative "../lib/pslr_conformance/model"

def product(path, canonical)
  spec = PslrConformance::Spec.new(JSON.parse(File.read(path, encoding: "UTF-8"))["text"])
  mutation = ENV["MUTATION"]&.to_sym
  [spec, PslrConformance::Model.new(spec, mutation: mutation, canonical: canonical).generate]
end

def generate(path, directory, canonical)
  _, product = product(path, canonical)
  result = { "status" => product.status, "messages" => product.messages }
  product.diagnostics.each { |key, value| result[key.to_s] = value }
  result["conflicts"] &&= result["conflicts"].map { |*rest, input| [*rest, input.unpack1("H*")] }
  if product.status == :ok
    result["tables"] = product.tables.to_h
    result["parser"] = [RbConfig.ruby, File.expand_path(__FILE__), "--parse", path]
  end
  File.write(File.join(directory, "result.json"), JSON.generate(result))
end

# The protocol is described in lib/pslr_conformance/process_runner.rb.
def parse(path)
  spec, product = product(path, false)
  number = ->(token) { spec.terminals.index(token) || -1 }
  text = ->(hex) { hex.empty? ? "-" : hex }
  $stdin.binmode
  while (size = $stdin.read(4))
    product.runner.run($stdin.read(size.unpack1("V")) || "").each do |kind, *rest|
      case kind
      when "T" then puts "T #{number.call(rest[0])} #{text.call(rest[1])} #{text.call(rest[2])}"
      when "L" then puts "L #{number.call(rest[0])} #{text.call(rest[1])}"
      when "E" then puts "E #{rest[0]} #{rest[1].map(&number).join(' ')}"
      else puts [kind, *rest].flatten.join(" ")
      end
    end
    puts "."
  end
end

if ARGV[0] == "--parse"
  parse(ARGV[1])
else
  generate(ARGV[0], ARGV[1], ARGV.include?("--canonical"))
end
