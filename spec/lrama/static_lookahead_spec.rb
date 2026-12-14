# frozen_string_literal: true

require "lrama/static_lookahead"

RSpec.describe Lrama::StaticLookahead do
  def context_for(body)
    text = "%define lr.type pslr\n%define api.pslr.lexer generated\n" + body
    grammar = Lrama::Parser.new(text, "lookahead.y").parse
    grammar.prepare
    grammar.validate!
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute
    states.compute_pslr
    Lrama::Context.new(states)
  end

  let(:deep) do
    context_for(<<~Y)
      %nonassoc 't'
      %%
      s: 'p' n 't' | 'q' n 't' | f 't' | f 'u' | 'q' n 'u';
      f: 'p' n %prec 't';
      n: 'z' n | 'x' | 'x' 'j';
    Y
  end

  it "splits the same LR top by history, including repeated pushes" do
    summary = described_class.new(deep)
    t = deep.yytname.index("'t'")
    results = %w[p q].map do |first|
      id = 0
      (first + "z" * 200 + "x").each_char do |c|
        q, _, next_ids = summary.product.fetch(id)
        token = deep.yytname.index("'#{c}'")
        index = deep.yypact[q] + token
        expect(deep.yycheck.fetch(index)).to eq(token)
        id = next_ids.fetch(deep.yytable.fetch(index))
      end
      q, answers, = summary.product.fetch(id)
      [q, answers.fetch(t).first]
    end
    expect(results[0][0]).to eq(results[1][0])
    expect(results.map(&:last)).to eq([described_class::NO, described_class::YES])
  end

  it "discards an incomplete product and retains all frame summaries" do
    full = described_class.new(deep)
    expect(full.product).not_to be_nil
    small = described_class.new(deep, product_cells: full.rows.sum(&:size))
    expect(small.product).to be_nil
    expect(small.rows).to eq(full.rows)
  end

  it "follows the packed GOTO after unit rule elimination" do
    context = context_for("%define lr.eliminate-unit-rules\n%%\ns: a; a: b; b: 'x' 'y';")
    plan = described_class.new(context)
    expect(plan.edges.first).to include(context.yydefgoto.fetch(context.yytname.index("s") - context.yyntokens))
  end

  it "tracks five speculative pushes and each insufficient headroom" do
    context = context_for("%%\ns: n n n n n 'a';\nn: %empty;\n")
    t = context.yytname.index("'a'")
    plan = described_class.new(context)
    expect(plan.product[0][1][t]).to eq([described_class::YES, 5, [0, 1, 2, 3, 4]])
  end

  it "refuses a bounded infinite cycle instead of publishing NO" do
    context = context_for("%precedence 't'\n%precedence H\n%%\ns: n 't';\nn: n %prec H | %empty;\n")
    expect { described_class.new(context) }.to raise_error(described_class::GenerationError, /nonterminating lookahead/)
  end

  it "identifies an unbounded epsilon cycle" do
    context = context_for("%precedence 't'\n%precedence H\n%%\ns: n 't';\nn: %empty %prec H | n n;\n")
    plan = described_class.new(context)
    expect(plan.product).to be_nil
    expect(plan.rows[0].fetch(context.yytname.index("'t'")).first).to eq(described_class::GROW)
  end
end
