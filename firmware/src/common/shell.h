/* A line shell with the framing of the stock firmware: what is typed is echoed, a line ends
 * with CR, replies end each line with CR LF, and the prompt is "ch> " (docs/device-protocol.md). */
#ifndef SHELL_H
#define SHELL_H

#include <stddef.h>

#define SHELL_PROMPT "ch> "
#define SHELL_LINE_MAX 128
#define SHELL_ARGS_MAX 8

struct shell_cmd {
    const char *name;
    const char *usage;
    void (*run)(int argc, char **argv);
};

/* The commands, ended by an entry whose name is NULL. */
void shell_init(const struct shell_cmd *commands);
/* One received byte. A complete line runs its command before this returns. */
void shell_input(char c);
/* Lists the commands, as `help` does. */
void shell_help(void);

#endif
