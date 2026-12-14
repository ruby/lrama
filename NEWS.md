# NEWS for Lrama

## Unreleased

### [EXPERIMENTAL] Support core PSLR(1) parser generation

Added experimental support for generating a PSLR(1)-style parser based on this dissertation.
https://open.clemson.edu/all_dissertations/519/

This adds the following PSLR-related grammar directives and integration points:

- `%define lr.type pslr` enables PSLR parser generation
- `%token-pattern` declares token candidates and their regular expressions for PSLR-aware lexical disambiguation
- `%token-action` attaches user code to matched token patterns; `yytext`, `yyleng`, `yylval`, and the accumulated
  layout text are available in the action body
- `%lex-prec` declares explicit lexical precedence for overlapping token patterns
- `%symbol-set` declares reusable sets of terminal tokens for PSLR lexical declarations
- `%lex-tie` expands parser-state acceptable-token sets for tied terminals
- `%lex-no-tie` records an explicit no-tie decision for terminals with overlapping token patterns
- `YYLAYOUT*` token patterns are recognized in every parser state and discarded by PSLR-aware lexers
- `%define api.pslr.lexer generated` enables pure mode: the generated parser owns lexical analysis completely
- `%define api.pslr.state-member` names the parser-state field to be shared with the lexer when using the generated helper macros (bridge mode)
- `%define parse.lac` controls lookahead correction (`full` by default for PSLR parsers, available to LALR/IELR parsers too)
- `%define pslr.tables canonical-lr` switches state splitting to canonical LR(1) compatibility for debugging merged conflict reports
- `%define pslr.max-states` and `%define pslr.max-state-ratio` are Lrama-specific safety guards for state growth
- `--report=pslr` renders split metrics, unresolved-conflict witnesses, useless `%lex-prec` rules, and lexical tie
  candidates; adding `states` (`--report=pslr,states`) also renders per-state acceptable-token sets and scanner-accepts rows

Typical usage looks like this:

```yacc
%define api.pure
%define lr.type pslr
%define api.pslr.state-member current_state

%parse-param {struct parse_params *p}
%lex-param {struct parse_params *p}

%token-pattern RSHIFT />>/ "right shift"
%token-pattern RANGLE />/ "right angle"
%token-pattern ID /[a-z]+/

%lex-no-tie RANGLE RSHIFT
```

In this setup, `%token-pattern` lists the tokens that the generated pseudo-scanner FSA should consider, and
`%lex-no-tie` records that `RANGLE` and `RSHIFT` should not be treated as tied tokens. In a template-closing
parser state only `RANGLE` is syntactically acceptable, while a shift-expression state accepts `RSHIFT`; PSLR
state splitting and scanner profiles choose between the two without a global shortest-match rule. Use `%lex-prec`
for real lexical precedence relations, such as comment patterns that need a shortest-match or longest-match rule
in every parser context.

For normal parser-state scanner rows, unresolved pseudo-scanner conflicts are not resolved by token declaration
order. They are reported as errors so the grammar can add an explicit `%lex-prec`, `%lex-tie`, or `%lex-no-tie`
declaration. For syntax-error handling, Lrama also emits a fallback scanner row. The fallback row first applies
explicit PSLR lexical precedence declarations. If a scanner conflict remains unresolved only because it is not a
pseudo-scanner conflict for any parser state, the fallback row completes the decision with scanner-default rules:
length conflicts use longest match and identity conflicts use token declaration order only for token pairs without
an explicit identity precedence relation. These defaults are composed with the explicit graph, so explicit identity
precedence is still honored when fallback length precedence is needed. For normal parser-state rows, explicit
precedence cycles remain unresolved and are reported as PSLR scanner conflicts. For the syntax-error fallback row
only, Lrama breaks unresolved identity ties by token declaration order. If a cycle in length precedence leaves
no winner, it chooses the longest match and breaks ties by declaration order. This returns a token whenever
`M(input, T0)` is non-empty. If no token pattern matches at all, the PSLR helper consumes one
byte and returns `YYUNDEF` as a character-token fallback, so error paths do not loop forever.

`%lex-prec` uses ASCII spellings for the PSLR lexical precedence operators:

| Lrama | Meaning |
|---|---|
| `<~` | identity conflict: right token wins; length conflict: longest match wins |
| `<-` | identity conflict: right token wins |
| `-~` | length conflict: longest match wins |
| `<<` | identity and length conflicts: right token wins |
| `-<` | length conflict: right token wins |
| `<s` | identity conflict: right token wins; length conflict: shortest match wins |
| `-s` | length conflict: shortest match wins |

The `<s` and `-s` operators make the right token's match length win when it is shorter. They are useful for cases
such as comment tokens, especially autolength conflicts like `%lex-prec COM -s COM`. They should not be used to
paper over context-sensitive token choices such as `>` versus `>>`; those cases should be handled by PSLR state
splitting plus `%lex-no-tie` when the tokens are intentionally not tied.

Contradictory length precedence declarations are rejected instead of being silently overwritten. For example,
declaring both `%lex-prec A -~ B` and `%lex-prec A -s B` reports the token pair, the two operators and lines, and
the scan direction where the contradiction occurs.

Lexical ties are separate from precedence. For example:

```yacc
%token-pattern IF /if/
%token-pattern ID /[a-z]+/
%symbol-set keywords IF
%lex-tie ID keywords
%lex-prec ID <~ keywords
```

Here, `IF` can be considered when the parser state accepts `ID`, but `%lex-tie` does not choose a winner.
The `%lex-prec ID <~ keywords` declaration resolves the `if` identity conflict in favor of `IF` while keeping
longer identifiers such as `ifx` as `ID`.

