/*
 * This is comment for this file.
 */

%{
static int yylex(YYSTYPE *val, YYLTYPE *loc);
static int yyerror(YYLTYPE *loc, const char *str);
%}

%union {
    int i;
}

%token <i> number
%token <i> number_alias

%rule suffixes(X) <i>: X?<i> X+<i> X*<i> { $$ = $1 + $2 + $3; }
                     ;

%rule named_suffixes(X) <i>: X?[x]<i> X+[y]<i> X*[z]<i> { $$ = $x + $y + $z; }
                           ;

%%

program         : suffixes(number) named_suffixes(number_alias)
                ;

%%

static int yylex(YYSTYPE *yylval, YYLTYPE *loc)
{
  return 0;
}

static int yyerror(YYLTYPE *loc, const char *str)
{
  return 0;
}

int main(int argc, char *argv[])
{
}
