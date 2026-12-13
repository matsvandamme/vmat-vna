/* The NanoVNA-H open firmware's shell commands. */
#ifndef COMMANDS_H_H
#define COMMANDS_H_H

#include "../common/shell.h"

/* The command table, ended by an entry whose name is NULL. */
extern const struct shell_cmd h_commands[];

/* Hands the command table to the shell (src/common/shell.c). */
void commands_h_init(void);

#endif
