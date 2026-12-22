/* States which shift the error token are split. */
%token a b c d e
%%
S: a A d | b B d | a B e | b A e | error d ;
A: c | error ;
B: c ;
