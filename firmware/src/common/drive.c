#include "drive.h"

#include <string.h>

#include "drive_window.h"
#include "engine.h"
#include "storage.h"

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

/* ---- creating a file ---- */

static uint8_t block[DRIVE_BLOCK];
static struct {
    bool open;
    struct drive_info d;
    char name[11];          /* as in the directory: 8 + 3, space-padded */
    uint32_t size, got, crc;
    uint16_t first, clusters;  /* the run of free clusters */
    uint32_t dir_sector;    /* the free root entry */
    uint8_t dir_index;
    int32_t loaded;         /* the block in `block`, or -1 */
} c;

void drive_create_abandon(void) { c.open = false; }

static const char *fail(const char *why)
{
    c.open = false;
    return why;
}

static uint32_t cluster_sector(uint16_t cluster) { return c.d.data_sector + (uint32_t)(cluster - 2) * c.d.per_cluster; }

/* Brings block b into `block`, writing the one there first. Every write to the chip goes through
 * here or store(), and both keep to the window. */
static const char *store(void)
{
    if (c.loaded < 0) return 0;
    if (!drive_block_allowed((uint32_t)c.loaded)) return "refused: outside the drive's window";
    const char *why = engine_drive_write_block((uint32_t)c.loaded, block);
    c.loaded = -1;
    return why;
}

static const char *load(uint32_t b)
{
    if (c.loaded == (int32_t)b) return 0;
    const char *why = store();
    if (why) return why;
    if (!drive_block_allowed(b)) return "refused: outside the drive's window";
    for (uint32_t s = 0; s < DRIVE_BLOCK_SECTORS; s++)
        if (!engine_drive_read(b * DRIVE_BLOCK_SECTORS + s, block + s * 512)) return "the flash didn't answer";
    c.loaded = (int32_t)b;
    return 0;
}

/* The byte in `block` for sector s, offset o (its block loaded). */
static uint8_t *at(uint32_t s, uint32_t o) { return block + (s % DRIVE_BLOCK_SECTORS) * 512 + o; }

static bool to_83(const char *name, char out[11])
{
    memset(out, ' ', 11);
    int k = 0, i = 0;
    for (; name[i] && name[i] != '.'; i++) {
        if (k == 8) return false;
        char ch = name[i];
        out[k++] = ch >= 'a' && ch <= 'z' ? (char)(ch - 32) : ch;
    }
    if (k == 0) return false;
    if (name[i] == '.') {
        k = 8;
        for (i++; name[i]; i++) {
            if (k == 11) return false;
            char ch = name[i];
            out[k++] = ch >= 'a' && ch <= 'z' ? (char)(ch - 32) : ch;
        }
    }
    for (int j = 0; j < 11; j++)
        if (out[j] < ' ' || out[j] == '.' || out[j] == '/' || out[j] == '\\' || out[j] == '*' || out[j] == '?') return false;
    return true;
}

/* The FAT entry of a cluster, from FAT copy 0. */
static bool fat_entry(uint16_t cluster, uint16_t *v)
{
    uint32_t s = c.d.reserved + cluster / 256u;
    if (!engine_drive_read(s, sector)) return false;
    *v = le16(sector + (cluster % 256u) * 2);
    return true;
}

/* The clusters this writer may use, from lowest to one before past: their data and FAT entries
 * inside the window (not the FAT sectors in block 0, nothing past the chip). c.d is read. */
static void window(uint32_t *lowest, uint32_t *past)
{
    *lowest = DRIVE_FIRST_BLOCK * DRIVE_BLOCK_SECTORS > c.d.reserved ? (DRIVE_FIRST_BLOCK * DRIVE_BLOCK_SECTORS - c.d.reserved) * 256u : 2;
    if (*lowest < 2) *lowest = 2;
    *past = c.d.clusters + 2;
    uint32_t fits = (DRIVE_CHIP_SECTORS - c.d.data_sector) / c.d.per_cluster + 2;
    if (fits < *past) *past = fits;
}

static uint32_t cluster_sector(uint16_t cluster);
static bool fat_entry(uint16_t cluster, uint16_t *v);

