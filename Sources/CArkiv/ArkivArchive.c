#include "ArkivArchive.h"
#include "ArkivRAR.h"
#include "../CArkivSeven/include/ArkivSeven.h"
#include "vendor/archive.h"
#include "vendor/archive_entry.h"
#include <errno.h>
#include <zlib.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

struct arkiv_cancel { atomic_int value; };
arkiv_cancel *arkiv_cancel_new(void) {
    arkiv_cancel *p = malloc(sizeof(*p));
    if (p) atomic_init(&p->value, 0);
    return p;
}
void arkiv_cancel_set(arkiv_cancel *p) { if (p) atomic_store(&p->value, 1); }
void arkiv_cancel_free(arkiv_cancel *p) { free(p); }
int arkiv_cancel_is_set(arkiv_cancel *p) { return p && atomic_load(&p->value); }
static int cancelled(arkiv_cancel *p) { return p && atomic_load(&p->value); }
const char *arkiv_backend_version(void) { return archive_version_string(); }
static int fail(char *error, size_t capacity, const char *message) {
    if (error && capacity) snprintf(error, capacity, "%s", message);
    return 1;
}

/* Deliberately register only in-process filters and the initial candidate formats.
   Never enable libarchive's external-program filter fallback. */
static struct archive *reader(const char *path, arkiv_cancel *token) {
    /* libarchive accepts a RAR signature alone as an empty archive. Every RAR
       needs an archive header after its 7/8-byte signature; reject truncation. */
    struct stat st;
    if (stat(path, &st) == 0 && st.st_size >= 7 && st.st_size <= 8) {
        unsigned char signature[8];
        int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0) return NULL;
        ssize_t n = read(fd, signature, sizeof(signature)); close(fd);
        if (n >= 7 && !memcmp(signature, "Rar!\x1a\x07", 6) &&
            (signature[6] == 0 || signature[6] == 1)) return NULL;
    }
    int rarfd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK),version=0,missing=0;size_t count=0;
    if(rarfd<0)return NULL;
    int policy=arkiv_rar_scan(rarfd,(arkiv_limits){100000,20ULL<<30},token,&version,&missing,NULL,&count);
    close(rarfd);if(policy)return NULL;
    struct archive *a = archive_read_new();
    if (!a) return NULL;
    archive_read_support_filter_none(a);
    archive_read_support_format_zip(a);
    archive_read_support_format_tar(a);
    archive_read_support_format_7zip(a);
    /* Do not let the bidder discover embedded SFX RAR past envelope admission. */
    if (version) { archive_read_support_format_rar(a); archive_read_support_format_rar5(a); }
    if (archive_read_open_filename(a, path, 65536) != ARCHIVE_OK) {
        archive_read_free(a); return NULL;
    }
    return a;
}

/* Strict relative paths. Backslashes/colons also reject foreign absolute/device paths.
   No ambiguous normalization: reject dot components and empty interior components. */
static int safe_path(const char *path) {
    if (!path || !*path || *path == '/' || strlen(path) > 4096) return 0;
    const char *part = path;
    for (const char *p = path;; p++) {
        if (*p == '\\' || *p == ':' || ((unsigned char)*p < 32 && *p)) return 0;
        if (*p == '/' || !*p) {
            size_t n = (size_t)(p - part);
            if (!n || (n == 1 && part[0] == '.') ||
                (n == 2 && part[0] == '.' && part[1] == '.')) return 0;
            if (!*p || !p[1]) return 1;
            part = p + 1;
        }
    }
}
static int entry_kind(struct archive_entry *e) {
    if (archive_entry_hardlink(e)) return 4;
    if (archive_entry_symlink(e)) return 3;
    if (archive_entry_filetype(e) == AE_IFREG) return 1;
    if (archive_entry_filetype(e) == AE_IFDIR) return 2;
    return 0;
}
int arkiv_list_metadata(const char *path, arkiv_limits limits, arkiv_cancel *token,
              arkiv_entry_callback callback, void *context, char *error, size_t capacity, char *format, size_t format_capacity) {
    if (cancelled(token)) return 2;
    struct archive *a = reader(path, token);
    if (!a) return fail(error, capacity, "Cannot read archive: unsupported, encrypted, corrupt, or inaccessible.");
    struct archive_entry *e;
    int status, result = 0;
    uint64_t count = 0;
    while ((status = archive_read_next_header(a, &e)) == ARCHIVE_OK) {
        if (cancelled(token)) { result = 2; break; }
        if (count >= limits.max_entries) { result = fail(error, capacity, "Archive entry limit exceeded."); break; }
        /* Encrypted ZIPs enter through authenticated unlock, never the generic
           listing path (including ZIP64/SFX layouts outside AES admission). */
        if (archive_entry_is_encrypted(e) > 0) { result = fail(error, capacity, "Encrypted entries require supported authenticated unlock."); break; }
        const char *name = archive_entry_pathname_utf8(e);
        if (!name || !safe_path(name)) { result = fail(error, capacity, "Unsafe or invalid archive path."); break; }
        if (callback && callback(context, (int64_t)count, name, archive_entry_size(e), entry_kind(e))) {
            result = fail(error, capacity, "Archive listing was rejected."); break;
        }
        count++;
        if (archive_read_data_skip(a) != ARCHIVE_OK) { result = fail(error, capacity, "Cannot skip damaged archive entry."); break; }
    }
    if (!result && cancelled(token)) result = 2;
    if (!result && status != ARCHIVE_EOF) result = fail(error, capacity, "Archive header is damaged or unsupported.");
    if (!result && format && format_capacity) snprintf(format,format_capacity,"%s",archive_format_name(a)?archive_format_name(a):"");
    archive_read_free(a);
    return result;
}

int arkiv_list(const char *path, arkiv_limits limits, arkiv_cancel *token, arkiv_entry_callback callback, void *context, char *error, size_t capacity) {
 return arkiv_list_metadata(path,limits,token,callback,context,error,capacity,NULL,0);
}

/* Walk from an already-open root, refusing symlinks at EVERY component.
   The caller owns a private root; created links are never traversed. */
