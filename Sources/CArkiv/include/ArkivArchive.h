#ifndef ARKIV_ARCHIVE_H
#define ARKIV_ARCHIVE_H
#include <stdint.h>
#include <stddef.h>

typedef struct arkiv_cancel arkiv_cancel;
arkiv_cancel *arkiv_cancel_new(void);
void arkiv_cancel_set(arkiv_cancel *token);
void arkiv_cancel_free(arkiv_cancel *token);

typedef struct {
    uint64_t max_entries;
    uint64_t max_bytes;
} arkiv_limits;
/* Callback strings are borrowed and valid only during the callback. */
typedef int (*arkiv_entry_callback)(void *, int64_t, const char *, int64_t, int);
typedef void (*arkiv_warning_callback)(void *, const char *, const char *);
typedef void (*arkiv_progress_callback)(void *, uint64_t, uint64_t);
/* Split 7z volume set. Caller owns private output parent. 10 missing, 6 incomplete/corrupt, 8 unsupported. */
typedef struct arkiv_volumes arkiv_volumes;
int arkiv_volumes_reconstruct(const char *, const char *, uint64_t, arkiv_cancel *, arkiv_progress_callback, void *, arkiv_volumes **, char *, size_t);
int arkiv_volumes_validate(arkiv_volumes *, arkiv_cancel *, char *, size_t);
uint64_t arkiv_volumes_size(arkiv_volumes *);
void arkiv_volumes_free(arkiv_volumes *);
unsigned arkiv_volumes_count(arkiv_volumes *);
/* Read-only multipart RAR (.partN.rar, new-style numbering, 1-128 volumes). Every volume is pinned
   and header-checked; nothing is concatenated. 10 missing volume (exact name), 6 damaged/inconsistent,
   8 unsupported (encryption, solid, legacy .rar/.r00 numbering, ambiguous names), 2 cancelled. */
int arkiv_rar_volumes_open(const char *, uint64_t, arkiv_limits, arkiv_cancel *, arkiv_volumes **, char *, size_t);
/* 1 if the name is <stem>.partN.rar; 1 if the file's RAR main header is (or may be) a volume. */
int arkiv_rar_volume_name(const char *);
int arkiv_rar_volume_candidate(const char *);
/* 4 or 5 for an opened RAR set, else 0. */
int arkiv_rar_volumes_version(arkiv_volumes *);
typedef void (*arkiv_metadata_callback)(void *, const char *, int64_t, double, const char *, int, int64_t, int64_t, int64_t);
/* Decode every entry with the system libarchive RAR reader; verify sizes and CRC32 independently.
   output NULL streams to a discard sink (Test). Results as arkiv_test, plus 11 when a CRC is absent. */
int arkiv_rar_volumes_decode(arkiv_volumes *, const char *, arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *,
                             arkiv_metadata_callback, void *, char *, size_t);

/* Return 0 success, 1 error, 2 cancellation. Error buffer never contains archive data. */
int arkiv_list_metadata(const char *, arkiv_limits, arkiv_cancel *, arkiv_entry_callback, void *, char *, size_t, char *, size_t);
int arkiv_list(const char *, arkiv_limits, arkiv_cancel *, arkiv_entry_callback, void *, char *, size_t);
/* Root must be a private, caller-owned directory. Never overwrites. IDs are sorted, unique archive ordinals;
   NULL IDs means all entries. Symlinks are preserved without traversal; hardlinks target only extracted regular files.
   Unsupported special entries are skipped. The warning variant reports each skipped entry. */