When both operands of `%lex-tie` are explicit tokens, Lrama ties them even if their token patterns do not conflict.
When either operand is a `%symbol-set` or `yyall`, Lrama follows the PSLR paper and ties only token pairs that have
a pairwise scanner conflict. This avoids unnecessary transitive lexical ties and the pseudo-scanner conflicts they
would create.

`%lex-no-tie` suppresses lexical tie candidate warnings; it does not break a final transitive tie closure. Generic
declarations such as `%lex-no-tie yyall yyall` can suppress broad candidate reports, and a more specific `%lex-tie`
can still tie the relevant token pair.

Token patterns named `YYLAYOUT` or starting with `YYLAYOUT` are layout tokens. They are included in every
parser-state scanner row and should be consumed and skipped by the PSLR-aware lexer instead of being returned to
the parser. The generated helpers include `YYPSLR_TOKEN_IS_LAYOUT(Token)` and the structured
`YYPSLR_PSEUDO_SCAN_RESULT(...)` API for this purpose.

`yy_pseudo_scan_result` is a low-level scanner helper and may report a layout token with `result->is_layout = 1`.
A PSLR-aware `yylex` must consume that text, keep the same parser state, and scan the remaining input instead of
passing the layout token to the parser.

The generated PSLR scanner FSA considers terminals declared with `%token-pattern` and character literal terminals
for which Lrama can synthesize an exact-match implicit token pattern. Grammar terminals without either a token
pattern or a supported literal spelling remain outside the generated pseudo-scanner helper. Thus, the paper's `T0`
fallback token set corresponds here to the set of terminals known to the generated scanner FSA. Parser-state rows
use the subset accepted by the current state plus tied tokens and layout tokens. The fallback row uses the whole
generated scanner universe so error handling can still identify and consume a token when the current parser state
has no normal scanner decision.

`%token-pattern` currently uses a byte-oriented regular-expression subset for PSLR pseudo scanning.
Supported constructs are literals, escaped literals such as `\/`, `\*`, `\+`, `\?`, `\(`, `\)`, `\[`, `\]`,
and `\\`, grouping with `(...)`, alternation with `|`, repetition operators `*`, `+`, `?`, character classes with
escapes such as `[\]]`, `[\\]`, and `[\n\t\r]`, ranges such as `[a-z]`, negated classes such as `[^*]`, common
escapes such as `\n`, `\t`, and `\r`, `.`, and `{NAME}` references that inline the body of an earlier
`%token-pattern` (self and forward references are rejected; write a literal brace as `\{`). The `.` operator
matches any byte except newline; negated character classes range over all bytes (0-255), so multi-byte UTF-8
sequences pass through negated classes and `.` unmodified. Unicode properties and full Ruby/Onigmo regexp syntax
are not supported. Unsupported or malformed constructs are rejected during generation rather than silently
reinterpreted. Nullable token patterns such as `//`, `/()/`, `/a*/`, `/a?/`, and `/a|/` are generation errors
because PSLR token lexemes must be non-empty.

Two operating modes are supported. In pure mode (`%define api.pslr.lexer generated`), the generated parser owns
lexical analysis: `yylex` is generated, layout tokens are skipped with their text accumulated, `%token-action`
bodies build semantic values from `yytext`/`yyleng`, and the caller hands the input to the parser with
`yypslr_set_input(input, len)` before `yyparse`. Set the input on the thread that will parse it. A nested
`yyparse` call uses its own input cursor, source location, and layout buffer. In pure mode, each input terminal
used on the right-hand side of a rule needs an explicit or implicit token pattern. A symbol used only in
`%prec` supplies precedence without adding a scanner rule.
With `%locations`, the generated lexer reports one-based lines and byte columns, with an exclusive end.
To populate a custom `YYLTYPE`, define `YYPSLR_SET_LOCATION(Loc, FirstLine, FirstColumn, LastLine, LastColumn)`
in `%code requires` and assign the coordinates to `Loc`.
In bridge mode, `%define api.pslr.state-member` names the field in the first parser parameter that stores the
current parser state. An existing hand-written lexer consults the pseudo-scanner
through helper macros such as `YYPSLR_PSEUDO_SCAN(Context, Input, InputLen, MatchLength)`; terminals without a
token pattern stay owned by the user lexer and are reported as a warning. The scan API is length-delimited
(`input` plus `input_len`) so inputs containing NUL bytes are handled correctly. A single lexeme must fit in
the `int` match length. The scanner reports `YYUNDEF` for a longer match and caps source line and column
numbers at `INT_MAX`. The scan result reports
`from_fallback` when the token came from the syntax-error fallback row. The paper-compatible scanning path needs
the lexer to pass the unconsumed input prefix, not only an already-decided token fragment, so legacy external
lexer bridges may still be limited by the text they provide.

Unresolved pseudo-scanner conflict reports include a witness: an example input that reaches the conflicting
scanner profile. `%lex-prec` rules that never participate in a normal-row resolution are reported as useless.
The inadequacy count measures scanner compatibility at transitions. A zero count alone does not establish
equivalence with canonical LR.

PSLR parsers enable lookahead correction (`%define parse.lac full`) by default. Lrama compiles shiftability
checks into finite-state tables for both the fetched token and expected-token queries. Generated PSLR
parsers never run speculative reductions. They cache context IDs by parser stack depth or read existing
stack frames through a precomputed transition table. An unconditional default reduction can still run
its action before the next lexer call. The generator reports a nonterminating lookahead if a required
cell contains a bounded reduction cycle. This can reject a grammar even when a particular input never
visits the cycle. LALR and IELR parsers use the same tables only when
`%define parse.lac full` is explicitly requested.

PSLR support is still experimental. Scoped lexical declarations, lexical nonterminals, and `%lex` are not
implemented yet. If you find any bugs, please report them.

https://github.com/ruby/lrama/pull/774

## Lrama 0.8.1 (2026-12-23)

### Faster IELR state splitting

