//! purpose: A pattern which is only optional matches the empty string and is refused, too
//! requirements: LEX-02
//! verdict: reject
%token-pattern A /(ab)?/
%token-pattern B /b/
%%
s: A B;