int arkiv_extract(const char *, const char *, const int64_t *, size_t, arkiv_limits,
                 arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_extract_with_warnings(const char *, const char *, const int64_t *, size_t, arkiv_limits,
                 arkiv_cancel *, arkiv_progress_callback, arkiv_warning_callback, void *, char *, size_t);
int arkiv_extract_promised(const char *, const char *, const int64_t *, size_t, arkiv_limits,
                 arkiv_cancel *, arkiv_progress_callback, arkiv_warning_callback, void *, char *, size_t);
/* Test streams all payload into a discard sink. 0 OK, 2 cancelled, 4 password required,
   5 wrong password or encrypted damage, 6 corrupt, 7 CRC error, 8 unsupported method,
   9 warning: format has no payload checksum. 1 operational/security error. */
int arkiv_test(const char *, const char *, arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
/* Read-only policy on a pinned original. Bits match arkiv_seven_policy;
   never authorizes a commit. Password is borrowed for this operation only. */
int arkiv_inspect_seven_policy(const char *, const char *, uint32_t *, arkiv_cancel *);
const char *arkiv_backend_version(void);

/* Publish validated output beside its private staging directory. Never replaces or
   merges existing items. 3 = conflict. On failure, published counts committed
   top-level items; remaining output stays in staging for recovery. */
int arkiv_publish_extracted(const char *parent, const char *staging, const char *name,
                           int here, arkiv_cancel *, size_t *published, char *, size_t);

/* Publish one selected archive path to the exact promised filename, atomically and exclusively. */
int arkiv_prepare_promise_staging(const char *, const char *, char *, size_t);
int arkiv_publish_promised(const char *, const char *, const char *, const char *, arkiv_cancel *, char *, size_t);

/* Transactional ZIP creation. sources are absolute paths; stage/name are single components.
   3 means publication conflict. Compression: 0 Store, 1 Deflate. */
int arkiv_create_zip(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, int,
                     arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);

int arkiv_create_zip_at(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, int,
 arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t, const char *);
int arkiv_create_archive(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, int,
 arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t, int, const char *, int);
const char *arkiv_seven_loaded_library(void);
int arkiv_is_seven(const char *);
/* Content-only candidate detection; inspection still decides validity. */
int arkiv_archive_candidate(const char *);
int arkiv_unlock_seven(const char *, const char *, const char *, arkiv_cancel *);

/* Conservative ZIP32 mutation; transaction owns pinned source and parent descriptors. */
typedef struct arkiv_zip_transaction arkiv_zip_transaction;
arkiv_zip_transaction *arkiv_seven_encrypted_begin(const char *, const char *, arkiv_cancel *, char *, size_t);
int arkiv_seven_prepare_replace_encrypted(arkiv_zip_transaction *, const char *, const char *const *, size_t, size_t, const char *, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_seven_prepare_add_encrypted(arkiv_zip_transaction *, const char *, const char *, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_seven_prepare_delete_encrypted(arkiv_zip_transaction *, const char *const *, const unsigned char *, size_t, const char *, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_seven_prepare_rename_encrypted(arkiv_zip_transaction *, const char *const *, const char *const *, size_t, const char *, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
/* Plain single-volume non-solid 7z root additions use the same commit/end. */
int arkiv_seven_prepare_replace(arkiv_zip_transaction *, const char *, const char *const *, size_t, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_seven_prepare_delete(arkiv_zip_transaction *, const char *const *, const unsigned char *, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_seven_prepare_rename(arkiv_zip_transaction *, const char *const *, const char *const *, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
arkiv_zip_transaction *arkiv_seven_begin(const char *, char *, size_t);
int arkiv_seven_prepare(arkiv_zip_transaction *, const char *, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
arkiv_zip_transaction *arkiv_zip_begin(const char *, char *, size_t);
void arkiv_zip_end(arkiv_zip_transaction *);
int arkiv_zip_prepare(arkiv_zip_transaction *, const char *, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_zip_commit(arkiv_zip_transaction *, arkiv_cancel *, char *, size_t);


int arkiv_zip_prepare_delete(arkiv_zip_transaction *, const unsigned char *, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);


int arkiv_zip_replacement_method(arkiv_zip_transaction *, size_t, size_t, const char *);
int arkiv_zip_prepare_replace(arkiv_zip_transaction *, const char *, size_t, size_t, const char *, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_zip_prepare_rename(arkiv_zip_transaction *, const char *const *, const char *const *, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);

/* Private Open workspaces; locks protect live sessions from crash recovery. */
typedef struct arkiv_open_workspace arkiv_open_workspace;
arkiv_open_workspace *arkiv_open_workspace_new(const char *, const char *);
const char *arkiv_open_workspace_path(arkiv_open_workspace *);
int arkiv_open_workspace_attempt(arkiv_open_workspace *, const char *);
void arkiv_open_workspace_discard(arkiv_open_workspace *, const char *);
int arkiv_open_workspace_regular(arkiv_open_workspace *, const char *);
void arkiv_open_workspace_free(arkiv_open_workspace *);
void arkiv_open_sweep(const char *);
int arkiv_cancel_is_set(arkiv_cancel *);

int arkiv_zip_prepare_subtree(arkiv_zip_transaction *, const char *, const unsigned char *, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_create_zip_folder(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, int, arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t, const char *, int);

int arkiv_zip_prepare_merge(arkiv_zip_transaction *, const char *, const int64_t *, size_t, const unsigned char *, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);


/* Operation-local regular-file source pin; no-follow path revalidation. */
typedef struct arkiv_file_pin arkiv_file_pin;
arkiv_file_pin *arkiv_file_pin_begin(const char *);
int arkiv_file_pin_valid(arkiv_file_pin *);
void arkiv_file_pin_end(arkiv_file_pin *);
int arkiv_create_zip_files(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, const int *, arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);
int arkiv_zip_prepare_selected(arkiv_zip_transaction *, const char *, const int64_t *, size_t, size_t, const char *, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);

int arkiv_zip_modification_time(arkiv_zip_transaction *, size_t, size_t, const char *, int64_t *);
int arkiv_file_pin_mtime(arkiv_file_pin *, int64_t *, int32_t *);

int arkiv_create_archive_preset(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, int,
 arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t, int, const char *, int, int);
uint64_t arkiv_seven_creation_memory(unsigned, uint32_t, unsigned, uint64_t);
int arkiv_create_archive_advanced(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, int,
 arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t, int, const char *, int, int, uint32_t, unsigned);
uint64_t arkiv_seven_solid_memory(unsigned, uint32_t, unsigned, uint64_t, int, uint64_t);
int arkiv_create_archive_split(const char *const *, size_t, const char *, const char *, const char *, char *, size_t,
    arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t,
    const char *, int, int, uint32_t, unsigned, int, uint64_t, uint64_t);
int arkiv_create_archive_solid(const char *const *, size_t, const char *, const char *, const char *, char *, size_t, int,
 arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t, int, const char *, int, int, uint32_t, unsigned, int, uint64_t);
int arkiv_seven_metadata(int, const char *, uint32_t *, char *, size_t);
int arkiv_zip_encryption(const char *);
int arkiv_unlock_zip_aes(const char *, const char *, const char *, arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *);
int arkiv_zip_aes_entries(const char *, arkiv_metadata_callback, void *);
int arkiv_entry_metadata(const char *, arkiv_metadata_callback, void *);
int arkiv_seven_entries(int, const char *, arkiv_metadata_callback, void *);
int arkiv_archive_is_tar(const char *path);
int arkiv_compression_kind(const char *path);
int arkiv_decompress_tar(const char *path, const char *output, uint64_t limit, arkiv_cancel *token);

/* TAR creation: codec 0=plain, 1=gzip, 2=bzip2, 3=XZ. Fixed bounded settings. */
int arkiv_create_tar(const char *const *, size_t, const char *, const char *, const char *,
                    char *, size_t, int, arkiv_limits, arkiv_cancel *, arkiv_progress_callback,
                    void *, char *, size_t);
int arkiv_compress_tar_fd(int, int, int, uint64_t, arkiv_cancel *);

/* Shared bounded single-stream codecs; no implied TAR container. */
int arkiv_decompress_stream(const char *, const char *, uint64_t, arkiv_cancel *);
int arkiv_decompress_stream_progress(const char *, const char *, uint64_t, arkiv_cancel *, arkiv_progress_callback, void *);
int arkiv_compress_stream_fd(int, int, int, uint64_t, arkiv_cancel *, arkiv_progress_callback, void *);
int arkiv_tar_terminated(const char *);
int arkiv_tar_candidate(const char *);
int arkiv_file_pin_descriptor(arkiv_file_pin *);
int arkiv_copy_regular(const char *, const char *, const char *, uint64_t, arkiv_cancel *, arkiv_progress_callback, void *);
int arkiv_create_stream(const char *, const char *, const char *, const char *, char *, size_t, int,
                        arkiv_limits, arkiv_cancel *, arkiv_progress_callback, void *, char *, size_t);

/* Checksum evidence from the same pinned, fully decoded stream: 0 absent, 1 verified. */
int arkiv_decompress_stream_inspect(const char *, const char *, uint64_t, arkiv_cancel *, arkiv_progress_callback, void *, int *);

#endif
