/* Lookaheads merged into a processed state must reach its successors. */
%token a c e
%%
n0: e n1 | a;
n1: n0 c | e n0 n0 | e n1;
