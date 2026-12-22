/* The conflict is three transitions after the contexts part. */
%token a b c d e f g
%%
S: a A d | b B d | a B e | b A e ;
A: c f g ;
B: c f g ;
