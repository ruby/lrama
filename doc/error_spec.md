# Syntax error specifications

An error specification selects a C diagnostic by matching the parser stack and
the unexpected token. The matcher is generated alongside the parser, so it uses
the state numbers for that grammar and its selected LR algorithm. The pattern
language is based on [LRgrep](https://github.com/let-def/lrgrep). Lrama
specifications use C actions, grammar symbols and Lrama's parser tables.

## Try the calculator

Lrama's calculator accepts four binary operators. Its error specification
recognizes two ways of entering operators from other languages. Run these
commands from the Lrama checkout.

```sh
ruby exe/lrama --error-spec=sample/calc.errors -o calc.c sample/calc.y
cc calc.c -o calc
printf '(3+4)**2\n' | ./calc
printf '9//2\n' | ./calc
```

The first input reports `cannot raise 7 to a power with '**'`. The second
reports `use a single '/' for integer division`.
To inspect the same errors as token sequences, use one sequence per input line.
The interpreter supplies end-of-input after the last token.

```sh
printf "NUM '*' '*' NUM LF\nNUM '/' '/' NUM LF\n" |
  ruby exe/lrama error-spec interpret -s sample/calc.errors sample/calc.y
```

`interpret` prints the unexpected token and the state stack from bottom to top.
With `-s` it also prints matching clauses in priority order and the captured
frame indices. C actions run in the generated parser. A partial action can
reject a match based on a semantic value the interpreter does not have.
The interpreter stops with an input error if it reads `YYerror` (also spelled
`error`). This token signals that the scanner has already reported an error.
The generated parser enters error recovery directly.

`lrama error-spec check -s grammar.errors grammar.y` checks the specification without
writing a parser. Pass the same `-Dlr.type=ielr` or `--locations` options used
for generation.

## Find missing diagnostics

To see which syntax errors can reach the verbose fallback, enumerate the gaps
for each rule. Omitting `-s` lists syntax errors for a grammar before you write
any diagnostics.

```sh
ruby exe/lrama error-spec enumerate --sentences -s sample/calc.errors sample/calc.y
ruby exe/lrama error-spec enumerate --format=json --sentences sample/calc.y
```

The report groups errors by rule, stack-top state at the last shift, unexpected
token and whether a partial action matches. Each group has a suggested pattern
for one representative stack. Run the analysis again after adding a clause,
since other stacks in that group may need a different pattern.
With `--sentences`, a completed analysis gives a shortest token sequence for
each group. You can paste the sequence into `interpret`. A partial action can decline a match, so the
report marks cases that depend on its C code. The analysis follows parser
tables up to the first syntax error and assumes the scanner can supply any
declared terminal. Grammar actions and scanner conventions can further
restrict which errors occur in an application.

`check` and `enumerate` also report clauses that can never handle an error.
When earlier clauses cover every match, the report gives their clause numbers.
The search defaults to 30 seconds. Set `--timeout=SECONDS` to change the
limit. An interrupted search sets `complete` to `false` in JSON. Its examples
can be replayed, but additional gaps and shorter examples may exist.

```sh
ruby exe/lrama error-spec check --strict --timeout=60 -s sample/calc.errors sample/calc.y
ruby exe/lrama --error-spec=sample/calc.errors --error-spec-report=coverage.md -o calc.c sample/calc.y
```

`--strict` makes either analysis command fail on gaps, redundant clauses or
a timeout. During parser generation, `--error-spec-report=FILE` writes the
Markdown report with token sequences. Add `--error-spec-strict` to require a
clean report before writing the parser. The calculator intentionally covers
two mistakes, so its strict check fails.

Ordinary generation and `interpret` use a faster check that only inspects
stack-top states and lookaheads. A warning from this check can describe an
unreachable combination. An item filter that matches no state has its own
warning.

## Write a rule

```
rule operators = parse error
| base=expr; '*' @ '*'
    { fprintf(stderr, "cannot raise %d to a power with '**'\n", $base); }
```

Here the stack holds the left operand and the first `*`. The lookahead is a
second `*`, and `$base` supplies the value of the left operand to the message.

A rule matches the stack immediately after the last shift, before subsequent
reductions can replace those frames. A clause can also constrain the
unexpected lookahead. Clauses are tried in source order. When several patterns
share an action, the pattern consuming the fewest stack frames wins. Ties use
source order.

| Pattern | Meaning |
| --- | --- |
| `X`, `'+'`, `"name"` | Consume a frame whose accessing symbol is the named grammar symbol. |
| `_` | Consume one frame. |
| `a; b` | Match `a` below `b` on the stack. |
| `(a \| b)`, `a?` | Choice and optional match. |
| `p*`, `p**` | Prefer the shortest or longest repetition that lets the rest of the pattern match. |
| `/ lhs: α . β` | Check for a matching LR item at the current frame without consuming it. `_*` matches a sequence of item symbols. |
| `[p]` | Match the stack after possible reductions on one hypothetical lookahead. |
| `[[p]]` | Prefer the longest matching reduction when several reductions can match. |
| `p @ T, first(N)` | Require the actual lookahead to be `T` or in the FIRST set of nonterminal `N`. |
| `x=X` | Bind the frame for use in the action. |

A value capture `$x` uses the grammar symbol's semantic type. Use `$<tag>x` to
select a union member explicitly. A location capture
`@x` requires locations. A capture of a reduction has a location range only.
Semantic values are shallow copies. If a grammar action frees a pointed-to
object during reduction, use the captured location for the diagnostic.

The address of a value or location on the parser stack remains valid until the
frame is popped or the stack is relocated. If an action can retain references
to live frames, each shift snapshots the range containing those frames.
Shifting unrelated tokens above that range adds no extra copying.

A `%partial { ... }` action can execute `YYERROR_SPEC_REJECT;` to continue with the
next clause.

## Call the matcher

Each rule generates a static `yyerror_spec_<name>` function. Its arguments are the
error context, the grammar's parse parameters, and any C parameters declared
on the rule. It returns 1 after an action handles the error, 0 if no action
handles it, or a negative value on memory exhaustion.
Rule actions can call other rules in the same specification, including rules
declared later. Put helper functions that call matchers after the rules so
they can use the generated declarations in both C and C++.

Define the custom reporter in the grammar epilogue or in a trailing `%{ ... %}`
section of the specification. For a rule named `diagnose` with no parameters:

```c
static int
yyreport_syntax_error(const yypcontext_t *ctx)
{
    int result = yyerror_spec_diagnose(ctx);
    if (result < 0)
        return YYENOMEM;
    if (result == 0)
        return yyreport_syntax_error_verbose(ctx);
    return 0;
}
```

`--error-spec` selects custom error reporting. A grammar that also specifies
`parse.error` must set it to `custom`. `YYERROR_SPEC_ENABLED` is defined when an error
specification is embedded, so a grammar can also support ordinary generation.