Lrama now splits IELR states on the compact automaton. It tracks lookahead
tokens that can change how a conflict is resolved and reuses the LALR
lookaheads for states that do not split. IELR reports recover the full
annotations from the same automaton on demand.

This also fixes the parser generated for some grammars. When a merge changed
the lookaheads of the state that a transition came from, the transition could
go to the wrong state and the parser could reject a valid sentence. States that
become unreachable by the split are removed, so their conflicts are no longer
counted.

https://github.com/ruby/lrama/pull/966

### Faster reductions in generated parsers

The generated parser finds the state to go to after a reduction with fewer
table lookups that wait for each other. The goto tables are indexed by the
rule (`yyrbase` and `yyrgoto` replace `yypgoto` and `yydefgoto`), and a default
reduction reads the length of its rule and its gotos from tables indexed by
the state (`yydlen`, `yydbase`, `yydgoto`) along with the rule number.
The parser does the same shifts and reductions and prints the same trace.

https://github.com/ruby/lrama/pull/954

### Support `%define lr.eliminate-unit-rules`

Lrama can now skip reductions by rules with only one symbol on the right-hand side and no action (e.g. `expr: term;`).
To enable this optimization, add the following directive to your grammar file.

```yacc
%define lr.eliminate-unit-rules true
```

`%before-reduce` and `%after-reduce` are not called for the skipped reductions.

https://github.com/ruby/lrama/pull/898

### Keep compiled code of the `lrama` command with `LRAMA_ISEQ_CACHE`

When the environment variable `LRAMA_ISEQ_CACHE` names a directory, the
`lrama` command keeps compiled code of itself and of the libraries it requires
in a file there and loads it in the next run (CRuby only). Most of the time to
start the command is spent in compiling them. The file is loaded as code, so a
directory which belongs to another user or which everyone can write to is not
used.

https://github.com/ruby/lrama/pull/955

### Typed inline actions

An inline rule can declare its semantic type and assign its result to `$$`.
The parser evaluates the action once per occurrence, even when the enclosing action reads its result more than once.

```yacc
%union { int i; }
%token <i> NUM
%type <i> expr
%rule %inline twice <i>: NUM { $$ = 2 * $1; };
%%
expr: twice { $$ = $1 + $1; };
```

Inline actions run as C code within the generated parser.
Bare operator fragments such as `{ + }` cause a C compilation error.
To pass an operator to the enclosing action, return a function pointer through `$$` and call it there.
Use `--no-inline` to generate ordinary nonterminals for inline rules, including parameterized rules such as `ioption(X)`.
To run the same grammar in both modes, use a semantic value for each result that the enclosing action reads.

Inlining can delay an action until the enclosing rule reduces.
When a midrule action depends on a computed inline value or location, Lrama can introduce an extra reduction to make that result available.
Alternatives that share the same saved result also share its reduction.
That reduction can affect parser conflicts, and `-W` reports where Lrama inserted it.

https://github.com/ruby/lrama/pull/771

### Allow suffixes in parameterized rule arguments

The suffixes `?`, `+` and `*` can now be used in any argument of a parameterized rule.
For example, `number*` in the following rule is expanded to `list(number)`.

```yacc
program: delimited('(', number*, ')')
       ;
```

You can also use named references and type tags after a suffix (e.g. `X?[opt]<i>`) inside a `%rule` body.

https://github.com/ruby/lrama/pull/820
https://github.com/ruby/lrama/pull/897

### Support structured semantic value tags

You can now use `.` and `->` in type tags to access members of a structure.

```yacc
%union {
    struct { int integer; } value;
}

%token <value.integer> NUM
%type <value.integer> expr
```

https://github.com/ruby/lrama/pull/802

### Use raw token numbers with `%define api.token.raw`

The generated parser uses the same numbers for lexer tokens and parser symbols
and omits the token translation table. Grammars in this mode must use named
tokens or string aliases in place of character literals.

https://github.com/ruby/lrama/pull/770

### Support `%define api.prefix`

You can change the default prefix `yy` by using `%define api.prefix`.
This is useful when you use more than one parser in a program.

```yacc
%define api.prefix {calc}
```

In this example, `yyparse`, `yylex` and `yyerror` are renamed to `calcparse`, `calclex` and `calcerror`, respectively.

https://github.com/ruby/lrama/pull/939

### Support `%param` and multiple parameters

You can now use `%param` to pass the same parameters to both `yyparse` and `yylex`.

```yacc
%param {int *result} {void *scanner}
```

`%parse-param` and `%lex-param` also support multiple parameters.

https://github.com/ruby/lrama/pull/818

### Report syntax errors with `%define parse.error custom`

Define `yyreport_syntax_error` in the grammar epilogue to report a syntax
error. The generated parser passes the error context followed by any
`%parse-param` arguments. Use `yypcontext_token`, `yypcontext_location` and
`yypcontext_expected_tokens` to inspect the error. To send the usual message
to `yyerror`, return the result of Lrama's `yyreport_syntax_error_verbose`
with the same arguments.

https://github.com/ruby/lrama/pull/893

### Diagnose syntax errors with stack patterns (experimental)

`lrama --error-messages=FILE grammar.y` embeds a matcher for patterns over the
parser stack. A matching clause can report a diagnostic using captured values,
locations and the unexpected token. Use `lrama interpret-error` to see which
clauses match a token sequence. `lrama list-errors --sentences`
produces inputs that reach missing diagnostics. Use `--error-messages-strict`
to require complete coverage and detect redundant clauses during generation.
The [calculator example](sample/calc.errors) and [usage guide](doc/syntax_diagnostic.md)
show how to write and test a specification.

https://github.com/ruby/lrama/pull/893
https://github.com/ruby/lrama/pull/894

### Support `YY_BEFORE_SHIFT` macro

