//! purpose: `<-` selects the right token for matches of the same text
//! requirements: PREC-01 LEX-03
//! verdict: accept
//! golden: "ay" => B Y | ok
//! golden: "ax" => B X | error@1
%token-pattern A /a/
%token-pattern B /a/
%token-pattern X /x/
%token-pattern Y /y/
%lex-prec A <- B
%%
s: A X | B Y;
