# frozen_string_literal: true

require "open3"
require "rbconfig"
require "stringio"
require "tempfile"
require "tmpdir"

RSpec.describe "preprocessed grammar round trips" do
  root = File.expand_path("../..", __dir__)
  invalid = %w[
    spec/fixtures/inlining/recursive_direct.y
    spec/fixtures/inlining/recursive_mutual.y
    spec/fixtures/parameterized/error/invalid_argument_number.y
    spec/fixtures/parameterized/error/invalid_rule_name.y
  ]
  fixtures = Dir.glob(%w[sample/*.y spec/fixtures/common/basic.y spec/fixtures/integration/*.y spec/fixtures/parameterized/**/*.y spec/fixtures/inlining/*.y], base: root) - invalid

  def preprocess(grammar, path)
    out = StringIO.new
    Lrama::GrammarPrinter.new(grammar, mode: :full, source_path: path).write(out)
    out.string
  end

  fixtures.each do |relative_path|
    it "round trips #{relative_path} in LALR and IELR" do
      path = File.join(root, relative_path)
      no_inline = relative_path == "sample/calc_no_inline.y"
      pipeline = Lrama::Pipeline.new
      original = pipeline.build_grammar(File.read(path), path, no_inline: no_inline)
      text = preprocess(original, path)
      expanded = pipeline.build_grammar(text, "expanded.y")
      expect(preprocess(expanded, "expanded.y")).to eq(text)

      [:lalr, :ielr].each do |lr_type|
        ielr = lr_type == :ielr
        old_graph = Lrama::Automaton::GraphBuilder.build(pipeline.compute_states(original, ielr: ielr), original,
                                                       lr_type: lr_type, grammar_file: path, defines: {})
        new_graph = Lrama::Automaton::GraphBuilder.build(pipeline.compute_states(expanded, ielr: ielr), expanded,
                                                       lr_type: lr_type, grammar_file: "expanded.y", defines: {})
        matching = Lrama::Automaton::Diff::Matcher.new(old_graph, new_graph).match
        result = Lrama::Automaton::Diff::Comparator.new(old_graph, new_graph, matching).compare
        expect(result.differs?).to be(false), "#{lr_type}: #{result.summary}, #{result.rules}, #{result.symbols}"
      end
    end
  end

  { "LF" => "\n", "CRLF" => "\r\n" }.each do |line_ending, newline|
    it "compares renamed parameterized rules with lrama diff on #{line_ending} files" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "original.y")
        expanded = File.join(dir, "expanded.y")
        File.binwrite(path, "%%\nstart: separated_list(',', item);\nitem: 'i';\n".gsub("\n", newline))
        stdout, stderr, status = Open3.capture3(RbConfig.ruby, exe_path("lrama"), "--only-preprocess", path)
        expect([status.exitstatus, stderr]).to eq([0, ""])
        File.binwrite(expanded, ("\n/* Copyright example */\n// Generated file\n" + stdout).gsub(/\r?\n/, newline))

        stdout, stderr, status = Open3.capture3(RbConfig.ruby, exe_path("lrama"), "diff", "--exit-code", path, expanded)
        expect([status.exitstatus, stderr]).to eq([0, ""]), stdout + stderr
      end
    end
  end

  it "produces a grammar Bison 3.8 can read" do
    bison = ENV.fetch("BISON", "bison")
    version, _, status = Open3.capture3(bison, "--version")
    version = version[/\d+\.\d+(?:\.\d+)?/]
    skip "Bison 3.8 or newer is required" unless status.success? && version && Gem::Version.new(version) >= Gem::Version.new("3.8")

    %w[spec/fixtures/command/basic.y spec/fixtures/integration/no_union.y sample/calc.y sample/json.y sample/sql.y].each do |relative_path|
      path = File.join(root, relative_path)
      grammar = Lrama::Pipeline.new.build_grammar(File.read(path), path)
      Tempfile.create(["expanded", ".y"]) do |file|
        file.write(preprocess(grammar, path))
        file.flush
        _, stderr, status = Open3.capture3(bison, "-o", File::NULL, file.path)
        expect(status.success?).to be(true), "#{relative_path}: #{stderr}"
      end
    end
    Dir.mktmpdir do |dir|
      path = File.join(dir, "midrule.y")
      report = File.join(dir, "midrule.xml")
      grammar = Lrama::Pipeline.new.build_grammar("%token A\n%left X\n%%\na: A { mid(); } %prec X { finish(); };\n", path)
      File.write(path, preprocess(grammar, path))
      _, stderr, status = Open3.capture3(bison, "--xml=#{report}", "-o", File::NULL, path)
      expect(status.success?).to be(true), stderr
      expect(File.read(report)).to include('<symbol>$@1</symbol>')
    end
  rescue Errno::ENOENT
    skip "Bison is unavailable"
  end
end
