#include "drive.h"

#include <string.h>

#include "engine.h"

static uint8_t sector[512];

static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
static uint32_t le32(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }

const char *drive_info(struct drive_info *d)
{
    memset(d, 0, sizeof *d);
    if (!engine_drive_read(0, sector)) return "the flash didn't answer";
    if (sector[510] != 0x55 || sector[511] != 0xAA) return "no boot sector (no 55 AA)";
    if (le16(sector + 11) != 512) return "sectors aren't 512 bytes";
    d->per_cluster = sector[13];
    d->reserved = le16(sector + 14);
    d->fats = sector[16];
    d->root_entries = le16(sector + 17);
    d->sectors = le16(sector + 19) ? le16(sector + 19) : le32(sector + 32);
    d->fat_sectors = le16(sector + 22);
    if (!d->per_cluster || (d->per_cluster & (d->per_cluster - 1)) || !d->reserved || !d->fats || d->fats > 2 ||
        !d->root_entries || d->root_entries % 16 || !d->fat_sectors || d->sectors > 65536)
        return "not a FAT12/16 layout this firmware reads";
    d->root_sector = d->reserved + (uint32_t)d->fats * d->fat_sectors;
    d->data_sector = d->root_sector + d->root_entries / 16;
    if (d->data_sector >= d->sectors) return "the layout doesn't fit the volume";
    d->clusters = (d->sectors - d->data_sector) / d->per_cluster;
    d->fat_bits = d->clusters < 4085 ? 12 : 16;
    return 0;
}

int drive_list(void (*each)(const char *name, uint32_t size, uint8_t attributes, uint16_t cluster, void *ctx), void *ctx)
{
    struct drive_info d;
    if (drive_info(&d)) return -1;
    int found = 0;
    for (uint32_t s = 0; s < (uint32_t)d.root_entries / 16; s++) {
        if (!engine_drive_read(d.root_sector + s, sector)) return -1;
        for (int e = 0; e < 16; e++) {
            const uint8_t *p = sector + e * 32;
            if (p[0] == 0) return found;  /* the end of the directory */
            uint8_t attributes = p[11];
            if (p[0] == 0xE5 || attributes == 0x0F || (attributes & 0x08)) continue;  /* deleted, long name, label */
            char name[13];
            int k = 0;
            for (int i = 0; i < 8 && p[i] != ' '; i++) name[k++] = (char)p[i];
            if (p[8] != ' ') {
                name[k++] = '.';
                for (int i = 8; i < 11 && p[i] != ' '; i++) name[k++] = (char)p[i];
            }
            name[k] = 0;
            if (name[0] == 0x05) name[0] = (char)0xE5;
            each(name, le32(p + 28), attributes, le16(p + 26), ctx);
            found++;
        }
    }
    return found;
}
