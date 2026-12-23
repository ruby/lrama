//! purpose: States are split early enough if a difference shows up only after several shifts
//! requirements: LR-04
//! verdict: accept
//! golden: "pxyxyif" => P X Y X Y IF | ok
//! golden: "qxyxyif" => Q X Y X Y ID | ok
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern IF /if/
%token-pattern ID /[a-o]+/
%lex-prec ID <~ IF
%%
s: P n IF | Q n ID;
n: X Y X Y;
