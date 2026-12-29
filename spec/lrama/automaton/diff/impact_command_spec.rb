# frozen_string_literal: true

require "json"

RSpec.describe Lrama::Automaton::Diff::Command do
  let(:before) { "s: a; a: 'a';" }
  let(:after) { "s: a; a: 'a' | 'b';" }

  def diff(*args)
    Dir.mktmpdir do |dir|
      paths = [before, after].each_with_index.map do |rules, i|
        path = File.join(dir, "#{i}.y")
        File.write(path, rules.include?("%%") ? rules : "%%\n#{rules}")
        path
      end
      output = File.join(dir, "diff")
      status = 0
      begin
        described_class.new([*args, "-o", output, *paths]).run
      rescue SystemExit => e
        status = e.status
      end
      [File.exist?(output) && File.read(output), status]
    end
  end

  it "uses the default scope for reports and requires opt-in to fail the build" do
    out, status = diff("--impact")
    expect(status).to eq(0)
    expect(out).to include("verdict: extension", "scope: a", "example: 'b'", "State", "error recovery",
                           "Grammar", "Automaton and tables", "Accepted inputs", "Scope check", "inside scope")
    expect(diff("--no-examples").first).to include("verdict: extension")
    expect(diff("--no-examples").first).not_to include("example:")
    expect(diff("--scope", "--allow=extension,identical").last).to eq(0)
    expect(diff("--scope=s").last).to eq(1)
    expect(diff("--scope=a", "--allow=restriction").last).to eq(1)
    expect(diff("--scope", "--exit-code").last).to eq(1)
  end

  it "validates scope, verdicts, explanation limits and simulation modes" do
    %w[--scope=bogus --scope=a, --allow=always --allow= --explain=-1 --structural=all].each do |option|
      expect { expect(diff(option)).to eq([false, 2]) }.to output(/lrama diff/).to_stderr
    end
  end

  it "serializes the verdict, scope, row classifications and optional evidence" do
    output, status = diff("-f", "json", "--scope=s", "--no-examples", "--explain")
    data = JSON.parse(output)
    expect(status).to eq(1)
    expect(data["format"]).to eq("lrama-impact")
    expect(data.fetch("scope")).to include("declared" => ["s"], "outside" => 1, "ok" => false)
    expect(data.fetch("states")).to include(include("table" => "changed", "class" => "direct"))
    expect(data.fetch("language")).to include("verdict" => "extension", "mode" => "named")
    expect(data.fetch("language")).not_to have_key("examples")
  end

  it "keeps the table verdict separate from action changes" do
    allow(self).to receive(:after).and_return("s: a; a: 'a' { log(); };")
    expect(diff("--exit-code", "--allow=identical")).to match([include("verdict: identical", "a: 'a'"), 1])
    expect(diff("--exit-code", "--no-actions").last).to eq(0)
  end

  it "displays the generated targets when unit rules are eliminated" do
    allow(self).to receive(:before).and_return("s: e; e: t | e '+' t; t: f; f: 'n';")
    allow(self).to receive(:after).and_return(before.sub("t: f;", "t: f { log(); };"))
    text, status = diff("--impact", "-Dlr.eliminate-unit-rules=true")
    expect(status).to eq(0)
    expect(text).to include("target_changed 3 -> 5", "target_changed 8 -> 5")
  end

  it "uses the selected structural check to enforce the verdict" do
    allow(self).to receive(:before).and_return("s: 'a' 'b';")
    allow(self).to receive(:after).and_return("s: 'a' { log(); } 'b';")
    expect(diff("--structural", "--allow=equivalent").last).to eq(1)
    expect(diff("--structural=empty", "--allow=equivalent")).to match([include("equivalent (empty)", "ignored in NEW", "paired:"), 0])
    expect(diff("--ignore-unit-rules").first).to include("changed (unit)")
  end

  it "colors scope changes in DOT and includes explanatory paths in text" do
    allow(self).to receive(:before).and_return("s: a 'b'; a: x; x: 'x';")
    allow(self).to receive(:after).and_return("s: a 'b' | a 'c'; a: x; x: 'x';")
    dot, status = diff("--scope", "-f", "dot")
    expect(status).to eq(0)
    expect(dot).to include('color="orange"', 'color="blue"', " -> ", "'c'")
    expect(dot).not_to include("n0 [")
    expect(diff("--scope", "-f", "dot", "--context=-1").first).to include("n0 [")
    expect(diff("--impact").first).not_to include("why:")
    expect(diff("--impact", "--no-lookaheads").first).to include("annotation only 0")
    expect(diff("--explain=1").first.scan("why: NEW").size).to eq(1)
    html, = diff("--explain", "-f", "html")
    expect(html).to include("Nonterminal view", "Lookahead propagation", "via a", "via x")
    expect(diff("--explain").first).to include("lookback", "includes", "shifts 'c'", "annotation only 2")
  end

  context "when precedence leaves states out of the parser" do
    let(:before) { "%left 'a'\n%%\ns: 'b' t 'a' | 'b' 'a' u | 'c' v; t: %empty %prec 'a'; u: 'b' | 'd'; v: 'd' | 'd' 'e';" }
    let(:after) { before.sub("'c' v;", "'c' v | 'd' v 'a';").sub("'d' 'e';", "'d' 'e' | 'd' 'e' 'f';") }

    it "uses the state numbers of --report throughout the text and HTML reports" do
      states = JSON.parse(diff("--impact", "-f", "json").first).fetch("states")
      expect(states).to include(include("old" => 13, "old_report" => 9, "new" => 15, "new_report" => 11),
                                include("old" => nil, "new" => 9, "new_report" => 8))
      text, = diff("--explain", "--scope=s")
      expect(text).to include("State 9 -> 11 ", "State - -> 8 ", "v: added - -> 8\n", "state 11 / 9 on 'f'",
                              "state 9 -> 11: NEW reads", "goto(3, v) -> state 8 shifts 'a'")
      expect(diff("--explain", "-f", "html").first).to include("v: added - -&gt; 8", "state 11 / 9 on")
    end
  end

  it "links both removed and added transitions to the state table" do
    allow(self).to receive(:before).and_return("s: 'a' | 'b';")
    allow(self).to receive(:after).and_return("s: 'a' | 'c';")
    html, status = diff("-f", "html")
    expect(status).to eq(0)
    expect(html).to include("Changed transitions", "(added)", "(removed)")
    anchors = html.scan(/href="#(state-\d+)"/).flatten
    expect(anchors.size).to eq(4)
    anchors.each { |id| expect(html).to include(%(id="#{id}")) }
  end

  it "escapes grammar contents in standalone HTML" do
    allow(self).to receive(:after).and_return("s: a; a: 'a' | '<' '>';")
    html, status = diff("-f", "html")
    expect(status).to eq(0)
    expect(html).to include("<!doctype html>", "extension", "Outside scope", "Table row changed", "Annotation only", "&lt;")
    expect(html).not_to include("a: '<'")
  end
end
