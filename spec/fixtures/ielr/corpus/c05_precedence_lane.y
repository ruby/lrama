/* Fig. 5 of the IELR paper with a longer lane. */
%token a b c
%precedence a
%precedence tHIGHEST
%%
S: a A B a | b A B b;
A: a C D D D D D D E;
B: c | %empty;
C: D;
D: a;
E: a | %empty %prec tHIGHEST;