/* Bytes in whole free blocks inside the window: what files can still take. -1: unreadable. */
int32_t drive_free_bytes(void)
{
    if (drive_info(&c.d) || c.d.fat_bits != 16 || c.d.per_cluster > DRIVE_BLOCK_SECTORS || DRIVE_BLOCK_SECTORS % c.d.per_cluster)
        return -1;
    uint32_t lowest, past, per_block = DRIVE_BLOCK_SECTORS / c.d.per_cluster, run = 0, blocks = 0;
    window(&lowest, &past);
    for (uint32_t k = lowest; k < past; k++) {
        uint16_t v;
        if (!fat_entry((uint16_t)k, &v)) return -1;
        if (v != 0) run = 0;
        else if (run > 0 || cluster_sector((uint16_t)k) % DRIVE_BLOCK_SECTORS == 0) run++;
        if (run == per_block) {
            blocks++;
            run = 0;
        }
    }
    return (int32_t)(blocks * DRIVE_BLOCK);
}

const char *drive_create_begin(const char *name, uint32_t size, uint32_t keep_free)
{
    c.open = false;
    c.loaded = -1;
    const char *why = drive_info(&c.d);
    if (why) return why;
    if (c.d.fat_bits != 16) return "not a FAT16 volume";
    if (!to_83(name, c.name)) return "not an 8.3 name";
    if (size == 0) return "an empty file";

    /* The root directory: no file of this name, and the first free entry. Writing it rewrites its
     * whole block, so the root has to be inside the window. */
    if (!drive_block_allowed(c.d.root_sector / DRIVE_BLOCK_SECTORS) ||
        !drive_block_allowed((c.d.data_sector - 1) / DRIVE_BLOCK_SECTORS))
        return "the root directory is outside the drive's window";
    bool found_free = false, end = false, at_end = false;
    for (uint32_t s = 0; s < (uint32_t)c.d.root_entries / 16 && !end; s++) {
        if (!engine_drive_read(c.d.root_sector + s, sector)) return "the flash didn't answer";
        for (int e = 0; e < 16; e++) {
            const uint8_t *p = sector + e * 32;
            if (p[0] == 0) end = true;
            if (end || p[0] == 0xE5) {
                if (!found_free) {
                    found_free = true;
                    at_end = end;
                    c.dir_sector = c.d.root_sector + s;
                    c.dir_index = (uint8_t)e;
                }
                if (end) break;
                continue;
            }
            if (p[11] != 0x0F && memcmp(p, c.name, 11) == 0) return "a file of that name is already there";
        }
    }
    if (!found_free) return "the root directory is full";
    /* An end marker taken: the entry after it has to be one too, so the directory still ends there. */
    uint32_t next = (c.dir_sector - c.d.root_sector) * 16 + c.dir_index + 1;
    if (at_end && next < c.d.root_entries) {
        if (!engine_drive_read(c.d.root_sector + next / 16, sector)) return "the flash didn't answer";
        if (sector[(next % 16) * 32] != 0) return "the root directory doesn't end cleanly";
    }

    /* A run of free clusters whose data and FAT entries are all inside the window: the FAT sectors
     * in block 0 (clusters 0 to 256 x (8 - reserved) - 1) and the sectors past the chip are left
     * alone, whatever the volume says. And whole free blocks of them, from a block's start to a
     * block's end, so the erases before the data never touch another file's sectors. */
    if (c.d.per_cluster > DRIVE_BLOCK_SECTORS || DRIVE_BLOCK_SECTORS % c.d.per_cluster) return "clusters this writer doesn't fit in blocks";
    uint32_t per_cluster_bytes = 512u * c.d.per_cluster, per_block = DRIVE_BLOCK_SECTORS / c.d.per_cluster;
    uint32_t file = (size + per_cluster_bytes - 1) / per_cluster_bytes;
    uint32_t need = (file + per_block - 1) / per_block * per_block;
    uint32_t lowest, past;
    window(&lowest, &past);
    if (keep_free) {
        /* Room left for what matters more (an update.bin) after this file. */
        struct drive_info d = c.d;
        int32_t room = drive_free_bytes();
        c.d = d;
        if (room < 0) return "the flash didn't answer";
        if ((uint32_t)room < need * per_cluster_bytes + keep_free) return "no room on the drive (some is kept free for firmware updates)";
    }
    uint32_t run = 0;
    for (uint32_t k = lowest; k < past && run < need; k++) {
        uint16_t v;
        if (!fat_entry((uint16_t)k, &v)) return "the flash didn't answer";
        if (v != 0) {
            run = 0;
        } else if (run > 0) {
            run++;
        } else if (cluster_sector((uint16_t)k) % DRIVE_BLOCK_SECTORS == 0) {
            run = 1;  /* a run starts at a block's start only */
            c.first = (uint16_t)k;
        }
    }
    if (run < need) return "no room on the drive";
    c.clusters = (uint16_t)file;  /* the chain; the rest of its last block stays free */
    if (c.d.fats > 1) {
        /* The other copies' sectors must be in the window too. */
        uint32_t last = c.d.reserved + (uint32_t)(c.d.fats - 1) * c.d.fat_sectors + (c.first + need - 1) / 256u;
        if (last >= DRIVE_CHIP_SECTORS) return "the FAT is outside the drive's window";
    }
    c.size = size;
    c.got = 0;
    c.crc = 0;
    c.open = true;
    return 0;
}

