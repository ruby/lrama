//! purpose: A conflict with white space or comments is reported, too, if no `%lex-prec` decides it
//! requirements: LAY-03
//! verdict: reject
%token-pattern HASH /#[a-z]+/
%token-pattern ID /[a-z]+/
%token-pattern YYLAYOUT /#.*/
%%
s: HASH ID;
