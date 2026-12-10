#include "shell.h"

#include <string.h>

#include "out.h"

static const struct shell_cmd *cmds;
static char line[SHELL_LINE_MAX];
static size_t len;

void shell_init(const struct shell_cmd *commands)
{
    cmds = commands;
    len = 0;
}

void shell_help(void)
{
    out_line("There are all commands");
    for (const struct shell_cmd *c = cmds; c && c->name; c++) {
        out_str(c->name);
        out_char(':');
        for (size_t i = strlen(c->name) + 1; i < 21; i++) out_char(' ');
        out_line(c->usage);
    }
}

static void run(void)
{
    char *argv[SHELL_ARGS_MAX + 1];
    int argc = 0;
    char *p = line;
    line[len] = 0;
    while (*p) {
        while (*p == ' ' || *p == '\t') *p++ = 0;
        if (!*p) break;
        if (argc == SHELL_ARGS_MAX) {
            out_line("too many arguments");
            return;
        }
        argv[argc++] = p;
        while (*p && *p != ' ' && *p != '\t') p++;
    }
    argv[argc] = NULL;
    if (argc == 0) return;
    for (const struct shell_cmd *c = cmds; c && c->name; c++) {
        if (strcmp(c->name, argv[0]) == 0) {
            c->run(argc - 1, argv + 1);
            return;
        }
    }
    out_str(argv[0]);
    out_line("?");
}

void shell_input(char c)
{
    if (c == '\r') {
        out_crlf();
        run();
        len = 0;
        out_str(SHELL_PROMPT);
        return;
    }
    if (c == '\n') return;
    if (c == 8 || c == 127) {  /* backspace, delete */
        if (len) {
            len--;
            out_write("\b \b", 3);
        }
        return;
    }
    if ((unsigned char)c < 0x20 || len >= SHELL_LINE_MAX - 1) return;
    line[len++] = c;
    out_char(c);
}
