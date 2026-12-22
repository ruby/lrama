/* Lookaheads pass through chains of unit rules. */
%token a b c d e
%%
S: a X d | b Y d | a Y e | b X e ;
X: L1 ;
L1: L2 ;
L2: L3 ;
L3: c ;
Y: M1 ;
M1: M2 ;
M2: M3 ;
M3: c ;
