/* Empty rules of midrule actions. */
%token a b c d e
%%
S: a A d | b B d | a B e | b A e ;
A: c { } N ;
B: c { } N ;
N: %empty ;
