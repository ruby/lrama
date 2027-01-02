# Lrama

[![Gem Version](https://badge.fury.io/rb/lrama.svg)](https://badge.fury.io/rb/lrama)
[![build](https://github.com/ruby/lrama/actions/workflows/test.yaml/badge.svg)](https://github.com/ruby/lrama/actions/workflows/test.yaml)
[![RubyDoc](https://img.shields.io/badge/%F0%9F%93%9ARubyDoc-documentation-informational.svg)](https://www.rubydoc.info/gems/lrama)

Lrama (pronounced in the same way as the noun “llama” in English) is LALR (1) parser generator written by Ruby. The first goal of this project is providing error tolerant parser for CRuby with minimal changes on CRuby parse.y file.

- [Features](#features)
- [Installation](#installation)
- [Usage](#usage)
- [Documentation](#documentation)
- [Versions and Branches](#versions-and-branches)
  - [v0\_8 (`master` branch)](#v0_8-master-branch)
  - [v0\_7 (`lrama_0_7` branch)](#v0_7-lrama_0_7-branch)
  - [v0\_6 (`lrama_0_6` branch)](#v0_6-lrama_0_6-branch)
  - [v0\_5 (`lrama_0_5` branch)](#v0_5-lrama_0_5-branch)
  - [v0\_4 (`lrama_0_4` branch)](#v0_4-lrama_0_4-branch)
- [Supported Ruby version](#supported-ruby-version)
- [Development](#development)
  - [How to generate parser.rb](#how-to-generate-parserrb)
  - [How to Write a Type Signature](#how-to-write-a-type-signature)
  - [Test](#test)
  - [Build Ruby](#build-ruby)
- [Release flow](#release-flow)
- [License](#license)

## Features

* Bison style grammar file is supported with some assumptions
  * b4_locations_if is always true
  * b4_pure_if is always true
  * b4_pull_if is always false
  * b4_lac_if is always false
* Error Tolerance parser
  * Subset of [Repairing Syntax Errors in LR Parsers (Corchuelo et al.)](https://idus.us.es/bitstream/handle/11441/65631/Repairing%20syntax%20errors.pdf) algorithm is supported
* Parameterizing rules
  * The definition of a non-terminal symbol can be parameterized with other (terminal or non-terminal) symbols.
  * Providing a generic definition of parameterized rules as a [standard library](lib/lrama/grammar/stdlib.y).
* Inlining
  * `%inline` expands a rule at each use. Its actions can return a typed semantic value through `$$`.
  * Resolve shift/reduce conflicts without artificially altering the grammar file.
* Syntax Diagrams
  * Easily generate syntax diagrams from the grammar file.
  * These visual diagrams are an useful development tool for grammar development and can also function as automatic self-documentation.

## Installation

```shell
$ gem install lrama
```

From source codes,

```shell
$ cd "$(lrama root)"
$ bundle install
$ bundle exec rake install
$ bundle exec lrama --version
lrama 0.7.0
```

## Usage

```shell
# "y.tab.c" and "y.tab.h" are generated
$ lrama -d sample/parse.y
```

```shell
# "calc", "calc.c", and "calc.h" are generated
$ lrama -d sample/calc.y -o calc.c && gcc -Wall calc.c -o calc && ./calc
Enter the formula:
1
=> 1
1+2*3
=> 7
(1+2)*3
=> 9
```

### Print the expanded grammar

`lrama --only-preprocess` expands parameterized rules, `%inline`, and standard
library rules and writes a grammar to stdout. It exits before building parser
states. Feed the default `full` output back to Lrama to generate a parser or
compare automata with `lrama diff`. Bison 3.8 can read output that uses its
grammar syntax and action references. Expanding inline or shared midrule
actions can emit Lrama-specific references and code for Lrama's C skeleton.

Use `--only-preprocess=bare` to inspect the rule structure with actions omitted.
Removing midrule actions can change the automaton and its conflicts. Use
`full` mode when comparing the expanded automaton with the original.

```sh
lrama --only-preprocess sample/parse.y > expanded.y
lrama diff --exit-code sample/parse.y expanded.y
lrama --only-preprocess=bare sample/calc.y
```

With `-W`, Lrama reports a midrule action whose relative rule order changes.
Such a change can affect reduce/reduce conflict resolution.

### Diagnose syntax errors with stack patterns

Generate a parser with an experimental stack-pattern specification. The
calculator reports `use a single '/' for integer division` when a user types
two slashes.

```sh
lrama --error-messages=sample/calc.errors -o calc.c sample/calc.y
cc calc.c -o calc
printf '9//2\n' | ./calc
```

Use `lrama list-errors --sentences` to find inputs with no matching
total clause. See [Syntax diagnostics](doc/syntax_diagnostic.md)
for the rule syntax and examples.

### Compare parser automata

`lrama diff OLD NEW` compares grammar attributes and parser automata.
It matches states across changes in state and rule numbering and shows which
matched states have different parser table rows.
Each input can also be a JSON snapshot saved by `--graph-snapshot[=FILE]`.

```sh
lrama diff old.y new.y
lrama diff --format=json old.y new.y
lrama diff --format=dot --context=1 old.y new.y | dot -Tsvg -o diff.svg
lrama diff --old-lr-type=lalr --new-lr-type=ielr parse.y parse.y
lrama --graph-snapshot=base.json -o /dev/null parse.y
lrama diff --exit-code base.json parse.y
```

With `--exit-code`, the command returns 0 for no differences, 1 for changes
and 2 for an error. Changes to rule actions count by default. Use
`--no-actions` to ignore action bodies. Run `lrama diff --help` for all options.
To generate a parser from a grammar named `diff`, use `lrama ./diff`.

Use `--impact` to see which parser decisions changed outside the rules you
edited. For example, adding an alternative can change the reduction selected
for a token in another rule. The report separates these changes from lookahead
changes that leave the parser table unchanged.

```sh
lrama diff --impact old.y new.y
lrama diff -f html -o impact.html old.y new.y
lrama diff --scope --allow=extension old.y new.y
```

The last command checks that every changed table row falls within the edited
nonterminals and that the new parser preserves how the old parser handled
accepted token sequences. Either check can fail independently. See
[Grammar impact](doc/manual/manual.md#grammar-impact) for the verdicts and limits.

### Interpret token sequences

`lrama interpret GRAMMAR [SENTENCE_FILE]` checks token sequences against the
grammar's parser tables. It reads standard input when `SENTENCE_FILE` is omitted.

```sh
printf "NUM '+' NUM '*' NUM LF\nNUM '+' '+' LF\n" |
  lrama interpret --show-cst sample/calc.y
```

Write one sentence per line, with tokens separated by whitespace. Use terminal
names, character literals such as `'+'`, or quoted aliases such as
`"end of file"`. Start a line with `list:` to name the grammar's start symbol.
Use `%empty` for an empty sentence. Blank lines and lines starting with `#`
are ignored. The interpreter supplies `YYEOF` at the end of each sentence.
An explicit `YYEOF` must be the last token.

`ACCEPT` means the parser reached its final state. `REJECT` shows the unexpected
token, its position, the state stack, and the tokens expected in that state.
The interpreter executes no semantic actions and stops at the first error.

Use `--show-cst` to show the concrete syntax tree and `--show-midrule` to keep
midrule action nodes in it. `--format=json` writes one JSON object per sentence
and `--trace` writes shifts and reductions to standard error. Use
`-Dlr.type=ielr` to interpret the IELR tables. The interpreter keeps unit
reductions in the tree and trace even when `lr.eliminate-unit-rules` is enabled
for the generated C parser.

With `--no-eof`, a sentence that runs out of tokens before it can be
accepted reports `INCOMPLETE`. A sentence that would be accepted at EOF
still reports `ACCEPT`. An explicit `YYEOF` is treated as end of input.

Use `--assert` to check a file of expected outcomes. Prefix each sentence
with `+` for acceptance, `-` for rejection, or `~` for incomplete input
with `--no-eof`. Separate the marker from the tokens with whitespace.

```sh
lrama interpret --assert sample/calc.y sample/calc.sentences
```

The command returns 0 for a completed run, 1 for assertion mismatches, and 2
for invalid input. In JSON mode, assertion diagnostics and the summary go to
standard error.
To generate a parser from a grammar named `interpret`, use `lrama ./interpret`.

From Ruby, use the same interpreter for multiple sentences.

```ruby
interpreter = Lrama::Interpreter.load("sample/calc.y", define: { "lr.type" => "ielr" })
result = interpreter.parse(%w[NUM '+' NUM LF])
result.outcome # => :accept
result.cst
```

### Generate random sentences

`lrama random-sentence GRAMMAR` prints token sequences that the parser accepts.
Pass them to `lrama interpret` to inspect them.

```sh
lrama random-sentence --count=5 --length=15 --seed=1 sample/calc.y |
  lrama interpret --show-cst sample/calc.y
```

`--length` sets a target maximum of 10 tokens by default. If the shortest
sentence is longer, the generator uses that sentence. Sampling is nonuniform.
The command prints the seed and generation counts on standard error. Pass the
same `--seed` to reproduce the output.

The parser can reject a sentence derived from the grammar when precedence or
`%nonassoc` resolves a conflict. By default, the generator retries and reports
rejections by state and lookahead. `--keep-rejected` prints rejected sentences
with a `# rejected` comment and counts them toward `--count`. `--no-validate`
skips the parser check, as does `--start=SYMBOL` for a different nonterminal.

`--concrete` uses token spellings from a JSON object supplied with `--token-map`,
such as `{"NUM": ["1", "42"], "LF": "\n"}`. For tokens missing from the map,
it uses string aliases or character literals.

The command returns 0 when it prints `--count` sentences, 1 when
`--max-attempts` runs out first, and 2 for invalid input.

From Ruby, generate sentences with `Lrama::RandomSentence::Generator`.

```ruby
grammar = Lrama::Pipeline.new.build_grammar(File.read("sample/calc.y"), "sample/calc.y")
generator = Lrama::RandomSentence::Generator.new(grammar, random: Random.new(1))
generator.generate(grammar.find_symbol_by_s_value!("expr"), length: 20).map(&:name)
```

## Documentation

https://ruby.github.io/lrama/ provides a comprehensive guide to Lrama's features and usage.

## Versions and Branches

### v0_8 (`master` branch)

This branch is for Ruby 4.1. `lrama_0_8` branch is created from this branch, once Ruby 4.1 is released.

### v0_7 (`lrama_0_7` branch)

This branch is for Ruby 4.0.

### v0_6 (`lrama_0_6` branch)

This branch is for Ruby 3.4.

### v0_5 (`lrama_0_5` branch)

This branch is for Ruby 3.3.

### v0_4 (`lrama_0_4` branch)

This branch generates "parse.c" compatible with Bison 3.8.2 for ruby 3.0, 3.1, 3.2. The first version migrated to ruby is ["0.4.0"](https://github.com/ruby/ruby/pull/7798) therefore keep this branch for Bison compatible branch.

## Supported Ruby version

See [Supported Ruby version](/doc/Index.md#supported-ruby-version) in doc.

## Development

### How to generate parser.rb

```shell
$ bundle exec rake build:parser
```

`parser.rb` is generated from `parser.y` by Racc.
Run the rake command when you update `parser.y` then commit changes of both files.

### How to Write a Type Signature

We use [Steep](https://github.com/soutaro/steep) for type checking and [rbs-inline](https://github.com/soutaro/rbs-inline) for type declarations.

Currently, type signatures are declared in the [sig/lrama](https://github.com/ruby/lrama/blob/master/sig/lrama) directory. However, these files will be replaced with `rbs-inline`. This means type signatures should be written directly in the source code.

For guidance on writing type signatures, refer to the [Syntax Guide](https://github.com/soutaro/rbs-inline/wiki/Syntax-guide) in the rbs-inline documentation.

### Test

Running tests:

```shell
$ bundle install
$ bundle exec rspec
# or
$ bundle exec rake spec
```

Running type check:

```shell
$ bundle install
$ bundle exec rbs collection install
$ bundle exec steep check
# or
$ bundle exec rake steep
```

Running both of them:

```shell
$ bundle install
$ bundle exec rake
```

### Build Ruby

1. Install Lrama
2. Run `make main`

## Release flow

1. Update `Lrama::VERSION` and NEWS.md
2. Release as a gem by `rake release`
3. Update Lrama in ruby/ruby by `cp -r LEGAL.md NEWS.md MIT exe lib template ruby/tool/lrama`
4. Create new release on [GitHub](https://github.com/ruby/lrama/releases)

## License

See [LEGAL.md](./LEGAL.md) file.
