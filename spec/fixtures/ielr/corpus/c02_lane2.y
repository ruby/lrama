/* The conflict is two transitions after the contexts part. */
%token a b c d e f
%%
S: a A d | b B d | a B e | b A e ;
A: c f ;
B: c f ;
