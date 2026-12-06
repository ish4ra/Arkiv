#ifndef ARKIV_RAR_H
#define ARKIV_RAR_H
#include "ArkivArchive.h"
/* Header evidence only; payload decoding remains exclusively in libarchive.
   split: 1 continues from the previous volume, 2 continues in the next one.
   name_crc/name_length/unpacked identify the parts of one split file. */
typedef struct { int64_t packed, crc, mode, attributes; unsigned method, version, directory;
                 int64_t unpacked; uint32_t name_crc; unsigned name_length, split; } arkiv_rar_item;
/* 0 valid/non-RAR, 2 cancelled, 6 corrupt, 8 unsupported, 10 multipart.
   missing_checksum means a complete decode must report Warning, not CRC success. */
int arkiv_rar_scan(int fd, arkiv_limits, arkiv_cancel *, int *version, int *missing_checksum,
                   arkiv_rar_item **items, size_t *count);
/* One member of a .partN.rar set. first: the set's first volume; numbered/number:
   the volume's own 0-based index when recorded; next: more volumes follow. */
typedef struct { int first, numbered, next; uint64_t number; } arkiv_rar_volume;
/* info NULL: arkiv_rar_scan. Otherwise volume/split flags are evidence, not
   rejection; encryption, solid, legacy numbering and other headers still reject. */
int arkiv_rar_scan_volume(int fd, arkiv_limits, arkiv_cancel *, arkiv_rar_volume *info, int *version,
                          int *missing_checksum, arkiv_rar_item **items, size_t *count);
/* Validated multipart RAR set (ArkivVolumes.c), for the libarchive decoder. */
int arkiv_volumes_fd(arkiv_volumes *, unsigned);
uint64_t arkiv_volumes_part_size(arkiv_volumes *, unsigned);
const arkiv_rar_item *arkiv_volumes_rar_items(arkiv_volumes *, size_t *count, int *missing_checksum);
#endif
