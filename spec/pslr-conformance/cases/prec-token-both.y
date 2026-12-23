//! purpose: `<<` selects the right token for the same length and for different lengths
//! requirements: PREC-05 RES-02
//! verdict: accept
//! golden: "ab" => A B | ok
//! golden: "a" => A | ok
//! golden: "cd" => CC | ok
//! golden: "c" => CC | ok
%token-pattern LONG /a|ab/
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /c/
%token-pattern CC /c|cd/
%token-pattern D /d/
%lex-prec LONG << A
%lex-prec C << CC
%%
s: item | s item;
item: LONG | A | B | C | CC | D;
