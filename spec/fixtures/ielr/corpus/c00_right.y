/* Control: with %right the shift wins in every context. No split. */
%token X Y Z
%right X
%%
top: X pair X | Y pair Y | Z alt ;
pair: X X | X ;
alt: X Y | pair ;
