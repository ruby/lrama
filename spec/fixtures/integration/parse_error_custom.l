%option noinput nounput noyywrap never-interactive bison-bridge bison-locations

%{
#include "parse_error_custom.h"
#define YY_USER_ACTION yylloc->first_column = yylloc->last_column; yylloc->last_column += yyleng;
%}

%%

[0-9]    { *yylval = yytext[0] - '0'; return NUMBER; }
"+"      { return '+'; }
"!"      { return OOM; }
"?"      { return BISON_OOM; }
<<EOF>>  { yylloc->first_column = yylloc->last_column; return YYEOF; }

%%
