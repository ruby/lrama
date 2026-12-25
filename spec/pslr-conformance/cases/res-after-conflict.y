//! purpose: The best match so far is not used beyond an unresolved conflict
//! requirements: RES-03 RES-04
//! verdict: reject
//! note: B and C are unresolved for "xy", and "xyz" beyond it is reported as unresolved, too
%token-pattern X /x/
%token-pattern B /xy/
%token-pattern C /xy/
%token-pattern D /xyz/
%lex-prec X -~ B
%lex-prec X -~ C
%lex-prec D -< X
%lex-prec B -~ D
%lex-prec C -~ D
%%
s: X | B | C | D;
