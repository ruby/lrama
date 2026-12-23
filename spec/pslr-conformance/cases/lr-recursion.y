//! purpose: Scanner results stay separate for each context after repeated left or right recursion
//! requirements: LR-04 LR-08
//! verdict: accept
//! golden: "pxxyif" => P X X Y IF | ok
//! golden: "qxxyif" => Q X X Y ID | ok
//! golden: "qyzzif" => Q Y Z Z ID | ok
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern Z /z/
%token-pattern IF /if/
%token-pattern ID /[a-o]+/
%%
s: P n IF | Q n ID;
n: X n | m;
m: Y | m Z;
