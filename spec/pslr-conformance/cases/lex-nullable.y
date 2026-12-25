//! purpose: A pattern which matches the empty string is refused
//! requirements: LEX-02
//! verdict: reject
%token-pattern A /a*/
%token-pattern B /b/
%%
s: A B;
