/* R/R conflict only from merged states. Split one state. */
%token a b c d e
%%
S: a A d | b B d | a B e | b A e ;
A: c ;
B: c ;
