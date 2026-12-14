# Static lookahead proofs

For a fixed lookahead token and a finite, resolved LR table, can a parser
decide whether it can shift the token without executing reductions at run time?
[`Static.eliminate`](Elimination.lean) constructs one finite automaton that
answers this question for stacks of **any depth**, including grammars with
empty productions. The state set must contain every GOTO target.

The automaton returns `some true` for a shift, `some false` for a syntax
error, and `none` when no finite sequence of reductions reaches either result.
A shift says nothing about the rest of the input.

## Run the checks

With [elan](https://github.com/leanprover/elan) or Lean 4.19.0 on your PATH,
run this command from the repository root.

```sh
spec/lean/pslr/check.sh
```

The script builds the modules in a temporary directory and checks the axiom
dependencies of the 31 results in [Audit.lean](Audit.lean). It allows only
`propext`, `Classical.choice` and `Quot.sound`. The proofs use the Lean
standard library. Building Lrama and running RSpec do not require Lean.

## How the proofs relate to Lrama

| Lean modules | What they establish |
| --- | --- |
| `CoreLac`, `Model`, `CoreBridge` | A reduction sequence and its decomposition into individual stack operations agree. |
| `Exact`, `Exist` | The finite construction terminates. Reading the original stack through the resulting table gives the same answers as the reduction sequence. |
| `Product`, `Elimination` | Updating a cached context ID as the stack grows agrees with reading the stack at query time. |
| `Weighted`, `Profile` | The peak stack usage and available space determine whether a finite run fits the depth limit. See `Static.bounded_elimination`. |
| `DeepTable`, `Examples` | For every `n`, the lookahead `t` after `p zⁿ x` fails and after `q zⁿ x` succeeds. The examples also cover empty rules and reduction cycles. |

[`StaticLookahead`](../../../lib/lrama/static_lookahead.rb) solves the same
equations by depth-first search and builds only reachable contexts.
[`StaticLookaheadC`](../../../lib/lrama/static_lookahead_c.rb) emits either
cached context transitions or a table for scanning the existing stack.
Both implementations use the token already selected by the lexer.

Lean verifies the mathematical construction. The Ruby solver, classification
of cycles, encoding of the C tables, allocation failures, lexer and error
recovery remain outside the proof. The [table specs](../../lrama/static_lookahead_spec.rb)
and [generated parser specs](../../lrama/lac_runtime_spec.rb) exercise these
implementations, including the grammar used for `DeepTable`.
