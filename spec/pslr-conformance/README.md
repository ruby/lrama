# PSLR(1) conformance checks

These checks decide whether Lrama satisfies PSLR(1) as defined in the dissertation of
Joel E. Denny, [PSLR(1): Pseudo-Scannerless Minimal LR(1) for the Deterministic Parsing of
Composite Languages](https://open.clemson.edu/all_dissertations/519) (2010).

A reference implementation computes the definitions of the dissertation directly and shares
no code with Lrama. Lrama conforms when both of these hold:

1. All requirements in `catalog/requirements.yml` pass their checks, except the three which
   need an exploratory parse.
2. Random grammars show no difference from the reference. A difference which no requirement
   explains means that a requirement or a grammar is missing.

The checks need Ruby 3.2 or later, `fork`, and a C compiler (`cc`, or the one named by the
environment variable `CC`). They need no gems.

## Usage

Run the commands in the root of the repository:

```sh
# Check the checks themselves
ruby spec/pslr-conformance/bin/pslr-conformance selftest

# Check Lrama with the fixed grammars and 250 random grammars
ruby spec/pslr-conformance/bin/pslr-conformance check --lrama=. --without-lac --report=pslr.md

# Check more random grammars before a judgment about conformance
ruby spec/pslr-conformance/bin/pslr-conformance check --lrama=. --without-lac --random=1500

# Check some requirements only
ruby spec/pslr-conformance/bin/pslr-conformance check --lrama=. --without-lac --only=RES,LR-03
```

A requirement has one of these results:

- `pass`: all of its checks passed.
- `fail`: Lrama differs from the reference.
- `unknown`: the adapter does not return what a check needs. This never counts as a pass.
- `excluded`: `--except` or `--without-lac` leaves the requirement out.

Lrama has no exploratory parse (LAC, section 3.5.2) on purpose. `--without-lac` leaves out
ERR-05, ERR-06 and ERR-07, which need one. Decision D-15 says what must hold instead.

Exit codes are:

- `0`: Lrama conforms.
- `1`: something fails or is unknown.
- `2`: invalid arguments.

CI runs `selftest` and `check` for pull requests, always with the same grammars. A weekly run
checks 3,000 random grammars with new numbers.

## Investigate a difference

```sh
cd spec/pslr-conformance
ruby bin/pslr-conformance random random-1092 > failing.y
ruby bin/pslr-conformance shrink --lrama=../.. --without-lac failing.y > small.y
ruby bin/pslr-conformance explain small.y 'abc'
```

`explain` shows how the reference reads an input. `list requirements` names the clauses of the
dissertation behind each requirement. Compare the behavior with these clauses:

- If Lrama is wrong, fix it and add the small grammar to `cases/`.
- If the reference is wrong, fix it because of a clause and run `selftest` again.
- If the dissertation leaves the behavior open, add a decision to the list below and make
  `checker.rb` accept both results.

Never copy an expected result from the output of Lrama. If `check` says that Lrama crashed,
`--keep=DIR` keeps the grammar and the messages.

## Files

| Path | Content |
| --- | --- |
| `catalog/` | Clauses of the dissertation, requirements, checks and mutants |
| `cases/` | Fixed grammars with their purpose, requirements and expected results |
| `lib/pslr_conformance/` | The reference, the comparison and the selftest |
| `lib/pslr_conformance/model.rb` | A small sample generator into which the selftest puts mistakes |
| `adapters/lrama.rb` | Reads the tables from the generated C and the reports from the messages |
| `adapters/command.rb` | Adapter for any other generator. `examples/adapter.rb` is an example |
| `tools/mutate_lrama.rb` | Changes the code of Lrama in one place at a time |
| `tools/mutation.tsv` | The results of these changes |

`list NAME` prints a ledger as a Markdown table. The names are `requirements`, `checks`,
`clauses`, `grammars`, `coverage` and `mutants`.

## Add a grammar or a requirement

A grammar in `cases/` starts with `//!` lines:

```yacc
//! purpose: `<-` selects the right token for matches of the same text
//! requirements: PREC-01
//! verdict: accept
//! golden: "ab" => B B2 | ok
//! golden: "a" => B $end | error@1
%token-pattern A /a/
%token-pattern B /a/
%token-pattern B2 /b/
%lex-prec A <- B
%%
s: A B2 | B B2;
```

- `verdict` is `accept`, or `reject` for a grammar which must be refused.
- `golden` has an input, the expected tokens and the result. `error@1` is a syntax error at
  offset 1. Derive it from the dissertation by hand.
- `states`, `lalr-states` and `canonical-states` can fix numbers of states.

Names of tokens start with an uppercase letter and names of nonterminals with a lowercase one.
Rule actions are not supported.

A new requirement also needs its checks in `catalog/requirements.yml`, a clause in
`catalog/clauses.yml`, and a mistake which violates it in `model.rb` and `catalog/mutants.yml`.
`selftest` fails if one of them is missing or if the checks do not notice the mistake.

## Measure the checks with changes of Lrama

`tools/mutation.tsv` records what the checks notice when the PSLR code of Lrama is changed in
one place. After a change of this code, run the tool on the changed files and update their
lines:

```sh
cd spec/pslr-conformance
ruby tools/mutate_lrama.rb --lrama=../.. --jobs=4 lib/lrama/state/scanner_accepts.rb
```

A line which starts with `none` is a change which no check noticed. Read the code and write the
reason into the last column:

- `no effect on results`: the change can not alter a result.
- `unused method`: the generation does not call the method.
- `open decision`: the dissertation does not decide the behavior.
- `specific to Lrama`: the feature is not part of the dissertation.
- `malformed pattern`: the code refuses patterns with invalid syntax.
- `report or statistics`: only the text of a report changes.

If no reason fits, a requirement or a grammar is missing.

## Decisions

The dissertation leaves these points open. Where both behaviors pass, Lrama chooses one and
needs a test of its own.

| Number | Question | Decision |
| --- | --- | --- |
| D-01 | Is a token read before a reduction? | Not in a state whose only action is one reduction. Other states read first |
| D-02 | Does acc(sp) come from the actions before or after parser conflicts are resolved? | After |
| D-03 | Are conflicts in unreachable parser states reported? | A conflict in a state which some token sequence reaches must be reported. One in a state which became unreachable because precedence removed a shift must not make the generation fail. If shifts and gotos lead to a state but no token sequence does, both pass |
| D-04 | What happens to contradicting declarations like `A -~ B` and `A -s B`? | They must be refused if the conflict happens in the grammar. Otherwise both pass |
| D-05 | What happens if a set relates a token with itself, or if `%lex-tie` contradicts `%lex-no-tie`? | Both pass, except that `%lex-no-tie` between two tokens which are tied by transitivity must be refused (TIE-06) |
| D-06 | Can merging change the token of a syntax error? | Any token which matches passes. The offset must be the same. The token must be the same, too, if LALR(1) and canonical LR(1) have the same number of states |
| D-07 | How do `%lex-prec`, the longest match and declaration order combine in a selection from all tokens? | `%lex-prec` decides the pairs which it names, then the longest match, then declaration order. In a cycle, any matching token passes |
| D-08 | Do tie candidates count tied tokens and states which read no token? | Pairs for which this matters and pairs with layout pass in both cases |
| D-09 | Do useless `%lex-prec` count states which read no token? | Declarations for which this matters pass in both cases. Declarations with sets and several for one pair are not checked |
| D-10 | Does a state without any action left read a token before the error? | Not checked |
| D-11 | What do the tables hold at a longer match which lost against a shorter one? | Only the result is checked: the shorter match keeps its length |
| D-12 | Is the input read as characters or bytes? | Bytes |
| D-13 | What does a `%token-action` for a layout token do? | Not checked |
| D-14 | Do the tables have the parser states which became unreachable because precedence removed a shift? | Tables with all of them and tables without them pass |
| D-15 | What must hold without an exploratory parse (`--without-lac`)? | The tokens and the offset of an error stay the same. Reductions may happen between the last token and its error, and the expected tokens may differ, but only if states may have been merged or the grammar uses `%nonassoc`. Any other grammar must behave as with LAC |

## Limits

- The tables are checked for every input of a grammar, but only for the grammars which were
  tried. The generated C code runs only on listed inputs.
- Features which the dissertation does not define are not checked here. Examples are error
  recovery, nested parsers, failed allocations, locations, the bridge to a handwritten lexer and
  limits of states. `spec/lrama/` has tests for them.
