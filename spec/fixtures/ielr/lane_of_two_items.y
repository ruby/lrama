%define lr.type ielr
%token t0 t2
%nonassoc t0
%%
n0: t0 n2;
n1: t0 | n2 n4;
n2: t2 | n0 n1;
n4: t0 n2 | n0 t0;