static int open_output(int root, const char *name, int directory) {
    char *copy = strdup(name);
    if (!copy) return -1;
    size_t length = strlen(copy);
    if (length && copy[length - 1] == '/') copy[length - 1] = 0;
    int parent = dup(root), result = -1;
    if (parent < 0) { free(copy); return -1; }
    char *part = copy;
    for (;;) {
        char *slash = strchr(part, '/');
        if (slash) *slash = 0;
        if (slash || directory) {
            if (mkdirat(parent, part, 0700) != 0 && errno != EEXIST) break;
            int next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (next < 0) break;
            close(parent); parent = next;
            if (!slash) { result = parent; parent = -1; break; }
            part = slash + 1;
        } else {
            result = openat(parent, part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
            break;
        }
    }
    if (parent >= 0) close(parent);
    free(copy);
    return result;
}
/* Resolve the parent without following any archive-created symlink. */
static int output_parent(int root, const char *name, int create, char **leaf) {
    char *copy = strdup(name);
    if (!copy) return -1;
    size_t n = strlen(copy);
    if (n && copy[n - 1] == '/') copy[n - 1] = 0;
    int parent = dup(root);
    char *part = copy, *slash;
    while (parent >= 0 && (slash = strchr(part, '/'))) {
        *slash = 0;
        if (create && mkdirat(parent, part, 0700) && errno != EEXIST) { close(parent); parent = -1; break; }
        int next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        close(parent); parent = next; part = slash + 1;
    }
    *leaf = parent >= 0 ? strdup(part) : NULL;
    if (parent >= 0 && !*leaf) { close(parent); parent = -1; }
    free(copy); return parent;
}
struct extracted_item {
    char *name, *target;
    dev_t device; ino_t inode;
    int ready;
    struct extracted_item *next;
};
static void free_items(struct extracted_item *item) {
    while (item) { struct extracted_item *next = item->next; free(item->name); free(item->target); free(item); item = next; }
}
static int remember_item(struct extracted_item **items, const char *name, const char *target, int fd) {
    struct extracted_item *item = calloc(1, sizeof(*item));
    if (!item) return -1;
    item->name = strdup(name); item->target = target ? strdup(target) : NULL;
    struct stat st;
    if (!item->name || (target && !item->target) || (!target && fstat(fd, &st))) { free_items(item); return -1; }
    if (!target) { item->device = st.st_dev; item->inode = st.st_ino; item->ready = 1; }
    item->next = *items; *items = item; return 0;
}
static int finish_hardlinks(int root, struct extracted_item *items, arkiv_cancel *token,
                            arkiv_progress_callback progress, void *context, uint64_t *files, uint64_t total,
                            char *error, size_t capacity) {
    int pending, changed;
    uint64_t work = 0;
    do {
        pending = changed = 0;
        for (struct extracted_item *item = items; item; item = item->next) {
            if (cancelled(token)) return 2;
            if (item->ready) continue;
            pending++;
            struct extracted_item *source;
            for (source = items; source; source = source->next) {
                if (cancelled(token)) return 2;
                if (++work > 10000000) return fail(error, capacity, "Hardlink resolution work limit exceeded.");
                if (source->ready && !strcmp(source->name, item->target)) break;
            }
            if (!source) continue;
            char *src = NULL, *dst = NULL;
            int from = output_parent(root, source->name, 0, &src);
            int to = output_parent(root, item->name, 1, &dst);
            struct stat st;
            int bad = from < 0 || to < 0 || fstatat(from, src, &st, AT_SYMLINK_NOFOLLOW) ||
                !S_ISREG(st.st_mode) || st.st_dev != source->device || st.st_ino != source->inode;
            if (!bad) bad = linkat(from, src, to, dst, 0);
            if (from >= 0) close(from);
            if (to >= 0) close(to);
            free(src); free(dst);
            if (bad) return fail(error, capacity, "Hardlink output conflict or unsafe target.");
            item->ready = 1; item->device = source->device; item->inode = source->inode;
            changed++; (*files)++;
            if (progress) progress(context, *files, total);
        }
    } while (pending && changed);
    if (cancelled(token)) return 2;
    if (pending) return fail(error, capacity, "Hardlink target is missing, unselected, cyclic, or not an extracted regular file.");
    return 0;
}
static int selected(int64_t id, const int64_t *ids, size_t count) {
    if (!ids) return 1;
    size_t low = 0, high = count;
    while (low < high) {
        size_t mid = low + (high - low) / 2;
        if (ids[mid] == id) return 1;
        if (ids[mid] < id) low = mid + 1; else high = mid;
    }
    return 0;
}
struct selection_entry { char *name, *target; int64_t id; };
static int selection_compare(const void *a, const void *b) {
    return strcmp(((const struct selection_entry *)a)->name, ((const struct selection_entry *)b)->name);
}
/* Resolve selected hardlinks before extracting, so their data dependency can precede
   or follow the link in the archive. No unrelated file payload is materialized. */
static int selection_dependencies(const char *path, const int64_t *ids, size_t count,
                                  arkiv_limits limits, arkiv_cancel *token,
                                  int64_t **expanded, size_t *expanded_count, char *error, size_t capacity) {
    struct archive *a = reader(path, token);
    if (!a) return fail(error, capacity, "Cannot read archive dependencies.");
    struct selection_entry *entries = NULL;
    size_t used = 0; int result = 0, status; struct archive_entry *e;
    while ((status = archive_read_next_header(a, &e)) == ARCHIVE_OK) {
        if (cancelled(token)) { result = 2; break; }
        if (used >= limits.max_entries) { result = fail(error, capacity, "Archive entry limit exceeded."); break; }
        if (archive_entry_is_encrypted(e) > 0) { result = fail(error, capacity, "Encrypted entries require supported authenticated unlock."); break; }
        const char *name = archive_entry_pathname_utf8(e), *target = archive_entry_hardlink(e);
        if (!name) { result = fail(error, capacity, "Invalid archive path."); break; }
        struct selection_entry *next = realloc(entries, (used + 1) * sizeof(*entries));
        if (!next) { result = fail(error, capacity, "Cannot track archive dependencies."); break; }
        entries = next;
        entries[used] = (struct selection_entry){strdup(name), target ? strdup(target) : NULL, (int64_t)used};
        used++;
        if (!entries[used-1].name || (target && !entries[used-1].target)) { result = fail(error, capacity, "Cannot track archive dependencies."); break; }
        if (archive_read_data_skip(a) != ARCHIVE_OK) { result = fail(error, capacity, "Damaged archive data."); break; }
    }
    archive_read_free(a);
    if (!result && status != ARCHIVE_EOF) result = fail(error, capacity, "Cannot read archive dependencies.");
    unsigned char *wanted = NULL;
    int64_t *queue = NULL;
    struct selection_entry **by_id = NULL;
    if (!result) {
        wanted = calloc(used ? used : 1, 1); queue = malloc((used ? used : 1) * sizeof(*queue));
        by_id = malloc((used ? used : 1) * sizeof(*by_id));
        if (!wanted || !queue || !by_id) result = fail(error, capacity, "Cannot track selection.");
    }
    size_t tail = 0;
    if (!result) {
        qsort(entries, used, sizeof(*entries), selection_compare);
        for (size_t i = 0; i < used; i++) by_id[entries[i].id] = &entries[i];
        for (size_t i = 0; i < count; i++) {
            if ((uint64_t)ids[i] >= used) { result = fail(error, capacity, "Selected entry no longer exists."); break; }
            wanted[ids[i]] = 1; queue[tail++] = ids[i];
        }
        for (size_t head = 0; !result && head < tail; head++) {
            if (cancelled(token)) { result = 2; break; }
            const char *target = by_id[queue[head]]->target;
            if (!target) continue;
            struct selection_entry key = {(char *)target, NULL, 0};
            struct selection_entry *dependency = bsearch(&key, entries, used, sizeof(*entries), selection_compare);
            if (!dependency || !safe_path(target)) { result = fail(error, capacity, "Hardlink target is unavailable or unsafe."); break; }
            size_t position = (size_t)(dependency - entries);
            if ((position && !strcmp(entries[position-1].name, target)) ||
                (position + 1 < used && !strcmp(entries[position+1].name, target))) {
                result = fail(error, capacity, "Hardlink target is ambiguous."); break;
            }
            if (!wanted[dependency->id]) { wanted[dependency->id] = 1; queue[tail++] = dependency->id; }
        }
        if (!result) {
            size_t n = 0;
            for (size_t i = 0; i < used; i++) if (wanted[i]) queue[n++] = (int64_t)i;
            *expanded = queue; *expanded_count = n; queue = NULL;
        }
    }
    for (size_t i = 0; i < used; i++) { free(entries[i].name); free(entries[i].target); }
    free(entries); free(wanted); free(queue); free(by_id);
    return result;
}
static int extract_reporting(int dependencies, const char *path, const char *root_path, const int64_t *ids, size_t selected_count,
                 arkiv_limits limits, arkiv_cancel *token, arkiv_progress_callback progress,
                 arkiv_warning_callback warning, void *context, char *error, size_t capacity) {
    if (cancelled(token)) return 2;
    for (size_t i = 0; i < selected_count; i++) {
        if (ids[i] < 0) return fail(error, capacity, "Invalid selection.");
        if (i && ids[i] <= ids[i - 1]) return fail(error, capacity, "Selection must be sorted and unique.");
    }
    int64_t *expanded = NULL;
    if (ids && dependencies) {
        int dependency_result = selection_dependencies(path, ids, selected_count, limits, token,
            &expanded, &selected_count, error, capacity);
        if (dependency_result) return dependency_result;
        ids = expanded;
    }
    int root = open(root_path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (root < 0) { free(expanded); return fail(error, capacity, "Output directory is unavailable or unsafe."); }
    struct archive *a = reader(path, token);
    if (!a) { free(expanded); close(root); return fail(error, capacity, "Cannot read archive: unsupported, encrypted, corrupt, or inaccessible."); }
    int rfd=open(path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK),rv=0,rm=0;size_t rc=0;arkiv_rar_item *ri=NULL;
    int policy=rfd<0?6:arkiv_rar_scan(rfd,limits,token,&rv,&rm,&ri,&rc);if(rfd>=0)close(rfd);
    if(policy){free(expanded);archive_read_free(a);close(root);return policy;}
    struct archive_entry *e;
    int status, result = 0;
    uint64_t count = 0, total = 0, files = 0, found = 0;
    char buffer[65536];
    struct extracted_item *items = NULL;
    while ((status = archive_read_next_header(a, &e)) == ARCHIVE_OK) {
        if (cancelled(token)) { result = 2; break; }
        if (count >= limits.max_entries) { result = fail(error, capacity, "Archive entry limit exceeded."); break; }
        if(rv && count>=rc){result=6;break;}
        /* Check even unselected entries: skipping an encrypted item must not
           turn an unauthenticated mixed archive into a usable selection. */
        if (archive_entry_is_encrypted(e) > 0) { result = fail(error, capacity, "Encrypted entries require supported authenticated unlock."); break; }
        int wanted = selected((int64_t)count++, ids, selected_count);
        if (!wanted) {
            if (archive_read_data_skip(a) != ARCHIVE_OK) { result = fail(error, capacity, "Damaged archive data."); break; }
            continue;
        }
        found++;
        const char *name = archive_entry_pathname_utf8(e);
        int kind = entry_kind(e);
        if (!safe_path(name)) { result = fail(error, capacity, "Unsafe archive path."); break; }
        if (!kind) {
            if (warning) warning(context, name, "Unsupported special file was skipped.");
            if (archive_read_data_skip(a) != ARCHIVE_OK) { result = fail(error, capacity, "Damaged archive data."); break; }
            continue;
        }
        int64_t size = archive_entry_size(e);
        if (size < 0 || (uint64_t)size > limits.max_bytes - total) { result = fail(error, capacity, "Expanded size limit exceeded."); break; }
        if (kind == 3 || kind == 4) {
            if (kind == 3) {
                char *leaf = NULL;
                int parent = output_parent(root, name, 1, &leaf);
                int bad = parent < 0 || symlinkat(archive_entry_symlink(e), parent, leaf);
                if (parent >= 0) close(parent);
                free(leaf);
                if (bad) { result = fail(error, capacity, "Symlink output conflict or unsafe directory."); break; }
                files++;
                if (progress) progress(context, files, total);
            } else {
                const char *target = archive_entry_hardlink(e);
                if (!safe_path(target)) { result = fail(error, capacity, "Unsafe hardlink target."); break; }
                if (remember_item(&items, name, target, -1)) { result = fail(error, capacity, "Cannot track hardlink."); break; }
            }
            if (archive_read_data_skip(a) != ARCHIVE_OK) { result = fail(error, capacity, "Damaged archive data."); break; }
            continue;
        }
        int output = open_output(root, name, kind == 2);
        if (output < 0) { result = fail(error, capacity, "Output conflict, unsafe directory, or permission denied."); break; }
        uint32_t rar_crc=0;uint64_t entry_bytes=0;
        if (kind == 1) {
            for (;;) {
                if (cancelled(token)) { result = 2; break; }
                la_ssize_t n = archive_read_data(a, buffer, sizeof(buffer));
                if (n < 0) { result = fail(error, capacity, "Archive data is corrupt, encrypted, or unsupported (including CRC failure)."); break; }
                if (!n) break;
                if(rv){rar_crc=crc32(rar_crc,(const Bytef *)buffer,(uInt)n);entry_bytes+=(uint64_t)n;}
                if ((uint64_t)n > limits.max_bytes - total) { result = fail(error, capacity, "Expanded size limit exceeded."); break; }
                size_t offset = 0;
                while (offset < (size_t)n) {
                    ssize_t written = write(output, buffer + offset, (size_t)n - offset);
                    if (written < 0 && errno == EINTR) continue;
                    if (written <= 0) { result = fail(error, capacity, "Cannot write output; check disk space and permissions."); break; }
                    offset += (size_t)written;
                }
                if (result) break;
                total += (uint64_t)n;
                if (progress) progress(context, files, total);
            }
        }
        if(!result && rv && kind==1 && (entry_bytes!=(uint64_t)size || (ri[count-1].crc>=0 && rar_crc!=(uint32_t)ri[count-1].crc))) {
            result=7;fail(error,capacity,"RAR payload CRC or size does not match.");
        }
        if (!result && fchmod(output, (archive_entry_perm(e) & 0555) | (kind == 2 ? 0700 : 0600)))
            result = fail(error, capacity, "Cannot set safe output permissions.");
        if (!result && kind == 1 && remember_item(&items, name, NULL, output))
            result = fail(error, capacity, "Cannot track extracted file.");
        if (close(output) != 0 && !result) result = fail(error, capacity, "Cannot finish writing output.");
        if (result) break;
        files++;
        if (progress) progress(context, files, total);
    }
    if (!result && cancelled(token)) result = 2;
    if (!result && status != ARCHIVE_EOF) result = fail(error, capacity, "Archive is truncated, damaged, or unsupported.");
    if (!result && ids && found != selected_count) result = fail(error, capacity, "Selected entries no longer exist in the archive.");
    if (!result) result = finish_hardlinks(root, items, token, progress, context, &files, total, error, capacity);
    free_items(items);
    free(ri);
    free(expanded);
    archive_read_free(a);
    close(root);
    return result;
}
int arkiv_extract_with_warnings(const char *path, const char *root, const int64_t *ids, size_t count,
    arkiv_limits limits, arkiv_cancel *token, arkiv_progress_callback progress,
    arkiv_warning_callback warning, void *context, char *error, size_t capacity) {
    return extract_reporting(0, path, root, ids, count, limits, token, progress, warning, context, error, capacity);
}
int arkiv_extract_promised(const char *path, const char *root, const int64_t *ids, size_t count,
    arkiv_limits limits, arkiv_cancel *token, arkiv_progress_callback progress,
    arkiv_warning_callback warning, void *context, char *error, size_t capacity) {
    return extract_reporting(1, path, root, ids, count, limits, token, progress, warning, context, error, capacity);
}
int arkiv_extract(const char *path, const char *root_path, const int64_t *ids, size_t selected_count,
                  arkiv_limits limits, arkiv_cancel *token, arkiv_progress_callback progress,
                  void *context, char *error, size_t capacity) {
    return arkiv_extract_with_warnings(path, root_path, ids, selected_count, limits, token,
                                       progress, NULL, context, error, capacity);
}

#include <dirent.h>
#include <locale.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif
#ifdef __linux__
#include <sys/syscall.h>
#endif

/* Both platforms provide an atomic no-replace rename. Never substitute rename(),
   which could overwrite a file created after the conflict preflight. */
static int move_exclusive(int from, const char *source, int to, const char *destination) {
#ifdef __APPLE__
    return renameatx_np(from, source, to, destination, RENAME_EXCL);
#elif defined(__linux__) && defined(SYS_renameat2)
    return (int)syscall(SYS_renameat2, from, source, to, destination, 1 /* RENAME_NOREPLACE */);
#else
    errno = ENOTSUP;
    return -1;
#endif
}
static int component(const char *name) {
    return safe_path(name) && !strchr(name, '/');
}
int arkiv_publish_extracted(const char *parent_path, const char *staging, const char *name,
                           int here, arkiv_cancel *token, size_t *published, char *error, size_t capacity) {
    *published = 0;
    if (!component(staging) || !component(name) || !strcmp(staging, name))
        return fail(error, capacity, "Invalid output folder name.");
    if (cancelled(token)) return 2;
    int parent = open(parent_path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (parent < 0) return fail(error, capacity, "Destination directory is unavailable or unsafe.");
    int source = openat(parent, staging, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (source < 0) { close(parent); return fail(error, capacity, "Extracted output is unavailable or unsafe."); }
    int result = 0;
    if (!here) {
        if (cancelled(token)) result = 2;
        else if (move_exclusive(parent, staging, parent, name) != 0) {
            result = errno == EEXIST ? 3 : 1;
            fail(error, capacity, "Cannot place the archive folder; check conflicts and permissions.");
        }
        close(source); close(parent); return result;
    }
    DIR *directory = fdopendir(source);
    if (!directory) { close(source); close(parent); return fail(error, capacity, "Cannot read extracted output."); }
    struct dirent *entry;
    /* A conflict known before publication leaves the destination completely untouched.
       Directories also conflict: never merge existing trees. Include hidden entries. */
    errno = 0;
    while ((entry = readdir(directory))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        if (cancelled(token)) { result = 2; break; }
        struct stat existing;
        if (!component(entry->d_name) || fstatat(parent, entry->d_name, &existing, AT_SYMLINK_NOFOLLOW) == 0) {
            result = 3; fail(error, capacity, "An output name already exists; folders are not merged."); break;
        }
        if (errno != ENOENT) { result = fail(error, capacity, "Cannot check destination conflicts."); break; }
        errno = 0;
    }
    if (!result && errno) result = fail(error, capacity, "Cannot enumerate extracted output.");
    if (!result) {
        rewinddir(directory);
        errno = 0;
        while ((entry = readdir(directory))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            if (cancelled(token)) { result = 2; break; }
            if (move_exclusive(source, entry->d_name, parent, entry->d_name) != 0) {
                result = fail(error, capacity, "Placement stopped because of a conflict or filesystem error."); break;
            }
            (*published)++;
            errno = 0;
        }
        if (!result && errno) result = fail(error, capacity, "Cannot enumerate extracted output.");
    }
    closedir(directory);
    if (!result && unlinkat(parent, staging, AT_REMOVEDIR) != 0)
        result = fail(error, capacity, "Files were placed, but the empty staging folder could not be removed.");
    close(parent);
    return result;
}

#include <dirent.h>
#include <locale.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif
/* Walk every ancestor without following links, including the final component. */
static int create_open(const char *path) {
    if (!path || path[0] != '/') { errno = EINVAL; return -1; }
    char *copy = strdup(path); if (!copy) return -1;
    int fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    char *save = NULL;
    for (char *p = strtok_r(copy, "/", &save); p && fd >= 0; p = strtok_r(NULL, "/", &save)) {
        if (!strcmp(p, ".") || !strcmp(p, "..")) { close(fd); fd = -1; errno = EINVAL; break; }
        int next = openat(fd, p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        close(fd); fd = next;
    }
    free(copy); return fd;
}
int arkiv_prepare_promise_staging(const char *parent_path, const char *name, char *error, size_t capacity) {
    if (!component(name)) return fail(error, capacity, "Invalid staging name.");
    int parent = create_open(parent_path);
    if (parent < 0) return fail(error, capacity, "Promise destination is unavailable or unsafe.");
    int result = mkdirat(parent, name, 0700);
    close(parent);
    return result ? fail(error, capacity, "Cannot create private promise staging.") : 0;
}
int arkiv_publish_promised(const char *root_path, const char *path, const char *parent_path,
                           const char *name, arkiv_cancel *token, char *error, size_t capacity) {
    if (!safe_path(path) || !component(name)) return fail(error, capacity, "Invalid promised path.");
    if (cancelled(token)) return 2;
    int root = create_open(root_path), parent = create_open(parent_path);
    if (root < 0 || parent < 0) {
        if (root >= 0) close(root);
        if (parent >= 0) close(parent);
        return fail(error, capacity, "Promise destination is unavailable or unsafe.");
    }
    char *leaf = NULL;
    int source = output_parent(root, path, 0, &leaf);
    int result = 0;
    if (source < 0) result = fail(error, capacity, "Promised output is unavailable or unsafe.");
    else if (cancelled(token)) result = 2;
    else if (move_exclusive(source, leaf, parent, name))
        result = fail(error, capacity, "Cannot place promised item; an item already exists or the destination is unavailable.");
    if (source >= 0) close(source);
    free(leaf); close(root); close(parent);
    return result;
}
static int create_same_stat(const struct stat *a, const struct stat *b) {
#ifdef __APPLE__
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino && a->st_size == b->st_size &&
        a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec && a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec &&
        a->st_ctimespec.tv_sec == b->st_ctimespec.tv_sec && a->st_ctimespec.tv_nsec == b->st_ctimespec.tv_nsec;
#else
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino && a->st_size == b->st_size &&
        a->st_mtim.tv_sec == b->st_mtim.tv_sec && a->st_mtim.tv_nsec == b->st_mtim.tv_nsec &&
        a->st_ctim.tv_sec == b->st_ctim.tv_sec && a->st_ctim.tv_nsec == b->st_ctim.tv_nsec;
#endif
}
struct create_source { char *disk, *entry; struct stat stamp; };
struct create_manifest { struct create_source *items; size_t count, capacity, bytes; };
static int create_remember(struct create_manifest *m, const char *disk, const char *entry, const struct stat *st) {
    size_t bytes = strlen(disk) + strlen(entry) + 2 + sizeof(struct create_source);
    if (bytes > (64U << 20) - m->bytes) return 1;
    if (m->count == m->capacity) {
        size_t capacity = m->capacity ? m->capacity * 2 : 32;
        void *items = realloc(m->items, capacity * sizeof(*m->items));
        if (!items) return 1;
        m->items = items; m->capacity = capacity;
    }
    struct create_source item = { strdup(disk), strdup(entry), *st };
    if (!item.disk || !item.entry) { free(item.disk); free(item.entry); return 1; }
    m->items[m->count++] = item; m->bytes += bytes; return 0;
}
struct tar_output { int fd; uint64_t bytes, limit; arkiv_cancel *token; };
static la_ssize_t create_tar_write(struct archive *a, void *opaque, const void *data, size_t size) {
    (void)a; struct tar_output *out = opaque;
    if (cancelled(out->token) || size > out->limit - out->bytes) return -1;
    size_t offset = 0;
    while (offset < size) {
        ssize_t n = write(out->fd, (const char *)data + offset, size - offset);
        if (n <= 0) return -1;
        offset += (size_t)n;
    }
    out->bytes += size; return (la_ssize_t)size;
}
struct create_state {
    struct archive *writer; arkiv_limits limits; arkiv_cancel *token;
    arkiv_progress_callback progress; void *context;
    uint64_t entries, bytes; char *error; size_t capacity;
    dev_t stage_dev; ino_t stage_ino; int omit_root, preserve_permissions;
    struct create_manifest *manifest;
};
static int create_walk(struct create_state *s, int fd, const char *path, unsigned depth, const char *disk) {
    if (cancelled(s->token)) return 2;
    struct stat st;
    if (depth > 128 || !safe_path(path) || fstat(fd, &st) ||
        (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode)) ||
        (st.st_dev == s->stage_dev && st.st_ino == s->stage_ino))
        return fail(s->error, s->capacity, "Source contains a link, special file, or unsafe path.");
    int omit = s->omit_root && depth == 0 && S_ISDIR(st.st_mode);
    if ((!omit && ++s->entries > s->limits.max_entries) || st.st_size < 0 ||
        (S_ISREG(st.st_mode) && (uint64_t)st.st_size > s->limits.max_bytes - s->bytes))
        return fail(s->error, s->capacity, "Creation safety limit exceeded.");
    if (s->manifest && create_remember(s->manifest, disk, path, &st))
        return fail(s->error, s->capacity, "Creation source metadata exceeds the 64 MiB safety limit.");
    if (!omit) {
    struct archive_entry *entry = archive_entry_new();
    if (!entry) return fail(s->error, s->capacity, "Cannot allocate archive entry.");
    archive_entry_set_pathname_utf8(entry, path);
    archive_entry_set_filetype(entry, S_ISDIR(st.st_mode) ? AE_IFDIR : AE_IFREG);
    archive_entry_set_perm(entry, s->preserve_permissions ? st.st_mode & 0777 : (S_ISDIR(st.st_mode) ? 0755 : 0644));
    archive_entry_set_mtime(entry, st.st_mtime, 0);
    archive_entry_set_size(entry, S_ISDIR(st.st_mode) ? 0 : st.st_size);
    int result = archive_write_header(s->writer, entry); archive_entry_free(entry);
    if (result != ARCHIVE_OK) return fail(s->error, s->capacity, "Cannot write archive header.");
    }
    if (S_ISDIR(st.st_mode)) {
        DIR *dir = fdopendir(dup(fd));
        if (!dir) return fail(s->error, s->capacity, "Cannot enumerate source folder.");
        struct dirent *item; int status = 0;
        for (;;) {
            errno = 0; item = readdir(dir);
            if (!item) { if (errno) status = fail(s->error, s->capacity, "Cannot read source folder."); break; }
            if (!strcmp(item->d_name, ".") || !strcmp(item->d_name, "..")) continue;
            char child[4097];
            if (snprintf(child, sizeof(child), "%s/%s", path, item->d_name) >= (int)sizeof(child)) {
                status = fail(s->error, s->capacity, "Source path is too long."); break;
            }
            int childfd = openat(fd, item->d_name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
            if (childfd < 0) { status = fail(s->error, s->capacity, "Cannot safely open source item."); break; }
            char *child_disk = NULL;
            if (s->manifest && asprintf(&child_disk, "%s/%s", disk, item->d_name) < 0) {
                close(childfd); status = 1; break;
            }
            status = create_walk(s, childfd, child, depth + 1, child_disk); free(child_disk); close(childfd);
            if (status) break;
        }
        closedir(dir); if (status) return status;
    } else {
        char buffer[65536]; uint64_t count = 0;
        while (count < (uint64_t)st.st_size) {
            if (cancelled(s->token)) return 2;
            size_t wanted = (uint64_t)st.st_size - count < sizeof(buffer) ? (size_t)((uint64_t)st.st_size - count) : sizeof(buffer);
            ssize_t n = read(fd, buffer, wanted);
            if (n <= 0 || archive_write_data(s->writer, buffer, (size_t)n) != n)
                return fail(s->error, s->capacity, "Source changed or archive write failed.");
            count += (uint64_t)n; s->bytes += (uint64_t)n;
            if (s->progress) s->progress(s->context, s->entries, s->bytes);
        }
        struct stat after;
        if (fstat(fd, &after) || !create_same_stat(&after, &st))
            return fail(s->error, s->capacity, "Source changed during creation.");
    }
    struct stat final_stat;
    if (fstat(fd, &final_stat) || !create_same_stat(&final_stat, &st))
        return fail(s->error, s->capacity, "Source changed during creation.");
    if (!omit && archive_write_finish_entry(s->writer) != ARCHIVE_OK) return fail(s->error, s->capacity, "Cannot finish archive entry.");
    if (s->progress) s->progress(s->context, s->entries, s->bytes);
    return 0;
}
static int zip_encrypted_fd(int fd);
static int zip_aes_process(int fd,int out,const char *password,arkiv_limits limits,arkiv_cancel *token,arkiv_progress_callback progress,void *context);
static int seven_cancel(void *token) { return cancelled(token); }
/* Same-filesystem exclusive publication, shared by containers and standalone streams. */
static int create_publish(int stagefd, const char *payload, int parentfd, const char *name, const char *suffix,
                          char *published_name, size_t published_capacity, arkiv_cancel *token) {
    size_t extension = strlen(suffix);
    for (unsigned attempt = 1; attempt <= 1000; attempt++) {
        if (cancelled(token)) return 2;
        int length = attempt == 1 ? snprintf(published_name, published_capacity, "%s", name) :
            snprintf(published_name, published_capacity, "%.*s (%u)%s", (int)(strlen(name)-extension), name, attempt, suffix);
        if (length < 0 || (size_t)length >= published_capacity) return 1;
        if (!linkat(stagefd,payload,parentfd,published_name,0)) return 0;
        if (errno != EEXIST) return 1;
    }
    return 3;
}
/* Private staged parts are verified by the Phase 1 reader before any link is
   published. Multi-file publication is rollback-safe, not crash-atomic. */
static int split_sources_valid(struct create_manifest *m, arkiv_cancel *token) {
    for (size_t i=0;i<m->count;i++) {
        if (cancelled(token)) return 2;
        struct stat st; int fd=create_open(m->items[i].disk);
        int ok=fd>=0&&!fstat(fd,&st)&&create_same_stat(&st,&m->items[i].stamp);
        if(fd>=0)close(fd);
        if(!ok)return 1;
    }
    return 0;
}
static int split_source_order(const void *a,const void *b) {
    const struct create_source *aa=*(const struct create_source *const *)a,*bb=*(const struct create_source *const *)b;
    return strcmp(aa->entry,bb->entry);
}
/* The encoder may reorder entries. Compare its decoded TAR by exact member name,
   kind, size and bytes. This encoder does not store source POSIX modes/mtime. */
static int split_verify_decoded(int fd,struct create_manifest *m,arkiv_cancel *token) {
    struct create_source **sorted=calloc(m->count,sizeof(*sorted));unsigned char *seen=calloc(m->count,1);
    struct archive *reader=archive_read_new();int status=1,r=0;size_t count=0;
    if(!sorted||!seen||!reader)goto done;
    for(size_t i=0;i<m->count;i++)sorted[i]=&m->items[i];
    qsort(sorted,m->count,sizeof(*sorted),split_source_order);
    if(lseek(fd,0,SEEK_SET)<0||archive_read_support_filter_none(reader)!=ARCHIVE_OK||archive_read_support_format_tar(reader)!=ARCHIVE_OK||archive_read_open_fd(reader,fd,65536)!=ARCHIVE_OK)goto done;
    struct archive_entry *entry;
    while((r=archive_read_next_header(reader,&entry))==ARCHIVE_OK) {
        if(cancelled(token))goto done;
        const char *path=archive_entry_pathname_utf8(entry);if(!path||strlen(path)>4096)goto done;
        char name[4097];strcpy(name,path);size_t len=strlen(name);if(len&&name[len-1]=='/')name[len-1]=0;
        struct create_source key={NULL,name,{0}},*keyptr=&key;
        struct create_source **found=bsearch(&keyptr,sorted,m->count,sizeof(*sorted),split_source_order);
        if(!found)goto done;
        struct create_source *source=*found;size_t index=(size_t)(source-m->items);
        if(seen[index]++)goto done;
        int directory=S_ISDIR(source->stamp.st_mode);
        if(entry_kind(entry)!=(directory?2:1)||archive_entry_size(entry)!=(directory?0:source->stamp.st_size))goto done;
        int input=create_open(source->disk);struct stat st;
        if(input<0)goto done;
        int bad=fstat(input,&st)||!create_same_stat(&st,&source->stamp);uint64_t bytes=0;ssize_t n=0;
        char data[65536],original[65536];
        while(!bad&&(n=archive_read_data(reader,data,sizeof(data)))>0) {
            size_t offset=0;
            while(offset<(size_t)n){ssize_t got=read(input,original+offset,(size_t)n-offset);if(got<=0){bad=1;break;}offset+=(size_t)got;}
            if(bad||cancelled(token)||memcmp(data,original,(size_t)n)){bad=1;break;}
            bytes+=(uint64_t)n;
        }
        if(n<0||(!directory&&bytes!=(uint64_t)source->stamp.st_size)||fstat(input,&st)||!create_same_stat(&st,&source->stamp))bad=1;
        close(input);if(bad)goto done;count++;
    }
    if(r==ARCHIVE_EOF&&count==m->count)status=0;
done:
    if(reader)archive_read_free(reader);
    free(sorted);free(seen);return status;
}
static int split_directory_valid(const char *path,int held) {
    struct stat a,b;int fd=create_open(path);
    int ok=fd>=0&&!fstat(fd,&a)&&!fstat(held,&b)&&S_ISDIR(a.st_mode)&&a.st_dev==b.st_dev&&a.st_ino==b.st_ino;
    if(fd>=0)close(fd);
    return ok;
}
static void split_unlink_identity(int dir,const char *name,const struct stat *owned) {
    struct stat now;
    if(!fstatat(dir,name,&now,AT_SYMLINK_NOFOLLOW)&&owned->st_dev==now.st_dev&&owned->st_ino==now.st_ino)unlinkat(dir,name,0);
}
static void split_unlink_owned(int dir,const char *name,int fd) {
    struct stat held,now;
    if(fd>=0&&!fstat(fd,&held)&&!fstatat(dir,name,&now,AT_SYMLINK_NOFOLLOW)&&held.st_dev==now.st_dev&&held.st_ino==now.st_ino)unlinkat(dir,name,0);
}
static int create_split_publish(int input,int stagefd,int parentfd,const char *parent,const char *stage,
    const char *name,uint64_t part_size,struct create_manifest *manifest,arkiv_cancel *token,
    arkiv_progress_callback progress,void *context,char *published,size_t published_cap,char *error,size_t cap) {
    struct stat original,part_stats[128];unsigned count=0,created=0,pub=0;int status=1,out=-1,check=-1;
    char part[512];char *first=NULL,*joined=NULL,*stagepath=NULL;arkiv_volumes *volumes=NULL;
    if(fstat(input,&original)||original.st_size<=0||(uint64_t)original.st_size>(4ULL<<30)||part_size<32||part_size>=(4ULL<<30))
        return fail(error,cap,"Split input or size exceeds the 4 GiB physical limit.");
    uint64_t total=(uint64_t)original.st_size,n=(total-1)/part_size+1;
    if(n<2||n>128)return fail(error,cap,"Choose a split size producing 2 to 128 volumes; otherwise choose no splitting.");
    count=(unsigned)n;
    struct statvfs space;
    if(!fstatvfs(stagefd,&space) && space.f_frsize && total*2/space.f_frsize+1>space.f_bavail)
        return fail(error,cap,"Insufficient temporary space for parts and reconstruction.");
    if(asprintf(&stagepath,"%s/%s",parent,stage)<0||asprintf(&first,"%s/%s.001",stagepath,name)<0||asprintf(&joined,"%s/reconstructed.7z",stagepath)<0)goto done;
    if(!split_directory_valid(parent,parentfd)||!split_directory_valid(stagepath,stagefd))goto done;
    /* Refuse an existing set, including extra or ambiguously numbered parts. */
    DIR *dir=fdopendir(openat(parentfd,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC));
    if(!dir)goto done;
    unsigned visited=0;struct dirent *entry;int collision=0;errno=0;
    while((entry=readdir(dir))) {
        if(++visited>100000||cancelled(token)){collision=1;break;}
        size_t len=strlen(name);
        if(!strncasecmp(entry->d_name,name,len)&&entry->d_name[len]=='.') {
            const char *p=entry->d_name+len+1;int numeric=*p!=0;
            while(*p){if(*p<'0'||*p>'9')numeric=0;p++;}
            if(numeric){collision=1;break;}
        }
    }
    if(errno)collision=1;
    closedir(dir);
    if(collision){fail(error,cap,"An existing volume set conflicts with this name, or its directory cannot be safely scanned.");goto done;}
    uint64_t copied=0;unsigned char buffer[65536];
    for(unsigned i=0;i<count;i++) {
        snprintf(part,sizeof(part),"%s.%03u",name,i+1);
        out=openat(stagefd,part,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
        if(out<0)goto done;
        if(fstat(out,&part_stats[i]))goto done;
        created++;
        uint64_t end=total-copied<part_size?total:copied+part_size;
        while(copied<end) {
            if(cancelled(token))goto done;
            size_t want=end-copied<sizeof(buffer)?(size_t)(end-copied):sizeof(buffer);
            if(pread(input,buffer,want,(off_t)copied)!=(ssize_t)want)goto done;
            size_t offset=0;while(offset<want){ssize_t k=write(out,buffer+offset,want-offset);if(k<=0)goto done;offset+=(size_t)k;}
            copied+=want;if(progress)progress(context,i+1,copied);
        }
        if(fsync(out)||fstat(out,&part_stats[i]))goto done;
        close(out);out=-1;
    }
    status=arkiv_volumes_reconstruct(first,joined,4ULL<<30,token,progress,context,&volumes,error,cap);
    if(status)goto done;
    status=1;check=openat(stagefd,"reconstructed.7z",O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    if(check<0)goto done;
    /* Exact comparison to fully decoded/verified original preserves ciphertext,
       headers, CRCs, hierarchy and encoder settings without another encoder. */
    for(uint64_t offset=0;offset<total;) {
        if(cancelled(token))goto done;
        unsigned char other[65536];size_t want=total-offset<sizeof(buffer)?(size_t)(total-offset):sizeof(buffer);
        if(pread(input,buffer,want,(off_t)offset)!=(ssize_t)want||pread(check,other,want,(off_t)offset)!=(ssize_t)want||memcmp(buffer,other,want))goto done;
        offset+=want;
    }
    if(arkiv_volumes_validate(volumes,token,error,cap))goto done;
    for(unsigned i=0;i<count;i++) {
        if(cancelled(token)||split_sources_valid(manifest,token)||!split_directory_valid(parent,parentfd)||!split_directory_valid(stagepath,stagefd))goto done;
        snprintf(part,sizeof(part),"%s.%03u",name,i+1);
        if(linkat(stagefd,part,parentfd,part,0)) {fail(error,cap,"A volume already exists or exclusive publication failed.");goto done;}
        pub++;
        if(progress)progress(context,pub,total);
    }
    /* Drop private hardlinks so the strict reader can validate the published set.
       A concurrent rename/replacement/addition must not become a successful set. */
    for(unsigned i=0;i<created;i++){snprintf(part,sizeof(part),"%s.%03u",name,i+1);split_unlink_identity(stagefd,part,&part_stats[i]);}
    created=0;split_unlink_owned(stagefd,"reconstructed.7z",check);close(check);check=-1;
    arkiv_volumes_free(volumes);volumes=NULL;
    free(first);first=NULL;
    if(asprintf(&first,"%s/%s.001",parent,name)<0)goto done;
    if(!split_directory_valid(parent,parentfd)||!split_directory_valid(stagepath,stagefd))goto done;
    for(unsigned i=0;i<count;i++) {
        struct stat now;snprintf(part,sizeof(part),"%s.%03u",name,i+1);
        if(fstatat(parentfd,part,&now,AT_SYMLINK_NOFOLLOW)||now.st_dev!=part_stats[i].st_dev||now.st_ino!=part_stats[i].st_ino)goto done;
    }
    if(arkiv_volumes_reconstruct(first,joined,4ULL<<30,token,NULL,NULL,&volumes,error,cap))goto done;
    check=openat(stagefd,"reconstructed.7z",O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    if(check<0)goto done;
    for(uint64_t offset=0;offset<total;) {
        unsigned char other[65536];size_t want=total-offset<sizeof(buffer)?(size_t)(total-offset):sizeof(buffer);
        if(cancelled(token)||pread(input,buffer,want,(off_t)offset)!=(ssize_t)want||pread(check,other,want,(off_t)offset)!=(ssize_t)want||memcmp(buffer,other,want))goto done;
        offset+=want;
    }
    if(arkiv_volumes_validate(volumes,token,error,cap))goto done;
    if(cancelled(token)||split_sources_valid(manifest,token)||!split_directory_valid(parent,parentfd)||fsync(parentfd))goto done;
    snprintf(published,published_cap,"%s.001",name);status=0;
done:
    if(out>=0)close(out);
    split_unlink_owned(stagefd,"reconstructed.7z",check);
    if(check>=0)close(check);
    arkiv_volumes_free(volumes);
    if(status)for(unsigned i=0;i<pub;i++) {
        struct stat now;snprintf(part,sizeof(part),"%s.%03u",name,i+1);
        if(!fstatat(parentfd,part,&now,AT_SYMLINK_NOFOLLOW)&&now.st_dev==part_stats[i].st_dev&&now.st_ino==part_stats[i].st_ino)unlinkat(parentfd,part,0);
    }
    for(unsigned i=0;i<created;i++){snprintf(part,sizeof(part),"%s.%03u",name,i+1);split_unlink_identity(stagefd,part,&part_stats[i]);}
    free(first);free(joined);free(stagepath);
    if(status&&cancelled(token))return 2;
    if(status&&error&&cap&&!error[0])fail(error,cap,"Split creation failed, source/destination changed, or disk space was exhausted. Newly published parts were rolled back.");
    return status;
}

static int create_archive(const char *const *sources, size_t count, const char *parent,
                     const char *stage, const char *name, char *published_name, size_t published_capacity, int compression, arkiv_limits limits,
                     arkiv_cancel *token, arkiv_progress_callback progress, void *context,
                     char *error, size_t capacity, int format, const char *password, int headers, const char *prefix, const char *root, int omit_root, const int *methods, int level, uint32_t dictionary, unsigned threads, int solid, uint64_t block, uint64_t split_size) {
    int seven = format == 1, tar = format >= 2, codec = format - 2, aes = format == 0 && password != NULL;
    if(split_size && (!seven || split_size<32 || split_size>=(4ULL<<30))) return fail(error,capacity,"Invalid split creation settings.");
    if(aes && (!password[0]||strnlen(password,1025)>1024||prefix[0]||root||methods))
        return fail(error,capacity,"Invalid AES ZIP creation request.");
    if (format < 0 || format > 6 || (tar && (password || prefix[0] || root || methods)))
        return fail(error, capacity, "Invalid TAR creation options.");
    if ((!seven && (dictionary || threads!=2 || solid || block)) || (seven && !arkiv_seven_solid_memory(level,dictionary,threads,0,solid,block)))
        return fail(error, capacity, "Unsupported 7z dictionary or thread count.");
    if (!tar && (seven ? (compression != 1 || (level!=1&&level!=3&&level!=5&&level!=7&&level!=9)) :
        (compression==0 ? level!=0 : compression!=1 || (level!=1&&level!=3&&level!=6&&level!=9))))
        return fail(error, capacity, "Unsupported compression method or level.");
    if (omit_root && !root) return fail(error, capacity, "Invalid replacement root.");
    if (root && (count != 1 || seven || !safe_path(root))) return fail(error, capacity, "Invalid replacement folder.");
    if (prefix && *prefix && !safe_path(prefix)) return fail(error, capacity, "Invalid archive folder.");
    if (cancelled(token)) return 2;
    const char *suffix = seven ? ".7z" : ".zip";
    if (tar) {
        const char *suffixes[] = { ".tar", ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst" };
        const char *aliases[] = { ".tar", ".tgz", ".tbz2", ".txz", ".tzst" };
        suffix = suffixes[codec];
        size_t n = strlen(name), alias = strlen(aliases[codec]);
        if (n > alias && !strcmp(name + n - alias, aliases[codec])) suffix = aliases[codec];
    }
    size_t extension = strlen(suffix);
    const char *initial = tar ? "archive.tar" : "archive.zip";
    const char *payload = tar ? (codec ? "archive.compressed" : initial) : (seven ? "archive.7z" : initial);
    if (!published_name || published_capacity < 256 || !count || count > limits.max_entries || !safe_path(stage) || strchr(stage, '/') || !safe_path(name) || strchr(name, '/') || strlen(name) <= extension || strcmp(name + strlen(name) - extension, suffix))
        return fail(error, capacity, "Invalid creation request.");
    locale_t utf8 = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", NULL);
    if (!utf8) utf8 = newlocale(LC_CTYPE_MASK, "C.UTF-8", NULL);
    if (!utf8) return fail(error, capacity, "UTF-8 filename support is unavailable.");
    locale_t previous = uselocale(utf8);
    int parentfd = create_open(parent), stagefd = -1, output = -1, sevenfd = -1, checkfd = -1, status = 1;
    struct archive *writer = NULL, *verify = NULL;
    struct create_manifest manifest = {0};
    struct tar_output tar_out = { -1, 0, limits.max_bytes < (20ULL << 30) ? limits.max_bytes : (20ULL << 30), token };
    if (parentfd < 0) goto done;
    if(split_size && mkdirat(parentfd,stage,0700)) goto done;
    stagefd = openat(parentfd, stage, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (stagefd < 0) goto done;
    output = openat(stagefd, initial, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (output < 0) goto done;
    writer = archive_write_new();
    char zipLevel[2] = { (char)('0' + (seven ? 6 : level)), 0 };
    if (tar) {
        tar_out.fd = output;
        if (!writer || archive_write_set_format_pax_restricted(writer) != ARCHIVE_OK ||
            archive_write_set_bytes_per_block(writer, 512) != ARCHIVE_OK ||
            archive_write_open(writer, &tar_out, NULL, create_tar_write, NULL) != ARCHIVE_OK) goto done;
    } else if (!writer || archive_write_set_format_zip(writer) != ARCHIVE_OK ||
        archive_write_set_format_option(writer, "zip", "compression", compression ? "deflate" : "store") != ARCHIVE_OK ||
        archive_write_set_format_option(writer, "zip", "hdrcharset", "UTF-8") != ARCHIVE_OK ||
        archive_write_set_format_option(writer, "zip", "compression-level", zipLevel) != ARCHIVE_OK ||
        (aes && (archive_write_set_format_option(writer,"zip","encryption","aes256")!=ARCHIVE_OK || archive_write_set_passphrase(writer,password)!=ARCHIVE_OK)) ||
        archive_write_open_fd(writer, output) != ARCHIVE_OK) goto done;
    struct stat stage_stat;
    if (fstat(stagefd, &stage_stat)) goto done;
    struct create_state state = { writer, limits, token, progress, context, 0, 0, error, capacity, stage_stat.st_dev, stage_stat.st_ino, omit_root, tar || aes || split_size || root != NULL, (tar || aes || split_size) ? &manifest : NULL };
    for (size_t i = 0; i < count; i++) {
        /* Each new root begins in failure state until it is fully written. */
        status = 1;
        if (methods) {
            if (methods[i] != 0 && methods[i] != 8) goto done;
            int r = methods[i] == 0 ? archive_write_zip_set_compression_store(writer) : archive_write_zip_set_compression_deflate(writer);
            if (r != ARCHIVE_OK) goto done;
        }
        int fd = create_open(sources[i]);
        if (fd < 0) goto done;
        if (root) { struct stat source_stat; if (fstat(fd,&source_stat) || !S_ISDIR(source_stat.st_mode)) { close(fd); goto done; } }
        const char *base = strrchr(sources[i], '/');
        char *entry_path = NULL;
        if (prefix && *prefix) {
            if (asprintf(&entry_path, "%s/%s", prefix, base ? base + 1 : sources[i]) < 0) { close(fd); goto done; }
        }
        status = create_walk(&state, fd, root ? root : (entry_path ? entry_path : (base ? base + 1 : sources[i])), 0, sources[i]);
        free(entry_path); close(fd);
        if (status) goto done;
    }
    status = 1;
    if (archive_write_close(writer) != ARCHIVE_OK || fsync(output) || lseek(output, 0, SEEK_SET) < 0) goto done;
    archive_write_free(writer); writer = NULL;
    if(aes) {
        status=zip_aes_process(output,-1,password,limits,token,progress,context);
        if(status)goto done;
        status=1;if(lseek(output,0,SEEK_SET)<0)goto done;
    }
    verify = archive_read_new();
    if (verify && aes && archive_read_add_passphrase(verify,password)!=ARCHIVE_OK)goto done;
    if (!verify || archive_read_support_filter_none(verify) != ARCHIVE_OK ||
        (tar ? archive_read_support_format_tar(verify) : archive_read_support_format_zip(verify)) != ARCHIVE_OK ||
        (aes && archive_read_set_format_option(verify,"zip","mac-ext",NULL)!=ARCHIVE_OK) ||
        archive_read_open_fd(verify, output, 65536) != ARCHIVE_OK) goto done;
    struct archive_entry *entry; int r; uint64_t entries = 0, bytes = 0; char buffer[65536];
    while ((r = archive_read_next_header(verify, &entry)) == ARCHIVE_OK) {
        if (++entries > limits.max_entries || (entry_kind(entry) != 1 && entry_kind(entry) != 2)) goto done;
        int sourcefd = -1;
        if (tar || aes || split_size) {
            if (entries > manifest.count) goto done;
            struct create_source *source = &manifest.items[entries-1];
            const char *path = archive_entry_pathname_utf8(entry);
            size_t length = path ? strlen(path) : 0;
            if (length && path[length-1] == '/') length--;
            struct stat st;
            sourcefd = create_open(source->disk);
            if (!path || strlen(source->entry) != length || memcmp(path, source->entry, length) ||
                sourcefd < 0 || fstat(sourcefd, &st) || !create_same_stat(&st, &source->stamp) ||
                archive_entry_perm(entry) != (source->stamp.st_mode & 0777) ||
                archive_entry_mtime(entry) != source->stamp.st_mtime ||
                (S_ISDIR(st.st_mode) ? entry_kind(entry) != 2 :
                    entry_kind(entry) != 1 || archive_entry_size(entry) != st.st_size)) {
                if (sourcefd >= 0) close(sourcefd);
                goto done;
            }
        }
        ssize_t n; int bad = 0;
        while ((n = archive_read_data(verify, buffer, sizeof(buffer))) > 0) {
            if (cancelled(token)) { status = 2; bad = 1; break; }
            if ((uint64_t)n > limits.max_bytes - bytes) { bad = 1; break; }
            bytes += (uint64_t)n;
            if (tar || aes || split_size) {
                char original[65536]; size_t offset = 0;
                while (offset < (size_t)n) {
                    ssize_t got = read(sourcefd, original + offset, (size_t)n - offset);
                    if (got <= 0) { bad = 1; break; }
                    offset += (size_t)got;
                }
                if (bad || memcmp(original, buffer, (size_t)n)) { bad = 1; break; }
            }
        }
        if (sourcefd >= 0) close(sourcefd);
        if (n < 0 || bad) goto done;
    }
    if (r != ARCHIVE_EOF || entries != state.entries || bytes != state.bytes) goto done;
    if (cancelled(token)) { status = 2; goto done; }
    if (seven) {
        uint64_t memory=arkiv_seven_solid_memory(level,dictionary,threads,state.bytes,solid,block);
        if(!memory||memory>((uint64_t)2<<30)) { status=fail(error,capacity,"Estimated 7z compression memory exceeds the 2 GiB safety ceiling.");goto done; }
        archive_read_free(verify); verify = NULL;
        if (lseek(output, 0, SEEK_SET) < 0) goto done;
        sevenfd = openat(stagefd, "archive.7z", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        checkfd = openat(stagefd, "verify.zip", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (sevenfd < 0 || checkfd < 0) goto done;
        status = arkiv_seven_encode_solid(output, sevenfd, password, headers, seven_cancel, token, progress, context, level, dictionary, threads,solid,block);
        if (status) goto done;
        status = 1;
        if (fsync(sevenfd)) goto done;
        status = arkiv_seven_decode(sevenfd, checkfd, password, seven_cancel, token);
        if (status) goto done;
        if(split_size && split_verify_decoded(checkfd,&manifest,token)) {
            status=fail(error,capacity,"Created 7z contents do not match the source manifest.");goto done;
        }
    }
    if (tar && codec) {
        sevenfd = openat(stagefd, payload, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (sevenfd < 0) goto done;
        status = arkiv_compress_tar_fd(output, sevenfd, codec, tar_out.limit, token);
        if (status) goto done;
        status = 1;
        char *packed = NULL, *decoded = NULL;
        if (asprintf(&packed, "%s/%s/%s", parent, stage, payload) < 0) goto done;
        if (asprintf(&decoded, "%s/%s/verify.tar", parent, stage) < 0) { free(packed); goto done; }
        /* The actual bounded reader validates the complete compression checksum. */
        int decoded_status = arkiv_decompress_tar(packed, decoded, tar_out.limit, token);
        free(packed); free(decoded);
        if (decoded_status) { status = decoded_status; goto done; }
        checkfd = openat(stagefd, "verify.tar", O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (checkfd < 0 || lseek(output, 0, SEEK_SET) < 0) goto done;
        for (;;) {
            if (cancelled(token)) { status = 2; goto done; }
            ssize_t n = read(output, buffer, sizeof(buffer));
            if (n < 0) goto done;
            char decoded_buffer[65536]; size_t offset = 0;
            while (offset < (size_t)n) {
                ssize_t got = read(checkfd, decoded_buffer + offset, (size_t)n - offset);
                if (got <= 0) goto done;
                offset += (size_t)got;
            }
            if (memcmp(buffer, decoded_buffer, (size_t)n)) goto done;
            if (!n) { if (read(checkfd, decoded_buffer, 1) != 0) goto done; break; }
        }
    }
    if (tar) {
        char *validated = NULL;
        if (asprintf(&validated, "%s/%s/%s", parent, stage, codec ? "verify.tar" : initial) < 0) goto done;
        int integrity = arkiv_test(validated, NULL, limits, token, NULL, NULL, error, capacity);
        free(validated);
        /* TAR has no stored content CRC: the shared reader's Warning is expected.
           Payload correctness was separately checked byte-for-byte above. */
        if (integrity != 9) { status = integrity ? integrity : 1; goto done; }
    }
    if(tar || aes || split_size) {
        for (size_t i = 0; i < manifest.count; i++) {
            if (cancelled(token)) { status = 2; goto done; }
            struct create_source *source = &manifest.items[i]; struct stat st;
            int fd = create_open(source->disk);
            int valid = fd >= 0 && !fstat(fd, &st) && create_same_stat(&source->stamp, &st);
            if (fd >= 0) close(fd);
            if (!valid) { status = fail(error, capacity, "Source changed during creation."); goto done; }
        }
    }
    status = split_size ? create_split_publish(sevenfd,stagefd,parentfd,parent,stage,name,split_size,&manifest,token,progress,context,published_name,published_capacity,error,capacity) :
        create_publish(stagefd,payload,parentfd,name,suffix,published_name,published_capacity,token);

done:
    for (size_t i = 0; i < manifest.count; i++) { free(manifest.items[i].disk); free(manifest.items[i].entry); }
    free(manifest.items);
    if (verify) archive_read_free(verify);
    if (writer) archive_write_free(writer);
    if(split_size && stagefd>=0) {
        split_unlink_owned(stagefd,"archive.zip",output);
        split_unlink_owned(stagefd,"archive.7z",sevenfd);
        split_unlink_owned(stagefd,"verify.zip",checkfd);
        struct stat held,now;
        if(!fstat(stagefd,&held)&&!fstatat(parentfd,stage,&now,AT_SYMLINK_NOFOLLOW)&&held.st_dev==now.st_dev&&held.st_ino==now.st_ino)
            unlinkat(parentfd,stage,AT_REMOVEDIR);
        close(stagefd);stagefd=-1;
    }
    if (sevenfd >= 0) close(sevenfd);
    if (checkfd >= 0) close(checkfd);
    if (output >= 0) close(output);
    if (stagefd >= 0) { unlinkat(stagefd, "archive.zip", 0); unlinkat(stagefd, "archive.7z", 0); unlinkat(stagefd, "verify.zip", 0); unlinkat(stagefd, "archive.tar", 0); unlinkat(stagefd, "archive.compressed", 0); unlinkat(stagefd, "verify.tar", 0);
        if(split_size) {
            struct stat held,now;
            if(!fstat(stagefd,&held)&&!fstatat(parentfd,stage,&now,AT_SYMLINK_NOFOLLOW)&&held.st_dev==now.st_dev&&held.st_ino==now.st_ino)
                unlinkat(parentfd,stage,AT_REMOVEDIR);
        }
        close(stagefd); }
    if (parentfd >= 0) close(parentfd);
    uselocale(previous); freelocale(utf8);
    if (status && cancelled(token)) status = 2;
    if (status != 0 && status != 2 && status != 3 && error && capacity && !error[0]) fail(error, capacity, "Cannot safely create or verify archive.");
    return status;
}

int arkiv_create_zip_files(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, const int *methods, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity) {
 if (!methods) return fail(error,capacity,"Missing per-file compression methods.");
 return create_archive(sources,count,parent,stage,name,published,published_capacity,1,limits,token,progress,context,error,capacity,0,NULL,0,"",NULL,0,methods,6,0,2,0,0,0);
}
/* Retain each source descriptor and compare full identity/timestamps until commit. */
struct arkiv_file_pin { int fd; char *path; struct stat stamp; };
arkiv_file_pin *arkiv_file_pin_begin(const char *path) {
 int fd=create_open(path); if(fd<0)return NULL;
 arkiv_file_pin *p=calloc(1,sizeof(*p)); if(!p){close(fd);return NULL;}
 p->fd=fd;p->path=strdup(path);
 if(!p->path||fstat(fd,&p->stamp)||!S_ISREG(p->stamp.st_mode)){arkiv_file_pin_end(p);return NULL;}
 return p;
}
int arkiv_file_pin_valid(arkiv_file_pin *p) {
 if(!p)return 0;
 struct stat held,current;int fd=create_open(p->path);if(fd<0)return 0;
 int ok=!fstat(p->fd,&held)&&!fstat(fd,&current)&&create_same_stat(&held,&p->stamp)&&create_same_stat(&current,&p->stamp);
 close(fd);return ok;
}
int arkiv_file_pin_descriptor(arkiv_file_pin *p) { return p ? p->fd : -1; }
void arkiv_file_pin_end(arkiv_file_pin *p){if(p){close(p->fd);free(p->path);free(p);}}

int arkiv_create_zip_folder(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int compression, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity, const char *root, int omit_root) {
 return create_archive(sources,count,parent,stage,name,published,published_capacity,compression,limits,token,progress,context,error,capacity,0,NULL,0,"",root,omit_root,NULL,compression?6:0,0,2,0,0,0);
}
int arkiv_create_zip_at(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int compression, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity, const char *prefix) {
 return create_archive(sources,count,parent,stage,name,published,published_capacity,compression,limits,token,progress,context,error,capacity,0,NULL,0,prefix,NULL,0,NULL,compression?6:0,0,2,0,0,0);
}
int arkiv_create_archive_split(const char *const *sources,size_t count,const char *parent,const char *stage,
 const char *name,char *published,size_t published_capacity,arkiv_limits limits,arkiv_cancel *token,
 arkiv_progress_callback progress,void *context,char *error,size_t capacity,const char *password,int headers,
 int level,uint32_t dictionary,unsigned threads,int solid,uint64_t block,uint64_t split_size) {
 if(!split_size)return fail(error,capacity,"Split size must be nonzero.");
 return create_archive(sources,count,parent,stage,name,published,published_capacity,1,limits,token,progress,context,error,capacity,1,password,headers,"",NULL,0,NULL,level,dictionary,threads,solid,block,split_size);
}
int arkiv_create_archive_solid(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int compression, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity,
 int seven, const char *password, int headers, int level, uint32_t dictionary, unsigned threads, int solid, uint64_t block) {
 return create_archive(sources,count,parent,stage,name,published,published_capacity,compression,limits,token,progress,context,error,capacity,seven,password,headers,"",NULL,0,NULL,level,dictionary,threads,solid,block,0);
}
int arkiv_create_archive_advanced(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int compression, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity,
 int seven, const char *password, int headers, int level, uint32_t dictionary, unsigned threads) {
 return create_archive(sources,count,parent,stage,name,published,published_capacity,compression,limits,token,progress,context,error,capacity,seven,password,headers,"",NULL,0,NULL,level,dictionary,threads,0,0,0);
}
int arkiv_create_archive_preset(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int compression, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity,
 int seven, const char *password, int headers, int level) {
 return create_archive(sources,count,parent,stage,name,published,published_capacity,compression,limits,token,progress,context,error,capacity,seven,password,headers,"",NULL,0,NULL,level,0,2,0,0,0);
}
int arkiv_create_archive(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int compression, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity,
 int seven, const char *password, int headers) {
 return create_archive(sources,count,parent,stage,name,published,published_capacity,compression,limits,token,progress,context,error,capacity,seven,password,headers,"",NULL,0,NULL,seven?5:(compression?6:0),0,2,0,0,0);
}
int arkiv_create_zip(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int compression, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity) {
 return create_archive(sources,count,parent,stage,name,published,published_capacity,compression,limits,token,progress,context,error,capacity,0,NULL,0,"",NULL,0,NULL,compression?6:0,0,2,0,0,0);
}
int arkiv_is_seven(const char *path) {
 int fd=create_open(path); if(fd<0)return 0;unsigned char b[6];ssize_t n=read(fd,b,6);close(fd);
 return n==6&&!memcmp(b,"7z\xbc\xaf\x27\x1c",6);
}
int arkiv_archive_is_tar(const char *path) {
 struct archive *a=reader(path, NULL);if(!a)return 0;
 struct archive_entry *e;int status=archive_read_next_header(a,&e);
 int yes=(status==ARCHIVE_OK||status==ARCHIVE_EOF)&&((archive_format(a)&ARCHIVE_FORMAT_BASE_MASK)==ARCHIVE_FORMAT_TAR);
 archive_read_free(a);return yes;
}
int arkiv_archive_candidate(const char *path) {
 if(arkiv_compression_kind(path))return 1;
 int fd=create_open(path); if(fd<0)return -1;
 unsigned char b[512]; ssize_t n=read(fd,b,sizeof(b)); close(fd);
 if(n<0)return -1;
 /* Preserve recognizable damaged containers as candidates: never send these to
    the default app on automatic activation after a failed archive inspection. */
 if((n>=4 && (!memcmp(b,"PK\003\004",4) || !memcmp(b,"PK\005\006",4) || !memcmp(b,"PK\007\010",4))) ||
    (n>=6 && !memcmp(b,"7z\xbc\xaf\x27\x1c",6)) ||
    (n>=7 && !memcmp(b,"Rar!\x1a\x07",6) && (b[6]==0 || b[6]==1)) ||
    (n>=262 && !memcmp(b+257,"ustar",5))) return 1;
 /* Reuse the registered backend bidders for old/empty TAR and SFX ZIP.
    No extension checks, new formats, payload extraction, or external filters. */
 struct archive *a=reader(path, NULL);
 if(!a)return 0;
 struct archive_entry *entry=NULL;
 (void)archive_read_next_header(a,&entry);
 int recognized=archive_format(a)!=0;
 archive_read_free(a);
 return recognized;
}
int arkiv_unlock_seven(const char *path, const char *output, const char *password, arkiv_cancel *token) {
 if(cancelled(token))return 2;
 int in=create_open(path);if(in<0)return 1;
 int out=open(output,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(out<0){close(in);return 1;}
 locale_t utf8=newlocale(LC_CTYPE_MASK,"en_US.UTF-8",NULL);
 if(!utf8)utf8=newlocale(LC_CTYPE_MASK,"C.UTF-8",NULL);
 int result=1;
 if(utf8){locale_t previous=uselocale(utf8);result=arkiv_seven_decode(in,out,password,seven_cancel,token);uselocale(previous);freelocale(utf8);}
 close(in);close(out);if(result)unlink(output);return result;
}

int arkiv_inspect_seven_policy(const char *path,const char *password,uint32_t *flags,arkiv_cancel *token) {
 if(!flags)return 1;
 *flags=0;
 if(cancelled(token))return 2;
 int fd=create_open(path);if(fd<0)return 1;
 struct stat before,after,current;int result=1;
 if(fstat(fd,&before)||!S_ISREG(before.st_mode))goto done;
 locale_t utf8=newlocale(LC_CTYPE_MASK,"en_US.UTF-8",NULL);
 if(!utf8)utf8=newlocale(LC_CTYPE_MASK,"C.UTF-8",NULL);
 if(utf8){locale_t previous=uselocale(utf8);result=arkiv_seven_policy(fd,password,flags,seven_cancel,token);uselocale(previous);freelocale(utf8);}
 if(fstat(fd,&after)||lstat(path,&current)||!create_same_stat(&before,&after)||!create_same_stat(&before,&current))result=1;
done:close(fd);if(result)*flags=0;return result;
}

const char *arkiv_seven_loaded_library(void) { return arkiv_seven_library_path(); }

/* libarchive's seekable reader may recover a damaged central directory as empty.
   Check the directory envelope/count before letting the backend decode entries.
   This is not a codec/parser replacement; all payload/CRC work stays in libarchive. */
static uint16_t integrity_u16(const unsigned char *p) { return (uint16_t)(p[0] | ((uint16_t)p[1] << 8)); }
static uint32_t integrity_u32(const unsigned char *p) { return (uint32_t)integrity_u16(p) | ((uint32_t)integrity_u16(p+2) << 16); }
static uint64_t integrity_u64(const unsigned char *p) { return (uint64_t)integrity_u32(p) | ((uint64_t)integrity_u32(p+4) << 32); }
static int integrity_zip_directory(int fd, uint64_t size, arkiv_limits limits, arkiv_cancel *token,
                                   uint64_t *entries, char *error, size_t capacity) {
    unsigned char tail[65557];
    size_t length = size < sizeof(tail) ? (size_t)size : sizeof(tail);
    if (length < 22 || pread(fd, tail, length, (off_t)(size-length)) != (ssize_t)length) return 6;
    size_t position = length-22;
    for (;;) {
        if (!memcmp(tail+position, "PK\x05\x06", 4) && integrity_u16(tail+position+20) == length-position-22) break;
        if (!position) return 6;
        position--;
    }
    const unsigned char *end = tail+position;
    uint64_t end_offset = size-length+position;
    uint64_t count = integrity_u16(end+10), directory_size = integrity_u32(end+12), offset = integrity_u32(end+16);
    if (integrity_u16(end+4) || integrity_u16(end+6) || integrity_u16(end+8) != count) {
        fail(error, capacity, "Multipart ZIP testing is unsupported."); return 8;
    }
    if (count == 0xffff || directory_size == UINT32_MAX || offset == UINT32_MAX) {
        unsigned char locator[20], record[56];
        if (end_offset < 20 || pread(fd, locator, 20, (off_t)(end_offset-20)) != 20 || memcmp(locator,"PK\x06\x07",4)) return 6;
        uint64_t zip64 = integrity_u64(locator+8);
        if (integrity_u32(locator+4) || integrity_u32(locator+16) != 1) return 8;
        if (zip64 > end_offset-20 || end_offset-20-zip64 < 56 ||
            pread(fd,record,56,(off_t)zip64) != 56 || memcmp(record,"PK\x06\x06",4) ||
            integrity_u64(record+4) < 44 || integrity_u64(record+4) != end_offset-20-zip64-12) return 6;
        if (integrity_u32(record+16) || integrity_u32(record+20) || integrity_u64(record+24) != integrity_u64(record+32)) return 8;
        count = integrity_u64(record+32); directory_size = integrity_u64(record+40); offset = integrity_u64(record+48);
        end_offset = zip64;
    }
    if (count > limits.max_entries) return fail(error,capacity,"Archive entry limit exceeded.");
    if (offset > end_offset || directory_size != end_offset-offset || (!count && offset)) return 6;
    uint64_t cursor = offset;
    for (uint64_t i=0; i<count; i++) {
        if (cancelled(token)) return 2;
        unsigned char header[46];
        if (end_offset-cursor < sizeof(header) || pread(fd,header,sizeof(header),(off_t)cursor) != sizeof(header) || memcmp(header,"PK\x01\x02",4)) return 6;
        uint64_t length = 46u + integrity_u16(header+28) + integrity_u16(header+30) + integrity_u16(header+32);
        if (length > end_offset-cursor) return 6;
        cursor += length;
    }
    if (cursor != end_offset) return 6;
    *entries = count;
    return 0;
}

static int integrity_error(struct archive *a, char *error, size_t capacity) {
    const char *detail = archive_error_string(a);
    if (detail && (strstr(detail, "CRC") || strstr(detail, "crc"))) {
        fail(error, capacity, "Archive payload CRC does not match."); return 7;
    }
    if (detail && (strstr(detail, "Unsupported compression") || strstr(detail, "unsupported compression"))) {
        fail(error, capacity, "Archive compression method is unsupported."); return 8;
    }
    fail(error, capacity, "Archive structure or payload is damaged."); return 6;
}
int arkiv_test(const char *path, const char *password, arkiv_limits limits, arkiv_cancel *token,
               arkiv_progress_callback progress, void *context, char *error, size_t capacity) {
    if (cancelled(token)) return 2;
    int fd = create_open(path);
    struct stat before, after;
    if (fd < 0) return fail(error, capacity, "Cannot safely open archive.");
    if (fstat(fd, &before) || !S_ISREG(before.st_mode)) { close(fd); return fail(error, capacity, "Choose a regular archive file."); }
    unsigned char signature[6]; ssize_t n = pread(fd, signature, 6, 0);
    int result = 0;arkiv_rar_item *rar_items=NULL;
    if (n == 6 && !memcmp(signature, "7z\xbc\xaf\x27\x1c", 6)) {
        locale_t utf8 = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", NULL);
        if (!utf8) utf8 = newlocale(LC_CTYPE_MASK, "C.UTF-8", NULL);
        if (!utf8) { close(fd); return fail(error, capacity, "UTF-8 support unavailable."); }
        locale_t previous = uselocale(utf8);
        result = arkiv_seven_test(fd, password, limits.max_entries, limits.max_bytes, seven_cancel, token, progress, context);
        uselocale(previous); freelocale(utf8);
        if (result == 1) result = 6;
    } else {
        int aes=zip_encrypted_fd(fd);
        if(aes) {result=aes<0?8:zip_aes_process(fd,-1,password,limits,token,progress,context);goto integrity_done;}
        int rar_version=0,rar_missing=0;size_t rar_count=0;
        result=arkiv_rar_scan(fd,limits,token,&rar_version,&rar_missing,&rar_items,&rar_count);
        if(result)goto integrity_done;
        uint64_t zip_entries = UINT64_MAX;
        int is_zip = n >= 4 && !memcmp(signature, "PK", 2);
        if (is_zip) result = integrity_zip_directory(fd, (uint64_t)before.st_size, limits, token, &zip_entries, error, capacity);
        if (result || (is_zip && zip_entries == 0)) goto integrity_done;
        struct archive *a = archive_read_new();
        if (!a) { result = fail(error,capacity,"Cannot allocate archive reader."); goto integrity_done; }
        archive_read_support_filter_none(a);
        archive_read_support_format_zip_seekable(a); archive_read_support_format_tar(a);
        if (rar_version) { archive_read_support_format_rar(a); archive_read_support_format_rar5(a); }
        if (archive_read_open_fd(a, fd, 65536) != ARCHIVE_OK) result = integrity_error(a, error, capacity);
        struct archive_entry *entry; int status = ARCHIVE_EOF; uint64_t files = 0, bytes = 0;
        char buffer[65536];
        while (!result && (status = archive_read_next_header(a, &entry)) == ARCHIVE_OK) {
            if (cancelled(token)) { result = 2; break; }
            if (files >= limits.max_entries || !safe_path(archive_entry_pathname_utf8(entry)) || (entry_kind(entry) != 1 && entry_kind(entry) != 2 && !(((archive_format(a)&ARCHIVE_FORMAT_BASE_MASK)==ARCHIVE_FORMAT_TAR || rar_version) && (entry_kind(entry)==3 || entry_kind(entry)==4)))) {
                result = fail(error, capacity, "Archive entry limit or safe path/type policy exceeded."); break;
            }
            if (archive_entry_is_encrypted(entry) > 0) { result = 8; fail(error, capacity, "Encrypted ZIP testing is unsupported."); break; }
            if(rar_version && files>=rar_count){result=6;break;}
            uint32_t rar_crc=0;
            int64_t expected = archive_entry_size(entry); uint64_t read_bytes = 0;
            if (expected < 0 || (uint64_t)expected > limits.max_bytes - bytes) {
                result = fail(error, capacity, "Expanded size limit exceeded."); break;
            }
            for (;;) {
                if (cancelled(token)) { result = 2; break; }
                la_ssize_t amount = archive_read_data(a, buffer, sizeof(buffer));
                if (amount < 0) { result = integrity_error(a, error, capacity); break; }
                if (!amount) break;
                if ((uint64_t)amount > limits.max_bytes - bytes) { result = fail(error, capacity, "Expanded size limit exceeded."); break; }
                if(rar_version)rar_crc=crc32(rar_crc,(const Bytef *)buffer,(uInt)amount);
                bytes += amount; read_bytes += amount;
                if (progress) progress(context, files, bytes);
            }
            if (!result && read_bytes != (uint64_t)expected) result = 6;
            if(!result && rar_version && entry_kind(entry)==1 && rar_items[files].crc>=0 && rar_crc!=(uint32_t)rar_items[files].crc)result=7;
            if (!result) { files++; if (progress) progress(context, files, bytes); }
        }
        if (!result && status != ARCHIVE_EOF) result = integrity_error(a, error, capacity);
        if (!result && !is_zip && (archive_format(a) & ARCHIVE_FORMAT_BASE_MASK) == ARCHIVE_FORMAT_ZIP) {
            result = integrity_zip_directory(fd, (uint64_t)before.st_size, limits, token, &zip_entries, error, capacity);
            is_zip = 1;
        }
        if (!result && is_zip && files != zip_entries) result = 6;
        if (!result && rar_version && files != rar_count) result = 6;
        if (!result && rar_version && rar_missing) result = 11;
        if (!result && (archive_format(a) & ARCHIVE_FORMAT_BASE_MASK) == ARCHIVE_FORMAT_TAR) result = 9;
        archive_read_free(a);
    }
integrity_done:
    free(rar_items);
    if (cancelled(token)) result = 2;
    if (fstat(fd, &after) || !create_same_stat(&before, &after)) result = fail(error, capacity, "Archive changed during testing.");
    close(fd); return result;
}

#ifdef __APPLE__
#include <copyfile.h>
#endif
struct zip_envelope { uint32_t offset, size; uint16_t count, comment; unsigned char end[65557]; };
struct arkiv_zip_transaction {
    int source, parent, stage; char *name, *parent_path; struct stat stamp, replacement_stamp; int ready, seven; struct zip_envelope zip;
};
static void zip_put16(unsigned char *p, uint16_t v) { p[0]=v; p[1]=v>>8; }
static void zip_put32(unsigned char *p, uint32_t v) { zip_put16(p,v);zip_put16(p+2,v>>16); }
/* Reject ambiguous/special layouts; copy every accepted local record and metadata byte unchanged. */
static int zip_envelope_mode(int fd, struct zip_envelope *z, int aes) {
    struct stat st; unsigned char tail[65557];
    if(fstat(fd,&st)||!S_ISREG(st.st_mode)||st.st_size<22||st.st_size>=UINT32_MAX)return 0;
    size_t n=(uint64_t)st.st_size<sizeof(tail)?(size_t)st.st_size:sizeof(tail);
    if(pread(fd,tail,n,st.st_size-n)!=(ssize_t)n)return 0;
    size_t p=n-22;
    for(;;) { if(!memcmp(tail+p,"PK\005\006",4)&&integrity_u16(tail+p+20)==n-p-22)break;if(!p)return 0;p--; }
    unsigned char *e=tail+p;z->count=integrity_u16(e+10);z->offset=integrity_u32(e+16);z->size=integrity_u32(e+12);z->comment=integrity_u16(e+20);
    if(integrity_u16(e+4)||integrity_u16(e+6)||integrity_u16(e+8)!=z->count||z->count==65535||
       (uint64_t)z->offset+z->size!=(uint64_t)st.st_size-n+p)return 0;
    uint64_t cursor=z->offset, localEnd=0;
    for(unsigned i=0;i<z->count;i++) {
        unsigned char h[46],l[30];
        if(cursor+46>(uint64_t)z->offset+z->size||pread(fd,h,46,cursor)!=46||memcmp(h,"PK\001\002",4))return 0;
        uint16_t flags=integrity_u16(h+8), method=integrity_u16(h+10), name=integrity_u16(h+28), extra=integrity_u16(h+30);
        uint32_t off=integrity_u32(h+42), compressed=integrity_u32(h+20);
        uint64_t len=46u+name+extra+integrity_u16(h+32);
        if(!name||flags & ~(aes ? 0x080f : 0x080e) || (method!=0&&method!=8&&!(aes&&method==99))||((flags&1)!=0)!=(method==99)||integrity_u16(h+34)||compressed==UINT32_MAX||integrity_u32(h+24)==UINT32_MAX||
           cursor+len>(uint64_t)z->offset+z->size||off!=localEnd||pread(fd,l,30,off)!=30||memcmp(l,"PK\003\004",4)||
           integrity_u16(l+6)!=flags||integrity_u16(l+8)!=method||integrity_u16(l+26)!=name)return 0;
        unsigned char names[65535],localnames[65535];
        if(pread(fd,names,name,cursor+46)!=name||pread(fd,localnames,name,off+30)!=name||memcmp(names,localnames,name))return 0;
        if(aes&&(flags&1)) {
            /* libarchive skips data/HMAC initialization for nonregular entries.
               Reject every stored directory/type hint before password handling;
               a valid short password verifier is not payload authentication. */
            uint32_t attrs=integrity_u32(h+38);
            unsigned type=h[5]==3?(attrs>>16)&S_IFMT:0;
            if(names[name-1]=='/'||(attrs&0x10)||(type&&type!=S_IFREG))return 0;
        }
        /* ZIP64, encryption, Unicode path aliases and opaque extras are unsafe to reinterpret.
           Known timestamp/Unix ownership fields are preserved byte-for-byte. */
        unsigned char aes_fields[2][7]={{0}};int has_aes[2]={0};
        uint16_t lengths[2]={extra,integrity_u16(l+28)};
        uint64_t starts[2]={cursor+46+name,(uint64_t)off+30+name};
        for(int side=0;side<2;side++) {
            unsigned char fields[65535];size_t q=0;
            if(pread(fd,fields,lengths[side],starts[side])!=lengths[side])return 0;
            while(q<lengths[side]) { if(lengths[side]-q<4)return 0;unsigned tag=integrity_u16(fields+q),s=integrity_u16(fields+q+2);
                if(s>lengths[side]-q-4)return 0;
                if(aes&&tag==0x9901) {
                    if(has_aes[side]++||s!=7)return 0;
                    memcpy(aes_fields[side],fields+q+4,7);
                } else if(tag!=0x5455&&tag!=0x7875&&tag!=0x7855&&tag!=0x000a)return 0;
                q+=4+s;if(q>lengths[side])return 0;
            }
        }
        if(aes) {
            if(has_aes[0]!=(method==99)||has_aes[1]!=has_aes[0])return 0;
            if(method==99) {
                unsigned char *v=aes_fields[0];unsigned version=integrity_u16(v),strength=v[4],real=integrity_u16(v+5);
                if(memcmp(v,aes_fields[1],7)||(version!=1&&version!=2)||v[2]!='A'||v[3]!='E'||strength<1||strength>3||
                   (real!=0&&real!=8)||compressed<4*strength+16||(version==2&&integrity_u32(h+16)))return 0;
            }
            if(flags&8) {
                for(unsigned b=0;b<3;b++)if(integrity_u32(l+14+4*b)&&integrity_u32(l+14+4*b)!=integrity_u32(h+16+4*b))return 0;
            }
        }
        localEnd=(uint64_t)off+30+name+integrity_u16(l+28)+compressed;
        if(flags&8) { unsigned char d[16];if(pread(fd,d,16,localEnd)!=16)return 0;
            unsigned shift=!memcmp(d,"PK\007\010",4)?4:0;
            if(integrity_u32(d+shift)!=integrity_u32(h+16)||integrity_u32(d+shift+4)!=compressed||integrity_u32(d+shift+8)!=integrity_u32(h+24))return 0;
            localEnd+=12+shift;
        } else if(memcmp(l+14,h+16,12))return 0;
        if(localEnd>z->offset)return 0;
        cursor+=len;
    }
    if(cursor!=(uint64_t)z->offset+z->size||localEnd!=z->offset)return 0;
    memcpy(z->end,e,22+z->comment);return 1;
}
static int zip_envelope(int fd,struct zip_envelope *z) { return zip_envelope_mode(fd,z,0); }

/* WinZip AES uses the system libarchive codec/platform crypto. No plaintext is
   exposed to a snapshot until every entry's authentication and decoding passes. */
static int zip_encrypted_fd(int fd) {
    unsigned char sig[4];struct stat st;
    if(pread(fd,sig,4,0)!=4||memcmp(sig,"PK",2)||fstat(fd,&st)||st.st_size<22)return 0;
    unsigned char tail[65557];size_t n=st.st_size<(off_t)sizeof(tail)?(size_t)st.st_size:sizeof(tail);
    if(pread(fd,tail,n,st.st_size-n)!=(ssize_t)n)return -1;
    size_t p=n-22;for(;;){if(!memcmp(tail+p,"PK\005\006",4)&&integrity_u16(tail+p+20)==n-p-22)break;if(!p)return 0;p--;}
    uint64_t cursor=integrity_u32(tail+p+16);unsigned count=integrity_u16(tail+p+10);
    if(count==65535||cursor==UINT32_MAX)return 0; // Existing ordinary ZIP64 reader; never AES admission.
    for(unsigned i=0;i<count;i++) {
        unsigned char h[46];if(cursor+46>(uint64_t)st.st_size||pread(fd,h,46,cursor)!=46||memcmp(h,"PK\001\002",4))return 0;
        if((integrity_u16(h+8)&1)||integrity_u16(h+10)==99){struct zip_envelope z;return zip_envelope_mode(fd,&z,1)?1:-1;}
        cursor+=46u+integrity_u16(h+28)+integrity_u16(h+30)+integrity_u16(h+32);
    }
    return 0;
}
int arkiv_zip_encryption(const char *path) {int fd=create_open(path);if(fd<0)return -1;int r=zip_encrypted_fd(fd);close(fd);return r;}
static int zip_aes_error(struct archive *a) {
    const char *s=archive_error_string(a);if(!s)return 6;
    if(strstr(s,"Incorrect passphrase"))return 5;
    if(strstr(s,"Passphrase required"))return 4;
    if(strstr(s,"Authentication"))return 12;
    if(strstr(s,"CRC"))return 7;
    if(strstr(s,"unsupported")||strstr(s,"Unsupported"))return 8;
    return 6;
}
static int name_compare(const void *a,const void *b) {return strcmp(*(char *const *)a,*(char *const *)b);}
static int zip_aes_process(int fd,int out,const char *password,arkiv_limits limits,arkiv_cancel *token,arkiv_progress_callback progress,void *context) {
    struct zip_envelope z;struct stat before,after;
    if(!zip_envelope_mode(fd,&z,1)||fstat(fd,&before)||z.count>limits.max_entries)return 8;
    char **names=calloc(z.count?z.count:1,sizeof(char*));if(!names)return 8;
    int result=6;uint64_t cursor=z.offset,total=0,namesBytes=0;
    struct archive *a=NULL,*writer=NULL;
    struct tar_output spool={out,0,limits.max_bytes,token};
    for(unsigned i=0;i<z.count;i++) {
        if(cancelled(token)){result=2;goto done;}
        unsigned char h[46];if(pread(fd,h,46,cursor)!=46)goto done;
        unsigned n=integrity_u16(h+28);uint32_t size=integrity_u32(h+24),attrs=integrity_u32(h+38);
        if(n>4096||size>limits.max_bytes-total||(namesBytes+=n+1)>(64ULL<<20))goto done;
        total+=size;names[i]=calloc(n+1,1);if(!names[i])goto done;
        if(pread(fd,names[i],n,cursor+46)!=n||memchr(names[i],0,n))goto done;
        if(!(integrity_u16(h+8)&0x800))for(unsigned j=0;j<n;j++)if((unsigned char)names[i][j]>=128)goto done;
        if(n&&names[i][n-1]=='/')names[i][--n]=0;
        if(!safe_path(names[i]))goto done;
        if(h[5]==3) {unsigned type=(attrs>>16)&S_IFMT;if(type&&type!=S_IFREG&&type!=S_IFDIR){result=8;goto done;}}
        cursor+=46u+integrity_u16(h+28)+integrity_u16(h+30)+integrity_u16(h+32);
    }
    qsort(names,z.count,sizeof(char*),name_compare);
    for(unsigned i=1;i<z.count;i++)if(!strcmp(names[i-1],names[i]))goto done;
    if(!password){result=4;goto done;}
    a=archive_read_new();if(!a)goto done;
    archive_read_support_filter_none(a);archive_read_support_format_zip_seekable(a);
    /* Authenticate ordinary __MACOSX/._ records too; do not let the macOS
       reader hide or merge them as resource-fork metadata. */
    if(archive_read_set_format_option(a,"zip","mac-ext",NULL)!=ARCHIVE_OK||
       archive_read_add_passphrase(a,password)!=ARCHIVE_OK||lseek(fd,0,SEEK_SET)<0||archive_read_open_fd(a,fd,65536)!=ARCHIVE_OK)goto done;
    if(out>=0) {
        writer=archive_write_new();
        if(!writer||archive_write_set_format_pax_restricted(writer)!=ARCHIVE_OK||archive_write_set_bytes_per_block(writer,512)!=ARCHIVE_OK||
           archive_write_open(writer,&spool,NULL,create_tar_write,NULL)!=ARCHIVE_OK)goto done;
    }
    struct archive_entry *e;uint64_t bytes=0,entries=0;int status;unsigned char buffer[65536];
    while((status=archive_read_next_header(a,&e))==ARCHIVE_OK) {
        if(cancelled(token)){result=2;goto done;}
        const char *name=archive_entry_pathname_utf8(e);int kind=entry_kind(e);int64_t expected=archive_entry_size(e);
        if(++entries>z.count||!safe_path(name)||(kind!=1&&kind!=2)||expected<0||(uint64_t)expected>limits.max_bytes-bytes)goto done;
        if(kind!=1&&archive_entry_is_encrypted(e)>0){result=8;goto done;}
        if(writer&&archive_write_header(writer,e)!=ARCHIVE_OK)goto done;
        uint64_t actual=0;
        for(;;) {
            if(cancelled(token)){result=2;goto done;}
            la_ssize_t n=archive_read_data(a,buffer,sizeof(buffer));
            if(n<0){result=zip_aes_error(a);goto done;}if(!n)break;
            if((uint64_t)n>limits.max_bytes-bytes||(uint64_t)n>(uint64_t)expected-actual)goto done;
            actual+=n;bytes+=n;
            if(writer&&archive_write_data(writer,buffer,(size_t)n)!=n)goto done;
            if(progress)progress(context,entries,bytes);
        }
        if(actual!=(uint64_t)expected)goto done;
        if(writer&&archive_write_finish_entry(writer)!=ARCHIVE_OK)goto done;
    }
    if(status!=ARCHIVE_EOF){result=zip_aes_error(a);goto done;}
    if(entries!=z.count||bytes!=total)goto done;
    if(writer&&(archive_write_close(writer)!=ARCHIVE_OK||fsync(out)))goto done;
    result=0;
done:
    if(writer)archive_write_free(writer);
    if(a)archive_read_free(a);
    for(unsigned i=0;i<z.count;i++)free(names[i]);
    free(names);
    if(cancelled(token))result=2;
    if(fstat(fd,&after)||!create_same_stat(&before,&after))result=6;
    return result;
}
int arkiv_unlock_zip_aes(const char *path,const char *output,const char *password,arkiv_limits limits,arkiv_cancel *token,arkiv_progress_callback progress,void *context) {
    int in=create_open(path);if(in<0)return 6;
    int out=open(output,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(out<0){close(in);return 6;}
    struct stat before,after;int result=6;
    locale_t utf8=newlocale(LC_CTYPE_MASK,"en_US.UTF-8",NULL);if(!utf8)utf8=newlocale(LC_CTYPE_MASK,"C.UTF-8",NULL);
    if(utf8&&!fstat(in,&before)) {
        locale_t previous=uselocale(utf8);result=zip_aes_process(in,out,password,limits,token,progress,context);uselocale(previous);
        if(lstat(path,&after)||!create_same_stat(&before,&after))result=6;
    }
    if(utf8)freelocale(utf8);
    close(in);close(out);if(result)unlink(output);return result;
}
/* Multipart RAR: libarchive's own RAR/RAR5 readers see the pinned volumes through
   one callback dataset per descriptor (as archive_read_open_filenames does), never
   a concatenated stream and never a path. Every regular payload is CRC-checked
   here against the merged header evidence; output is a private TAR or nothing. */
struct rar_part { int fd; int64_t size, position; arkiv_cancel *token; unsigned char *buffer; };
static la_ssize_t rar_part_read(struct archive *a,void *data,const void **block) {
    struct rar_part *p=data;*block=p->buffer;
    if(cancelled(p->token)){archive_set_error(a,ECANCELED,"Cancelled");return ARCHIVE_FATAL;}
    int64_t left=p->size-p->position;size_t want=left<65536?(size_t)left:65536;
    if(!want)return 0;
    ssize_t n=pread(p->fd,p->buffer,want,(off_t)p->position);
    if(n<=0){archive_set_error(a,EIO,"Volume read failed");return ARCHIVE_FATAL;}
    p->position+=n;return n;
}
static la_int64_t rar_part_skip(struct archive *a,void *data,la_int64_t request) {
    (void)a;struct rar_part *p=data;if(request<0)return 0;
    if(request>p->size-p->position)request=p->size-p->position;
    p->position+=request;return request;
}
static la_int64_t rar_part_seek(struct archive *a,void *data,la_int64_t offset,int whence) {
    (void)a;struct rar_part *p=data;
    int64_t base=whence==SEEK_SET?0:whence==SEEK_CUR?p->position:whence==SEEK_END?p->size:-1;
    if(base<0||(offset<0&&-offset>base)||(offset>0&&offset>p->size-base))return ARCHIVE_FATAL;
    p->position=base+offset;return p->position;
}
static int rar_part_open(struct archive *a,void *data){(void)a;if(data)((struct rar_part *)data)->position=0;return ARCHIVE_OK;}
static int rar_part_switch(struct archive *a,void *old,void *next){(void)a;(void)old;if(next)((struct rar_part *)next)->position=0;return ARCHIVE_OK;}
static int rar_part_close(struct archive *a,void *data){(void)a;(void)data;return ARCHIVE_OK;}
unsigned arkiv_volumes_count(arkiv_volumes *);
int arkiv_rar_volumes_decode(arkiv_volumes *v,const char *output,arkiv_limits limits,arkiv_cancel *token,
                             arkiv_progress_callback progress,void *context,arkiv_metadata_callback metadata,void *metadata_context,
                             char *error,size_t capacity) {
    size_t count=0;int missing=0;const arkiv_rar_item *items=arkiv_volumes_rar_items(v,&count,&missing);
    unsigned parts=arkiv_volumes_count(v);
    if(!items||!parts||!count)return fail(error,capacity,"No validated RAR volume set.");
    if(cancelled(token))return 2;
    int result=arkiv_volumes_validate(v,token,error,capacity);if(result)return result;
    int out=-1;
    if(output){out=open(output,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(out<0)return fail(error,capacity,"Cannot create private RAR spool.");}
    struct rar_part *state=calloc(parts,sizeof(*state));struct archive *a=NULL,*writer=NULL;
    struct tar_output spool={out,0,limits.max_bytes<(20ULL<<30)?limits.max_bytes+(64ULL<<20):(20ULL<<30)+(64ULL<<20),token};
    locale_t utf8=newlocale(LC_CTYPE_MASK,"en_US.UTF-8",NULL);if(!utf8)utf8=newlocale(LC_CTYPE_MASK,"C.UTF-8",NULL);
    locale_t previous=utf8?uselocale(utf8):(locale_t)0;
    result=6;
    if(!state||!utf8){result=fail(error,capacity,"Cannot allocate the RAR volume reader.");goto done;}
    a=archive_read_new();if(!a)goto done;
    archive_read_support_filter_none(a);
    if(items[0].version==5)archive_read_support_format_rar5(a);else archive_read_support_format_rar(a);
    if(archive_read_set_open_callback(a,rar_part_open)||archive_read_set_read_callback(a,rar_part_read)||
       archive_read_set_skip_callback(a,rar_part_skip)||archive_read_set_seek_callback(a,rar_part_seek)||
       archive_read_set_switch_callback(a,rar_part_switch)||archive_read_set_close_callback(a,rar_part_close))goto done;
    for(unsigned i=0;i<parts;i++) {
        state[i]=(struct rar_part){arkiv_volumes_fd(v,i),(int64_t)arkiv_volumes_part_size(v,i),0,token,malloc(65536)};
        if(!state[i].buffer||archive_read_append_callback_data(a,&state[i])!=ARCHIVE_OK){result=fail(error,capacity,"Cannot allocate the RAR volume reader.");goto done;}
    }
    if(archive_read_open1(a)!=ARCHIVE_OK){result=integrity_error(a,error,capacity);goto done;}
    if(out>=0) {
        writer=archive_write_new();
        if(!writer||archive_write_set_format_pax_restricted(writer)!=ARCHIVE_OK||archive_write_set_bytes_per_block(writer,512)!=ARCHIVE_OK||
           archive_write_open(writer,&spool,NULL,create_tar_write,NULL)!=ARCHIVE_OK){result=fail(error,capacity,"Cannot write the private RAR spool.");goto done;}
    }
    struct archive_entry *e;size_t entries=0;uint64_t bytes=0;int status;unsigned char *buffer=malloc(65536);
    if(!buffer){result=fail(error,capacity,"Cannot allocate the RAR volume reader.");goto done;}
    result=0;
    while((status=archive_read_next_header(a,&e))==ARCHIVE_OK) {
        if(cancelled(token)){result=2;break;}
        const char *name=archive_entry_pathname_utf8(e);int kind=entry_kind(e);int64_t expected=archive_entry_size(e);
        if(entries>=count){fail(error,capacity,"RAR volumes contain more entries than their headers declare.");result=6;break;}
        const arkiv_rar_item *item=&items[entries];
        if(!safe_path(name)||!kind||archive_entry_is_encrypted(e)>0||expected<0||(uint64_t)expected>limits.max_bytes-bytes||
           (kind==1&&expected!=item->unpacked)){result=fail(error,capacity,"Archive entry limit or safe path/type policy exceeded.");break;}
        if(metadata) {
            double t=archive_entry_mtime_is_set(e)?(double)archive_entry_mtime(e)+(double)archive_entry_mtime_nsec(e)/1e9:__builtin_nan("");
            char method[24];snprintf(method,sizeof(method),"RAR%u m%u",item->version,item->method);
            metadata(metadata_context,name,item->directory?-1:item->packed,t,item->directory?NULL:method,0,item->directory?-1:item->crc,item->mode,item->attributes);
        }
        if(writer&&archive_write_header(writer,e)!=ARCHIVE_OK){result=fail(error,capacity,"Insufficient space or private RAR spool write failure.");break;}
        uint32_t crc=0;uint64_t actual=0;
        for(;;) {
            if(cancelled(token)){result=2;break;}
            la_ssize_t n=archive_read_data(a,buffer,65536);
            if(n<0){result=integrity_error(a,error,capacity);break;}
            if(!n)break;
            if((uint64_t)n>limits.max_bytes-bytes||(uint64_t)n>(uint64_t)expected-actual){result=fail(error,capacity,"Expanded size limit exceeded.");break;}
            crc=(uint32_t)crc32(crc,(const Bytef *)buffer,(uInt)n);actual+=(uint64_t)n;bytes+=(uint64_t)n;
            if(writer&&archive_write_data(writer,buffer,(size_t)n)!=n){result=fail(error,capacity,"Insufficient space or private RAR spool write failure.");break;}
            if(progress)progress(context,entries,bytes);
        }
        if(result)break;
        if(actual!=(uint64_t)expected){fail(error,capacity,"RAR payload is truncated.");result=6;break;}
        if(kind==1&&item->crc>=0&&crc!=(uint32_t)item->crc){fail(error,capacity,"RAR payload CRC does not match.");result=7;break;}
        if(writer&&archive_write_finish_entry(writer)!=ARCHIVE_OK){result=fail(error,capacity,"Insufficient space or private RAR spool write failure.");break;}
        entries++;if(progress)progress(context,entries,bytes);
    }
    free(buffer);
    if(!result) {
        if(status!=ARCHIVE_EOF)result=integrity_error(a,error,capacity);
        else if(entries!=count){fail(error,capacity,"RAR volumes end before every declared entry was decoded.");result=6;}
    }
    if(!result&&writer&&(archive_write_close(writer)!=ARCHIVE_OK||fsync(out)))result=fail(error,capacity,"Insufficient space or private RAR spool write failure.");
    if(!result)result=arkiv_volumes_validate(v,token,error,capacity);
    if(!result&&missing)result=11;
done:
    if(writer)archive_write_free(writer);
    if(a)archive_read_free(a);
    if(state)for(unsigned i=0;i<parts;i++)free(state[i].buffer);
    free(state);
    if(utf8){uselocale(previous);freelocale(utf8);}
    if(cancelled(token))result=2;
    if(out>=0){close(out);if(result&&result!=11)unlink(output);}
    return result;
}
int arkiv_rar_volume_candidate(const char *path) {
    int fd=create_open(path);if(fd<0)return -1;
    unsigned char h[64];ssize_t n=pread(fd,h,sizeof(h),0);close(fd);
    if(n<7||memcmp(h,"Rar!\x1a\x07",6))return 0;
    if(h[6]==0)return n<12||h[9]!=0x73||(h[10]&1);
    if(n<12||h[6]!=1||h[7]!=0)return 0;
    size_t p=12;uint64_t value[5]={0};
    for(int field=0;field<5;field++) { // size, type, flags, [extra], [data] then archive flags
        if(field==3&&!(value[2]&1)){continue;}
        if(field==4&&!(value[2]&2)){continue;}
        unsigned shift=0;
        for(;;){if(p>=(size_t)n||shift>63)return 1;unsigned c=h[p++];value[field]|=(uint64_t)(c&127)<<shift;shift+=7;if(!(c&128))break;}
    }
    if(value[1]!=1)return 1;
    uint64_t flags=0;unsigned shift=0;
    for(;;){if(p>=(size_t)n||shift>63)return 1;unsigned c=h[p++];flags|=(uint64_t)(c&127)<<shift;shift+=7;if(!(c&128))break;}
    return (flags&1)!=0;
}
int arkiv_zip_aes_entries(const char *path,arkiv_metadata_callback cb,void *ctx) {
    int fd=create_open(path);if(fd<0)return 1;struct zip_envelope z;int result=1;
    if(!zip_envelope_mode(fd,&z,1))goto done;
    uint64_t cursor=z.offset;
    for(unsigned i=0;i<z.count;i++) {
        unsigned char h[46],extra[65535];char name[4097];if(pread(fd,h,46,cursor)!=46)goto done;
        unsigned n=integrity_u16(h+28),x=integrity_u16(h+30),method=integrity_u16(h+10),version=0;
        if(n>4096||pread(fd,name,n,cursor+46)!=n||pread(fd,extra,x,cursor+46+n)!=x)goto done;
        name[n]=0;
        if(method==99)for(unsigned p=0;p<x;p+=4+integrity_u16(extra+p+2))if(integrity_u16(extra+p)==0x9901){version=integrity_u16(extra+p+4);method=integrity_u16(extra+p+9);}
        uint32_t attrs=integrity_u32(h+38);
        cb(ctx,name,integrity_u32(h+20),__builtin_nan(""),method==0?"Store":"Deflate",!!(integrity_u16(h+8)&1),version==2?-1:(int64_t)integrity_u32(h+16),h[5]==3?(int64_t)(attrs>>16):-1,h[5]==3?-1:(int64_t)attrs);
        cursor+=46u+n+x+integrity_u16(h+32);
    }
    result=0;
done:close(fd);return result;
}

static arkiv_zip_transaction *rewrite_begin(const char *path,int seven,char *error,size_t cap,const char *password,arkiv_cancel *token) {
    arkiv_zip_transaction *t=calloc(1,sizeof(*t));if(!t)return NULL;
    t->source=t->parent=t->stage=-1;t->seven=seven;
    char *parent=strdup(path);char *slash=parent?strrchr(parent,'/'):NULL;
    if(!slash||!slash[1])goto bad;
    t->name=strdup(slash+1);if(slash==parent)slash[1]=0;else *slash=0;
    t->parent=create_open(parent);t->parent_path=parent;parent=NULL;
    if(t->parent<0||!t->name)goto bad;
    t->source=openat(t->parent,t->name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if(t->source<0||fstat(t->source,&t->stamp)||(seven==1?arkiv_seven_probe_append(t->source)!=0:seven==0?!zip_envelope(t->source,&t->zip):0)||faccessat(t->parent,t->name,W_OK,0)||faccessat(t->parent,".",W_OK|X_OK,0))goto bad;
    if(seven==2) {uint32_t flags=0;
        if(!password||arkiv_seven_policy(t->source,password,&flags,seven_cancel,token)||!(flags&3)||(flags&4)||!(flags&8)||!(flags&16))goto bad;
    }
    return t;
bad: free(parent);arkiv_zip_end(t);fail(error,cap,seven?"This archive is read-only. Add requires a writable, plain, non-solid single 7z archive with supported metadata.":"This archive is read-only. Editing requires a writable, ordinary ZIP32 archive with supported metadata.");return NULL;
}
arkiv_zip_transaction *arkiv_zip_begin(const char *path,char *error,size_t cap) { return rewrite_begin(path,0,error,cap,NULL,NULL); }
arkiv_zip_transaction *arkiv_seven_begin(const char *path,char *error,size_t cap) { return rewrite_begin(path,1,error,cap,NULL,NULL); }
arkiv_zip_transaction *arkiv_seven_encrypted_begin(const char *path,const char *password,arkiv_cancel *token,char *error,size_t cap) { return rewrite_begin(path,2,error,cap,password,token); }
void arkiv_zip_end(arkiv_zip_transaction *t) { if(!t)return;if(t->source>=0)close(t->source);if(t->parent>=0)close(t->parent);if(t->stage>=0)close(t->stage);free(t->name);free(t->parent_path);free(t); }
static int zip_copy(int in,int out,uint64_t start,uint64_t length,arkiv_cancel *token) {
    unsigned char buffer[65536];while(length) { if(cancelled(token))return 2;size_t n=length<sizeof(buffer)?length:sizeof(buffer);
        if(pread(in,buffer,n,start)!=(ssize_t)n)return 1;
        size_t done=0;while(done<n){ssize_t w=write(out,buffer+done,n-done);if(w<=0)return 1;done+=w;}start+=n;length-=n;
    }return 0;
}
/* Resolve the listing ordinal against the pinned central directory, without decoding aliases. */
int arkiv_zip_replacement_method(arkiv_zip_transaction *t, size_t ordinal, size_t count, const char *name) {
    if(!t||t->seven||!name||count!=t->zip.count||ordinal>=count)return -1;
    uint64_t cursor=t->zip.offset;
    for(size_t i=0;i<count;i++) {
        unsigned char h[46],raw[65535];
        if(cursor+46>(uint64_t)t->zip.offset+t->zip.size||pread(t->source,h,46,cursor)!=46||memcmp(h,"PK\001\002",4))return -1;
        unsigned n=integrity_u16(h+28);
        if(cursor+46+n+integrity_u16(h+30)+integrity_u16(h+32)>(uint64_t)t->zip.offset+t->zip.size)return -1;
        if(i==ordinal) {
            unsigned mode=integrity_u32(h+38)>>16;
            if(strlen(name)!=n||!n||name[n-1]=='/'||(mode&S_IFMT && (mode&S_IFMT)!=S_IFREG)||
               (integrity_u32(h+38)&0x10)||pread(t->source,raw,n,cursor+46)!=(ssize_t)n||memcmp(raw,name,n))return -1;
            if(!(integrity_u16(h+8)&0x800))for(unsigned q=0;q<n;q++)if(raw[q]>=128)return -1;
            return integrity_u16(h+10);
        }
        cursor+=46+n+integrity_u16(h+30)+integrity_u16(h+32);
    }
    return -1;
}
/* Conservative time interpretation, separate from editing eligibility. A bad/unknown
   time does not change existing editing behavior. UT is signed Unix seconds; do not
   guess post-2038 unsigned interpretations. NTFS timestamps are deferred here. */
static int zip_ut_time(int fd,uint64_t start,size_t length,int central,int *present,uint32_t *mtime) {
    unsigned char extra[65535];size_t q=0;*present=0;
    if(length>sizeof(extra)||pread(fd,extra,length,start)!=(ssize_t)length)return 0;
    while(q<length) {
        if(length-q<4)return 0;
        unsigned tag=integrity_u16(extra+q),n=integrity_u16(extra+q+2);q+=4;
        if(n>length-q)return 0;
        if(tag==0x000a)return 0; /* Never silently discard a competing NTFS time. */
        if(tag==0x5455) {
            if(*present||n<5)return 0;
            unsigned flags=extra[q];
            if((flags&~7)||!(flags&1))return 0;
            unsigned expected=1+4*((flags&1)!=0)+4*((flags&2)!=0)+4*((flags&4)!=0);
            if(central?n!=5:n!=expected)return 0;
            *mtime=integrity_u32(extra+q+1);
            if(*mtime>INT32_MAX)return 0;
            *present=1;
        }
        q+=n;
    }
    return 1;
}
/* 1: UTC Unix seconds, 2: packed DOS date/time, 0: unknown/ambiguous. */
int arkiv_zip_modification_time(arkiv_zip_transaction *t,size_t ordinal,size_t count,const char *name,int64_t *value) {
    if(!value||arkiv_zip_replacement_method(t,ordinal,count,name)<0)return 0;
    struct stat held,current;
    if(fstat(t->source,&held)||fstatat(t->parent,t->name,&current,AT_SYMLINK_NOFOLLOW)||
       !create_same_stat(&held,&t->stamp)||!create_same_stat(&current,&t->stamp))return 0;
    uint64_t cursor=t->zip.offset;
    for(size_t i=0;i<count;i++) {
        unsigned char h[46],l[30];
        if(pread(t->source,h,46,cursor)!=46)return 0;
        unsigned n=integrity_u16(h+28);
        if(i==ordinal) {
            uint64_t off=integrity_u32(h+42);
            if(pread(t->source,l,30,off)!=30||memcmp(h+12,l+10,4))return 0;
            int cp=0,lp=0;uint32_t ct=0,lt=0;
            if(!zip_ut_time(t->source,cursor+46+n,integrity_u16(h+30),1,&cp,&ct)||
               !zip_ut_time(t->source,off+30+n,integrity_u16(l+28),0,&lp,&lt)||
               (cp&&lp&&ct!=lt))return 0;
            int kind=(cp||lp)?1:2;
            *value=kind==1?(cp?ct:lt):integrity_u32(h+12);
            if(fstat(t->source,&held)||fstatat(t->parent,t->name,&current,AT_SYMLINK_NOFOLLOW)||
               !create_same_stat(&held,&t->stamp)||!create_same_stat(&current,&t->stamp))return 0;
            return kind;
        }
        cursor+=46+n+integrity_u16(h+30)+integrity_u16(h+32);
    }
    return 0;
}
int arkiv_file_pin_mtime(arkiv_file_pin *p,int64_t *seconds,int32_t *nanoseconds) {
    if(!seconds||!nanoseconds||!arkiv_file_pin_valid(p))return 0;
#ifdef __APPLE__
    *seconds=p->stamp.st_mtimespec.tv_sec;*nanoseconds=p->stamp.st_mtimespec.tv_nsec;
#else
    *seconds=p->stamp.st_mtim.tv_sec;*nanoseconds=p->stamp.st_mtim.tv_nsec;
#endif
    return 1;
}
/* Read one newly encoded regular-file payload; metadata comes from the old record. */
static int zip_update_content(int fd,uint64_t central,unsigned char *h,unsigned char *l,uint64_t *start) {
    if(pread(fd,h,46,central)!=46||memcmp(h,"PK\001\002",4)||
       (integrity_u32(h+38)&0x10)||((integrity_u32(h+38)>>16)&S_IFMT)!=S_IFREG)return 0;
    uint64_t off=integrity_u32(h+42);
    if(pread(fd,l,30,off)!=30||memcmp(l,"PK\003\004",4))return 0;
    *start=off+30u+integrity_u16(l+26)+integrity_u16(l+28);
    return 1;
}
/* Keep masks follow listing ordinals: accepted ZIPs have identical local/central order.
   Deletion leaves retained local records byte-identical; rename changes names and encoding flags.
   Replacement splices generated compressed bytes into the selected record, retaining its metadata. */
static int zip_preserve_method(unsigned char *content, unsigned method, int *empty) {
 *empty=0;
 if(method==8 && integrity_u16(content+10)==0 && !integrity_u32(content+16) && !integrity_u32(content+20) && !integrity_u32(content+24)) {
  *empty=1;zip_put16(content+10,8);zip_put32(content+20,2);
  if(integrity_u16(content+6)<20)zip_put16(content+6,20);
 }
 return integrity_u16(content+10)==method;
}
static int zip_prepare(arkiv_zip_transaction *t,const char *addition,const unsigned char *keep,const char *const *oldnames,const char *const *names,size_t count,size_t replacement,const char *expected,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap,const int64_t *updates,const unsigned char *incoming_keep,size_t incoming_count, int preserve_methods) {
    uint64_t *incomingCenters=NULL;uint32_t *newOffsets=NULL;unsigned char *seenUpdates=NULL;
    int in=-1,out=-1,result=1;struct zip_envelope z;struct stat st;uint32_t *offsets=NULL;unsigned char content[46], contentLocal[30];uint64_t contentStart=0;
    int replacing=replacement!=SIZE_MAX, emptyDeflate=0;
    if(!t||t->seven||t->stage>=0||t->ready)goto done;
    if(keep && count!=t->zip.count)goto done;
    if(addition) {
        in=create_open(addition);
        if(in<0||!zip_envelope(in,&z)||(!replacing&&(t->zip.count+z.count>=65535||
           (uint64_t)t->zip.offset+z.offset+t->zip.size+z.size+22+t->zip.comment>=UINT32_MAX)))goto done;
        if(replacing) {
            int method=arkiv_zip_replacement_method(t,replacement,count,expected);
            if(method<0||z.count!=1||pread(in,content,46,z.offset)!=46||pread(in,contentLocal,30,0)!=30||
               (integrity_u32(content+38)&0x10)||
               ((integrity_u32(content+38)>>16)&S_IFMT)!=S_IFREG)goto done;
            /* Apple libarchive forces Store for empty input, even when Deflate was requested.
               Preserve the target method using the RFC 1951 final fixed block containing only
               end-of-block (03 00). Accept only a genuine zero-byte, zero-CRC stored record. */
            if(method==8 && integrity_u16(content+10)==0 &&
               integrity_u32(content+16)==0 && integrity_u32(content+20)==0 && integrity_u32(content+24)==0) {
                emptyDeflate=1;
                zip_put16(content+10,8);zip_put32(content+20,2);
                if(integrity_u16(content+6)<20)zip_put16(content+6,20);
            }
            if(integrity_u16(content+10)!=method)goto done;
            contentStart=30u+integrity_u16(contentLocal+26)+integrity_u16(contentLocal+28);
        }
    } else if(replacing)goto done;
    else if(count!=t->zip.count||(!keep&&!names&&count))goto done;
    if(updates) {
        if(!addition||!keep||(!incoming_keep&&incoming_count)||incoming_count!=z.count||replacing||names)goto done;
        incomingCenters=calloc(z.count+1,sizeof(*incomingCenters));
        newOffsets=calloc(z.count?z.count:1,sizeof(*newOffsets));
        seenUpdates=calloc(z.count?z.count:1,1);
        if(!incomingCenters||!newOffsets||!seenUpdates)goto done;
        uint64_t cursor=z.offset;
        for(size_t i=0;i<z.count;i++) {
            unsigned char h[46];
            if(incoming_keep[i]>1||pread(in,h,46,cursor)!=46)goto done;
            incomingCenters[i]=cursor;
            cursor+=46u+integrity_u16(h+28)+integrity_u16(h+30)+integrity_u16(h+32);
        }
        for(size_t i=0;i<count;i++) {
            if(!keep[i]||updates[i]<-1)goto done;
            if(updates[i]>=0) {
                if((uint64_t)updates[i]>=z.count||incoming_keep[updates[i]]||seenUpdates[updates[i]])goto done;
                seenUpdates[updates[i]]=1;
            }
        }
    } else if(incoming_keep)goto done;
    t->stage=create_open(stage);if(t->stage<0)goto done;
    if(fstat(t->stage,&st)||!S_ISDIR(st.st_mode)||st.st_uid!=geteuid()||(st.st_mode&077)!=0||st.st_dev!=t->stamp.st_dev)goto done;
    out=openat(t->stage,"replacement.zip",O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0600);if(out<0)goto done;
    if(addition&&!replacing&&!keep) {
    result=zip_copy(t->source,out,0,t->zip.offset,token);if(result)goto done;
    result=zip_copy(in,out,0,z.offset,token);if(result)goto done;
    result=zip_copy(t->source,out,t->zip.offset,t->zip.size,token);if(result)goto done;
    uint64_t cursor=z.offset;
    for(unsigned i=0;i<z.count;i++) {
        unsigned char h[46];if(pread(in,h,46,cursor)!=46){result=1;goto done;}
        zip_put32(h+42,integrity_u32(h+42)+t->zip.offset);
        if(write(out,h,46)!=46){result=1;goto done;}
        uint64_t len=integrity_u16(h+28)+integrity_u16(h+30)+integrity_u16(h+32);
        result=zip_copy(in,out,cursor+46,len,token);if(result)goto done;cursor+=46+len;
    }
    unsigned char *e=t->zip.end;zip_put16(e+8,t->zip.count+z.count);zip_put16(e+10,t->zip.count+z.count);
    zip_put32(e+12,t->zip.size+z.size);zip_put32(e+16,t->zip.offset+z.offset);
    if(write(out,e,22+t->zip.comment)!=22+t->zip.comment){result=1;goto done;}
    } else {
        offsets=calloc(count?count:1,sizeof(*offsets));if(!offsets)goto done;
        uint64_t cursor=t->zip.offset, centralEnd=(uint64_t)t->zip.offset+t->zip.size;unsigned retained=0;
        for(size_t i=0;i<count;i++) {
            unsigned char h[46],l[30];
            if(cancelled(token)){result=2;goto done;}
            if(cursor+46>centralEnd||pread(t->source,h,46,cursor)!=46||memcmp(h,"PK\001\002",4))goto done;
            unsigned n=integrity_u16(h+28),extra=integrity_u16(h+30),comment=integrity_u16(h+32);
            uint64_t off=integrity_u32(h+42),recordEnd;
            if((keep&&keep[i]>1)||cursor+46+n+extra+comment>centralEnd||off+30>t->zip.offset)goto done;
            if(pread(t->source,l,30,off)!=30||memcmp(l,"PK\003\004",4)||integrity_u16(l+26)!=n)goto done;
            recordEnd=off+30+n+integrity_u16(l+28)+integrity_u32(h+20);
            if(recordEnd>t->zip.offset)goto done;
            if(integrity_u16(h+8)&8) { unsigned char d[4];if(recordEnd+4>t->zip.offset||pread(t->source,d,4,recordEnd)!=4)goto done;recordEnd+=!memcmp(d,"PK\007\010",4)?16:12; }
            if(recordEnd>t->zip.offset)goto done;
            if(!keep||keep[i]) {
                off_t position=lseek(out,0,SEEK_CUR);if(position<0||(uint64_t)position+recordEnd-off>=UINT32_MAX)goto done;
                offsets[i]=(uint32_t)position;
                if(updates && updates[i]>=0) {
                    unsigned mode=integrity_u32(h+38)>>16;
                    if((integrity_u32(h+38)&0x10)||((mode&S_IFMT)&&(mode&S_IFMT)!=S_IFREG)||
                       !zip_update_content(in,incomingCenters[updates[i]],content,contentLocal,&contentStart))goto done;
                    emptyDeflate=0;
                    if(preserve_methods && !zip_preserve_method(content,integrity_u16(h+10),&emptyDeflate))goto done;
                }
                if((replacing&&i==replacement)||(updates&&updates[i]>=0)) {
                    uint64_t length=30u+n+integrity_u16(l+28)+integrity_u32(content+20)+(integrity_u16(h+8)&8?16:0);
                    if((uint64_t)position+length>=UINT32_MAX)goto done;
                    memcpy(l+14,content+16,12);
                    zip_put16(l+8,integrity_u16(content+10));
                    zip_put16(l+6,(integrity_u16(l+6)&~6)|(integrity_u16(content+8)&6));
                    if(integrity_u16(l+4)<integrity_u16(content+6))zip_put16(l+4,integrity_u16(content+6));
                    if(write(out,l,30)!=30)goto done;
                    result=zip_copy(t->source,out,off+30,n+integrity_u16(l+28),token);if(result)goto done;
                    if(emptyDeflate) {
                        const unsigned char emptyBlock[2]={3,0};
                        result=1;if(write(out,emptyBlock,sizeof(emptyBlock))!=(ssize_t)sizeof(emptyBlock))goto done;
                    } else {
                        result=zip_copy(in,out,contentStart,integrity_u32(content+20),token);if(result)goto done;
                    }
                    result=1;
                    if(integrity_u16(h+8)&8) {
                        unsigned char descriptor[16]={'P','K',7,8};memcpy(descriptor+4,content+16,12);
                        if(write(out,descriptor,16)!=16)goto done;
                    }
                } else if(names && names[i]) {
                    unsigned char original[65535],commentBytes[65535];
                    size_t length=strlen(names[i]);uint16_t flags=integrity_u16(h+8);
                    if(!oldnames||!oldnames[i]||!length||length>65535||strlen(oldnames[i])!=n||
                       pread(t->source,original,n,cursor+46)!=(ssize_t)n||memcmp(original,oldnames[i],n))goto done;
                    /* Legacy non-ASCII names cannot be mapped to the decoded listing reliably.
                       Bit 11 also governs comments: never reinterpret a legacy non-ASCII comment. */
                    if(!(flags&0x800)) {
                        for(unsigned q=0;q<n;q++)if(original[q]>=128)goto done;
                        int unicode=0;for(size_t q=0;q<length;q++)if((unsigned char)names[i][q]>=128)unicode=1;
                        if(unicode) {
                            if(pread(t->source,commentBytes,comment,cursor+46+n+extra)!=(ssize_t)comment)goto done;
                            for(unsigned q=0;q<comment;q++)if(commentBytes[q]>=128)goto done;
                            flags|=0x800;
                        }
                    }
                    if((uint64_t)position+recordEnd-off+length-n>=UINT32_MAX)goto done;
                    zip_put16(l+6,flags);zip_put16(l+26,length);
                    if(write(out,l,30)!=30||write(out,names[i],length)!=(ssize_t)length)goto done;
                    result=zip_copy(t->source,out,off+30+n,recordEnd-off-30-n,token);if(result)goto done;
                } else {
                    result=zip_copy(t->source,out,off,recordEnd-off,token);if(result)goto done;
                }
                result=1;retained++;
            }
            if(callback)callback(context,i+1,recordEnd);
            cursor+=46+n+extra+comment;
        }
        off_t additionOffset=lseek(out,0,SEEK_CUR);
        if(additionOffset<0)goto done;
        if(addition && keep) {
            if(incoming_keep) {
                for(size_t j=0;j<z.count;j++) {
                    if(!incoming_keep[j])continue;
                    unsigned char h[46],next[46];
                    if(pread(in,h,46,incomingCenters[j])!=46)goto done;
                    uint64_t off=integrity_u32(h+42),end=z.offset;
                    if(j+1<z.count) { if(pread(in,next,46,incomingCenters[j+1])!=46)goto done;end=integrity_u32(next+42); }
                    off_t position=lseek(out,0,SEEK_CUR);
                    if(position<0||end<off||(uint64_t)position+end-off>=UINT32_MAX)goto done;
                    newOffsets[j]=(uint32_t)position;
                    result=zip_copy(in,out,off,end-off,token);if(result)goto done;result=1;
                }
            } else { result=zip_copy(in,out,0,z.offset,token);if(result)goto done;result=1; }
        }
        off_t central=lseek(out,0,SEEK_CUR);if(central<0||central>=UINT32_MAX)goto done;
        cursor=t->zip.offset;
        for(size_t i=0;i<count;i++) {
            if(cancelled(token)){result=2;goto done;}
            unsigned char h[46];if(cursor+46>centralEnd||pread(t->source,h,46,cursor)!=46||memcmp(h,"PK\001\002",4))goto done;
            unsigned n=integrity_u16(h+28),rest=integrity_u16(h+30)+integrity_u16(h+32);
            if(cursor+46+n+rest>centralEnd)goto done;
            if(!keep||keep[i]) {
                zip_put32(h+42,offsets[i]);
                if(updates&&updates[i]>=0 && !zip_update_content(in,incomingCenters[updates[i]],content,contentLocal,&contentStart))goto done;
                if(updates&&updates[i]>=0&&preserve_methods&&!zip_preserve_method(content,integrity_u16(h+10),&emptyDeflate))goto done;
                if((replacing&&i==replacement)||(updates&&updates[i]>=0)) {
                    zip_put16(h+10,integrity_u16(content+10));
                    memcpy(h+16,content+16,12);
                    zip_put16(h+8,(integrity_u16(h+8)&~6)|(integrity_u16(content+8)&6));
                    if(integrity_u16(h+6)<integrity_u16(content+6))zip_put16(h+6,integrity_u16(content+6));
                }
                if(names && names[i]) {
                    size_t length=strlen(names[i]);uint16_t flags=integrity_u16(h+8);
                    for(size_t q=0;q<length;q++)if((unsigned char)names[i][q]>=128)flags|=0x800;
                    zip_put16(h+8,flags);zip_put16(h+28,length);
                    if(write(out,h,46)!=46||write(out,names[i],length)!=(ssize_t)length)goto done;
                    result=zip_copy(t->source,out,cursor+46+n,rest,token);
                } else {
                    if(write(out,h,46)!=46)goto done;
                    result=zip_copy(t->source,out,cursor+46,n+rest,token);
                }
                if(result)goto done;
                result=1;
            }
            cursor+=46+n+rest;
        }
        if(addition && keep) {
            uint64_t extraCursor=z.offset;
            for(unsigned i=0;i<z.count;i++) {
                unsigned char h[46];
                if(pread(in,h,46,extraCursor)!=46)goto done;
                uint64_t length=integrity_u16(h+28)+integrity_u16(h+30)+integrity_u16(h+32);
                if(incoming_keep&&!incoming_keep[i]) { extraCursor+=46+length;continue; }
                uint64_t offset=incoming_keep?newOffsets[i]:(uint64_t)integrity_u32(h+42)+additionOffset;
                if(offset>=UINT32_MAX)goto done;
                zip_put32(h+42,offset);
                if(write(out,h,46)!=46)goto done;
                result=zip_copy(in,out,extraCursor+46,length,token);if(result)goto done;
                result=1;extraCursor+=46+length;retained++;
            }
        }
        off_t finish=lseek(out,0,SEEK_CUR);if(finish<central||(uint64_t)finish+22+t->zip.comment>=UINT32_MAX)goto done;
        unsigned char *e=t->zip.end;zip_put16(e+8,retained);zip_put16(e+10,retained);zip_put32(e+12,finish-central);zip_put32(e+16,central);
        if(write(out,e,22+t->zip.comment)!=22+t->zip.comment)goto done;
        result=0;
    }
#ifdef __APPLE__
    if(fcopyfile(t->source,out,NULL,COPYFILE_METADATA)){result=1;goto done;}
#else
    if(fchmod(out,t->stamp.st_mode&07777)){result=1;goto done;}
#endif
    if(fsync(out)){result=1;goto done;}
    char *output=NULL;if(asprintf(&output,"%s/replacement.zip",stage)<0){result=1;goto done;}
    result=arkiv_test(output,NULL,(arkiv_limits){100000,20ULL*1024*1024*1024},token,callback,context,error,cap);free(output);
    if(result!=0&&result!=2)result=1;
    if(!result) { if(fstat(out,&t->replacement_stamp))result=1;else t->ready=1; }
done:free(incomingCenters);free(newOffsets);free(seenUpdates);free(offsets);if(in>=0)close(in);if(out>=0)close(out);if(result==1)fail(error,cap,"Cannot safely build and verify the updated ZIP. Original archive unchanged.");return result;
}
int arkiv_zip_prepare(arkiv_zip_transaction *t,const char *addition,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    return zip_prepare(t,addition,NULL,NULL,NULL,0,SIZE_MAX,NULL,stage,token,callback,context,error,cap,NULL,NULL,0,0);
}
int arkiv_zip_prepare_selected(arkiv_zip_transaction *t,const char *addition,const int64_t *updates,size_t count,size_t incoming_count,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
 if(!updates||incoming_count<1)return fail(error,cap,"Choose at least one qualifying replacement file.");
 unsigned char *keep=malloc(count?count:1),*append=calloc(incoming_count,1);
 if(!keep||!append){free(keep);free(append);return 1;}memset(keep,1,count);
 size_t selected=0;for(size_t i=0;i<count;i++)if(updates[i]>=0)selected++;
 int result=selected==incoming_count?zip_prepare(t,addition,keep,NULL,NULL,count,SIZE_MAX,NULL,stage,token,callback,context,error,cap,updates,append,incoming_count,1):1;
 free(keep);free(append);return result;
}
int arkiv_zip_prepare_merge(arkiv_zip_transaction *t,const char *addition,const int64_t *updates,size_t count,const unsigned char *incoming_keep,size_t incoming_count,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!updates||(!incoming_keep&&incoming_count))return fail(error,cap,"Invalid folder merge plan.");
    unsigned char *keep=malloc(count?count:1);if(!keep)return 1;memset(keep,1,count);
    int result=zip_prepare(t,addition,keep,NULL,NULL,count,SIZE_MAX,NULL,stage,token,callback,context,error,cap,updates,incoming_keep,incoming_count,0);
    free(keep);return result;
}
int arkiv_zip_prepare_subtree(arkiv_zip_transaction *t,const char *addition,const unsigned char *keep,size_t count,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!addition||!keep)return fail(error,cap,"Invalid subtree replacement.");
    return zip_prepare(t,addition,keep,NULL,NULL,count,SIZE_MAX,NULL,stage,token,callback,context,error,cap,NULL,NULL,0,0);
}
int arkiv_zip_prepare_delete(arkiv_zip_transaction *t,const unsigned char *keep,size_t count,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    return zip_prepare(t,NULL,keep,NULL,NULL,count,SIZE_MAX,NULL,stage,token,callback,context,error,cap,NULL,NULL,0,0);
}

int arkiv_zip_prepare_rename(arkiv_zip_transaction *t,const char *const *oldnames,const char *const *names,size_t count,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!oldnames||!names)return fail(error,cap,"Missing rename plan.");
    return zip_prepare(t,NULL,NULL,oldnames,names,count,SIZE_MAX,NULL,stage,token,callback,context,error,cap,NULL,NULL,0,0);
}

int arkiv_zip_prepare_replace(arkiv_zip_transaction *t,const char *content,size_t ordinal,size_t count,const char *name,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    return zip_prepare(t,content,NULL,NULL,NULL,count,ordinal,name,stage,token,callback,context,error,cap,NULL,NULL,0,0);
}

/* The stage and publication are shared with ZIP, but the replacement is 7z.
   Only the new inputs are staged as ZIP; original 7z streams stay compressed. */
static int seven_prepare(arkiv_zip_transaction *t,const char *addition,const char *const *oldnames,const char *const *newnames,const unsigned char *keep,size_t count,size_t replacement,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap,const char *password) {
    int in=-1,out=-1,result=1;struct stat st;
    if(!t||!t->seven||t->stage>=0||t->ready)goto done;
    if(t->seven==2?(!password||((keep!=NULL)+(newnames!=NULL)+(addition!=NULL)!=1)||(replacement!=SIZE_MAX&&(!addition||!oldnames||replacement>=count))):password!=NULL)goto done;
    if(cancelled(token)){result=2;goto done;}
    if(addition){in=create_open(addition);if(in<0)goto done;}
    else if(!keep&&!newnames)goto done;
    t->stage=create_open(stage);if(t->stage<0)goto done;
    if(fstat(t->stage,&st)||!S_ISDIR(st.st_mode)||st.st_uid!=geteuid()||(st.st_mode&077)!=0||st.st_dev!=t->stamp.st_dev)goto done;
    out=openat(t->stage,"replacement.zip",O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0600);if(out<0)goto done;
    result=password?(replacement!=SIZE_MAX?arkiv_seven_replace_encrypted(t->source,in,oldnames,count,replacement,out,password,seven_cancel,token,callback,context):addition?arkiv_seven_append_encrypted(t->source,in,out,password,seven_cancel,token,callback,context):newnames?arkiv_seven_rename_encrypted(t->source,oldnames,newnames,count,out,password,seven_cancel,token,callback,context):arkiv_seven_delete_encrypted(t->source,oldnames,keep,count,out,password,seven_cancel,token,callback,context)):replacement!=SIZE_MAX?arkiv_seven_replace(t->source,in,oldnames,count,replacement,out,seven_cancel,token,callback,context):newnames?arkiv_seven_rename(t->source,oldnames,newnames,count,out,seven_cancel,token,callback,context):keep?arkiv_seven_delete(t->source,oldnames,keep,count,out,seven_cancel,token,callback,context):arkiv_seven_append(t->source,in,out,seven_cancel,token,callback,context);
    if(result)goto done;
    result=arkiv_seven_test(out,password,100000,20ULL*1024*1024*1024,seven_cancel,token,callback,context);
    if(result)goto done;
#ifdef __APPLE__
    if(fcopyfile(t->source,out,NULL,COPYFILE_METADATA)){result=1;goto done;}
#else
    if(fchmod(out,t->stamp.st_mode&07777)){result=1;goto done;}
#endif
    if(fsync(out)||fstat(out,&t->replacement_stamp)){result=1;goto done;}
    t->ready=1;
done:
    if(in>=0)close(in);
    if(out>=0)close(out);
    if(result!=0&&result!=2)result=fail(error,cap,"Cannot safely build and verify the updated 7z. Original archive unchanged.");
    return result;
}

int arkiv_seven_prepare(arkiv_zip_transaction *t,const char *addition,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    return seven_prepare(t,addition,NULL,NULL,NULL,0,SIZE_MAX,stage,token,callback,context,error,cap,NULL);
}
int arkiv_seven_prepare_delete(arkiv_zip_transaction *t,const char *const *oldnames,const unsigned char *keep,size_t count,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    return seven_prepare(t,NULL,oldnames,NULL,keep,count,SIZE_MAX,stage,token,callback,context,error,cap,NULL);
}

int arkiv_seven_prepare_rename(arkiv_zip_transaction *t,const char *const *oldnames,const char *const *newnames,size_t count,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!oldnames||!newnames)return fail(error,cap,"Missing rename plan.");
    return seven_prepare(t,NULL,oldnames,newnames,NULL,count,SIZE_MAX,stage,token,callback,context,error,cap,NULL);
}

int arkiv_seven_prepare_replace(arkiv_zip_transaction *t,const char *content,const char *const *oldnames,size_t count,size_t replacement,const char *stage,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!content||!oldnames||replacement>=count)return fail(error,cap,"Missing replacement plan.");
    return seven_prepare(t,content,oldnames,NULL,NULL,count,replacement,stage,token,callback,context,error,cap,NULL);
}

int arkiv_seven_prepare_replace_encrypted(arkiv_zip_transaction *t,const char *content,const char *const *oldnames,size_t count,size_t replacement,const char *stage,const char *password,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!t||t->seven!=2||!password||!content||!oldnames||replacement>=count)return fail(error,cap,"Encrypted Replace requires a validated single-file transaction.");
    return seven_prepare(t,content,oldnames,NULL,NULL,count,replacement,stage,token,callback,context,error,cap,password);
}

int arkiv_seven_prepare_add_encrypted(arkiv_zip_transaction *t,const char *addition,const char *stage,const char *password,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!t||t->seven!=2||!password||!addition)return fail(error,cap,"Encrypted Add requires a validated transaction.");
    return seven_prepare(t,addition,NULL,NULL,NULL,0,SIZE_MAX,stage,token,callback,context,error,cap,password);
}

int arkiv_seven_prepare_delete_encrypted(arkiv_zip_transaction *t,const char *const *oldnames,const unsigned char *keep,size_t count,const char *stage,const char *password,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!t||t->seven!=2||!password)return fail(error,cap,"Encrypted Delete requires a validated transaction.");
    return seven_prepare(t,NULL,oldnames,NULL,keep,count,SIZE_MAX,stage,token,callback,context,error,cap,password);
}

int arkiv_seven_prepare_rename_encrypted(arkiv_zip_transaction *t,const char *const *oldnames,const char *const *newnames,size_t count,const char *stage,const char *password,arkiv_cancel *token,arkiv_progress_callback callback,void *context,char *error,size_t cap) {
    if(!t||t->seven!=2||!password||!newnames)return fail(error,cap,"Encrypted Rename requires a validated transaction.");
    return seven_prepare(t,NULL,oldnames,newnames,NULL,count,SIZE_MAX,stage,token,callback,context,error,cap,password);
}

int arkiv_zip_commit(arkiv_zip_transaction *t,arkiv_cancel *token,char *error,size_t cap) {
    struct stat current,opened,pinned_parent,current_parent,replacement;
    if(cancelled(token))return 2;
    int parent_now=create_open(t->parent_path);
    int parent_matches=parent_now>=0&&!fstat(parent_now,&current_parent)&&!fstat(t->parent,&pinned_parent)&&
        current_parent.st_dev==pinned_parent.st_dev&&current_parent.st_ino==pinned_parent.st_ino;
    if(parent_now>=0)close(parent_now);
    if(!parent_matches)return fail(error,cap,"Archive parent changed during editing. Original archive was not replaced.");
    if(!t->ready||t->stage<0||fstatat(t->stage,"replacement.zip",&replacement,AT_SYMLINK_NOFOLLOW)||
       !create_same_stat(&t->replacement_stamp,&replacement)||fstat(t->source,&opened)||fstatat(t->parent,t->name,&current,AT_SYMLINK_NOFOLLOW)||
       !create_same_stat(&t->stamp,&opened)||!create_same_stat(&t->stamp,&current))return fail(error,cap,"Archive changed during editing. Original archive was not replaced.");
    if(cancelled(token))return 2;
    if(renameat(t->stage,"replacement.zip",t->parent,t->name))return fail(error,cap,"Cannot atomically replace the archive. Original archive unchanged.");
    return 0;
}

/* Header evidence only. ZIP packed/method fields use the existing conservative
   validated ZIP32 envelope; unsupported layouts keep those fields unknown. */
int arkiv_entry_metadata(const char *path, arkiv_metadata_callback cb, void *ctx) {
 int rfd=create_open(path),rv=0,missing=0;size_t rc=0;arkiv_rar_item *ri=NULL;
 if(rfd<0)return 1;
 int policy=arkiv_rar_scan(rfd,(arkiv_limits){100000,20ULL<<30},NULL,&rv,&missing,&ri,&rc);close(rfd);
 if(policy)return 1;
 struct archive *a=reader(path, NULL);if(!a){free(ri);return 1;}struct archive_entry *e;unsigned count=0;int r;
 while((r=archive_read_next_header(a,&e))==ARCHIVE_OK && count++<100000) {
 const char *name=archive_entry_pathname_utf8(e);if(!name||!safe_path(name))break;
 double t=archive_entry_mtime_is_set(e)?(double)archive_entry_mtime(e)+(double)archive_entry_mtime_nsec(e)/1e9:__builtin_nan("");
 if(rv && count<=rc){arkiv_rar_item item=ri[count-1];char method[24];snprintf(method,sizeof(method),"RAR%u m%u",item.version,item.method);
 cb(ctx,name,item.directory?-1:item.packed,t,item.directory?NULL:method,0,item.directory?-1:item.crc,item.mode,item.attributes);
 } else cb(ctx,name,-1,t,NULL,-1,-1,(archive_format(a)&ARCHIVE_FORMAT_BASE_MASK)==ARCHIVE_FORMAT_TAR ? (int64_t)archive_entry_mode(e) : -1,-1);
 if(archive_read_data_skip(a)!=ARCHIVE_OK)break;
 }
 archive_read_free(a);free(ri);if(r!=ARCHIVE_EOF || (rv && count!=rc))return 1;
 int fd=create_open(path);if(fd<0)return 1;struct zip_envelope z;
 if(zip_envelope(fd,&z)) {
 uint64_t cursor=z.offset;
 for(unsigned i=0;i<z.count;i++) {
 unsigned char h[46];if(pread(fd,h,46,cursor)!=46)break;
 unsigned n=integrity_u16(h+28);char *name=calloc(n+1,1);if(!name)break;
 if(pread(fd,name,n,cursor+46)==n && !memchr(name,0,n)) {
 int ascii=1;for(unsigned k=0;k<n;k++)if((unsigned char)name[k]>=128)ascii=0;
 if(ascii||(integrity_u16(h+8)&0x800))cb(ctx,name,integrity_u32(h+20),__builtin_nan(""),integrity_u16(h+10)==0?"Store":"Deflate",0,integrity_u32(h+16),h[5]==3 ? (int64_t)(integrity_u32(h+38)>>16) : -1,integrity_u32(h+38)&0xffff);
 }
 free(name);cursor+=46+n+integrity_u16(h+30)+integrity_u16(h+32);
 }
 }
 close(fd);return 0;
}

int arkiv_create_tar(const char *const *sources, size_t count, const char *parent, const char *stage,
 const char *name, char *published, size_t published_capacity, int codec, arkiv_limits limits,
 arkiv_cancel *token, arkiv_progress_callback progress, void *context, char *error, size_t capacity) {
 if (codec < 0 || codec > 4) return fail(error,capacity,"Unsupported TAR compression.");
 return create_archive(sources,count,parent,stage,name,published,published_capacity,1,limits,token,progress,context,error,capacity,codec+2,NULL,0,"",NULL,0,NULL,6,0,2,0,0,0);
}

/* Recognizable damaged TAR must not fall back to an opaque standalone file. */
int arkiv_tar_candidate(const char *path) {
    if (arkiv_archive_is_tar(path)) return 1;
    int fd = create_open(path); if (fd < 0) return -1;
    unsigned char b[512]; ssize_t n = read(fd,b,sizeof(b)); close(fd);
    if (n < 0) return -1;
    return n >= 262 && !memcmp(b+257,"ustar",5);
}

int arkiv_copy_regular(const char *source,const char *parent,const char *name,uint64_t limit,
                       arkiv_cancel *token,arkiv_progress_callback progress,void *context) {
    if (!safe_path(name) || strchr(name,'/')) return 1;
    arkiv_file_pin *pin = arkiv_file_pin_begin(source);
    int in=arkiv_file_pin_descriptor(pin), dir=-1, out=-1, status=1;
    struct stat st;
    if (in<0 || fstat(in,&st) || st.st_size<0 || (uint64_t)st.st_size>limit) goto done;
    dir=create_open(parent); if (dir<0) goto done;
    if (cancelled(token)) { status=2; goto done; }
    out=openat(dir,name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600); if(out<0)goto done;
    unsigned char buffer[65536]; uint64_t total=0;
    for (;;) {
        if (cancelled(token)) {status=2;goto done;}
        ssize_t n=read(in,buffer,sizeof(buffer));if(n<0)goto done;if(!n)break;
        if((uint64_t)n>limit-total)goto done;
        size_t offset=0;while(offset<(size_t)n) {ssize_t w=write(out,buffer+offset,(size_t)n-offset);if(w<=0)goto done;offset+=(size_t)w;}
        total+=(uint64_t)n;if(progress)progress(context,1,total);
    }
    if(total!=(uint64_t)st.st_size || !arkiv_file_pin_valid(pin) || fsync(out))goto done;
    status=cancelled(token)?2:0;
 done:
    if(out>=0) {if(close(out) && !status)status=1;if(status)unlinkat(dir,name,0);}
    if(dir>=0)close(dir);
    arkiv_file_pin_end(pin);return status;
}

int arkiv_create_stream(const char *source,const char *parent,const char *stage,const char *name,
                        char *published,size_t published_capacity,int codec,arkiv_limits limits,
                        arkiv_cancel *token,arkiv_progress_callback progress,void *context,char *error,size_t capacity) {
    const char *suffixes[]={".gz",".bz2",".xz",".zst"};
    if(codec<1||codec>4||!limits.max_entries||!safe_path(stage)||strchr(stage,'/')||!safe_path(name)||strchr(name,'/')||!published||published_capacity<256)
        return fail(error,capacity,"Invalid standalone compression request.");
    const char *suffix=suffixes[codec-1];size_t ext=strlen(suffix);
    if(strlen(name)<=ext||strcmp(name+strlen(name)-ext,suffix))return fail(error,capacity,"Invalid compression suffix.");
    arkiv_file_pin *pin=arkiv_file_pin_begin(source);
    int input=arkiv_file_pin_descriptor(pin),parentfd=-1,stagefd=-1,out=-1,verify=-1,status=1;
    struct stat st;char *packed=NULL,*decoded=NULL;
    if(cancelled(token)){status=2;goto done;}
    if(input<0||fstat(input,&st)||st.st_size<0||(uint64_t)st.st_size>limits.max_bytes)goto done;
    parentfd=create_open(parent);if(parentfd<0)goto done;
    stagefd=openat(parentfd,stage,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(stagefd<0)goto done;
    out=openat(stagefd,"stream",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(out<0)goto done;
    status=arkiv_compress_stream_fd(input,out,codec,limits.max_bytes,token,progress,context);if(status)goto done;
    status=1;
    if(asprintf(&packed,"%s/%s/stream",parent,stage)<0||asprintf(&decoded,"%s/%s/decoded",parent,stage)<0)goto done;
    status=arkiv_decompress_stream(packed,decoded,limits.max_bytes,token);if(status)goto done;
    status=1;
    verify=openat(stagefd,"decoded",O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    if(verify<0||lseek(input,0,SEEK_SET)<0)goto done;
    for(;;) {
        if(cancelled(token)){status=2;goto done;}
        unsigned char original[65536],check[65536];ssize_t n=read(input,original,sizeof(original));
        if(n<0)goto done;
        size_t offset=0;while(offset<(size_t)n){ssize_t got=read(verify,check+offset,(size_t)n-offset);if(got<=0)goto done;offset+=(size_t)got;}
        if(memcmp(original,check,(size_t)n))goto done;
        if(!n){if(read(verify,check,1)!=0)goto done;break;}
    }
    if(!arkiv_file_pin_valid(pin))goto done;
    status=create_publish(stagefd,"stream",parentfd,name,suffix,published,published_capacity,token);
 done:
    free(packed);free(decoded);
    if(verify>=0)close(verify);
    if(out>=0)close(out);
    if(stagefd>=0){unlinkat(stagefd,"stream",0);unlinkat(stagefd,"decoded",0);close(stagefd);}
    if(parentfd>=0)close(parentfd);
    arkiv_file_pin_end(pin);
    if(status && cancelled(token))status=2;
    if(status && status!=2 && status!=3)fail(error,capacity,"Cannot safely compress or verify the source. It may have changed, be unsupported, or exceed resource limits.");
    return status;
}
