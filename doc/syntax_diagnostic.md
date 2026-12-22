# Syntax diagnostics

A diagnostic specification selects a C action by matching the parser stack and
the unexpected token. The matcher is generated alongside the parser, so it uses
the state numbers for that grammar and its selected LR algorithm. The pattern
language is based on [LRgrep](https://github.com/let-def/lrgrep). Lrama
specifications use C actions, grammar symbols and Lrama's parser tables.

Write specifications in UTF-8. Stack patterns use the state immediately after a
shift, so Lrama preserves unit rules when generating or checking diagnostics,
even if the grammar enables `lr.eliminate-unit-rules`.

## Try the calculator

Lrama's calculator accepts four binary operators. Its diagnostic specification
recognizes two ways of entering operators from other languages. Run these
commands from the Lrama checkout.

```sh
ruby exe/lrama --error-messages=sample/calc.errors -o calc.c sample/calc.y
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
  ruby exe/lrama interpret-error -s sample/calc.errors sample/calc.y
```

`interpret-error` prints the unexpected token and the state stack from bottom to top.
With `-s` it also prints matching clauses in priority order and the captured
frame indices. C actions run in the generated parser. A partial action can
reject a match based on a semantic value the interpreter does not have.
The interpreter stops with an input error if it reads `YYerror` (also spelled
`error`). This token signals that the scanner has already reported an error.
The generated parser enters error recovery directly.

`lrama check-errors -s grammar.errors grammar.y` checks the specification without
writing a parser. Pass the same `-Dlr.type=ielr` or `--locations` options used
for generation.

## Find missing diagnostics

Enumerate the gaps in each rule to see which syntax errors have no matching
total clause. Omitting `-s` lists syntax errors for a grammar before you write
any diagnostics.

```sh
ruby exe/lrama list-errors --sentences -s sample/calc.errors sample/calc.y
ruby exe/lrama list-errors --format=json --sentences sample/calc.y
```

The report groups errors by rule, stack-top state at the last shift, unexpected
token and whether a partial action matches. Each group has a suggested pattern
for one representative stack. Run the analysis again after adding a clause,
since other stacks in that group may need a different pattern.
With `--sentences`, a completed analysis gives a shortest token sequence for
each group. You can paste the sequence into `interpret-error`. A partial action can decline a match, so the
report marks cases that depend on its C code. The analysis follows parser
tables up to the first syntax error and assumes the scanner can supply any
declared terminal. Grammar actions and scanner conventions can further
restrict which errors occur in an application.

`check-errors` and `list-errors` also report clauses that can never handle an error.
When earlier clauses cover every match, the report gives their clause numbers.
The search defaults to 30 seconds. Set `--timeout=SECONDS` to change the
limit or `--timeout=unlimited` to run without a time limit. A zero timeout
stops the search immediately. These options also apply during parser generation
with `--error-messages-report` or `--error-messages-strict`. An interrupted search sets `complete` to `false` in JSON. Its examples
can be replayed, but additional gaps and shorter examples may exist.

```sh
ruby exe/lrama check-errors --strict --timeout=60 -s sample/calc.errors sample/calc.y
ruby exe/lrama --error-messages=sample/calc.errors --error-messages-report=coverage.md -o calc.c sample/calc.y
```

`--strict` makes either analysis command fail on gaps, redundant clauses or
a timeout. During parser generation, `--error-messages-report=FILE` writes the
Markdown report with token sequences. Add `--error-messages-strict` to require a
clean report before writing the parser. The calculator passes the strict check. Its final
clause matches all remaining errors and calls the verbose reporter.

Ordinary generation and `interpret-error` use a faster check that only inspects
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
| `/ lhs: α . β` | Check for a matching LR item at the current frame without consuming it. Include at least one dot to mark the item position. `_*` matches a sequence of item symbols. |
| `[p]` | Match the stack after possible reductions on one hypothetical lookahead. |
| `[[p]]` | Prefer the longest matching reduction when several reductions can match. |
| `p @ T, first(N)` | Require the actual lookahead to be `T` or in the FIRST set of nonterminal `N`. |
| `x=X` | Bind the frame for use in the action. |

Inside the brackets, name only the symbols that the reductions produce. Match
the frames below them outside. After `'(' NUM`, `'('; [expr]` matches and
`['('; expr]` does not. Lrama warns about a reduction pattern that can never match.

When a clause has no captures, each pattern uses one matcher, even if several
patterns share the action. With captures, Lrama compares alternatives to select
the winning frames. Equal-length alternatives share a matcher when their
depth from the stack top is fixed. For example, in `x=_; _**; (A | B)`, the
choice always tests the top frame. In `x=_; (A | B); _**`, it can test different
frames. Lrama skips sequences of named symbols that have no path through the
LR states. Many independent choices can still increase generation time.

A value capture `$x` uses the grammar symbol's semantic type. Use `$<tag>x` to
select a union member explicitly. A location capture
`@x` requires locations. A capture of a reduction has a location range only.
Semantic values are shallow copies. If a grammar action frees a pointed-to
object during reduction, use the captured location for the diagnostic.

By default, the parser saves frames before an action can modify them through
direct references such as `$0` or `@1`. It does not track writes through a
pointer retained by an earlier action across shifts.

If a later action writes through such a pointer, add
`%define parse.error.snapshot-aliases true` to the grammar. For grammars
shared with Bison, pass `-Dparse.error.snapshot-aliases=true` to Lrama
instead. Each shift then copies the range of live frames whose addresses earlier actions could have
retained. The cost per shift grows with the size of that range. An address
becomes invalid when the frame is popped or the stack is relocated, even
with this option enabled.

A `%partial { ... }` action can execute `YYSYNTAX_DIAGNOSTIC_REJECT;` to continue with the
next clause.

## Call the matcher

Each rule generates a static `yysyntax_diagnostic_<name>` function. Its arguments are the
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
    int result = yysyntax_diagnostic_diagnose(ctx);
    if (result < 0)
        return YYENOMEM;
    if (result == 0)
        return yyreport_syntax_error_verbose(ctx);
    return 0;
}
```

`--error-messages` selects custom error reporting. A grammar that also specifies
`parse.error` must set it to `custom`. `YYSYNTAX_DIAGNOSTIC_ENABLED` is defined when an error
specification is embedded, so a grammar can also support ordinary generation.
