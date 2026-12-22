/* Reductions by unit rules are skipped, and splits must not depend on that. */
%define lr.eliminate-unit-rules
%token a b c d e
%%
S: a X d | b Y d | a Y e | b X e ;
X: L ;
L: c ;
Y: M ;
M: c ;
