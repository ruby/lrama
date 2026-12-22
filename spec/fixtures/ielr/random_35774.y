%define lr.type ielr
%token d n0
%left d
%%
n1: d n3 | n4;
n3: n3 n1 | n0;
n4: n3 n1;
