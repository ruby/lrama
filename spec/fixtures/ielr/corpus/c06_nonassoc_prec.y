/* %nonassoc with %prec on an empty rule. */
%nonassoc 'a'
%%
S: 'x' A B 'a' | 'y' A B 'b';
A: 'a' E;
E: 'a' | %empty %prec 'a';
B: 'c' | %empty;
