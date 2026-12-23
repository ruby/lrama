//! purpose: A shorter match stays selected if it wins against two or more tokens at the end
//! requirements: RES-02 PREC-07
//! verdict: accept
//! golden: "ab" => A B | ok
//! golden: "cc" => C1 C1 | ok
%token-pattern A /a/
%token-pattern AB1 /ab/
%token-pattern AB2 /ab/
%token-pattern B /b/
%token-pattern C1 /c/
%token-pattern C2 /cc/
%lex-prec AB1 -< A
%lex-prec AB2 -s A
%lex-prec AB1 <- AB2
%lex-prec C1 <s C2
%%
s: item | s item;
item: A | AB1 | AB2 | B | C1 | C2;
