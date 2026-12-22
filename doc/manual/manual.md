# Lrama Reference Manual

## Foreword

Lrama is an LALR(1) parser generator written in Ruby. It reads a grammar file in the Yacc/Bison format, builds LR parser tables, and writes a parser in C.

Lrama exists for CRuby. CRuby's `parse.y` used to require a system Bison, and the generated parser depended on which Bison version a developer had installed. Lrama replaces that dependency with a tool that ships with Ruby, runs under the Ruby that builds Ruby, and can add the features the Ruby parser needs.

This manual assumes that the reader knows what a context-free grammar is and has some experience with Yacc or Bison. It describes Lrama as implemented on the `master` branch: every feature mentioned here is accepted by the current grammar parser or command line. Section [Comparison with Bison](#comparison-with-bison) lists what Lrama does not do.

The features that Lrama adds to the Bison format are:

- parameterized rules and a standard library of them ([Parameterized rules](#parameterized-rules));
- inlining of rules with `%inline` ([Inline rules](#inline-rules));
- an error-tolerant parser mode based on a subset of Corchuelo et al.'s repair algorithm ([Error handling](#error-handling));
- parser hooks such as `%after-shift` ([Parser hooks](#parser-hooks));
- HTML syntax diagrams ([Syntax diagrams](#syntax-diagrams));
- printing the expanded grammar and comparing two parser automata ([Comparing automata](#comparing-automata)).

## Installation

### From RubyGems

```shell
$ gem install lrama
$ lrama --version
```

### From a source checkout

```shell
$ git clone https://github.com/ruby/lrama.git
$ cd lrama
$ bundle install
$ bundle exec ruby exe/lrama --version
```

Run `bundle exec rake install` to install the gem built from the checkout.

### Supported Ruby versions

When Ruby is built from source, Lrama runs under BASERUBY with `--disable=gems`. Lrama therefore supports the BASERUBY version of each Ruby branch that uses it, and depends on default gems only. Optional features such as syntax diagrams and profiling load extra gems only when they are requested.

### Branches

| Branch | Lrama version | Used by |
| --- | --- | --- |
| `master` | 0.8 | Ruby 4.1 (development) |
| `lrama_0_7` | 0.7 | Ruby 4.0 |
| `lrama_0_6` | 0.6 | Ruby 3.4 |
| `lrama_0_5` | 0.5 | Ruby 3.3 |
| `lrama_0_4` | 0.4 | Ruby 3.0, 3.1, 3.2 (generates a `parse.c` compatible with Bison 3.8.2) |

## Getting started

The repository contains a small calculator, `sample/calc.y`. Generate the parser, compile it, and run it:

```shell
$ lrama -d sample/calc.y -o calc.c
$ gcc -Wall calc.c -o calc
$ ./calc
Enter the formula:
1+2*3
=> 7
(1+2)*3
=> 9
```

`-d` writes `calc.h` next to `calc.c`. The grammar is:

```bison
%{
#include <stdio.h>
#include <stdlib.h>
#include <ctype.h>

static int add(int a, int b) { return a + b; }
static int subtract(int a, int b) { return a - b; }
static int multiply(int a, int b) { return a * b; }
static int divide(int a, int b) { return a / b; }
%}

%code provides {
static int yylex(YYSTYPE *val, YYLTYPE *loc);
static int yyerror(YYLTYPE *loc, const char *str);
}

%union {
    int val;
    int (*fn)(int, int);
}
%token LF
%token <val> NUM
%type <val> expr
%left '+' '-'
%left '*' '/'

%locations

%rule %inline op <fn>: '+' { $$ = add; }
                     | '-' { $$ = subtract; }
                     | '*' { $$ = multiply; }
                     | '/' { $$ = divide; }
                     ;

%%

list : /* empty */
     | list LF
     | list expr LF { printf("=> %d\n", $2); }
     ;
expr : NUM
     | expr op expr { $$ = $2($1, $3); }
     | '(' expr ')'  { $$ = $2; }
     ;

%%

/* yylex, yyerror and main follow */
```

The rule `op` is declared `%inline`. Lrama replaces each use of `op` by its four alternatives before it builds the automaton, so `expr op expr` behaves like four rules `expr '+' expr`, `expr '-' expr`, and so on. The precedence declarations `%left '+' '-'` and `%left '*' '/'` then resolve the conflicts between these rules. Without `%inline`, the operator would be reduced to `op` before the parser sees the right operand, and precedence could not distinguish `+` from `*`.

Other samples in `sample/` are `parse.y` (the minimal file layout), `json.y` (standard-library list rules) and `sql.y` (a larger grammar).

## Usage

### Synopsis

```text
lrama [options] FILE
lrama [options] - FILE
lrama diff [options] OLD NEW
```

The first form reads the grammar from `FILE`. The second form reads the grammar from standard input; `FILE` is still required, and Lrama uses it in diagnostics and to derive default output paths. The third form compares two parser automata; see [Comparing automata](#comparing-automata). To process a grammar file named `diff`, write `lrama ./diff`.

From a source checkout, replace `lrama` with `bundle exec ruby exe/lrama`.

### Options

| Option | Meaning |
| --- | --- |
| `-o FILE`, `--output=FILE` | Write the parser to `FILE`. The default is `y.tab.c`. |
| `-d` | Also write a header file. Its path is the output file with the extension replaced by `.h` when `-o` is given, and the grammar file with its extension replaced by `.h` otherwise. |
| `-H[FILE]`, `--header[=FILE]` | Also write a header file, at `FILE` if given. Without `FILE`, the path is derived as for `-d`. |
| `-S FILE`, `--skeleton=FILE` | Use `FILE` as the parser skeleton instead of `bison/yacc.c`. See [Skeletons](#skeletons). |
| `--locations` | Enable location tracking, as `%locations` does. |
| `-D NAME[=VALUE]`, `--define=NAME[=VALUE]` | Set a `%define` variable, as `%define NAME VALUE` in the grammar does. |
| `-t`, `--debug` | Print the debugging output of Lrama's own grammar-file parser. Same as `-Dparse.trace`. This does not affect the generated parser. |
| `-e` | Generate the error-tolerant parser. See [Error-tolerant parsing](#error-tolerant-parsing). |
| `--no-inline` | Ignore every `%inline` keyword: inline rules become ordinary rules. |
| `-v`, `--verbose` | Same as `--report=states`. |
| `-r REPORTS`, `--report=REPORTS` | Write a report on the automaton. `REPORTS` is a comma-separated list of the words in [Reports](#reports). |
| `--report-file=FILE` | Write the report to `FILE`. When a report is requested without this option, the report goes to the grammar file with its extension replaced by `.output`. |
| `--graph-snapshot[=FILE]` | Also write the automaton as a JSON snapshot. The default path is the grammar file with its extension replaced by `.graph.json`. See [Comparing automata](#comparing-automata). |
| `--only-preprocess[=MODE]` | Print the expanded grammar to standard output and exit. `MODE` is `full` (the default) or `bare`. See [Printing the expanded grammar](#printing-the-expanded-grammar). |
| `--diagram[=FILE]` | Also write an HTML syntax diagram, to `diagram.html` by default. See [Syntax diagrams](#syntax-diagrams). |
| `--trace=TRACES` | Print traces of the generation process to standard error. `TRACES` is a comma-separated list of the words in [Traces](#traces). |
| `--profile=PROFILES` | Profile the generation process. `PROFILES` is a comma-separated list of the words in [Profiling](#profiling). |
| `-W`, `--warnings` | Report warnings. See [Warnings](#warnings). |
| `-V`, `--version` | Print the version and exit. |
| `-h`, `--help` | Print the option summary and exit. |

### Output files

| Output | Default path |
| --- | --- |
| Parser | `y.tab.c` |
| Header (`-d`, `-H`) | output file, or grammar file, with extension `.h` |
| Report (`-v`, `--report`) | grammar file with extension `.output` |
| Graph snapshot | grammar file with extension `.graph.json` |
| Syntax diagram | `diagram.html` |

### Exit status and errors

Lrama exits with a non-zero status and prints a message when the command line or the grammar is invalid. Command-line errors include:

| Message | Cause |
| --- | --- |
| `File should be specified` | No grammar file was given. |
| `File name for STDIN should be specified` | `-` was given without a file name after it. |
| `Invalid report option "..."` | A word in `--report` is not a report keyword. |
| `Invalid trace option "..."` | A word in `--trace` is not a supported trace keyword. |
| `Invalid profile option "..."` | A word in `--profile` is not a profile keyword. |

## Lexical conventions

Spaces, tabs and newlines separate tokens and are otherwise ignored. Comments are written `/* ... */` (not nested) or `// ...` up to the end of the line.

| Token | Syntax | Example |
| --- | --- | --- |
| Identifier | a letter, `_` or `.`, followed by letters, digits, `_`, `.` or `-` | `expr`, `tLPAREN`, `.hidden`, `my-rule` |
| Character literal | one character in single quotes, or a C escape | `'+'`, `'\n'`, `'\x41'` |
| String literal | text in double quotes, with C escapes | `"end of input"` |
| Integer | decimal digits | `256` |
| Tag | an identifier in angle brackets, optionally followed by `.member` or `->member` | `<val>`, `<node->loc>` |
| Directive | `%` followed by a keyword | `%token`, `%rule` |
| Code | C code in braces | `{ $$ = $1 + $3; }` |

Character literals may use the escapes `\' \" \? \\ \a \b \f \n \r \t \v`, octal `\ooo`, hexadecimal `\xHH`, and `\uHHHH` or `\UHHHHHHHH`. Only ASCII characters are allowed as character-literal tokens. String literals are used as aliases of tokens, as in `%token END 0 "end of input"`.

Inside code, Lrama tracks braces, string literals, character literals and comments to find the end of the block, and replaces `$` and `@` references (see [Semantic actions](#semantic-actions)). The rest is copied unchanged.

A name followed by `:` starts a new rule, so Lrama finds the end of the previous rule even when its `;` is missing.

## Grammar files

A grammar file has three parts separated by `%%`:

```bison
declarations
%%
rules
%%
epilogue
```

The declarations and the rules are required; the second `%%` and the epilogue are optional. The epilogue is copied verbatim to the end of the generated parser.

### Prologue

Declarations may contain prologue blocks:

```bison
%{
#include <stdio.h>
%}
```

Lrama copies prologue blocks into the generated parser in declaration order. Blocks before the first `%union` appear before the token and value type declarations. Blocks after it can use types such as `YYSTYPE`. Use prologue blocks for `#include` directives, macros, and declarations that actions need.

### Declarations

| Directive | Syntax | Meaning |
| --- | --- | --- |
| `%token` | `%token [<tag>] NAME [NUMBER] ["alias"] ...` | Declares terminals. Several `<tag>` groups may appear in one declaration. |
| `%type` | `%type <tag> symbol ...` | Gives semantic value tags to symbols. |
| `%nterm` | `%nterm <tag> symbol ...` | Gives semantic value tags to nonterminals. It is an error to name a terminal. |
| `%left`, `%right`, `%nonassoc` | `%left [<tag>] symbol ...` | Declares precedence and associativity. See [Precedence](#precedence). |
| `%precedence` | `%precedence [<tag>] symbol ...` | Declares precedence without associativity. |
| `%start` | `%start symbol` | Selects the start symbol. The default is the left-hand side of the first rule. Lrama rejects more than one `%start`. |
| `%union` | `%union { ... }` | Each block adds members to `YYSTYPE`. See [Semantic values](#semantic-values). |
| `%expect` | `%expect N` | Declares the expected number of shift/reduce conflicts. See [Conflicts](#conflicts). |
| `%define` | `%define name [value]`, `%define name { value }` | Sets a variable. Examples include `lr.type` (see [IELR(1)](#ielr1)) and `api.token.raw`. |
| `%locations` | `%locations` | Enables location tracking. |
| `%lex-param` | `%lex-param { type name }` | Adds a parameter to `yylex`. |
| `%parse-param` | `%parse-param { type name }` | Adds a parameter to `yyparse` and `yyerror`. |
| `%param` | `%param { type name }` | Accepted, but has no effect on the generated parser. Use `%lex-param` and `%parse-param`. |
| `%code` | `%code ID { ... }` | The default skeleton places `top` before the first prologue, `requires` before the token declarations, and `provides` after the parser declaration. Other qualifiers are an error. |
| `%initial-action` | `%initial-action { ... }` | Code run at the start of `yyparse`, before the first token is read. |
| `%destructor` | `%destructor { ... } symbol-or-tag ...` | Code run when the parser discards a semantic value. |
| `%printer` | `%printer { ... } symbol-or-tag ...` | Code that prints a semantic value in debug traces. |
| `%error-token` | `%error-token { ... } symbol-or-tag ...` | Semantic value of a token inserted by error recovery. See [Error-tolerant parsing](#error-tolerant-parsing). |
| `%after-shift` and others | `%after-shift function` | Parser hooks. See [Parser hooks](#parser-hooks). |
| `%rule` | `%rule [%inline] name(params) [<tag>]: ... ;` | Defines a parameterized or inline rule. See [Parameterized rules](#parameterized-rules). |
| `%no-stdlib` | `%no-stdlib` | Does not load the standard library. See [Standard library](#standard-library). |
| `%require` | `%require "VERSION"` | Accepted and ignored. `-W` reports that it has no effect. |

In `%destructor`, `%printer` and `%error-token`, a `<tag>` applies the code to every symbol with that tag.

`%define api.prefix {zz}` replaces the default `yy` prefix in the generated parser's public interface.
Call `zzparse` and provide `zzlex` and `zzerror`. The header declares `ZZSTYPE`, `ZZLTYPE` and the built-in token constants such as `ZZEOF`.
Use a C identifier for the prefix. Tokens you declare keep their names.

`%define api.token.raw` makes the lexer token numbers match the parser's internal symbol numbers and omits the token translation table.
Return the generated token constants from the lexer. Lrama ignores explicit nonzero token numbers in this mode and keeps token number `0` for end of input.
Use named tokens or string aliases in place of character literals such as `'+'`.
The default is `false`. A bare directive or a value of `true` enables the mode.

### Rules

A rule gives the alternatives of a nonterminal, separated by `|` and terminated by `;`:

```bison
stmts:
    %empty
  | stmts stmt
  ;
```

`%empty` marks an empty alternative explicitly. It is an error to write `%empty` in a non-empty alternative. An alternative with no symbols at all is also empty; `-W` warns about it (see [Warnings](#warnings)).

An alternative may end with a semantic action and a `%prec` annotation. Actions may also appear in the middle of an alternative; see [Midrule actions](#midrule-actions).

### Semantic actions

An action is a block of C code in braces. It runs when the parser reduces the alternative, and it may refer to the values and locations of the symbols in the alternative:

| Form | Meaning |
| --- | --- |
| `$$` | Semantic value of the left-hand side. |
| `$1`, `$2`, ... | Semantic value of the n-th symbol of the alternative. |
| `$name` | Semantic value of the symbol named `name`. |
| `$[name]` | Same, for names that contain `.` or `-`. |
| `$<tag>$`, `$<tag>1` | Same as `$$` and `$1`, with an explicit `%union` member. |
| `@$`, `@1`, `@name`, `@[name]` | Locations of the same symbols. |
| `$:1`, `$:name` | Index of the symbol on the parser stack (Lrama extension). |

`$name` refers to a symbol by its own name or by a name written in brackets after it. The left-hand side takes a bracketed name in the same way:

```bison
expr[result]:
    expr[left] '+' expr[right] { $result = $left + $right; }
  ;
```

A reference to a symbol that occurs twice in an alternative, such as `$expr` above without the bracketed names, is an error (``Referring symbol `expr` is duplicated``). `-W` warns about an action that mixes positional and named references.

Using `@` references enables location tracking, as `%locations` does.

### Midrule actions

An action that is not at the end of an alternative is a midrule action. Lrama turns it into a new empty nonterminal whose reduction runs the action, and inserts that nonterminal in its place:

```bison
block:
    '{' { push_scope(); } stmts '}' { pop_scope(); }
  ;
```

The midrule action counts as a symbol: in the example, `$3` is `stmts`. A midrule action can produce a value with `$$`. Give it a name and a type by writing them after the action, as in `{ $$ = scope(); }[sc]<node>`; later actions then refer to it as `$sc`.

## Parameterized rules

A parameterized rule takes symbols as arguments:

```bison
%rule pair(X, Y): X ',' Y { $$ = make_pair($1, $3); } ;

entry: pair(key, value) ;
```

Each use with distinct arguments creates one ordinary nonterminal, here `pair_key_value`, with the parameters replaced by the arguments. Arguments can themselves be uses of parameterized rules, as in `pair(key, list(value))`.

A parameterized rule is declared with `%rule` in the declarations section. Its result can be typed with a tag after the parameter list:

```bison
%rule list_of(X) <node>: X { $$ = node_new($1); }
                       | list_of(X) X { $$ = node_append($1, $2); }
                       ;
```

### Suffix operators

Three suffixes instantiate rules from the standard library:

| Form | Same as |
| --- | --- |
| `X?` | `option(X)` |
| `X*` | `list(X)` |
| `X+` | `nonempty_list(X)` |

A suffixed symbol and a parameterized-rule use may be followed by a name and a tag, in that order. The tag becomes the type of the generated nonterminal:

```bison
%rule body(X) <num>: stmts X?[value]<num> { $$ = $value; } ;
```

### Inline rules

`%rule %inline` defines a rule that is expanded at each use instead of becoming a nonterminal. The rule may have parameters or not:

```bison
%rule %inline op <fn>: '+' { $$ = add; }
                     | '-' { $$ = subtract; }
                     ;

expr: expr op expr { $$ = $2($1, $3); } ;
```

The use `expr op expr` becomes two alternatives, `expr '+' expr` and `expr '-' expr`. The action of each inline alternative is combined with the action of the use: the inline action runs first, once, and `$2` in the outer action receives the value it assigned to `$$`. When the inline rule has a tag, as `<fn>` above, that value has that type. Locations and precedence of the inlined symbols are preserved.

An inline action is C code, not a text fragment: an action such as `{ + }` is not pasted into the outer action. Return a value, such as the function pointer above, instead.

The start symbol cannot be inline, and an inline rule cannot use itself, directly or indirectly. When an inline rule must provide a value or location to a midrule action, Lrama adds a reduction for it, which can add conflicts; `-W` reports these cases.

Inlining changes the automaton. It is useful when a helper nonterminal would force an early reduction and hide information the parser needs; in the example, precedence needs to see the operator. To see what inlining changed, compare with the output of `--no-inline`, which turns every inline rule into an ordinary rule.

### Standard library

Unless the grammar declares `%no-stdlib`, Lrama loads these rules from `lib/lrama/grammar/stdlib.y`:

| Rule | Recognizes | Value |
| --- | --- | --- |
| `option(X)` | nothing, or `X` | none |
| `ioption(X)` | same as `option(X)`, inlined | none |
| `preceded(opening, X)` | `opening X` | value of `X` |
| `terminated(X, closing)` | `X closing` | value of `X` |
| `delimited(opening, X, closing)` | `opening X closing` | value of `X` |
| `list(X)` | zero or more `X` | none |
| `nonempty_list(X)` | one or more `X` | none |
| `separated_nonempty_list(separator, X)` | `X`, then zero or more `separator X` | none |
| `separated_list(separator, X)` | nothing, or `separated_nonempty_list(separator, X)` | none |

The rules marked "none" have no action, so their values are whatever the C code leaves in `$$`; write your own rule when you need a value. With `%no-stdlib`, the suffixes `?`, `*` and `+` still refer to `option`, `list` and `nonempty_list`, which the grammar must then define. `-W` warns when a grammar redefines a standard-library rule.

### Printing the expanded grammar

`--only-preprocess` prints the grammar after expanding parameterized rules, inline rules, and the standard library, and exits without building the automaton:

```shell
$ lrama --only-preprocess sample/parse.y > expanded.y
$ lrama --only-preprocess=bare sample/calc.y
```

The output begins with a comment that names the source grammar and lists the generated nonterminals, if any, with the uses they came from.

| Mode | Output |
| --- | --- |
| `full` | A complete grammar that Lrama can read again: prologue, declarations, expanded rules with their actions, and epilogue. Inline actions are rewritten into plain C. Values given with `-D` are written as `%define` lines. Bison 3.8 can read the output unless the expansion needed Lrama-specific code. |
| `bare` | The rule structure only, without actions and C code. Use it to read what the expansion produced. Removing midrule actions can change the automaton, so compare automata with `full` output. |

`--only-preprocess` cannot be combined with options that write other files (`-o`, `-d`, `-H`, `-v`, `--report`, `--report-file`, `--diagram`, `--graph-snapshot`) or with `--trace`. With `-W`, Lrama warns when the expansion changes the relative order of a midrule action, since that can change how reduce/reduce conflicts are resolved.

To check that the expanded grammar has the same automaton as the original:

```shell
$ lrama diff --exit-code sample/parse.y expanded.y
```

## Conflicts

### Precedence

Precedence declarations resolve shift/reduce conflicts. Each `%left`, `%right`, `%nonassoc` or `%precedence` line gives its tokens a precedence level; later lines bind tighter:

```bison
%left '+' '-'
%left '*' '/'
%right '^'
```

A rule has the precedence of the last terminal in its alternative, or of the symbol named by `%prec`:

```bison
expr: '-' expr %prec UMINUS ;
```

An alternative may contain at most one `%prec`.

When the parser could either shift a token or reduce a rule, and both have a precedence, Lrama compares the two and chooses the higher one. On a tie, `%left` reduces, `%right` shifts, and `%nonassoc` makes the token a syntax error. `%precedence` gives a level without an associativity, so a tie between two `%precedence` tokens is still reported as a conflict. Conflicts resolved this way are listed by `--report=solved`.

Reduce/reduce conflicts are always reported. The parser reduces the rule that appears first in the grammar.

### Expected conflicts

`%expect N` declares that the grammar has exactly `N` shift/reduce conflicts and no reduce/reduce conflicts. If the counts differ, Lrama prints

```text
error: shift/reduce conflicts: 2 found, 1 expected
```

and exits with a failure status without writing the parser. Without `%expect`, conflicts are not an error; `-W` reports their counts.

### Investigating conflicts

Generate a report with the states, lookaheads and counterexamples:

```shell
$ lrama --report=states,lookaheads,solved,counterexamples --report-file=grammar.output grammar.y
```

In the report, find the state that has the conflict, the lookahead tokens involved, and the items that can shift or reduce on them. A counterexample shows an input that reaches the conflict, either as one input with two derivations (an ambiguity) or as two inputs that share a prefix.

A conflict is usually one of:

- a real ambiguity, such as an expression grammar without precedence;
- a missing or misplaced precedence declaration, or a rule whose last terminal is not the one you intended (use `%prec`);
- an empty alternative that the parser must reduce before it can see enough input;
- a helper nonterminal that forces a reduction too early, which `%inline` can remove.

### Unreachable states

When precedence disables a shift, some states may no longer be reachable from the initial state. IELR(1) splitting can also leave a state without incoming transitions. By default, Lrama omits those states from the parser tables and state report and excludes their conflicts from warnings and `%expect` checks.

Use `%define lr.keep-unreachable-state true` or `-Dlr.keep-unreachable-state=true` to keep those states and count their conflicts. This can help explain how precedence affected the grammar. The default is `false`. Counterexamples follow only enabled transitions, so a retained conflict may have no counterexample.

Parser tables and reports number the retained states consecutively. Graph snapshots keep the full automaton with its original state numbers and default reductions. If an IELR split survives but its original LALR state was removed, the report labels the original state as omitted.

### IELR(1)

LALR(1) merges states that have the same items, and the merge can create conflicts that the grammar does not have under canonical LR(1). Lrama can build IELR(1) tables instead, which split such states only where needed:

```bison
%define lr.type ielr
```

or `-Dlr.type=ielr` on the command line. IELR(1) tables recognize the same language as canonical LR(1) tables, usually with far fewer states. `--report=ielr` explains which states were split and why.

## Debugging the grammar

### Reports

`--report` writes a description of the automaton. The words are:

| Word | Content |
| --- | --- |
| `states` | Each state with its items, actions, and gotos. |
| `itemsets` | The full closure of each item set, not only the kernel. |
| `lookaheads` | The lookahead tokens of each reduction. |
| `solved` | Conflicts resolved by precedence. |
| `counterexamples`, `cex` | Example inputs for each conflict. |
| `ielr` | IELR(1) state splits, with lookahead differences and reasons. |
| `rules` | Unused rules. |
| `terms` | Unused terminals. |
| `verbose` | Detailed internal state and analysis results. |
| `all` | All of the above. |
| `none` | No report. |

`-v` is `--report=states`. In the states report, each item is printed with a `•` at the parser position, followed by the actions of the state:

```text
State 7

    5 expr: expr • '+' expr
    6     | expr • '-' expr
    7     | expr • '*' expr
    8     | expr • '/' expr
    9     | '(' expr • ')'

    '+'  shift, and go to state 9
    '-'  shift, and go to state 10
    '*'  shift, and go to state 11
    '/'  shift, and go to state 12
    ')'  shift, and go to state 13
```

The `ielr` report is written only for an IELR(1) grammar in which some LALR(1) state was split. For each split state, it lists the new states, the transitions that reach them, the items whose lookaheads differ, and, for each conflicting token, what each state does with it.

The counterexample search gives up on a conflict after 10 seconds, and on the whole grammar after 120 seconds.

### Traces

`--trace` prints information about the generation process to standard error:

| Word | Content |
| --- | --- |
| `automaton` | The states. |
| `closure` | The closure computation. |
| `rules` | The grammar rules. |
| `only-explicit-rules` | The rules written in the grammar, without generated ones. |
| `actions` | The rules with their actions. |
| `time` | The time spent in each phase. |
| `all` | All of the above except `only-explicit-rules`. |
| `none` | No trace. |

Lrama accepts some other Bison trace names but does nothing for them.

### Warnings

`-W` enables these warnings:

| Warning | Meaning |
| --- | --- |
| `shift/reduce conflicts: N found` | The grammar has shift/reduce conflicts. |
| `reduce/reduce conflicts: N found` | The grammar has reduce/reduce conflicts. |
| `empty rule for X without %empty` | An empty alternative is not marked `%empty`. |
| ``rule `R` mixes positional and named references`` | An action uses both `$1` and `$name`. |
| `Precedence X (line: N) is defined but not used in any rule.` | A precedence declaration never resolves a conflict. |
| `parameterized rule name "X" conflicts with symbol name` | A `%rule` has the name of a symbol. |
| `parameterized rule redefined: X` | A `%rule` is defined twice, for example a standard-library rule. |
| `inline rule 'X' uses an additional reduction ...` | See [Inline rules](#inline-rules). |
| `preprocessing changes rule order for a midrule action ...` | See [Printing the expanded grammar](#printing-the-expanded-grammar). |
| `currently, %require is simply valid as a grammar but does nothing` | `%require` is ignored. |

These are reported even without `-W`:

| Warning | Meaning |
| --- | --- |
| `symbol X redeclared` | A token is declared twice. |
| `symbol "x" used more than once as a literal string` | Two tokens share an alias. |
| `symbol X given more than one literal string` | A token has two aliases. |

### Profiling

`--profile=call-stack` profiles the generation with the `stackprof` gem, and `--profile=memory` with the `memory_profiler` gem. The gems must be installed separately. These options exist for work on Lrama itself; see [Profiling](development/profiling_md.html).

## Comparing automata

`lrama diff` compares the automata of two grammars: their states, transitions, reductions and conflicts. It pairs states across the two versions even when states and rules are renumbered, so the report shows what a grammar change did to the parser rather than a line diff of two `.output` files.

```shell
$ lrama diff old.y new.y
$ lrama diff --format=dot --context=1 old.y new.y | dot -Tsvg -o diff.svg
$ lrama diff --old-lr-type=lalr --new-lr-type=ielr parse.y parse.y
```

### Inputs

Each of `OLD` and `NEW` is a grammar file or a JSON snapshot. A file is read as a snapshot if its name ends in `.json` or its content starts with `{`. A grammar file is processed as `lrama` would, with the standard library, and built as IELR(1) if it declares `%define lr.type ielr` and as LALR(1) otherwise.

`lrama --graph-snapshot[=FILE] grammar.y` saves the automaton of a grammar while it generates the parser. Saving a snapshot of a base version lets you compare later versions without keeping the old grammar around:

```shell
$ lrama --graph-snapshot=base.json -o /dev/null parse.y
$ lrama diff --exit-code base.json parse.y
```

A snapshot is a JSON object with `"format": "lrama-graph"` and `"format_version": 1`. It records the Lrama version, the grammar file, the LR type and the `-D` values, then the symbols, the rules, and each state with its kernel items, transitions, reductions with lookaheads, default reduction, conflicts, precedence resolutions, and, for IELR(1), the state it was split from. Lists are sorted, so a snapshot changes only when the automaton does.

### Diff options

| Option | Meaning |
| --- | --- |
| `-D NAME[=VALUE]`, `--define=NAME[=VALUE]` | Set a `%define` variable on both sides. |
| `--old-define=NAME[=VALUE]`, `--new-define=NAME[=VALUE]` | Set a `%define` variable on one side. |
| `--old-lr-type=TYPE`, `--new-lr-type=TYPE` | Build that side as `lalr` or `ielr`, whatever the grammar declares. |
| `--match=LIST` | The strategies used to pair states, from `kernel`, `isocore`, `path` and `similar`. The default is all four. See below. |
| `--similarity=RATIO` | The minimum kernel similarity, from 0 to 1, for the `similar` strategy. The default is 0.5. |
| `-f FORMAT`, `--format=FORMAT` | `text` (the default), `json`, or `dot`. |
| `-o FILE`, `--output=FILE` | Write the result to `FILE` instead of standard output. |
| `--[no-]lookaheads` | Include changes in reduction lookaheads. On by default. |
| `--context=N` | For `dot`, also draw the unchanged states within `N` transitions of a changed state. The default is 1; `-1` draws every state. |
| `--[no-]color` | Color the `text` output. On by default when writing to a terminal. |
| `--exit-code` | Exit with status 1 when the automata differ. |
| `-h`, `--help` | Print the option summary and exit. |

For a side that is a snapshot, Lrama ignores the define and LR-type options and prints a warning.

### Matching states

States are paired in stages. The initial states are always paired. Then each strategy pairs some of the remaining states, in this order. `kernel` pairs states with identical kernel items. `isocore` pairs states that share a kernel, such as the states IELR(1) splits, by their lookaheads. `path` pairs states reached by the same sequence of symbols. `similar` pairs the remaining states whose kernels are similar enough.

Each state is then reported as `unchanged`, `changed`, `added`, `removed`, `split` (one old state became several) or `merged` (several old states became one). For a changed state, the report lists the differences in kernel items, transitions, reductions, default reduction, conflicts and precedence resolutions.

### Output

The `text` format starts with a summary of state counts, conflict counts, and added or removed rules and symbols, then shows each state that is not unchanged:

```text
--- old.y (lalr, 14 states)
+++ new.y (lalr, 15 states)
...
State 7 -> 8  [changed]  matched by kernel
```

Lines starting with `+`, `-` and `~` are additions, removals and modifications. The `json` format (`"format": "lrama-graph-diff"`) contains the same information for tools. The `dot` format draws the changed part of the automaton for Graphviz: added and split states in green, removed and merged states in red, changed states in orange.

### Exit status

`lrama diff` exits with 0 on success, whether or not the automata differ, and with 2 on an error. With `--exit-code`, it exits with 1 when the automata differ.

## Syntax diagrams

`--diagram` writes an HTML page with a railroad diagram of each rule:

```shell
$ lrama --diagram=calc.html -o calc.c sample/calc.y
```

The diagram needs the `railroad_diagrams` gem, version 1.0.0 or later. Each nonterminal in a diagram links to its rule, and each rule links back to the rules that use it. Midrule actions are omitted; empty alternatives are shown.

## The generated parser

### Interface

The generated parser defines `yyparse`, which returns 0 on success and a non-zero value on failure:

```c
int yyparse(void);
```

`yyparse` calls two functions that the user provides:

```c
int yylex(YYSTYPE *lvalp, YYLTYPE *llocp);
int yyerror(YYLTYPE *llocp, const char *msg);
```

The parser is pure (reentrant): `yylex` receives pointers to the semantic value and location to fill in, rather than writing global variables. The location arguments are passed when location tracking is enabled. The return value of `yyerror` is ignored.

`%lex-param` and `%parse-param` add parameters:

```bison
%lex-param   { struct lexer *lex }
%parse-param { struct parser *p }
```

With these declarations, and with locations, the parser declares and calls:

```c
int yyparse(struct parser *p);
yylex(&yylval, &yylloc, lex);
yyerror(&yylloc, p, msg);
```

`yyerror` receives the `%parse-param` arguments between the location and the message.

### Semantic values

The type of semantic values is `YYSTYPE`. With `%union`, it is a union with the given members, and symbols carry a tag naming their member:

```bison
%union {
    int val;
    struct node *node;
}
%token <val> NUM
%type <node> expr
```

In an action, `$1` then expands to the member access for the symbol's tag. Without `%union`, `YYSTYPE` is `int` unless the prologue defines it.

### Locations

With location tracking, every symbol has a location of type `YYLTYPE`:

```c
typedef struct YYLTYPE {
    int first_line;
    int first_column;
    int last_line;
    int last_column;
} YYLTYPE;
```

Location tracking is enabled by `%locations`, by `--locations`, or by any `@` reference in an action. `yylex` must fill in `*llocp` for each token. When a rule is reduced, the parser sets `@$` from the locations of the right-hand side with the macro `YYLLOC_DEFAULT`, which the prologue may redefine.

### Header file

With `-d` or `-H`, Lrama writes a header that declares the token numbers, `YYSTYPE`, `YYLTYPE`, and `yyparse`. Include it in the lexer. `%code provides { ... }` adds code to the header, which is a good place to declare `yylex` and `yyerror`.

### Debugging the parser

Define `YYDEBUG` to 1 and set the global `yydebug` to a non-zero value to make the parser print each action:

```c
#define YYDEBUG 1
...
yydebug = 1;
```

`%printer` code prints semantic values in these traces.

### Parser hooks

Lrama adds hooks that call a user function at specific points of the parse. Each declaration names a C function:

```bison
%after-shift             after_shift
%before-reduce           before_reduce
%after-reduce            after_reduce
%after-shift-error-token after_shift_error_token
%after-pop-stack         after_pop_stack
```

The functions are called with these arguments, followed by the names declared with `%parse-param`:

| Hook | Called | Signature without `%parse-param` |
| --- | --- | --- |
| `%after-shift` | after a token is shifted | `void f(void)` |
| `%before-reduce` | before a reduction pops the right-hand side | `void f(int len)` |
| `%after-reduce` | after a reduction pushes the left-hand side | `void f(int len)` |
| `%after-shift-error-token` | after the `error` token is shifted | `void f(void)` |
| `%after-pop-stack` | after symbols are popped from the stack | `void f(int len)` |

`len` is the number of symbols popped: the rule length for reductions, and 1 for each symbol popped during error recovery. `spec/fixtures/integration/after_shift.y` shows all five.

CRuby uses the hooks to maintain its own parser-side stacks. `$:n` references in actions give the parser stack index of a symbol for the same purpose.

### Skeletons

The generated parser is rendered from an ERB template called a skeleton. The default is `template/bison/yacc.c`, and the header comes from `template/bison/yacc.h`. `-S FILE` selects another skeleton. A skeleton reads Lrama's internal output context, so a custom skeleton is tied to the Lrama version it was written for.

## Error handling

### The error token

The predefined token `error` lets a grammar recover from syntax errors, as in Yacc:

```bison
stmt:
    expr ';'
  | error ';' { yyerrok; }
  ;
```

On a syntax error, the parser pops states until it finds one that can shift `error`, shifts it, and then discards input tokens until it can continue. `%destructor` code runs for each semantic value discarded on the way. `yyerrok` resumes normal error reporting immediately; otherwise the parser stays silent until three tokens have been shifted.

### Error-tolerant parsing

With `-e`, Lrama generates a parser that repairs some syntax errors by inserting tokens. It implements a subset of the algorithm in Corchuelo et al., *Repairing Syntax Errors in LR Parsers*. When the parser finds an error, it searches for a short sequence of tokens that would let it continue, inserts it, and goes on.

An inserted token needs a semantic value. `%error-token` gives the code that produces it:

```bison
%error-token {
    $$ = 100;
} NUM
```

`spec/fixtures/integration/error_recovery.y` is a complete example.

## Building with Lrama

### Build steps

A build that uses Lrama typically:

1. runs Lrama on the grammar, producing the parser and its header;
2. compiles the parser, the lexer and the support code;
3. links them;
4. runs tests that cover valid input, syntax errors and error recovery.

Regenerate the parser when the grammar changes, and pass `-W` in development builds to catch grammar mistakes early.

### CRuby

CRuby builds `parse.c` from `parse.y` with the Lrama bundled in its source tree, under BASERUBY. When a change to Lrama can affect CRuby, run Lrama's test suite and also build Ruby with the changed Lrama.

### Context-dependent lexing

Many languages, Ruby among them, need the lexer to know something about the parser state: whether a newline ends a statement, whether a word is a keyword, and so on. Keep such state in a structure passed to both `yylex` and `yyparse` with `%lex-param` and `%parse-param`, and set it in actions. Prefer distinct tokens over a single token whose meaning depends on hidden state; distinct tokens also make conflict reports easier to read.

## Comparison with Bison

Lrama reads the Bison grammar format and generates a Bison-style C parser, but it is not a complete Bison. The generated parser corresponds to Bison's `yacc.c` skeleton with these settings fixed:

- locations are always supported (`b4_locations_if` is true);
- the parser is pure (`b4_pure_if` is true);
- the parser is a pull parser (`b4_pull_if` is false);
- lookahead correction (LAC) is not available (`b4_lac_if` is false).

| Bison feature | Lrama |
| --- | --- |
| Grammar file layout, `%token`, `%type`, `%nterm`, `%union` | Supported. |
| Precedence, `%prec`, `%expect` | Supported. |
| Named references, `$<tag>n` | Supported. |
| `%destructor`, `%printer`, `%initial-action`, `%code` | Supported. |
| `%lex-param`, `%parse-param` | Supported. |
| `%param`, `%require` | Accepted, no effect. |
| Multiple `%start` | Rejected. |
| LALR(1), IELR(1) | Supported. |
| Canonical LR(1) | Not supported. |
| GLR, push parsers, LAC | Not supported. |
| C++, D, Java skeletons | Not supported. C only. |
| Parameterized rules, `%inline`, suffixes `? * +` | Lrama extension. |
| Parser hooks, `$:n` | Lrama extension. |
| Error-tolerant parser (`-e`), `%error-token` | Lrama extension. |
| Syntax diagrams, `lrama diff`, `--only-preprocess` | Lrama extension. |

To move a grammar from Bison to Lrama, generate the parser with `-W`, compare the conflict counts with `%expect`, compare the `.output` reports of both tools, and run the project's parser tests, including tests of syntax errors.

## Questions and answers

**Does the generated parser depend on Ruby?** No. Lrama is written in Ruby, but the parser it writes is plain C.

**Can I use my Bison grammar unchanged?** Often, if it targets the C `yacc.c` skeleton and does not use the features listed as unsupported in [Comparison with Bison](#comparison-with-bison). Check it with `-W` and compare the reports.

**What is the difference between `-d` and `-H`?** Both write a header. `-H` can also name the file.

**Where did my report go?** Without `--report-file`, next to the grammar file, with the extension `.output`. In STDIN mode, the path is derived from the file name given after `-`.

**A standard-library rule name clashes with one of mine.** Rename your rule, or declare `%no-stdlib` and define the rules you use. `-W` reports the redefinition.

**Why does `%empty` produce an error?** `%empty` must be the only thing in its alternative. Write the empty case as a separate alternative.

**The generated parser does not compile.** Check that `yylex` and `yyerror` have the signatures implied by locations, `%lex-param` and `%parse-param`; that every symbol used with `$n` has a tag when `%union` is declared; and that the lexer includes the generated header.

## License

Lrama is distributed under the MIT License, except for the files `template/bison/_yacc.h`, `template/bison/yacc.c` and `template/bison/yacc.h`, which are under the GNU General Public License version 3 or later with the Bison exception. See `LEGAL.md` in the repository for the authoritative notice. The exception, as in Bison, allows the parser generated from these skeletons to be distributed under terms of your choice.
