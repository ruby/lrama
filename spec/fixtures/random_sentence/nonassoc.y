%token NUM
%nonassoc '<'
%left '+'

%%

expr: expr '<' expr | expr '+' expr | NUM ;
