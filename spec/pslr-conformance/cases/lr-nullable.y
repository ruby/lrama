//! purpose: Scanner results stay separate for each context after the reduction of an empty rule
//! requirements: LR-04 SCAN-05
//! verdict: accept
//! golden: "pxif" => P X IF | ok
//! golden: "qxif" => Q X ID | ok
//! golden: "qxyyif" => Q X Y Y ID | ok
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern IF /if/
%token-pattern ID /[a-o]+/
%%
s: P n IF | Q n ID;
n: X opt;
opt: %empty | Y opt;
