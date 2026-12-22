%define lr.type ielr
%token t0 t1
%%
start: t0 n3 ;
n1: t1 n1 n3 | n3 ;
n3: t0 t1 n5 t0 | t0 t1 | n1 t1 ;
n5: %empty ;
