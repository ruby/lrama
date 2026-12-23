/* Control: a real S/R conflict which IELR must keep. No split. */
%token IF THEN ELSE EXPR OTHER
%%
stmt: IF EXPR THEN stmt | IF EXPR THEN stmt ELSE stmt | OTHER ;
