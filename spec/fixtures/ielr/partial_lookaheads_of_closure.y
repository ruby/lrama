%define lr.type ielr
%token t1 t0 t2
%nonassoc t0 t2 t1
%%
n0: n1 t1 | t0 | n3 t0;
n1: t0 | t1 n0 n3 | n0 t2 t0;
n3: %empty | t0 n0 t2 n1;
