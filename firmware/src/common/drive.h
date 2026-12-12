/* The FAT volume on the SPI flash, the bootloader's drive (docs/firmware-hardware.md, section 6):
 * one FAT12/16 volume from sector 0, 512-byte sectors. Reading only. */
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

#endif
