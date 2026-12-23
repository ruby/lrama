%define lr.type ielr
%token t0 t1 t2
%nonassoc t0 t1
%%
n0: t0 n0 n1 | n3 t0;
n1: t0 | t1 n3 | n4;
n3: %empty | t0 n1 n0 t2 n1 | n4 n0;
n4: t0 n0 n1 | n0 t2 t0;
