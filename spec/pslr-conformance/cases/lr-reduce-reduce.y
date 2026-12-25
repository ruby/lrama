//! purpose: An LR(1) grammar which has a reduce/reduce conflict in LALR(1) is parsed correctly
//! requirements: LR-01
//! verdict: accept
//! golden: "acd" => A C D | ok
//! golden: "bce" => B C E | ok
//! golden: "ace" => A C E | ok
//! golden: "bcd" => B C D | ok
//! note: If the states are merged without regard to the first token, C is reduced to the wrong one of x and y
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /c/
%token-pattern D /d/
%token-pattern E /e/
%%
s: A x D | B y D | A y E | B x E;
x: C;
y: C;
