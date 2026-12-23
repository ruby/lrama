# IELR verification

These tools tell whether a change of the IELR code changes the generated parsers, and
whether the parsers are correct. They are for developing Lrama and are not in the gem.

Correct means the same as canonical LR(1). `lib/reference.rb` builds canonical LR(1)
from the grammar without any code of Lrama. `lib/product_check.rb` follows it together
with the tables in the generated C source through all states which can be reached. When
that finds no violation, both parsers accept the same sentences with the same shifts
and reductions and report an error at the same token, for all inputs.

## Commands

```sh
# Compare two revisions. TARGET defaults to HEAD.
ruby spec/ielr/differential.rb master
ruby spec/ielr/differential.rb BASE TARGET --count=1000 --report-md=ielr.md

# Compare the working tree. Untracked files are not included until `git add`.
ruby spec/ielr/differential.rb master WORKTREE

# Check one version, which defaults to the working tree
ruby spec/ielr/verify.rb
ruby spec/ielr/verify.rb --bison GRAMMAR.y

# Make a grammar smaller while the problem remains
ruby spec/ielr/shrink.rb GRAMMAR.y --until=violated
ruby spec/ielr/shrink.rb GRAMMAR.y --until=changed --base=master
```

`--help` lists the options. The tools need Ruby, Git and `tar`, and export revisions
to a temporary directory without changing the working tree or the index. Bison 3.8 is
optional.

Without grammars both commands use the fixtures in `spec/fixtures/ielr`, the corpus in
`spec/fixtures/ielr/corpus`, `integration/ielr.y` and random grammars for 250 seeds. The
type in the grammar is replaced by `--type`. Parameterizing rules and `%inline` are
expanded with `lrama --only-preprocess` first.

## Verdicts of differential.rb

The first condition which holds decides.

| Verdict | Condition |
| --- | --- |
| `MATCHED_FAILURE` | Both versions fail in the same way. |
| `STILL_BROKEN` | Both parsers are wrong, or they differ and have tables which can not be read. |
| `REGRESSION` | Only the target is wrong or fails, or a timeout or signal makes the result unknown. |
| `FIXED` | Only the base is wrong or fails, and the target is proved to be correct. |
| `IDENTICAL` | The C source, `parser.output`, stderr and the exit status are the same. |
| `TEXT_ONLY` | The automaton is the same including its numbers, or neither version writes a parser, but some text differs. |
| `RENUMBERED` | The automaton is the same up to the numbers of states. |
| `CHANGED_PROVED` | The automaton differs and the target is proved to be correct. |
| `CHANGED_UNPROVED` | The automaton differs or only the base is wrong or fails, and the target could not be checked. |

Exit codes are:

- `0`: all verdicts are `IDENTICAL`, `MATCHED_FAILURE` or in `--allow`.
- `1`: there is another verdict.
- `2`: invalid arguments or a setup error.

`--allow` accepts `TEXT_ONLY`, `RENUMBERED`, `CHANGED_PROVED` and `FIXED`. The artifacts
of all grammars are kept in the directory which the command prints.

`verify.rb` calls a parser `proved`, `violated`, `unproved` or `failed`, and exits with
`1` when one is violated or failed. It is unproved when canonical LR(1) has more states
than `--limit`, when reductions may not end (a cycle or hidden left recursion), or when
`lr.eliminate-unit-rules` is enabled.

`--counterexamples` uses `--report=all` and compares only text, without verdicts. The
messages about time limits in it vary between runs, so that identical revisions can
differ.

## When a grammar does not pass

| Verdict | First step |
| --- | --- |
| `REGRESSION` | Look at how both versions parse the witness in the Markdown report. |
| `STILL_BROKEN` | The defect is older than the change. Report it separately. |
| `CHANGED_PROVED` | Compare the numbers of states. Fewer states mean that a needless split is gone. |
| `CHANGED_UNPROVED` | Shrink the grammar or raise `--limit` until it can be proved. |
| `RENUMBERED` | Check whether the order of states or the handling of unreachable states should change. |
| `TEXT_ONLY` | Run `diff` on the artifacts. |

