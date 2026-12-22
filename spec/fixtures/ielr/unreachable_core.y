%define lr.type ielr
%token t0 t3
%%
start: n4 ;
n1: n7 | t3 ;
n3: n4 n4 | n1 n5 ;
n4: n1 t3 | t3 n1 | n1 n5 t3 ;
n5: n1 | %empty ;
n7: t0 n3 ;
