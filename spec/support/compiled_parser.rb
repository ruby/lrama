# frozen_string_literal: true

require "open3"
require "tmpdir"

module CompiledParser
  def with_compiled_parser(source, *options, flags: [])
    Dir.mktmpdir("lrama-runtime") do |dir|
      compiler = ENV.fetch("COMPILER", "cc")
      cpp = compiler.include?("++")
      grammar = File.join(dir, "parser.y")
      output = File.join(dir, cpp ? "parser.cpp" : "parser.c")
      executable = File.join(dir, "parser")
      File.write(grammar, source)
      Lrama::Command.new([*options, "-o", output, grammar]).run
      _out, err, status = Open3.capture3(compiler, cpp ? "-std=c++11" : "-std=c99", "-Werror", *flags, output, "-o", executable)
      expect(status).to be_success, err
      yield executable
    end
  end
end
