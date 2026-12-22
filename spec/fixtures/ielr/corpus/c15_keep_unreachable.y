/* Precedence removes the only way to two states, which are kept on request. */
%define lr.keep-unreachable-state
%token a b c d
%precedence a
%precedence HIGH
%%
S: N a d | b a c ;
N: b %prec HIGH ;
