/* Contexts share an option, whose empty rule needs lookaheads of the context. */
%token a b c d e
%%
S: a A d | b B d | a B e | b A e ;
A: c option(N) ;
B: c option(N) ;
N: c ;