You can now use `YY_BEFORE_SHIFT` to check whether a token was inserted by error recovery.
The last argument of this macro is `1` for a token inserted by error recovery and `0` for a token returned by `yylex`.

https://github.com/ruby/lrama/pull/963

### Interpret token sequences with `lrama interpret`

`lrama interpret grammar.y [sentences.txt]` reads one space-separated token
sequence per line from a file or standard input. Write terminal names,
character literals, or quoted aliases. `ACCEPT` means the parser reached its
final state. `REJECT` reports the unexpected token, its position, and the
state stack. Use `--show-cst` to inspect the concrete syntax tree or
`--trace` to see shifts and reductions.
`--no-eof` reports `INCOMPLETE` when the input ends before the parser can
accept it. Use `--assert` to check expected results marked with `+`, `-`,
or `~` for acceptance, rejection, or incomplete input.
To generate a parser from a grammar named `interpret`, use `lrama ./interpret`.

https://github.com/ruby/lrama/pull/903

### Generate random sentences with `lrama random-sentence`

`lrama random-sentence grammar.y` prints token sequences derived from the
grammar, one per line, in the spelling that `lrama interpret` reads. An empty
sentence is written as `%empty`. Use `--length` for the target maximum number
of tokens, `--count` for the number of sentences, and `--seed` to reproduce
the output. The sentences are not uniformly distributed.
Each sentence is checked with the parser tables. Sentences that the grammar
derives but the parser rejects because of precedence, associativity, or
`%nonassoc` are generated again, and the rejecting states and lookaheads are
summarized on standard error. Use `--keep-rejected` to print them or
`--no-validate` to skip the check. `--concrete` spells tokens with string
aliases, character literals, and a JSON `--token-map`.
To generate a parser from a grammar named `random-sentence`, use
`lrama ./random-sentence`.

https://github.com/ruby/lrama/pull/911

### Print expanded grammars with `--only-preprocess`

`lrama --only-preprocess grammar.y > expanded.y` expands parameterized and inline
rules and writes a grammar that Lrama can read. Bison 3.8 can read the subset
that uses its declaration and action syntax. Expanded inline actions can use
Lrama references or its C skeleton. Use `lrama diff --exit-code grammar.y expanded.y`
to compare the default `full` output with the original automaton.
`--only-preprocess=bare` omits actions so you can inspect the rule structure.

https://github.com/ruby/lrama/pull/901
https://github.com/ruby/lrama/pull/902

### Compare parser automata with `lrama diff`

`lrama diff old.y new.y` reports changes to states, transitions, reductions
and conflicts. It can compare LALR and IELR for the same grammar, or compare
a grammar against a JSON snapshot saved with `--graph-snapshot=FILE`.

https://github.com/ruby/lrama/pull/888
https://github.com/ruby/lrama/pull/890

### Support `--report=ielr` option

When you use `%define lr.type ielr`, you can use `--report=ielr` to see why a state was split.
The report shows the incoming transitions and the differences in lookahead tokens between the split states.

```console
$ exe/lrama --report=ielr grammar.y
```

https://github.com/ruby/lrama/pull/790

### Support `-Wcounterexamples` option

You can now use `-Wcounterexamples` or `-Wcex` to show counterexamples along with conflict warnings.

```console
$ exe/lrama -Wcounterexamples expr.y
warning: shift/reduce conflicts: 1 found

warning: shift/reduce conflict on token '+' [-Wcounterexamples]
  Example: expr '+' expr • '+' expr
```

https://github.com/ruby/lrama/pull/791

## Lrama 0.8.0 (2026-03-01)

### Support parser generation without %union directive (Bison compatibility)

When writing simple parsers or prototypes, defining `%union` can be cumbersome and unnecessary.
Lrama now supports generating parsers without the `%union` directive, defaulting `YYSTYPE` to `int`, the same behavior as Bison.

When `%union` is not defined:

- `YYSTYPE` defaults to `int`
- Semantic value references are generated without union member access
- The generated parser behaves identically to Bison-generated parsers

https://github.com/ruby/lrama/pull/765

### Allow named references on parameterized rule calls inside %rule

Named references (e.g. `[opt]`) can now be used with parameterized rule calls inside a `%rule` body.
Previously, writing `f_opt_arg(value)[opt]` inside a `%rule` resulted in a parse error.

```yacc
%rule example(X): f_opt_arg(X)[opt] { $$ = $opt; }
                ;
```

https://github.com/ruby/lrama/pull/778

### Fix nested parameterized rule calls in subsequent argument positions

Nested parameterized rule calls (e.g. `f_opt(number)`) can now appear in any argument position, not only the first one.
Previously, using a nested call as the second or later argument caused a parse error.

```yacc
%%
program: args_list(f_opt(number), opt_tail(string), number)
       ;
```

https://github.com/ruby/lrama/pull/779

## Lrama 0.7.1 (2025-12-24)

### Optimize IELR

Optimized performance to a level that allows for IELR testing in practical applications.

https://github.com/ruby/lrama/pull/595
https://github.com/ruby/lrama/pull/605
https://github.com/ruby/lrama/pull/685
https://github.com/ruby/lrama/pull/700

### Introduce counterexamples timeout

Counterexample searches can sometimes take a long time, so we've added a timeout to abort the process after a set period. The current limits are:

* 10 seconds per case
* 120 seconds total (cumulative)

Please note that these are hard-coded and cannot be modified by the user in the current version.

https://github.com/ruby/lrama/pull/623

### Optimize Counterexamples

Optimized counterexample search performance.

https://github.com/ruby/lrama/pull/607
https://github.com/ruby/lrama/pull/610
https://github.com/ruby/lrama/pull/614
https://github.com/ruby/lrama/pull/622
https://github.com/ruby/lrama/pull/627
https://github.com/ruby/lrama/pull/629
https://github.com/ruby/lrama/pull/659

