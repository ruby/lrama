//! purpose: A tie of sets covers only conflicting pairs, and a tie of tokens needs no conflict
//! requirements: TIE-03
//! verdict: accept
//! golden: "xa" => X A | ok
//! golden: "yz" => Y Z | error@1
//! golden: "xb" => X A2 | error@1
//! note: A and M do not conflict, so that the sets do not tie them. If they did, "xa" would be a Z because of the ties through M
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern A /a|b/
%token-pattern A2 /b/
%token-pattern M /m/
%token-pattern Z /a|z/
%symbol-set group A A2 M
%lex-tie group group
%lex-tie M Z
%lex-prec A <- Z
%lex-prec A <- A2
%%
s: X A | Y M | A2 | Z;
