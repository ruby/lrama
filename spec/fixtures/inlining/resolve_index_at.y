/*
 * This is comment for this file.
 */

%{
// Prologue
static int yylex(YYSTYPE *val, YYLTYPE *loc);
static int yyerror(YYLTYPE *loc, const char *str);
%}

%union {
    int i;
}

%token <i> NUM
%type <i> expression

%rule %inline op <i> : '+' { $$ = 1; }
                     | '+' '=' { $$ = 2; }
                     ;

%%

expression      : NUM
                | expression op expression { $$ = @1.first_line + $2 + @3.last_line; }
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