const char *drive_create_write(const uint8_t *data, uint32_t n)
{
    if (!c.open) return "no file being written";
    if (n > c.size - c.got) return fail("more bytes than the file has");
    c.crc = storage_crc32(c.crc, data, n);
    while (n) {
        uint32_t s = cluster_sector(c.first) + c.got / 512, o = c.got % 512;
        const char *why = load(s / DRIVE_BLOCK_SECTORS);
        if (why) return fail(why);
        uint32_t k = 512 - o < n ? 512 - o : n;
        memcpy(at(s, o), data, k);
        data += k;
        n -= k;
        c.got += k;
    }
    return 0;
}

const char *drive_create_finish(uint32_t crc)
{
    if (!c.open) return "no file being written";
    if (c.got != c.size) return fail("not all the bytes came");
    if (c.crc != crc) return fail("the bytes didn't arrive whole (CRC)");
    const char *why = store();
    if (why) return fail(why);

    /* The bytes, read back from the chip. */
    uint32_t check = 0;
    for (uint32_t done = 0; done < c.size; done += 512) {
        if (!engine_drive_read(cluster_sector(c.first) + done / 512, sector)) return fail("the flash didn't answer");
        check = storage_crc32(check, sector, c.size - done < 512 ? c.size - done : 512);
    }
    if (check != crc) return fail("the file didn't read back as written");

    /* The chain, in each FAT copy, once all its entries are seen to be still free. */
    for (uint32_t f = 0; f < c.d.fats; f++)
        for (uint32_t k = c.first; k < (uint32_t)c.first + c.clusters; k++) {
            if (!engine_drive_read(c.d.reserved + f * c.d.fat_sectors + k / 256u, sector)) return fail("the flash didn't answer");
            if (le16(sector + (k % 256u) * 2)) return fail("the free clusters were taken meanwhile");
        }
    for (uint32_t f = 0; f < c.d.fats; f++) {
        uint32_t base = c.d.reserved + f * c.d.fat_sectors;
        for (uint32_t k = c.first; k < (uint32_t)c.first + c.clusters; k++) {
            uint32_t s = base + k / 256u;
            if ((why = load(s / DRIVE_BLOCK_SECTORS))) return fail(why);
            uint8_t *e = at(s, (k % 256u) * 2);
            uint16_t next = k + 1 < (uint32_t)c.first + c.clusters ? (uint16_t)(k + 1) : 0xFFFF;
            e[0] = (uint8_t)next;
            e[1] = (uint8_t)(next >> 8);
        }
        if ((why = store())) return fail(why);
    }

    /* The entry: a plain file, dated 1980-01-01 (no clock), its first cluster and size. */
    if ((why = load(c.dir_sector / DRIVE_BLOCK_SECTORS))) return fail(why);
    uint8_t *e = at(c.dir_sector, c.dir_index * 32u);
    memset(e, 0, 32);
    memcpy(e, c.name, 11);
    e[11] = 0x20;
    e[16] = e[18] = 0x21;  /* created, accessed */
    e[24] = 0x21;          /* modified */
    e[26] = (uint8_t)c.first;
    e[27] = (uint8_t)(c.first >> 8);
    for (int i = 0; i < 4; i++) e[28 + i] = (uint8_t)(c.size >> (8 * i));
    if ((why = store())) return fail(why);
    c.open = false;
    return 0;
}

/* ---- reading and deleting a file ---- */

