//! purpose: `%lex-no-tie` only stops reports, and a declaration for tokens is preferred to one for sets
//! requirements: TIE-05 TIE-04
//! verdict: accept
//! golden: "pif" => P IF | ok
//! golden: "qif" => Q ID | ok
//! golden: "r1" => R ONE2 | error@1
//! note: ONE and ONE2 stay tied in spite of the no-tie for yyall
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern R /r/
%token-pattern IF /if/
%token-pattern ID /[a-o]+/
%token-pattern ONE /1/
%token-pattern ONE2 /1/
%lex-no-tie yyall yyall
%lex-tie ONE ONE2
%lex-prec ONE <- ONE2
%%
s: P IF | Q ID | R ONE | ONE2;
