%define lr.type ielr
%token t0 t1
%%
start: n0 ;
n0: t0 n4 | t1 t1 t1 n0 ;
n1: n3 ;
n2: t1 t1 n7 ;
n3: n6 | t1 n1 ;
n4: n5 | n2 ;
n5: n1 ;
n6: %empty | n7 n0 ;
n7: t1 t0 | n0 ;