1. Shrink the grammar with `shrink.rb`.
2. See why IELR splits:

   ```sh
   ruby exe/lrama -Dlr.type=ielr --report=ielr --report-file=g.output -o /dev/null G.y
   ruby exe/lrama diff --old-lr-type=lalr --new-lr-type=ielr G.y G.y
   ruby exe/lrama interpret --trace -Dlr.type=ielr G.y
   ```

3. Suspect the reference, too. Run `verify.rb --bison`. When both Bison and Lrama are
   violated, the reference may be wrong. Do not rely on Bison for grammars with useless
   rules. A different number of states in Bison is no defect, because both can be correct.
4. Add the shrunk grammar to `spec/fixtures/ielr`, and report the witness with the
   expected and the actual result.

A violation without a witness may never happen for a real sentence. It still shows that
splitting changed, so compare it with the base.

## Corpus

Each grammar in `spec/fixtures/ielr/corpus` shows one phenomenon. LALR is wrong for it and
IELR is proved, except for the controls (`c00`) and the grammars for settings (`c15`).
To add one:

1. Write the purpose as a comment on the first line. Do not write `%define lr.type` or
   `%expect`, and use only ASCII.
2. Check that `verify.rb --type=lalr G.y` is violated with a witness and that
   `verify.rb G.y` is proved.
3. Run `ruby spec/ielr/verify.rb --update-corpus` and review the change of `corpus.yml`.

`corpus_spec.rb` fails when a number of states changes. Update `corpus.yml` in the same
way when the change is intended. `large_grammar.rb` writes a grammar with 5,103 IELR states.

## Random grammars

One seed gives two grammars. `random-N` comes from `lib/random_grammar.rb`. What
follows a nonterminal often depends on the first token there, and rules can be
recursive, so many of these grammars need splits.

`seed-N` comes from `grammar.rb`, which uses a separate `Random.new(seed)` for every grammar. It generates
five terminals and seven nonterminals, terminal productions to ensure
productivity, empty productions, and randomized `%left`, `%right`, `%nonassoc`,
`%precedence`, and `%prec`. Nonterminals only reference later nonterminals, keeping
derivations finite. Recursive grammars need additional fixtures or `--grammar`.

The saved fixtures use this generator's seed sequence:

| Seed | Behavior at `ee571518` |
| --- | --- |
| 22 | `Context#compute_yydefact` raises on a nil reduce lookahead. |
| 108 | IELR splits 20 LALR states into 21 states. |
| 155 | IELR splits 12 LALR states into 13 states. |

These are new reproductions, not the historical seeds 29, 79, and 213 from earlier
experiments: that generator and its output files are unavailable. Seed 22 has a
pending regression example so a future fix makes it fail as unexpectedly passing.

## Tests

```sh
bundle exec rspec spec/ielr
```

`internal_spec.rb` compares redundant computations inside of IELR and uses private names of
`Lrama::States`. Rewrite it when they change.

`mutation.rb` changes the IELR code at one place at a time and shows which check detects it.
Run it after a large change of the checks or of the IELR code. It takes about 25 minutes.

```sh
bundle exec ruby spec/ielr/mutation.rb > result.tsv
bundle exec ruby spec/ielr/mutation.rb lib/lrama/states/splitter/lanes.rb
```

It fails when no check detects a change. Then add a grammar or a check which does. When the
change can not alter a result, add it to `equivalent_mutations.yml` with the reason. These
reasons expire when the file changes, because they may rely on what the old code did. All
changes in that list are tried, too, and it fails when one of them is detected.

A pull request which touches IELR is compared with its base branch for 1000 seeds. Every
week `master` is verified with 20000 new seeds.

## What these tools do not show

- Error recovery with `error`. `CHANGED_PROVED` only covers the parse up to the first error.
- Parsers with `lr.eliminate-unit-rules`. They are only compared with the base.
- Whether the number of states is minimal.
- The speed of Lrama and of the generated parser.
- Semantic actions, GLR, push parsers and LAC.
