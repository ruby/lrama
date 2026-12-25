//! purpose: If no token of the parser state matches, the erroneous token is selected by `%lex-prec`, then by the longest match, then by declaration order
//! requirements: ERR-02 ERR-03 ERR-04
//! verdict: accept
//! golden: "if" => KW | error@0
//! golden: "iff" => ID | error@0
//! golden: "000" => N3 | error@0
//! golden: "0" => N1 | error@0
//! golden: "?!" => $undefined | error@0
//! golden: "gh" => G | error@0
//! golden: "mm" => M1 | error@0
//! golden: "ufu" => U2 | error@0
//! note: For "uf", no declaration relates U1 and U3, so that U3 wins as the longest match, and U2 wins against U3 by a declaration
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /c/
%token-pattern D /d/
%token-pattern E /e/
%token-pattern ID /[f-i]+/
%token-pattern KW /if/
%token-pattern N1 /0/
%token-pattern N2 /0/
%token-pattern N3 /00/
%token-pattern G /g/
%token-pattern M1 /m/
%token-pattern M2 /mm/
%token-pattern U1 /u/
%token-pattern U2 /uf/
%token-pattern U3 /uf/
%lex-prec ID <~ KW
%lex-prec ID << G
%lex-prec M1 -s M2
%lex-prec U3 <- U2
%%
s: A KW | B ID | C N1 | D N2 | E N3 | A G | B M1 | C M2 | A U1 | B U2 | C U3;
