//! purpose: `-<` selects the right token for all different lengths and keeps the length of the selected match
//! requirements: PREC-04 RES-02 SCAN-02 SCAN-04 ACT-01
//! verdict: accept
//! golden: "ab" => A B | ok
//! golden: "cd" => CD | ok
//! golden: "efg" => E F G | ok
%token-pattern A /a/
%token-pattern AB /ab/
%token-pattern B /b/
%token-pattern C /c/
%token-pattern CD /cd/
%token-pattern D /d/
%token-pattern E /e/
%token-pattern EF /ef/
%token-pattern EFG /efg/
%token-pattern F /f/
%token-pattern G /g/
%lex-prec AB -< A
%lex-prec C -< CD
%lex-prec EF -< E
%lex-prec EFG -< E
%lex-prec EF -~ EFG
%%
s: item | s item;
item: A | AB | B | C | CD | D | E | EF | EFG | F | G;
