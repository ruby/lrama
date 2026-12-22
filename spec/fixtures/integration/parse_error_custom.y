%{
#include <stdio.h>
#include "parse_error_custom.h"
#include "parse_error_custom-lexer.h"

static void yyerror(YYLTYPE *, const char *, int, const char *);
%}

%define parse.error custom
%locations
%parse-param {const char *source} {int line}
%token NUMBER OOM BISON_OOM

%%

sum: NUMBER '+' NUMBER;

%%

static int yyreport_syntax_error(const yypcontext_t *ctx, const char *source, int line)
{
  yysymbol_kind_t token = yypcontext_token(ctx);
  yysymbol_kind_t expected[1];
  if (token == YYSYMBOL_YYEOF)
    return yyreport_syntax_error_verbose(ctx, source, line);
  if (token == YYSYMBOL_OOM)
    return YYENOMEM;
  if (token == YYSYMBOL_BISON_OOM)
    return 2;
  if (yypcontext_expected_tokens(ctx, expected, 1) == 1)
    printf("%s:%d:%d: expected %s, got %s\n", source, line,
           yypcontext_location(ctx)->first_column,
           yysymbol_name(expected[0]), yysymbol_name(token));
  return 0;
}

static void yyerror(YYLTYPE *loc, const char *source, int line, const char *message)
{
  printf("%s:%d:%d: %s\n", source, line, loc->first_column, message);
}

int main(int argc, char **argv)
{
  int status;
  if (argc == 2)
    yy_scan_string(argv[1]);
  status = yyparse("input", 7);
  printf("status %d\n", status);
  return status;
}
