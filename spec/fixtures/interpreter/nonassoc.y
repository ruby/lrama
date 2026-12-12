%token NUM "a number"
%nonassoc '<'
%start input

%%

expr: NUM | expr '<' expr;
input: expr | error;
