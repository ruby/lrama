# frozen_string_literal: true

cases = {
  "class < Parent; end" => "expected a class name before '<'",
  "def 123; end" => "expected a method name after 'def'",
  "alias 42 foo" => "expected a method name or global variable after 'alias'",
  "undef 42" => "expected a method name after 'undef'",
  "Widget::42" => "expected a name after '::'",
  "value&.42" => "expected a method name or '(' after '&.'",
  "{1 => }" => "expected a hash value after '=>'",
  "for in xs; end" => "expected a loop variable before 'in'",
  "case x; when then; end" => "expected a condition after 'when'",
  "if then; end" => "expected a condition after 'if'",
}

unchanged = {
  "def self.if then" => 1,
  "undef class <" => 1,
  "def alias 42" => 1,
  "def undef 42" => 1,
  "def def 42" => 1,
  "def for in" => 1,
  "def when then" => 1,
  "proc { x => }" => 1,
  "x.(" => 1,
  "self.class < Parent" => 0,
  "if value then 42 end" => 0,
}

if ARGV == ["--ripper"]
  require "ripper"
  parser = Class.new(Ripper) do
    def on_parse_error(message)
      puts "#{lineno}:#{column}: #{message}"
    end
  end
  (cases.keys + unchanged.keys).each do |source|
    puts source
    parser.new(source).parse
  end
  exit
end

require "open3"

baseline, candidate = ARGV
abort "Usage: ruby #{$PROGRAM_NAME} [--ripper | baseline/miniruby candidate/miniruby]" unless ARGV.size == 2

def check_syntax(ruby, source)
  stdout, stderr, status = Open3.capture3([ruby, "miniruby"], "--disable-gems", "--parser=parse.y", "-c", "-e", source)
  [status.exitstatus, stdout, stderr]
end

cases.each do |source, message|
  status, stdout, original = check_syntax(baseline, source)
  actual = check_syntax(candidate, source)
  expected = original.lines
  expected[0] = "-e:1: #{message}\n"
  unless status == 1 && original != expected.join && actual == [1, stdout, expected.join]
    abort "unexpected result for #{source.inspect}: #{actual.inspect}"
  end
  puts "#{source} | #{original.lines.first.chomp} | #{expected.first.chomp}"
end

unchanged.each do |source, exitstatus|
  original = check_syntax(baseline, source)
  actual = check_syntax(candidate, source)
  abort "changed fallback or success for #{source.inspect}" unless actual == original && actual.first == exitstatus
end
