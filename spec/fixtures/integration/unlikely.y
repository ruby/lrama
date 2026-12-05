%{

#define YYDEBUG 1

#include <stdio.h>
#include "unlikely.h"
#include "unlikely-lexer.h"

/* The skeleton uses YY_UNLIKELY defined by the user.  */
static int unlikely_count = 0;
#define YY_UNLIKELY(Expr) (unlikely_count++, (Expr))

static int yyerror(YYLTYPE *loc, const char *str);

%}

%union {
    int val;
}

%token <val> NUM
%type <val> expr
%left '+' '-'
%left '*' '/'

%locations

%%

program : /* empty */
     | expr { printf("=> %d", $1); }
     ;
expr : NUM
     | expr '+' expr { $$ = $1 + $3; }
     | expr '-' expr { $$ = $1 - $3; }
     | expr '*' expr { $$ = $1 * $3; }
     | expr '/' expr { $$ = $1 / $3; }
     | '(' expr ')'  { $$ = $2; }
     ;

%%

static int yyerror(YYLTYPE *loc, const char *str) {
    fprintf(stderr, "parse error: %s\n", str);
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc == 2) {
        yy_scan_string(argv[1]);
    }

    if (yyparse()) {
        fprintf(stderr, "syntax error\n");
        return 1;
    }
    if (unlikely_count > 0) {
        printf(" (YY_UNLIKELY is used)");
    }
    return 0;
}
