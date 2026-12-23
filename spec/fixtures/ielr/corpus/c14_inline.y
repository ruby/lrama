/* The end of the conflicting rules comes from an inline rule. */
%token a b c d e f
%rule %inline tail: f | f f ;
%%
S: a A d | b B d | a B e | b A e ;
A: c tail ;
B: c tail ;
