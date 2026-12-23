//! purpose: Contexts with different rivals but the same best match are not split
//! requirements: LR-05 LR-03
//! verdict: accept
//! lalr-states: 12
//! states: 12
//! canonical-states: 14
//! golden: "pxif" => P X ID | ok
//! golden: "qxif" => Q X ID | ok
//! note: ID wins for "if" in both contexts, so that accepting IF or not does not change the scanner result
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern IF /if/
%token-pattern ID /[a-o]+/
%lex-prec IF << ID
%%
s: P n ID | P n IF | Q n ID;
n: X | X Y;
