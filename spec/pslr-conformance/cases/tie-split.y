//! purpose: The condition for merging states takes tokens into account which ties add
//! requirements: LR-07
//! verdict: accept
//! golden: "qxb" => Q X B | ok
//! golden: "pxb" => P X C | error@2
//! golden: "qxyb" => Q X Y B | ok
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern R /r/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /b/
%lex-tie A C
%lex-prec B <- C
%%
s: P n A | Q n B | R C;
n: X | X Y;
