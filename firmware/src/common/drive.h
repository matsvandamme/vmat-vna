/* The FAT volume on the SPI flash, the bootloader's drive (docs/firmware-hardware.md, section 6):
 * one FAT12/16 volume from sector 0, 512-byte sectors. It reads, and it writes one thing: a new
 * file in the root directory of a FAT16 volume (image 6: update.bin), inside drive_window.h. */
#ifndef DRIVE_H
#define DRIVE_H

#include <stdbool.h>
#include <stdint.h>

struct drive_info {
    uint32_t sectors;           /* in the volume */
    uint16_t reserved;          /* sectors before the first FAT */
    uint8_t fats, per_cluster;  /* FAT copies; sectors per cluster */
    uint16_t fat_sectors;       /* each FAT's length */
    uint16_t root_entries;
    uint32_t root_sector, data_sector;
    uint32_t clusters;
    uint8_t fat_bits;           /* 12 or 16 */
};

/* The volume's layout from its boot sector; NULL, or why it isn't one this code reads. */
const char *drive_info(struct drive_info *d);

/* Each entry of the root directory that is a file or a folder (not deleted, not a long name, not
 * the volume label): its 8.3 name ("UPDATE.BIN"), size, attributes and first cluster. Returns how
 * many, or -1 when the volume can't be read. */
int drive_list(void (*each)(const char *name, uint32_t size, uint8_t attributes, uint16_t cluster, void *ctx), void *ctx);

/* A new file in the root directory, size bytes, written as they come: begin, write until all the
 * bytes are in, finish with their CRC-32 (as storage_crc32). Nothing the volume refers to changes
 * until finish: the bytes go to free clusters, are read back, and only then the FAT gets the chain
 * and the root directory the entry, in that order. A power loss before then leaves the volume as it
 * was; between the two, clusters marked used that no file holds. Each returns NULL, or why not, and
 * after an error the file is abandoned. The name is 8.3 ("UPDATE.BIN"); a file of that name already
 * there is refused, and so is one that would leave less than keep_free bytes free after it. */
const char *drive_create_begin(const char *name, uint32_t size, uint32_t keep_free);
const char *drive_create_write(const uint8_t *data, uint32_t n);
const char *drive_create_finish(uint32_t crc);
void drive_create_abandon(void);


/* Bytes in whole free blocks the writer may use: what files can still take. -1: unreadable. */
int32_t drive_free_bytes(void);

/* Whether the root holds a file of this 8.3 name. */
bool drive_has(const char *name);

/* A root file's bytes, exactly its size, through out a sector at a time; its size, or -1 when
 * there is no such file. Anything unreadable on the way goes out as 0xFF. */
int32_t drive_read_file(const char *name, void (*out)(const uint8_t *p, uint32_t n));

/* Deletes a root file this firmware wrote (its whole chain inside the window): the entry marked
 * deleted first, then its chain freed in the FAT. NULL, or why not. */
const char *drive_delete(const char *name);

#endif
