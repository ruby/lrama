//! purpose: A pattern is refused if only one of its alternatives matches the empty string, too
//! requirements: LEX-02
//! verdict: reject
%token-pattern A /b|a*/
%token-pattern B /c/
%%
s: A B;
