# frozen_string_literal: true

RSpec.describe Lrama::States::PslrCompatibility do
  def lalr_states(text)
    grammar = Lrama::Parser.new(text, "states/pslr_compatibility.y").parse
    grammar.prepare
    grammar.validate!
    states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
    states.compute
    states.send(:restore_original_states)
    states.send(:compute_predecessors)
    states.send(:compute_goto_tables, states.send(:lalr_lookaheads))
    states.send(:build_scanner_fsa)
    states.send(:build_length_precedences)
    states
  end

  def compatibility(states)
    described_class.new(
      states.states,
      Lrama::States::LookaheadLanes.new(states.states),
      states.instance_variable_get(:@grammar),
      states.scanner_fsa,
      states.length_precedences
    )
  end

  # The definition: the complete sets of acceptable tokens are compared on every path.
  def compatible_on_every_path?(states, state, left, right)
    pending = [[state, left, right]]
    visited = Set.new(pending)
    while (current, left, right = pending.pop)
      accepted = [left, right].map { |lookaheads| states.send(:acceptable_tokens_for_pslr, current, lookaheads) }
      return false unless states.send(:pslr_compatible_accept_sets?, *accepted)

      current.transitions.each do |transition|
        successor = transition.to_state
        pair = [successor, *[left, right].map { |lookaheads| current.propagate_lookaheads(successor, nil, lookaheads: lookaheads) }]
        pending << pair if visited.add?(pair)
      end
    end
    true
  end

  def subset(random, bits)
    Lrama::Bitmap.from_array(Lrama::Bitmap.to_array(bits).select { random.rand(2) == 1 })
  end

  grammars = {
    "a shared prefix" => <<~GRAMMAR,
      %define lr.type pslr
      %token-pattern RSHIFT />>/
      %token-pattern RANGLE />/
      %token-pattern ID /[a-z]+/
      %token-pattern LP /\\(/
      %token-pattern LT /</
      %lex-prec RANGLE -s RSHIFT
      %lex-no-tie yyall yyall
      %%
      program: LP expr RSHIFT ID | LT expr RANGLE | expr;
      expr: ID | ID LT args RANGLE;
      args: expr | args ID expr;
    GRAMMAR
    "keywords which are identifiers elsewhere" => <<~GRAMMAR,
      %define lr.type pslr
      %token-pattern DO_COND /do/
      %token-pattern DO_BLOCK /do/
      %token-pattern END /end/
      %token-pattern WHILE /while/
      %token-pattern ID /[a-z]+/
      %token-pattern LP /\\(/
      %token-pattern RP /\\)/
      %lex-prec ID <- DO_COND
      %lex-prec ID <- DO_BLOCK
      %lex-prec ID <- END
      %lex-prec ID <- WHILE
      %lex-prec DO_BLOCK <- DO_COND
      %lex-no-tie yyall yyall
      %%
      program: %empty | program stmt;
      stmt: expr | WHILE expr DO_COND program END;
      expr: call | call block;
      call: ID | ID LP expr RP | ID ID;
      block: DO_BLOCK program END;
    GRAMMAR
    "tied tokens, layout and nonassociative operators" => <<~GRAMMAR,
      %define lr.type pslr
      %token-pattern ID /[a-z]+/
      %token-pattern IF /if/
      %token-pattern THEN /then/
      %token-pattern LT /</
      %token-pattern LSHIFT /<</
      %token-pattern LP /\\(/
      %token-pattern RP /\\)/
      %token-pattern YYLAYOUT_WS /[ <]_/
      %nonassoc LT
      %left LSHIFT
      %lex-tie ID IF
      %lex-tie ID THEN
      %lex-prec ID <- IF
      %lex-prec ID <- THEN
      %lex-no-tie LT LSHIFT
      %%
      program: expr | IF expr THEN program | LP expr RP;
      expr: ID | expr LT expr | expr LSHIFT ID | LP expr RP;
    GRAMMAR
    "unresolved scanner conflicts" => <<~GRAMMAR
      %define lr.type pslr
      %token-pattern A /a/
      %token-pattern B /a|b/
      %token-pattern C /ab/
      %token-pattern D /a+/
      %token-pattern E /e/
      %lex-no-tie yyall yyall
      %%
      s: A n E | B n C | C n A | D n D | E n B;
      n: E m | m;
      m: E | E m D;
    GRAMMAR
  }

  grammars.each do |name, text|
    it "agrees with the comparison of all lookaheads on every path for #{name}" do
      states = lalr_states(text)
      compatibility = compatibility(states)
      random = Random.new(1)
      results = Hash.new(0)

      states.states.each do |state|
        20.times do
          left, right = Array.new(2) { state.item_lookahead_set.transform_values { |bits| subset(random, bits) } }
          expected = compatible_on_every_path?(states, state, left, right)
          results[expected] += 1
          expect(compatibility.compatible?(state, left, right)).to be(expected), "state #{state.id}: #{left.values} and #{right.values}"
        end
      end

      expect(results[true]).to be > 5
      expect(results[false]).to be > 5
    end
  end

  it "ignores lookaheads which cannot change a scanner decision" do
    states = lalr_states(<<~GRAMMAR)
      %define lr.type pslr
      %token-pattern ID /[a-z]+/
      %token-pattern PLUS /\\+/
      %token-pattern MINUS /-/
      %%
      program: PLUS n PLUS | MINUS n MINUS;
      n: ID;
    GRAMMAR
    state = states.states.find { |s| s.kernels.any? { |item| item.end_of_rule? && item.lhs.name == "n" } }
    kernel = state.kernels.first
    grammar = states.instance_variable_get(:@grammar)
    plus, minus = %w[PLUS MINUS].map { |name| grammar.find_symbol_by_s_value!(name).number_bitmap }

    expect(compatibility(states).compatible?(state, { kernel => plus }, { kernel => minus })).to be true
  end
end