### Support parameterized rule's arguments include inline

Allow to use %inline directive with Parameterized rules arguments. When an inline rule is used as an argument to a Parameterized rule, it expands inline at the point of use.

```yacc
%rule %inline op : '+'
                 | '-'
                 ;
%%
operation : op?
          ;
```

This expands to:

```yacc
operation : /* empty */
          | '+'
          | '-'
          ;
```

https://github.com/ruby/lrama/pull/637

### Render conflicts of each state on output file

Added token information for conflicts in the output file.
These information are useful when a state has many actions.

```
State 1

    4 class: keyword_class • tSTRING "end"
    5 $@1: ε •  [tSTRING]
    7 class: keyword_class • $@1 tSTRING '!' "end" $@2
    8 $@3: ε •  [tSTRING]
   10 class: keyword_class • $@3 tSTRING '?' "end" $@4

    Conflict on tSTRING. shift/reduce($@1)
    Conflict on tSTRING. shift/reduce($@3)
    Conflict on tSTRING. reduce($@1)/reduce($@3)

    tSTRING  shift, and go to state 6

    tSTRING  reduce using rule 5 ($@1)
    tSTRING  reduce using rule 8 ($@3)

    $@1  go to state 7
    $@3  go to state 8
```

https://github.com/ruby/lrama/pull/541

### Render the origin of conflicted tokens on output file

For example, for the grammar file like below:

```
%%

program: expr
       ;

expr: expr '+' expr
    | tNUMBER
    ;

%%
```

Lrama generates output file which describes where `"plus"` (`'+'`) look ahead tokens come from:

```
State 6

    2 expr: expr • "plus" expr
    2     | expr "plus" expr •  ["end of file", "plus"]

    Conflict on "plus". shift/reduce(expr)
      "plus" comes from state 0 goto by expr
      "plus" comes from state 5 goto by expr
```

state 0 and state 5 look like below:

```
State 0

    0 $accept: • program "end of file"
    1 program: • expr
    2 expr: • expr "plus" expr
    3     | • tNUMBER

    tNUMBER  shift, and go to state 1

    program  go to state 2
    expr     go to state 3

State 5

    2 expr: • expr "plus" expr
    2     | expr "plus" • expr
    3     | • tNUMBER

    tNUMBER  shift, and go to state 1

    expr  go to state 6
```

https://github.com/ruby/lrama/pull/726

### Render precedences usage information on output file

For example, for the grammar file like below:

```
%left  tPLUS
%right tUPLUS

%%

program: expr ;

expr: tUPLUS expr
    | expr tPLUS expr
    | tNUMBER
    ;

%%
```

Lrama generates output file which describes where these precedences are used to resolve conflicts:

```
Precedences
  precedence on "unary+" is used to resolve conflict on
    LALR
      state 5. Conflict between reduce by "expr -> tUPLUS expr" and shift "+" resolved as reduce ("+" < "unary+").
  precedence on "+" is used to resolve conflict on
    LALR
      state 5. Conflict between reduce by "expr -> tUPLUS expr" and shift "+" resolved as reduce ("+" < "unary+").
      state 8. Conflict between reduce by "expr -> expr tPLUS expr" and shift "+" resolved as reduce (%left "+").
```

https://github.com/ruby/lrama/pull/741

### Add support for reporting Rule Usage Frequency

Support to report rule usage frequency statistics for analyzing grammar characteristics.
Run `exe/lrama --report=rules` to show how frequently each terminal and non-terminal symbol is used in the grammar rules.

```console
$ exe/lrama --report=rules sample/calc.y
Rule Usage Frequency
    0 tSTRING (4 times)
    1 keyword_class (3 times)
    2 keyword_end (3 times)
    3 '+' (2 times)
    4 string (2 times)
    5 string_1 (2 times)
    6 '!' (1 times)
    7 '-' (1 times)
    8 '?' (1 times)
    9 EOI (1 times)
   10 class (1 times)
   11 program (1 times)
   12 string_2 (1 times)
   13 strings_1 (1 times)
   14 strings_2 (1 times)
   15 tNUMBER (1 times)
```

This feature provides insights into the language characteristics by showing:
- Which symbols are most frequently used in the grammar
- The distribution of terminal and non-terminal usage
- Potential areas for grammar optimization or refactoring

The frequency statistics help developers understand the grammar structure and can be useful for:
- Grammar complexity analysis
- Performance optimization hints
- Language design decisions
- Documentation and educational purposes

https://github.com/ruby/lrama/pull/677

### Render Split States information on output file

For example, for the grammar file like below:

```
%token a
%token b
%token c
%define lr.type ielr

%precedence tLOWEST
%precedence a
%precedence tHIGHEST

%%

S: a A B a
 | b A B b
 ;

A: a C D E
 ;

B: c
 | // empty
 ;

C: D
 ;

D: a
 ;

E: a
 | %prec tHIGHEST // empty
 ;

%%
```

Lrama generates output file which describes where which new states are created when IELR is enabled:

```
Split States

    State 19 is split from state 4
    State 20 is split from state 9
    State 21 is split from state 14
```

https://github.com/ruby/lrama/pull/624

### Add ioption support to the Standard library

Support `ioption` (inline option) rule, which is expanded inline without creating intermediate rules.

Unlike the regular `option` rule that generates a separate rule, `ioption` directly expands at the point of use:

```yacc
program: ioption(number) expr

// Expanded inline to:

program: expr
       | number expr
```

This differs from the regular `option` which would generate:

```yacc
program: option(number) expr

// Expanded to:

program: option_number expr
option_number: %empty
             | number
```

The `ioption` rule provides more compact grammar generation by avoiding intermediate rule creation, which can be beneficial for reducing the parser's rule count and potentially improving performance.

