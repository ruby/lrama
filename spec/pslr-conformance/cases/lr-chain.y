//! purpose: Scanner results stay separate for each context after a chain of rules with one symbol
//! requirements: LR-03 LR-04
//! verdict: accept
//! note: If the states are merged, no conflict is reported because of the `%lex-prec`, and "if" is always IF
//! golden: "p x if" => P X IF | ok
//! golden: "q x if" => Q X ID | ok
//! golden: "q x y if" => Q X Y ID | ok
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern IF /if/
%token-pattern ID /[a-o]+/
%token-pattern YYLAYOUT / +/
%lex-prec ID <~ IF
%%
s: P n1 IF | Q n1 ID;
n1: n2;
n2: X | X Y;
