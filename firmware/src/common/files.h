/* Sweeps kept as files on the analyser's drive (image 5): Touchstone, SWEEP001.S1P on, in the
 * root of the volume the bootloader reads, through the one-file writer in drive.c. */
#ifndef FILES_H
#define FILES_H

#include <stdint.h>

/* Kept free on the drive for an update.bin (the largest the bootloader takes, in whole blocks). */
#define FILES_KEEP_FREE (232u * 1024u)

/* While an update.bin waits for the bootloader, the drive's FAT isn't rewritten for anything else:
 * a power loss in the middle of that would cut the update's chain too, and the bootloader would
 * install half a firmware. */
#define FILES_UPDATE_WAITING "a firmware update is waiting: restart the analyser first"

/* Writes the sweep on the screen as the next SWEEPnnn.S1P (S11) or .S2P (with S21, when every
 * point has it); name gets its name ("SWEEP012.S1P"). NULL, or why not. */
const char *files_save_sweep(char name[13]);

#endif