This feature is inspired by Menhir's standard library and maintains compatibility with [Menhir's `ioption` behavior](https://github.com/let-def/menhir/blob/e8ba7bef219acd355798072c42abbd11335ecf09/src/standard.mly#L33-L41).

https://github.com/ruby/lrama/pull/666

### Syntax Diagrams

Lrama provides an API for generating HTML syntax diagrams. These visual diagrams are highly useful as grammar development tools and can also serve as a form of automatic self-documentation.

![Syntax Diagrams](https://github.com/user-attachments/assets/5d9bca77-93fd-4416-bc24-9a0f70693a22)

If you use syntax diagrams, you add `--diagram` option.

```console
$ exe/lrama --diagram sample.y
```

https://github.com/ruby/lrama/pull/523

### Support `--profile` option

You can profile parser generation process without modification for Lrama source code.
Currently `--profile=call-stack` and `--profile=memory` are supported.

```console
$ exe/lrama --profile=call-stack sample/calc.y
```

Then "tmp/stackprof-cpu-myapp.dump" is generated.

https://github.com/ruby/lrama/pull/525

### Add support Start-Symbol: `%start`

https://github.com/ruby/lrama/pull/576

## Lrama 0.7.0 (2025-01-21)

### [EXPERIMENTAL] Support the generation of the IELR(1) parser described in this paper

Support the generation of the IELR(1) parser described in this paper.
https://www.sciencedirect.com/science/article/pii/S0167642309001191

If you use IELR(1) parser, you can write the following directive in your grammar file.

```yacc
%define lr.type ielr
```

But, currently IELR(1) parser is experimental feature. If you find any bugs, please report it to us. Thank you.

### Support `-t` option as same as `--debug` option

Support to `-t` option as same as `--debug` option.
These options align with Bison behavior. So same as `--debug` option.

### Trace only explicit rules

Support to trace only explicit rules.
If you use `--trace=rules` option, it shows include mid-rule actions. If you want to show only explicit rules, you can use `--trace=only-explicit-rules` option.

Example:

```yacc
%{
%}
%union {
    int i;
}
%token <i> number
%type <i> program
%%
program         : number { printf("%d", $1); } number { $$ = $1 + $3; }
                ;
%%
```

Result of `--trace=rules`:

```console
$ exe/lrama --trace=rules sample.y
Grammar rules:
$accept -> program YYEOF
$@1 -> ε
program -> number $@1 number
```

Result of `--trace=only-explicit-rules`:

```console
$ exe/lrama --trace=explicit-rules sample.y
Grammar rules:
$accept -> program YYEOF
program -> number number
```

## Lrama 0.6.11 (2024-12-23)

### Add support for %type declarations using %nterm in Nonterminal Symbols

Allow to use `%nterm` in Nonterminal Symbols for `%type` declarations.

```yacc
%nterm <type> nonterminal…
```

This directive is also supported for compatibility with Bison, and only non-terminal symbols are allowed. In other words, definitions like the following will result in an error:

```yacc
%{
// Prologue
%}

%token EOI 0 "EOI"
%nterm EOI

%%

program: /* empty */
        ;
```

It show an error message like the following:

```command
❯ exe/lrama nterm.y
nterm.y:6:7: symbol EOI redeclared as a nonterminal
%nterm EOI
       ^^^
```

## Lrama 0.6.10 (2024-09-11)

### Aliased Named References for actions of RHS in Parameterizing rules

Allow to use aliased named references for actions of RHS in Parameterizing rules.

```yacc
%rule sum(X, Y): X[summand] '+' Y[addend] { $$ = $summand + $addend }
               ;
```

https://github.com/ruby/lrama/pull/410


### Named References for actions of RHS in Parameterizing rules caller side

Allow to use named references for actions of RHS in Parameterizing rules caller side.

```yacc
opt_nl: '\n'?[nl] <str> { $$ = $nl; }
      ;
```

https://github.com/ruby/lrama/pull/414

### Widen the definable position of Parameterizing rules

Allow to define Parameterizing rules in the middle of the grammar.

```yacc
%rule defined_option(X): /* empty */
                       | X
                       ;

%%

program         : defined_option(number) <i>
                | defined_list(number) <i>
                ;

%rule defined_list(X): /* empty */  /* <--- here */
                     | defined_list(X) number
                     ;
```

https://github.com/ruby/lrama/pull/420

### Report unused terminal symbols

Support to report unused terminal symbols.
Run `exe/lrama --report=terms` to show unused terminal symbols.

```console
$ exe/lrama --report=terms sample/calc.y
 11 Unused Terms
     0 YYerror
     1 YYUNDEF
     2 '\\\\'
     3 '\\13'
     4 keyword_class2
     5 tNUMBER
     6 tPLUS
     7 tMINUS
     8 tEQ
     9 tEQEQ
    10 '>'
```
https://github.com/ruby/lrama/pull/439

### Report unused rules

Support to report unused rules.
Run `exe/lrama --report=rules` to show unused rules.

```console
$ exe/lrama --report=rules sample/calc.y
  3 Unused Rules
     0 unused_option
     1 unused_list
     2 unused_nonempty_list
```

https://github.com/ruby/lrama/pull/441

### Ensure compatibility with Bison for `%locations` directive

Support `%locations` directive to ensure compatibility with Bison.
Change to `%locations` directive not set by default.

https://github.com/ruby/lrama/pull/446

### Diagnostics report for parameterized rules redefine

Support to warning redefined parameterized rules.
Run `exe/lrama -W` or  `exe/lrama --warnings` to show redefined parameterized rules.

```console
$ exe/lrama -W sample/calc.y
parameterized rule redefined: redefined_method(X)
parameterized rule redefined: redefined_method(X)
```

https://github.com/ruby/lrama/pull/448

### Support `-v` and `--verbose` option

Support to `-v` and `--verbose` option.
These options align with Bison behavior. So same as '--report=state' option.

https://github.com/ruby/lrama/pull/457

## Lrama 0.6.9 (2024-05-02)

### Callee side tag specification of Parameterizing rules

Allow to specify tag on callee side of Parameterizing rules.

```yacc
%union {
    int i;
}

%rule with_tag(X) <i>: X { $$ = $1; }
                     ;
```

### Named References for actions of RHS in Parameterizing rules

Allow to use named references for actions of RHS in Parameterizing rules.

```yacc
%rule option(number): /* empty */
                    | number { $$ = $number; }
                    ;
```

## Lrama 0.6.8 (2024-04-29)

### Nested Parameterizing rules with tag

Allow to nested Parameterizing rules with tag.

```yacc
%union {
    int i;
}

%rule nested_nested_option(X): /* empty */
                              | X
                              ;

%rule nested_option(X): /* empty */
                       | nested_nested_option(X) <i>
                       ;

%rule option(Y): /* empty */
               | nested_option(Y) <i>
               ;
```

## Lrama 0.6.7 (2024-04-28)

### RHS of user defined Parameterizing rules contains `'symbol'?`, `'symbol'+` and `'symbol'*`.

User can use `'symbol'?`, `'symbol'+` and `'symbol'*` in RHS of user defined Parameterizing rules.

```
%rule with_word_seps(X): /* empty */
                   | X ' '+
                   ;
```

## Lrama 0.6.6 (2024-04-27)

### Trace actions

Support trace actions for debugging.
Run `exe/lrama --trace=actions` to show grammar rules with actions.

```console
$ exe/lrama --trace=actions sample/calc.y
Grammar rules with actions:
$accept -> list, YYEOF {}
list -> ε {}
list -> list, LF {}
list -> list, expr, LF { printf("=> %d\n", $2); }
expr -> NUM {}
expr -> expr, '+', expr { $$ = $1  +  $3; }
expr -> expr, '-', expr { $$ = $1  -  $3; }
expr -> expr, '*', expr { $$ = $1  *  $3; }
expr -> expr, '/', expr { $$ = $1  /  $3; }
expr -> '(', expr, ')' { $$ = $2; }
```

### Inlining

Support inlining for rules.
The `%inline` directive causes all references to symbols to be replaced with its definition.

```yacc
%rule %inline op: PLUS { + }
                | TIMES { * }
                ;

%%

expr : number { $$ = $1; }
     | expr op expr { $$ = $1 $2 $3; }
     ;
```

as same as

```yacc
expr : number { $$ = $1; }
     | expr '+' expr { $$ = $1 + $3; }
     | expr '*' expr { $$ = $1 * $3; }
     ;
```

## Lrama 0.6.5 (2024-03-25)

### Typed Midrule Actions

User can specify the type of mid-rule action by tag (`<bar>`) instead of specifying it with in an action.

```yacc
primary: k_case expr_value terms?
           {
               $<val>$ = p->case_labels;
               p->case_labels = Qnil;
           }
         case_body
         k_end
           {
             ...
           }
```

can be written as

```yacc
primary: k_case expr_value terms?
           {
               $$ = p->case_labels;
               p->case_labels = Qnil;
           }<val>
         case_body
         k_end
           {
             ...
           }
```

`%destructor` for midrule action is invoked only when tag is specified by Typed Midrule Actions.

Difference from Bison's Typed Midrule Actions is that tag is postposed in Lrama however it's preposed in Bison.

Bison supports this feature from 3.1.

## Lrama 0.6.4 (2024-03-22)

### Parameterizing rules (preceded, terminated, delimited)

Support `preceded`, `terminated` and `delimited` rules.

```text
program: preceded(opening, X)

// Expanded to

program: preceded_opening_X
preceded_opening_X: opening X
```

```
program: terminated(X, closing)

// Expanded to

program: terminated_X_closing
terminated_X_closing: X closing
```

```
program: delimited(opening, X, closing)

// Expanded to

program: delimited_opening_X_closing
delimited_opening_X_closing: opening X closing
```

https://github.com/ruby/lrama/pull/382

### Support `%destructor` declaration

User can set codes for freeing semantic value resources by using `%destructor`.
In general, these resources are freed by actions or after parsing.
However, if syntax error happens in parsing, these codes may not be executed.
Codes associated to `%destructor` are executed when semantic value is popped from the stack by an error.

```yacc
%token <val1> NUM
%type <val2> expr2
%type <val3> expr

%destructor {
    printf("destructor for val1: %d\n", $$);
} <val1> // printer for TAG

%destructor {
    printf("destructor for val2: %d\n", $$);
} <val2>

%destructor {
    printf("destructor for expr: %d\n", $$);
} expr // printer for symbol
```

Bison supports this feature from 1.75b.

https://github.com/ruby/lrama/pull/385

## Lrama 0.6.3 (2024-02-15)

### Bring Your Own Stack

Provide functionalities for Bring Your Own Stack.

Ruby’s Ripper library requires their own semantic value stack to manage Ruby Objects returned by user defined callback method. Currently Ripper uses semantic value stack (`yyvsa`) which is used by parser to manage Node. This hack introduces some limitation on Ripper. For example, Ripper can not execute semantic analysis depending on Node structure.

Lrama introduces two features to support another semantic value stack by parser generator users.

1. Callback entry points

User can emulate semantic value stack by these callbacks.
Lrama provides these five callbacks. Registered functions are called when each event happens. For example %after-shift function is called when shift happens on original semantic value stack.

* `%after-shift` function_name
* `%before-reduce` function_name
* `%after-reduce` function_name
* `%after-shift-error-token` function_name
* `%after-pop-stack` function_name

2. `$:n` variable to access index of each grammar symbols

User also needs to access semantic value of their stack in grammar action. `$:n` provides the way to access to it. `$:n` is translated to the minus index from the top of the stack.
For example

```yacc
primary: k_if expr_value then compstmt if_tail k_end
          {
          /*% ripper: if!($:2, $:4, $:5) %*/
          /* $:2 = -5, $:4 = -3, $:5 = -2. */
          }
```

https://github.com/ruby/lrama/pull/367

## Lrama 0.6.2 (2024-01-27)

### %no-stdlib directive

If `%no-stdlib` directive is set, Lrama doesn't load Lrama standard library for
parameterized rules, stdlib.y.

https://github.com/ruby/lrama/pull/344

## Lrama 0.6.1 (2024-01-13)

### Nested Parameterizing rules

Allow to pass an instantiated rule to other Parameterizing rules.

```yacc
%rule constant(X) : X
                  ;

%rule option(Y) : /* empty */
                | Y
                ;

%%

program         : option(constant(number)) // Nested rule
                ;
%%
```

Allow to use nested Parameterizing rules when define Parameterizing rules.

```yacc
%rule option(x) : /* empty */
                | X
                ;

%rule double(Y) : Y Y
                ;

%rule double_opt(A) : option(double(A)) // Nested rule
                    ;

%%

program         : double_opt(number)
                ;

%%
```

https://github.com/ruby/lrama/pull/337

## Lrama 0.6.0 (2023-12-25)

### User defined Parameterizing rules

Allow to define Parameterizing rule by `%rule` directive.

```yacc
%rule pair(X, Y): X Y { $$ = $1 + $2; }
                ;

%%

program: stmt
       ;

stmt: pair(ODD, EVEN) <num>
    | pair(EVEN, ODD) <num>
    ;
```

https://github.com/ruby/lrama/pull/285

## Lrama 0.5.11 (2023-12-02)

### Type specification of Parameterizing rules

Allow to specify type of rules by specifying tag, `<i>` in below example.
Tag is post-modification style.

```yacc
%union {
    int i;
}

%%

program         : option(number) <i>
                | number_alias? <i>
                ;
```

https://github.com/ruby/lrama/pull/272


## Lrama 0.5.10 (2023-11-18)

### Parameterizing rules (option, nonempty_list, list)

Support function call style Parameterizing rules for `option`, `nonempty_list` and `list`.

https://github.com/ruby/lrama/pull/197

### Parameterizing rules (separated_list)

Support `separated_list` and `separated_nonempty_list` Parameterizing rules.

```text
program: separated_list(',', number)

// Expanded to

program: separated_list_number
separated_list_number: ε
separated_list_number: separated_nonempty_list_number
separated_nonempty_list_number: number
separated_nonempty_list_number: separated_nonempty_list_number ',' number
```

```
program: separated_nonempty_list(',', number)

// Expanded to

program: separated_nonempty_list_number
separated_nonempty_list_number: number
separated_nonempty_list_number: separated_nonempty_list_number ',' number
```

https://github.com/ruby/lrama/pull/204

## Lrama 0.5.9 (2023-11-05)

### Parameterizing rules (suffix)

Parameterizing rules are template of rules.
It's very common pattern to write "list" grammar rule like:

```yacc
opt_args: /* none */
        | args
        ;

args: arg
    | args arg
```

Lrama supports these suffixes:

* `?`: option
* `+`: nonempty list
* `*`: list

Idea of Parameterizing rules comes from Menhir LR(1) parser generator (https://gallium.inria.fr/~fpottier/menhir/manual.html#sec32).

https://github.com/ruby/lrama/pull/181

## Lrama 0.5.7 (2023-10-23)

### Racc parser

Replace Lrama's parser from handwritten parser to LR parser generated by Racc.
Lrama uses `--embedded` option to generate LR parser because Racc is changed from default gem to bundled gem by Ruby 3.3 (https://github.com/ruby/lrama/pull/132).

https://github.com/ruby/lrama/pull/62

## Lrama 0.5.4 (2023-08-17)

### Runtime configuration for error recovery

Make error recovery function configurable on runtime by two new macros.

* `YYMAXREPAIR`: Expected to return max length of repair operations. `%parse-param` is passed to this function.
* `YYERROR_RECOVERY_ENABLED`: Expected to return bool value to determine error recovery is enabled or not. `%parse-param` is passed to this function.

https://github.com/ruby/lrama/pull/74

## Lrama 0.5.3 (2023-08-05)

### Error Recovery

Support token insert base Error Recovery.
`-e` option is needed to generate parser with error recovery functions.

https://github.com/ruby/lrama/pull/44

## Lrama 0.5.2 (2023-06-14)

### Named References

Instead of positional references like `$1` or `$$`,
named references allow to access to symbol by name.

```yacc
primary: k_class cpath superclass bodystmt k_end
           {
             $primary = new_class($cpath, $bodystmt, $superclass);
           }
```

Alias name can be declared.

```yacc
expr[result]: expr[ex-left] '+' expr[ex.right]
                {
                  $result = $[ex-left] + $[ex.right];
                }
```

Bison supports this feature from 2.5.

### Add parse params to some macros and functions

`%parse-param` are added to these macros and functions to remove ytab.sed hack from Ruby.

* `YY_LOCATION_PRINT`
* `YY_SYMBOL_PRINT`
* `yy_stack_print`
* `YY_STACK_PRINT`
* `YY_REDUCE_PRINT`
* `yysyntax_error`

https://github.com/ruby/lrama/pull/40

See also: https://github.com/ruby/ruby/pull/7807

## Lrama 0.5.0 (2023-05-17)

### stdin mode

When `-` is given as grammar file name, reads the grammar source from STDIN, and takes the next argument as the input file name. This mode helps pre-process a grammar source.

https://github.com/ruby/lrama/pull/8

## Lrama 0.4.0 (2023-05-13)

This is the first version migrated to Ruby.
This version generates "parse.c" compatible with Bison 3.8.2.