/* The root entry of an 8.3 name: its sector and index, and a copy. */
static bool find_entry(const char *name, uint32_t *at_sector, int *at_index, uint8_t entry[32])
{
    char want[11];
    if (!to_83(name, want) || drive_info(&c.d)) return false;
    for (uint32_t s = 0; s < (uint32_t)c.d.root_entries / 16; s++) {
        if (!engine_drive_read(c.d.root_sector + s, sector)) return false;
        for (int e = 0; e < 16; e++) {
            const uint8_t *p = sector + e * 32;
            if (p[0] == 0) return false;
            if (p[0] == 0xE5 || p[11] == 0x0F || (p[11] & 0x18)) continue;  /* deleted, long name, label, folder */
            if (memcmp(p, want, 11) == 0) {
                *at_sector = c.d.root_sector + s;
                *at_index = e;
                memcpy(entry, p, 32);
                return true;
            }
        }
    }
    return false;
}

bool drive_has(const char *name)
{
    uint32_t s;
    int e;
    uint8_t entry[32];
    return find_entry(name, &s, &e, entry);
}

int32_t drive_read_file(const char *name, void (*out)(const uint8_t *p, uint32_t n))
{
    uint32_t s;
    int e;
    uint8_t entry[32];
    if (!find_entry(name, &s, &e, entry)) return -1;
    uint32_t size = le32(entry + 28), sent = 0;
    uint16_t cl = le16(entry + 26);
    uint32_t lowest, past;
    window(&lowest, &past);
    (void)lowest;
    /* Along the chain, a sector at a time; anything broken reads as erased flash, so exactly size
     * bytes go out whatever happens (the host reads by length). */
    for (uint32_t guard = 0; sent < size && guard < past; guard++) {
        bool ok = cl >= 2 && cl < past;
        for (uint32_t k = 0; k < c.d.per_cluster && sent < size; k++) {
            if (!ok || !engine_drive_read(cluster_sector(cl) + k, sector)) memset(sector, 0xFF, sizeof sector);
            uint32_t n = size - sent < 512 ? size - sent : 512;
            out(sector, n);
            sent += n;
        }
        uint16_t next;
        if (!ok || !fat_entry(cl, &next)) {
            cl = 0;
        } else {
            cl = next;
        }
    }
    memset(sector, 0xFF, sizeof sector);
    while (sent < size) {
        uint32_t n = size - sent < 512 ? size - sent : 512;
        out(sector, n);
        sent += n;
    }
    return (int32_t)size;
}

const char *drive_delete(const char *name)
{
    uint32_t s;
    int e;
    uint8_t entry[32];
    if (!find_entry(name, &s, &e, entry)) return "no such file";
    if (entry[11] & 0x07) return "a read-only, hidden or system file: delete it on the Mac";
    if (c.d.fat_bits != 16) return "not a FAT16 volume";
    /* Its chain, all inside the window: only a file this firmware wrote, never one whose FAT entries
     * are in block 0 (macOS's and the stock firmware's files are below). */
    uint32_t lowest, past;
    window(&lowest, &past);
    uint16_t first = le16(entry + 26), cl = first, chain = 0;
    uint32_t size = le32(entry + 28);
    if (size || first) {
        for (;;) {
            if (cl < lowest || cl >= past) return "a file this firmware didn't write: delete it on the Mac";
            uint16_t next;
            if (!fat_entry(cl, &next)) return "the flash didn't answer";
            chain++;
            if (next >= 0xFFF8) break;
            if (chain > past) return "its chain is damaged: check the drive on the Mac";
            cl = next;
        }
    }
    if (!drive_block_allowed(s / DRIVE_BLOCK_SECTORS)) return "the root directory is outside the drive's window";
    c.open = false;
    c.loaded = -1;
    /* The entry first: a power loss after it leaves lost clusters, never an entry on free ones. */
    const char *why = load(s / DRIVE_BLOCK_SECTORS);
    if (why) return why;
    *at(s, (uint32_t)e * 32) = 0xE5;
    if ((why = store())) return why;
    /* Then the chain, in each FAT copy. */
    for (uint32_t f = 0; f < c.d.fats && (size || first); f++) {
        cl = first;
        for (uint16_t k = 0; k < chain; k++) {
            uint32_t fs = c.d.reserved + f * c.d.fat_sectors + cl / 256u;
            if ((why = load(fs / DRIVE_BLOCK_SECTORS))) return why;
            uint8_t *p = at(fs, (cl % 256u) * 2);
            uint16_t next = (uint16_t)(p[0] | p[1] << 8);
            p[0] = p[1] = 0;
            cl = next;
        }
        if ((why = store())) return why;
    }
    return 0;
}
