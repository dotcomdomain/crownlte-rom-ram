/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-in-RAM stage: the namespace child that plays first-stage init.
 *
 * Runs as PID 1 of a new PID + mount + UTS namespace created by the outer
 * diagnostic PID1, after the host sent CROWNLTE-ROMRAM-START-1 and the guarded
 * UFS probe returned 0. It:
 *   1. requires the UFS host to carry crownlte,read-only-diagnostic (SCSI
 *      command guard: every write/unmap/sync/security-out CDB is rejected in
 *      ufshcd_queuecommand before submission);
 *   2. sets BLKROSET on every UFS disk and partition (sd*), verifies BLKROGET;
 *   3. finds SYSTEM/VENDOR/ODM by GPT PARTNAME, checks their sizes, mounts them
 *      ext4 MS_RDONLY "noload" (no journal replay) as / , /vendor, /odm;
 *   4. verifies every init rc file Lineage init will parse against the payload
 *      manifest (sha256, size, symlink targets, no unknown files) and
 *      bind-mounts the sanitized copies (mount_all/swapon_all/init_user0
 *      disarmed, recovery flasher and misc writer removed) read-only on top;
 *   5. builds RAM-only /dev, /data, /cache, /mnt, /debug_ramdisk,
 *      /second_stage_resources; a fresh proc with a substituted /proc/cmdline
 *      (androidboot.* values) and a masked /proc/sysrq-trigger; a fresh sysfs
 *      with the UFS host, its driver bind/unbind, the UFS module parameters,
 *      the SCSI bus/classes, USB role/typec classes and /sys/power/{state,
 *      wakeup_count,mem_sleep,disk} hidden; EFS_RO_DIR builds only: a
 *      read-only RAM tmpfs /mnt/vendor/efs with sha256-verified copies of a
 *      few EFS files (the EFS partition stays unmounted);
 *   6. switches root (MS_MOVE + chroot) and execs /system/bin/init
 *      selinux_setup exactly like first-stage init would.
 * Any failed check before exec exits non-zero; nothing is retried.
 * Inside the namespace, reboot(2) only kills the namespace (pid_ns reboot),
 * so Lineage init cannot reboot the phone; the outer timer owns the restart.
 */
#ifndef CROWNLTE_ROMRAM_H
#define CROWNLTE_ROMRAM_H
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#define RR_MAX_ENTRIES 1024
#define RR_MAX_WALKS 16
#define RR_MAX_REPL 32
#define RR_PATH 512

struct rr_entry {
        char type;              /* F file, L symlink, D directory */
        char path[RR_PATH];
        char sha[65];
        unsigned long long size;
        char action[96];        /* keep | replace | empty */
        char repl[96];
        char target[RR_PATH];
        int visited;
};
struct rr_part { char name[16]; unsigned long long bytes; char mountpoint[64]; };
struct rr_repl { char name[64]; char sha[65]; unsigned long long size; };
struct rr_manifest {
        struct rr_part parts[3];
        int nparts;
        char walks[RR_MAX_WALKS][RR_PATH];
        int nwalks;
        struct rr_entry e[RR_MAX_ENTRIES];
        int n;
        struct rr_repl r[RR_MAX_REPL];
        int nrepl;
        unsigned files_hashed, replaced, emptied;
};

static void rr_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

static int rr_sha_fd(int fd, char hex[65], unsigned long long *size)
{
        static char buf[65536];
        struct rom_sha s;
        ssize_t n;
        *size = 0;
        rom_sha_init(&s);
        while ((n = read(fd, buf, sizeof(buf))) > 0) {
                rom_sha_update(&s, buf, (size_t)n);
                *size += (unsigned long long)n;
        }
        if (n < 0)
                return -errno;
        rom_sha_hex(&s, hex);
        return 0;
}

static int rr_parse(struct rr_manifest *m, const char *path)
{
        static char text[512 * 1024];
        int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        size_t used = 0;
        ssize_t n;
        char *line, *next;
        memset(m, 0, sizeof(*m));
        if (fd < 0)
                return -errno;
        while ((n = read(fd, text + used, sizeof(text) - 1 - used)) > 0)
                used += (size_t)n;
        close(fd);
        if (n < 0)
                return -EIO;
        if (used >= sizeof(text) - 1)
                return -EOVERFLOW;
        text[used] = 0;
        for (line = text; line && *line; line = next) {
                next = strchr(line, '\n');
                if (next)
                        *next++ = 0;
                if (!*line || *line == '#')
                        continue;
                if (line[0] == 'P') {
                        struct rr_part *p;
                        if (m->nparts >= 3) return -E2BIG;
                        p = &m->parts[m->nparts++];
                        if (sscanf(line, "P %15s %llu %63s", p->name, &p->bytes, p->mountpoint) != 3)
                                return -EINVAL;
                } else if (line[0] == 'W') {
                        if (m->nwalks >= RR_MAX_WALKS) return -E2BIG;
                        if (sscanf(line, "W %511s", m->walks[m->nwalks]) != 1) return -EINVAL;
                        m->nwalks++;
                } else if (line[0] == 'R') {
                        struct rr_repl *r;
                        if (m->nrepl >= RR_MAX_REPL) return -E2BIG;
                        r = &m->r[m->nrepl++];
                        if (sscanf(line, "R %64s %llu %63s", r->sha, &r->size, r->name) != 3)
                                return -EINVAL;
                } else if (line[0] == 'F' || line[0] == 'L' || line[0] == 'D' || line[0] == 'A') {
                        struct rr_entry *e;
                        if (m->n >= RR_MAX_ENTRIES) return -E2BIG;
                        e = &m->e[m->n++];
                        e->type = line[0];
                        if (e->type == 'D' || e->type == 'A') {
                                if (sscanf(line + 1, " %511s", e->path) != 1) return -EINVAL;
                        } else if (e->type == 'L') {
                                if (sscanf(line, "L %511s %511s", e->path, e->target) != 2) return -EINVAL;
                        } else {
                                char action[96];
                                if (sscanf(line, "F %64s %llu %95s %511s", e->sha, &e->size, action, e->path) != 4)
                                        return -EINVAL;
                                if (!strncmp(action, "replace:", 8)) {
                                        snprintf(e->action, sizeof(e->action), "replace");
                                        snprintf(e->repl, sizeof(e->repl), "%s", action + 8);
                                } else if (!strcmp(action, "keep") || !strcmp(action, "empty")) {
                                        snprintf(e->action, sizeof(e->action), "%s", action);
                                } else
                                        return -EINVAL;
                        }
                        if (e->path[0] != '/') return -EINVAL;
                } else
                        return -EINVAL;
        }
        return m->nparts == 3 && m->nwalks > 0 && m->n > 0 ? 0 : -EINVAL;
}

static struct rr_entry *rr_find(struct rr_manifest *m, const char *path)
{
        for (int i = 0; i < m->n; i++)
                if (!strcmp(m->e[i].path, path))
                        return &m->e[i];
        return NULL;
}

static int rr_check_file(struct rr_manifest *m, struct rr_entry *e, int fd)
{
        char hex[65];
        unsigned long long size;
        int error = rr_sha_fd(fd, hex, &size);
        if (error) {
                rr_log("verify read %s errno=%d", e->path, -error);
                return error;
        }
        m->files_hashed++;
        if (size != e->size || strcmp(hex, e->sha)) {
                rr_log("verify MISMATCH %s size=%llu sha=%s expected size=%llu sha=%s",
                       e->path, size, hex, e->size, e->sha);
                return -EBADMSG;
        }
        return 0;
}

/* Walk one directory without following symlinks; every entry must be known. */
static int rr_walk(struct rr_manifest *m, int dfd, const char *cpath, int depth)
{
        DIR *dir;
        struct dirent *de;
        int error = 0;
        if (depth > 8)
                return -ELOOP;
        dir = fdopendir(dfd);
        if (!dir) {
                error = -errno;
                close(dfd);
                return error;
        }
        while (!error && (de = readdir(dir))) {
                char child[RR_PATH];
                struct stat st;
                struct rr_entry *e;
                if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, ".."))
                        continue;
                if ((size_t)snprintf(child, sizeof(child), "%s/%s", cpath, de->d_name) >= sizeof(child)) {
                        error = -ENAMETOOLONG;
                        break;
                }
                if (fstatat(dirfd(dir), de->d_name, &st, AT_SYMLINK_NOFOLLOW)) {
                        error = -errno;
                        break;
                }
                e = rr_find(m, child);
                if (!e) {
                        rr_log("verify UNKNOWN entry %s mode=0%o", child, (unsigned)st.st_mode);
                        error = -ENOENT;
                        break;
                }
                if (e->visited) {
                        error = -EEXIST;
                        break;
                }
                e->visited = 1;
                if (S_ISDIR(st.st_mode) && e->type == 'D') {
                        int sub = openat(dirfd(dir), de->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
                        error = sub < 0 ? -errno : rr_walk(m, sub, child, depth + 1);
                } else if (S_ISLNK(st.st_mode) && e->type == 'L') {
                        char target[RR_PATH];
                        ssize_t n = readlinkat(dirfd(dir), de->d_name, target, sizeof(target) - 1);
                        if (n < 0)
                                error = -errno;
                        else {
                                target[n] = 0;
                                if (strcmp(target, e->target)) {
                                        rr_log("verify LINK MISMATCH %s -> %s expected %s", child, target, e->target);
                                        error = -EBADMSG;
                                }
                        }
                } else if (S_ISREG(st.st_mode) && e->type == 'F') {
                        int fd = openat(dirfd(dir), de->d_name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
                        if (fd < 0)
                                error = -errno;
                        else {
                                error = rr_check_file(m, e, fd);
                                close(fd);
                        }
                } else {
                        rr_log("verify TYPE MISMATCH %s mode=0%o expected %c", child, (unsigned)st.st_mode, e->type);
                        error = -EBADMSG;
                }
        }
        closedir(dir);
        return error;
}

/* root: "" or a prefix such as "/rom" (container) / a host test tree. */
static int rr_verify(struct rr_manifest *m, const char *root, const char *repl_dir)
{
        char path[RR_PATH * 2];
        int error;
        for (int w = 0; w < m->nwalks; w++) {
                struct rr_entry *e = rr_find(m, m->walks[w]);
                int fd;
                if (!e || e->type != 'D')
                        return -EINVAL;
                e->visited = 1;
                snprintf(path, sizeof(path), "%s%s", root, m->walks[w]);
                fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
                if (fd < 0) {
                        error = -errno;
                        rr_log("verify walk root %s errno=%d", path, -error);
                        return error;
                }
                error = rr_walk(m, fd, m->walks[w], 0);
                if (error) {
                        rr_log("verify walk %s failed errno=%d", m->walks[w], -error);
                        return error;
                }
        }
        for (int i = 0; i < m->n; i++) {
                struct rr_entry *e = &m->e[i];
                int fd;
                if (e->visited)
                        continue;
                if (e->type == 'A') {
                        /* Must not exist: init would import it unverified. */
                        struct stat st;
                        snprintf(path, sizeof(path), "%s%s", root, e->path);
                        int present = !lstat(path, &st);
                        if (present || errno != ENOENT) {
                                rr_log("verify UNEXPECTED %s present=%d errno=%d", e->path, present, present ? 0 : errno);
                                return -EEXIST;
                        }
                        e->visited = 1;
                        continue;
                }
                if (e->type != 'F') {
                        rr_log("verify MISSING %c %s", e->type, e->path);
                        return -ENOENT;
                }
                snprintf(path, sizeof(path), "%s%s", root, e->path);
                fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
                if (fd < 0) {
                        error = -errno;
                        rr_log("verify MISSING file %s errno=%d", e->path, -error);
                        return error;
                }
                error = rr_check_file(m, e, fd);
                close(fd);
                if (error)
                        return error;
                e->visited = 1;
        }
        for (int i = 0; i < m->nrepl; i++) {
                struct rr_entry tmp = {0};
                int fd;
                tmp.type = 'F';
                snprintf(tmp.path, sizeof(tmp.path), "%s/%s", repl_dir, m->r[i].name);
                snprintf(tmp.sha, sizeof(tmp.sha), "%s", m->r[i].sha);
                tmp.size = m->r[i].size;
                fd = open(tmp.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
                if (fd < 0)
                        return -errno;
                error = rr_check_file(m, &tmp, fd);
                close(fd);
                if (error)
                        return error;
        }
        for (int i = 0; i < m->n; i++) {
                struct rr_entry *e = &m->e[i];
                int found = 0;
                if (strcmp(e->action, "replace"))
                        continue;
                for (int j = 0; j < m->nrepl; j++)
                        if (!strcmp(m->r[j].name, e->repl))
                                found = 1;
                if (!found)
                        return -ENOENT;
        }
        return 0;
}

/* ---------------------------------------------------------------- EFS_RO */
/*
 * EFS_RO_DIR builds only (gen_payload.py): /crownlte/efs-ro/list names a few
 * files copied from the phone's EFS (e.g. bluetooth/bt_addr, which the vendor
 * Bluetooth HAL aborts without); their bytes are /crownlte/efs-ro/f<N>.
 *   D <relpath or .> <uid> <gid> <mode>
 *   F <relpath> <uid> <gid> <mode> <size> <sha256> f<N>
 * populate (check=0): create every entry in the empty directory dst (".":
 * dst itself), with the listed owner/group/mode, checking size + sha256 of
 * the payload before and of the copy after writing. check=1: re-verify type,
 * owner, group, mode, size and sha256 in dst (src unused). File bytes and
 * hashes are never logged. MODEM builds: check=2 (RR_EFS_CHECK_COPY) checks
 * the phone's whole-EFS copy, whose root owner and the content of its live
 * calibration files (K lines) are not compared (see there); it names every
 * rejected entry with a reason class before it fails.
 *   K <relpath of an F entry> <slot>   (sensor hub S2, skipped here; see
 *   rr_efs_kcal(): the verified read-only copy goes once into the kernel's
 *   write-once calibration import, never back to any file)
 */
#define RR_EFS_MAX 48
#define RR_EFS_KCAL_MAX 4
#define RR_EFS_FILE_MAX 4096

static int rr_efs_name_ok(const char *p, int allow_slash)
{
        const char *s = p;
        if (!*p)
                return 0;
        for (const char *c = p;; c++) {
                if (*c == '/' || !*c) {
                        size_t len = (size_t)(c - s);
                        if (!len || (len == 1 && s[0] == '.') || (len == 2 && s[0] == '.' && s[1] == '.'))
                                return 0;
                        if (!*c)
                                return 1;
                        if (!allow_slash)
                                return 0;
                        s = c + 1;
                        continue;
                }
                if (!((*c >= 'a' && *c <= 'z') || (*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9') ||
                      *c == '.' || *c == '_' || *c == '-'))
                        return 0;
        }
}

static int rr_efs_hex_ok(const char *h)
{
        if (strlen(h) != 64)
                return 0;
        for (; *h; h++)
                if (!((*h >= '0' && *h <= '9') || (*h >= 'a' && *h <= 'f')))
                        return 0;
        return 1;
}

/* sha256 + size of an open regular file, compared without logging either. */
static int rr_efs_match(int fd, unsigned long long size, const char *sha)
{
        char hex[65];
        unsigned long long got;
        int error;
        if (lseek(fd, 0, SEEK_SET) < 0)
                return -errno;
        if ((error = rr_sha_fd(fd, hex, &got)))
                return error;
        return got == size && !strcmp(hex, sha) ? 0 : -EBADMSG;
}

static int rr_efs_attrs(int fd, int want_dir, unsigned uid, unsigned gid, unsigned mode)
{
        struct stat st;
        if (fstat(fd, &st))
                return -errno;
        if (want_dir ? !S_ISDIR(st.st_mode) : !S_ISREG(st.st_mode))
                return -EBADMSG;
        if (st.st_uid != uid || st.st_gid != gid || (st.st_mode & 07777) != mode)
                return -EBADMSG;
        return 0;
}

#ifdef RR_MODEM
/*
 * MODEM builds check the list against the phone's own EFS (the whole-EFS
 * read-only RAM copy), check = RR_EFS_CHECK_COPY. Its root directory is not
 * one the list made: the vendor rc sets it at every boot, twice
 * (init.samsungexynos9810.rc:814-815 "chown radio system" + 0771 at fs,
 * init.samsung.rc:94-95 "chown system radio /efs" + 0771 at post-fs-data;
 * /efs is the same mount), so on the phone it is system:radio 0771 while
 * "D ." describes the tmpfs root of the EFS_RO builds (radio:system 0771;
 * M0 HW 2026-11-19: list line 2 rejected, EBADMSG). For the copy's root
 * only the type and the mode are compared; every other entry as before.
 */
#define RR_EFS_CHECK_COPY 2

static int rr_efs_root_copy_attrs(int fd, unsigned mode)
{
        struct stat st;
        if (fstat(fd, &st))
                return -errno;
        if (!S_ISDIR(st.st_mode) || (st.st_mode & 07777) != mode)
                return -EBADMSG;
        return 0;
}

/*
 * R6 (M0 HW 2026-11-19 r5: list line 25 rejected): the files the list feeds
 * to the sensor hub calibration import (its K lines) are live calibration.
 * On 4.9 the sensor hub driver rewrites FactoryApp/gyro_cal_data in place
 * at runtime, keeping its size, owner and mode: bytes 0-11 on
 * MSG2AP_INST_GYRO_CAL (save_gyro_caldata, K49 drivers/sensorhub/brcm/
 * factory/gyro_lsm6dsl.c:125-133), bytes 12-24 on MSG2AP_INST_MAG_CAL
 * (save_magnetic_cal_param_to_nvm, magnetic_common.c:939-952; ssp_data.c:
 * 798-813). baro_delta is rewritten by its factory calibration
 * (pressure_bmp182.c). So a build-time sha256 of them is stale by design.
 * In the copy check their type, owner, group, mode and size are compared,
 * not their content; every other file in full.
 */
static char rr_efs_live[RR_EFS_KCAL_MAX][256];
static int rr_efs_nlive;

static int rr_efs_is_live(const char *rel)
{
        for (int i = 0; i < rr_efs_nlive; i++)
                if (!strcmp(rel, rr_efs_live[i]))
                        return 1;
        return 0;
}

static int rr_efs_size_is(int fd, unsigned long long size)
{
        struct stat st;
        if (fstat(fd, &st))
                return -errno;
        return (unsigned long long)st.st_size == size ? 0 : -EBADMSG;
}

/* Why the copy check rejected an entry: a class, never a value or a byte. */
static const char *rr_efs_reason(const char *line, const char *dst)
{
        char rel[256], path[RR_PATH * 2];
        unsigned uid, gid, mode;
        unsigned long long size = 0;
        struct stat st;
        int is_dir = line[0] == 'D', is_root;
        if (is_dir ? sscanf(line, "D %255s %u %u %o", rel, &uid, &gid, &mode) != 4
                   : sscanf(line, "F %255s %u %u %o %llu", rel, &uid, &gid, &mode, &size) != 5)
                return "unparsed";
        is_root = is_dir && !strcmp(rel, ".");
        if ((size_t)snprintf(path, sizeof(path), is_root ? "%s" : "%s/%s", dst, rel) >= sizeof(path))
                return "path too long";
        if (lstat(path, &st))
                return "missing";
        if (is_dir ? !S_ISDIR(st.st_mode) : !S_ISREG(st.st_mode))
                return "type";
        if (!is_root && (st.st_uid != uid || st.st_gid != gid))
                return "owner/group";
        if ((st.st_mode & 07777) != mode)
                return "mode";
        if (!is_dir && (unsigned long long)st.st_size != size)
                return "size";
        if (!is_dir && !rr_efs_is_live(rel))
                return "content (sha256)";
        return "other";
}
#endif

static int rr_efs_entry(char *line, const char *src, const char *dst, int check, unsigned *nfiles, int *root_seen)
{
        char rel[256], sha[65] = "", name[16] = "", path[RR_PATH * 2], buf[RR_EFS_FILE_MAX];
        unsigned uid, gid, mode;
        unsigned long long size = 0;
        int end = -1, fd, error = 0, is_root;
        if (line[0] == 'D') {
                if (sscanf(line, "D %255s %u %u %o%n", rel, &uid, &gid, &mode, &end) != 4 || line[end])
                        return -EINVAL;
        } else if (line[0] == 'F') {
                if (sscanf(line, "F %255s %u %u %o %llu %64s %15s%n", rel, &uid, &gid, &mode, &size, sha, name,
                           &end) != 7 || line[end])
                        return -EINVAL;
                if (!size || size > RR_EFS_FILE_MAX || !rr_efs_hex_ok(sha) || name[0] != 'f' ||
                    !name[1] || strspn(name + 1, "0123456789") != strlen(name + 1))
                        return -EINVAL;
        } else {
                return -EINVAL;
        }
        is_root = line[0] == 'D' && !strcmp(rel, ".");
        if (mode > 0777 || (!is_root && !rr_efs_name_ok(rel, 1)))
                return -EINVAL;
        /* "D ." comes first, exactly once. */
        if (is_root ? *root_seen : !*root_seen)
                return -EINVAL;
        if (is_root)
                *root_seen = 1;
        if ((size_t)snprintf(path, sizeof(path), is_root ? "%s" : "%s/%s", dst, rel) >= sizeof(path))
                return -ENAMETOOLONG;
        if (line[0] == 'D') {
                if (!is_root && !check && mkdir(path, 0700))
                        return -errno;
                fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
                if (fd < 0)
                        return -errno;
                if (!check && (fchown(fd, uid, gid) || fchmod(fd, mode)))
                        error = -errno;
#ifdef RR_MODEM
                if (!error)
                        error = is_root && check == RR_EFS_CHECK_COPY ? rr_efs_root_copy_attrs(fd, mode)
                                                                      : rr_efs_attrs(fd, 1, uid, gid, mode);
#else
                if (!error)
                        error = rr_efs_attrs(fd, 1, uid, gid, mode);
#endif
                close(fd);
                return error;
        }
        if (!check) {
                char from[RR_PATH * 2];
                ssize_t n;
                struct stat st;
                if ((size_t)snprintf(from, sizeof(from), "%s/%s", src, name) >= sizeof(from))
                        return -ENAMETOOLONG;
                fd = open(from, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
                if (fd < 0)
                        return -errno;
                if (fstat(fd, &st) || !S_ISREG(st.st_mode))
                        error = -EBADMSG;
                if (!error)
                        error = rr_efs_match(fd, size, sha);
                if (!error) {
                        n = pread(fd, buf, (size_t)size, 0);
                        if (n != (ssize_t)size)
                                error = -EIO;
                }
                close(fd);
                if (error)
                        return error;
                fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
                if (fd < 0)
                        return -errno;
                n = write(fd, buf, (size_t)size);
                if (n != (ssize_t)size)
                        error = n < 0 ? -errno : -EIO;
                if (!error && (fchown(fd, uid, gid) || fchmod(fd, mode)))
                        error = -errno;
                close(fd);
                memset(buf, 0, sizeof(buf));
                if (error)
                        return error;
        }
        fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0)
                return -errno;
        error = rr_efs_attrs(fd, 0, uid, gid, mode);
#ifdef RR_MODEM
        if (!error)
                error = check == RR_EFS_CHECK_COPY && rr_efs_is_live(rel) ? rr_efs_size_is(fd, size)
                                                                         : rr_efs_match(fd, size, sha);
#else
        if (!error)
                error = rr_efs_match(fd, size, sha);
#endif
        close(fd);
        if (!error)
                (*nfiles)++;
        return error;
}

static int rr_efs_apply(const char *list, const char *src, const char *dst, int check, unsigned *nfiles)
{
        static char text[8192];
        char *line, *next;
        size_t used = 0;
        ssize_t n;
        int fd = open(list, O_RDONLY | O_NOFOLLOW | O_CLOEXEC), entries = 0, root_seen = 0, no = 0, error = 0;
        int kentries = 0;
#ifdef RR_MODEM
        int first = 0, rejected = 0;
#endif
        *nfiles = 0;
        if (fd < 0)
                return -errno;
        while ((n = read(fd, text + used, sizeof(text) - 1 - used)) > 0)
                used += (size_t)n;
        close(fd);
        if (n < 0)
                return -EIO;
        if (used >= sizeof(text) - 1)
                return -EOVERFLOW;
        text[used] = 0;
#ifdef RR_MODEM
        /*
         * R6: the K lines name the live calibration files (rr_efs_is_live).
         * R7 (Sol R2 S13): only the two files 4.9 rewrites, each fed to its
         * own slot; any other K entry keeps full sha256 verification.
         */
        rr_efs_nlive = 0;
        if (check == RR_EFS_CHECK_COPY) {
                static const char *const live[][2] = {
                        { "FactoryApp/gyro_cal_data", "gyro_cal_data" },
                        { "FactoryApp/baro_delta", "baro_delta" },
                };
                /*
                 * R8 (Sol R3 S23): a file is exempt only if it is fed to its
                 * own slot and every K line naming it targets that slot.
                 */
                for (size_t j = 0; j < sizeof(live) / sizeof(live[0]); j++) {
                        int canonical = 0, other = 0;
                        for (const char *l = text; l && *l; l = strchr(l, '\n') ? strchr(l, '\n') + 1 : NULL) {
                                char rel[256], slot[32];
                                if (l[0] != 'K' || sscanf(l, "K %255s %31s", rel, slot) != 2 ||
                                    strcmp(rel, live[j][0]))
                                        continue;
                                if (!strcmp(slot, live[j][1]))
                                        canonical = 1;
                                else
                                        other = 1;
                        }
                        if (canonical && !other && rr_efs_nlive < RR_EFS_KCAL_MAX)
                                snprintf(rr_efs_live[rr_efs_nlive++], sizeof(rr_efs_live[0]), "%s", live[j][0]);
                }
        }
#endif
        for (line = text; line && *line; line = next) {
                next = strchr(line, '\n');
                if (next)
                        *next++ = 0;
                no++;
                if (!*line || *line == '#')
                        continue;
                if (*line == 'K') {     /* kernel cal feed, rr_efs_kcal() */
                        if (++kentries > RR_EFS_KCAL_MAX) {
                                error = -E2BIG;
                                break;
                        }
                        continue;
                }
                if (++entries > RR_EFS_MAX) {
                        error = -E2BIG;
                        break;
                }
                if ((error = rr_efs_entry(line, src, dst, check, nfiles, &root_seen))) {
#ifdef RR_MODEM
                        /* R6: the copy check names every mismatching entry, then fails */
                        if (check == RR_EFS_CHECK_COPY && (error == -EBADMSG || error == -ENOENT)) {
                                rr_log("efs-ro: list line %d rejected errno=%d (copy check: %s)", no, -error,
                                       rr_efs_reason(line, dst));
                                if (!first)
                                        first = error;
                                rejected++;
                                error = 0;
                                continue;
                        }
#endif
                        break;
                }
        }
#ifdef RR_MODEM
        if (!error && first) {
                rr_log("efs-ro: copy check: %d list entries rejected, %u files match", rejected, *nfiles);
                return first;
        }
#endif
        if (error) {
                rr_log("efs-ro: list line %d rejected errno=%d (%s)", no, -error, check ? "check" : "populate");
                return error;
        }
        return *nfiles ? 0 : -ENOENT;
}

#ifndef ROMRAM_HOST_TEST
/* ---------------------------------------------------------------- device */
#include <grp.h>
#include <limits.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/statvfs.h>
#include <sys/sysmacros.h>
#include <linux/fs.h>

#define RR_ROOT "/rom"
#define RR_PAYLOAD "/crownlte"
#define RR_UFS "/sys/bus/platform/devices/11120000.ufs"
/* crownlte sensor hub S2: the kernel's write-once calibration import */
#define RR_SHUB_CAL RR_ROOT "/sys/bus/spi/devices/spi20.0/efs_cal"
#define RR_GUARD RR_UFS "/of_node/crownlte,read-only-diagnostic"
#define AID_READPROC 3009
#define AID_SYSTEM 1000
#define RR_EFS_LIST RR_PAYLOAD "/efs-ro/list"
#define RR_EFS_DST RR_ROOT "/mnt/vendor/efs"

static int rr_kmsg = -1;
static void rr_log(const char *fmt, ...)
{
        char buf[900];
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(buf, sizeof(buf), fmt, ap);
        va_end(ap);
        if (rr_kmsg >= 0)
                dprintf(rr_kmsg, "<6>crownlte-romram: %s\n", buf);
}

static int rr_text(const char *path, char *buf, size_t cap)
{
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        ssize_t n, used = 0;
        if (fd < 0)
                return -errno;
        while ((n = read(fd, buf + used, cap - 1 - (size_t)used)) > 0)
                used += n;
        close(fd);
        if (n < 0)
                return -EIO;
        buf[used] = 0;
        return (int)used;
}

static int rr_write(const char *path, const char *data, size_t len, mode_t mode)
{
        int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode);
        ssize_t n;
        if (fd < 0)
                return -errno;
        n = write(fd, data, len);
        close(fd);
        return n == (ssize_t)len ? 0 : -EIO;
}

/*
 * Sensor hub S2 (owner decision 2026-11-14: calibrated from a read-only RAM
 * copy of /efs). For each "K <rel> <slot>" line of the efs-ro list, after the
 * read-only recheck: read the verified copy <dst>/<rel> and write it in one
 * write() to RR_SHUB_CAL/<slot>, then write "1" to RR_SHUB_CAL/seal. The
 * kernel accepts each slot once and nothing after the seal. Never fatal:
 * without it the hub runs uncalibrated, as 4.9 does with a missing file.
 * Only slot names, sizes and errno are logged.
 */
static int rr_shub_setup_ok(void);

static void rr_efs_kcal(const char *list, const char *dst)
{
        static const char *slots[] = { "gyro_cal_data", "calibration_data", "baro_delta", "hw_offset" };
        static char text[8192];
        char *line, *next, buf[RR_EFS_FILE_MAX];
        unsigned want = 0, fed = 0;
        int n = rr_text(list, text, sizeof(text)), tries, error;
        if (n < 0) {
                rr_log("efs-ro: kernel cal: list read errno=%d", -n);
                return;
        }
        for (line = text; line && *line; line = next) {
                next = strchr(line, '\n');
                if (next)
                        *next++ = 0;
                if (*line == 'K')
                        want++;
        }
        if (!want)
                return;
        if (!rr_shub_setup_ok()) {
                rr_log("efs-ro: kernel cal: %u files not fed (setup task not authorised), uncalibrated", want);
                return;
        }
        /* the hub driver probes at boot; give a deferred probe a few seconds */
        for (tries = 0; access(RR_SHUB_CAL "/seal", W_OK) && tries < 50; tries++)
                usleep(100000);
        if (access(RR_SHUB_CAL "/seal", W_OK)) {
                rr_log("efs-ro: kernel cal: %s missing (hub driver absent) errno=%d; %u files not fed, uncalibrated",
                       RR_SHUB_CAL, errno, want);
                return;
        }
        rr_text(list, text, sizeof(text));
        for (line = text; line && *line; line = next) {
                char rel[256], slot[32], from[RR_PATH * 2], to[RR_PATH];
                int end = -1, ok = 0, fd;
                ssize_t got, put;
                next = strchr(line, '\n');
                if (next)
                        *next++ = 0;
                if (*line != 'K')
                        continue;
                if (sscanf(line, "K %255s %31s%n", rel, slot, &end) != 2 || line[end] || !rr_efs_name_ok(rel, 1)) {
                        rr_log("efs-ro: kernel cal: bad K line");
                        continue;
                }
                for (unsigned i = 0; i < sizeof(slots) / sizeof(slots[0]); i++)
                        ok |= !strcmp(slot, slots[i]);
                if (!ok) {
                        rr_log("efs-ro: kernel cal: unknown slot");
                        continue;
                }
                snprintf(from, sizeof(from), "%s/%s", dst, rel);
                snprintf(to, sizeof(to), RR_SHUB_CAL "/%s", slot);
                fd = open(from, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
                got = fd < 0 ? -1 : read(fd, buf, sizeof(buf));
                error = fd < 0 || got <= 0 ? -errno : 0;
                if (fd >= 0)
                        close(fd);
                if (!error) {
                        fd = open(to, O_WRONLY | O_NOFOLLOW | O_CLOEXEC);
                        put = fd < 0 ? -1 : write(fd, buf, (size_t)got);
                        error = put == got ? 0 : put < 0 ? -errno : -EIO;
                        if (fd >= 0)
                                close(fd);
                }
                memset(buf, 0, sizeof(buf));
                if (!error)
                        fed++;
                rr_log("efs-ro: kernel cal %s: %zd bytes %s errno=%d", slot, got, error ? "REFUSED" : "ok", -error);
        }
        error = rr_write(RR_SHUB_CAL "/seal", "1\n", 2, 0);
        rr_log("efs-ro: kernel cal fed %u of %u, import sealed (errno=%d)", fed, want, -error);
}

/*
 * Sensor hub S2 (Sol R1 #3a): hand the kernel the identity of the lhd that
 * rr_shub_pins() just hashed: "<major>:<minor> <inode>" of
 * /vendor/bin/hw/lhd (ext4, MS_RDONLY), written once to the hub driver's
 * write-once node, which accepts writes from global pid 1 only. The kernel
 * then opens /dev/ttyBCM and /dev/bbd_* only for a process running exactly
 * that inode as uid gps. Never fatal here: without it the kernel refuses
 * lhd (fail closed) and the sensors stay off.
 */
#define RR_SHUB_TRUST RR_ROOT "/sys/bus/spi/devices/spi20.0/trusted_lhd"
#define RR_SHUB_SETUP RR_ROOT "/sys/bus/spi/devices/spi20.0/setup_task"
/*
 * Sol R2 #2: this task is pid 1 of its own pid namespace only. The real
 * init (global pid 1, init.c shub_authorize()) authorises it in the hub
 * driver right after clone(); the node reads "1" only for the authorised
 * task. Wait up to 10 s for that before any write the kernel restricts.
 */
static int rr_shub_setup_ok(void)
{
        static int state;       /* 0 unknown, 1 ok, -1 gave up */
        char v[8];
        int tries;
        if (state)
                return state > 0;
        for (tries = 0; tries < 100; tries++) {
                if (rr_text(RR_SHUB_SETUP, v, sizeof(v)) > 0 && v[0] == '1') {
                        state = 1;
                        rr_log("shub setup: this task is authorised by global pid 1");
                        return 1;
                }
                usleep(100000);
        }
        state = -1;
        rr_log("shub setup: not authorised by global pid 1 after 10 s; lhd identity and calibration not handed over (hub stays closed)");
        return 0;
}

static void rr_shub_trust(void)
{
        struct stat st;
        char line[64];
        int tries, n, error;
        if (access(RR_PAYLOAD "/shub-pins", F_OK))
                return;
        if (!rr_shub_setup_ok())
                return;
        if (stat(RR_ROOT "/vendor/bin/hw/lhd", &st) || !S_ISREG(st.st_mode)) {
                rr_log("shub trust: lhd stat errno=%d; kernel will refuse lhd", errno);
                return;
        }
        for (tries = 0; access(RR_SHUB_TRUST, W_OK) && tries < 50; tries++)
                usleep(100000);
        n = snprintf(line, sizeof(line), "%u:%u %llu\n", major(st.st_dev), minor(st.st_dev),
                     (unsigned long long)st.st_ino);
        error = rr_write(RR_SHUB_TRUST, line, (size_t)n, 0);
        rr_log("shub trust: pinned lhd dev %u:%u inode %llu handed to the kernel (errno=%d)",
               major(st.st_dev), minor(st.st_dev), (unsigned long long)st.st_ino, -error);
}

/*
 * Sensor hub S2 hard guard G6: /crownlte/shub-pins lists the vendor lhd and
 * lhd.conf with their pinned size and sha256 (gen_payload.py SHUB_PINS).
 * Any mismatch stops the ROM stage, so lhd never runs with other bytes.
 */
static int rr_shub_pins(void)
{
        static char text[1024];
        char *line, *next;
        int n = rr_text(RR_PAYLOAD "/shub-pins", text, sizeof(text)), count = 0;
        if (n == -ENOENT)
                return 0;
        if (n < 0)
                return n;
        for (line = text; line && *line; line = next) {
                char path[RR_PATH], sha[65], full[RR_PATH * 2];
                unsigned long long size;
                int end = -1, fd, error;
                next = strchr(line, '\n');
                if (next)
                        *next++ = 0;
                if (!*line || *line == '#')
                        continue;
                if (sscanf(line, "%255s %llu %64s%n", path, &size, sha, &end) != 3 || line[end] ||
                    path[0] != '/' || !rr_efs_hex_ok(sha))
                        return -EINVAL;
                snprintf(full, sizeof(full), RR_ROOT "%s", path);
                fd = open(full, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
                if (fd < 0)
                        return -errno;
                error = rr_efs_match(fd, size, sha);
                close(fd);
                rr_log("shub pin %s %llu bytes sha256 %.8s...: %s", path, size, sha, error ? "MISMATCH" : "ok");
                if (error)
                        return error;
                count++;
        }
        return count == 2 ? 0 : -EINVAL;
}

static int rr_copy(const char *src, const char *dst, mode_t mode)
{
        static char buf[256 * 1024];
        int n = rr_text(src, buf, sizeof(buf));
        if (n < 0)
                return n;
        if ((size_t)n >= sizeof(buf) - 1)
                return -EFBIG;
        return rr_write(dst, buf, (size_t)n, mode);
}

struct rr_blk {
        char name[32];
        unsigned major, minor;
        char partname[40];
        int partition;
};

/* Every sd* node must belong to the UFS host. Returns count or -errno. */
static int rr_scan(struct rr_blk *b, int max)
{
        DIR *dir = opendir("/sys/class/block");
        struct dirent *de;
        int count = 0, error = 0;
        if (!dir)
                return -errno;
        while ((de = readdir(dir))) {
                char path[256], text[1024], real[PATH_MAX];
                struct rr_blk *x;
                if (strncmp(de->d_name, "sd", 2))
                        continue;
                if (count >= max) { error = -E2BIG; break; }
                snprintf(path, sizeof(path), "/sys/class/block/%s", de->d_name);
                if (!realpath(path, real)) { error = -errno; break; }
                if (!strstr(real, "/11120000.ufs/")) {
                        rr_log("block %s is not below 11120000.ufs (%s); refusing", de->d_name, real);
                        error = -EXDEV;
                        break;
                }
                snprintf(path, sizeof(path), "/sys/class/block/%s/uevent", de->d_name);
                if ((error = rr_text(path, text, sizeof(text))) < 0)
                        break;
                error = 0;
                x = &b[count];
                memset(x, 0, sizeof(*x));
                snprintf(x->name, sizeof(x->name), "%s", de->d_name);
                for (char *l = text, *nl; l && *l; l = nl) {
                        nl = strchr(l, '\n');
                        if (nl) *nl++ = 0;
                        if (!strncmp(l, "MAJOR=", 6)) x->major = (unsigned)strtoul(l + 6, NULL, 10);
                        else if (!strncmp(l, "MINOR=", 6)) x->minor = (unsigned)strtoul(l + 6, NULL, 10);
                        else if (!strncmp(l, "PARTNAME=", 9)) snprintf(x->partname, sizeof(x->partname), "%s", l + 9);
                        else if (!strcmp(l, "DEVTYPE=partition")) x->partition = 1;
                }
                count++;
        }
        closedir(dir);
        return error ? error : count;
}

static int rr_roset(const struct rr_blk *x, unsigned long long *bytes)
{
        char node[64];
        struct stat st;
        int fd, one = 1, ro = 0, error = 0;
        snprintf(node, sizeof(node), "/dev/%s", x->name);
        fd = open(node, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0)
                return -errno;
        if (fstat(fd, &st)) error = -errno;
        else if (!S_ISBLK(st.st_mode) || st.st_rdev != makedev(x->major, x->minor)) error = -EXDEV;
        else if (ioctl(fd, BLKROSET, &one)) error = -errno;
        else if (ioctl(fd, BLKROGET, &ro)) error = -errno;
        else if (ro != 1) error = -EROFS;
        else if (bytes && ioctl(fd, BLKGETSIZE64, bytes)) error = -errno;
        close(fd);
        return error;
}

static int rr_ro_mounted(const char *path)
{
        struct statvfs v;
        if (statvfs(path, &v))
                return -errno;
        return (v.f_flag & ST_RDONLY) ? 0 : -EROFS;
}

static int rr_mask_dir(const char *path)
{
        struct stat st;
        if (lstat(path, &st)) {
                rr_log("mask dir %s absent errno=%d (nothing to hide)", path, errno);
                return 0;
        }
        if (!S_ISDIR(st.st_mode))
                return -ENOTDIR;
        if (mount("tmpfs", path, "tmpfs", MS_RDONLY | MS_NOSUID | MS_NODEV | MS_NOEXEC, "size=4k,mode=0555"))
                return -errno;
        rr_log("masked dir %s", path);
        return 0;
}

static int rr_bind_ro(const char *src, const char *dst)
{
        if (mount(src, dst, NULL, MS_BIND, NULL))
                return -errno;
        if (mount(NULL, dst, NULL, MS_REMOUNT | MS_BIND | MS_RDONLY | MS_NOSUID | MS_NODEV, NULL))
                return -errno;
        return 0;
}

static int rr_mask_file(const char *path)
{
        struct stat st;
        int error;
        if (lstat(path, &st)) {
                rr_log("mask file %s absent errno=%d (nothing to hide)", path, errno);
                return 0;
        }
        error = rr_bind_ro(RR_PAYLOAD "/empty", path);
        if (!error)
                rr_log("masked file %s", path);
        return error;
}

static int rr_mount(const char *src, const char *dst, const char *type,
                    unsigned long flags, const char *opts)
{
        if (mount(src, dst, type, flags, opts))
                return -errno;
        return 0;
}

static struct rr_manifest rr_m;
static struct rr_blk rr_blocks[256];

/* ------------------------------------------------------------------- FRP */
/*
 * v10: PersistentDataBlockService opens ro.frp.pst (/dev/block/persistent,
 * which init.samsungexynos9810.rc links to by-name/PERSISTENT). The container
 * hides the UFS from ueventd, so no by-name links exist and system_server
 * died in boot phase 500. FRP must not be bypassed and PERSISTENT must never
 * be written, so the service gets the device's REAL FRP block as a RAM copy:
 *  - the real partition is read through its block node, opened O_RDONLY
 *    after BLKROSET=1 was verified on it (the SCSI write guard also
 *    rejects any write to the UFS);
 *  - the bytes go into a private tmpfs outside RR_ROOT, unreachable once
 *    the container chroots (only the loop device keeps the file open);
 *  - read 1 (hash of the partition), read 2 (the copy, re-hashed) and
 *    read 3 (through the loop device) must give the same sha256;
 *  - the loop device is read-write, so whatever the service writes
 *    (format, OEM-unlock bit, ...) lands in RAM and is gone at restart;
 *  - only by-name/PERSISTENT is created in the container. RADIO, MISC,
 *    STEADY, PARAM and every other partition stay invisible.
 * Any failure leaves the node absent (the v9 behaviour), never a fake one.
 */
#include <linux/loop.h>

#define RR_FRP_PART "PERSISTENT"
#define RR_FRP_DIR "/crownlte-frp"
#define RR_FRP_IMG RR_FRP_DIR "/persistent.img"
#define RR_FRP_MAX (4ULL << 20)
#define RR_FRP_BYNAME RR_ROOT "/dev/block/platform/11120000.ufs/by-name"

static int rr_sha_at0(int fd, char hex[65], unsigned long long *size)
{
        if (lseek(fd, 0, SEEK_SET) < 0)
                return -errno;
        return rr_sha_fd(fd, hex, size);
}

static int rr_copy_fd(int in, int out, unsigned long long bytes)
{
        static char buf[65536];
        unsigned long long done = 0;
        while (done < bytes) {
                size_t want = bytes - done < sizeof(buf) ? (size_t)(bytes - done) : sizeof(buf);
                ssize_t n = pread(in, buf, want, (off_t)done);
                if (n < 0 && errno == EINTR)
                        continue;
                if (n < 0)
                        return -errno;
                if (n == 0)
                        return -EIO;
                for (ssize_t w = 0; w < n;) {
                        ssize_t m = pwrite(out, buf + w, (size_t)(n - w), (off_t)(done + (unsigned long long)w));
                        if (m < 0 && errno == EINTR)
                                continue;
                        if (m < 0)
                                return -errno;
                        w += m;
                }
                done += (unsigned long long)n;
        }
        return 0;
}

static int rr_mkdirs(const char *path, mode_t mode)
{
        char tmp[RR_PATH];
        if ((size_t)snprintf(tmp, sizeof(tmp), "%s", path) >= sizeof(tmp))
                return -ENAMETOOLONG;
        for (char *c = tmp + 1; *c; c++) {
                if (*c != '/')
                        continue;
                *c = 0;
                if (mkdir(tmp, mode) && errno != EEXIST)
                        return -errno;
                *c = '/';
        }
        if (mkdir(tmp, mode) && errno != EEXIST)
                return -errno;
        return 0;
}

static int rr_frp_setup(int nblk)
{
        const struct rr_blk *x = NULL;
        const char *what = "find";
        char node[64], loopdev[32], dst[RR_PATH];
        char src_sha[65] = "", img_sha[65] = "", loop_sha[65] = "";
        unsigned long long bytes = 0, n1 = 0, n2 = 0, n3 = 0, lbytes = 0;
        unsigned char hdr[40], last = 0;
        struct stat st;
        int blk = -1, img = -1, ctl = -1, lfd = -1, ro = 0, num = -1, matches = 0, error = 0;

        for (int i = 0; i < nblk; i++)
                if (rr_blocks[i].partition && !strcmp(rr_blocks[i].partname, RR_FRP_PART)) {
                        x = &rr_blocks[i];
                        matches++;
                }
        if (matches != 1) {
                error = matches ? -EEXIST : -ENOENT;
                goto out;
        }

        /* read 1: the real partition, read-only, hashed */
        what = "open-partition";
        snprintf(node, sizeof(node), "/dev/%s", x->name);
        blk = open(node, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        if (blk < 0) { error = -errno; goto out; }
        what = "check-partition";
        if (fstat(blk, &st)) { error = -errno; goto out; }
        if (!S_ISBLK(st.st_mode) || st.st_rdev != makedev(x->major, x->minor)) { error = -EXDEV; goto out; }
        if (ioctl(blk, BLKROGET, &ro)) { error = -errno; goto out; }
        if (ro != 1) { error = -EROFS; goto out; }
        if (ioctl(blk, BLKGETSIZE64, &bytes)) { error = -errno; goto out; }
        if (bytes < 4096 || bytes > RR_FRP_MAX || bytes % 512) { error = -EFBIG; goto out; }
        what = "hash-partition";
        if ((error = rr_sha_at0(blk, src_sha, &n1))) goto out;
        if (n1 != bytes) { error = -EIO; goto out; }

        /* read 2: copy into a private tmpfs that the container never sees */
        what = "ram-tmpfs";
        if (mkdir(RR_FRP_DIR, 0700) && errno != EEXIST) { error = -errno; goto out; }
        if ((error = rr_mount("tmpfs", RR_FRP_DIR, "tmpfs", MS_NOSUID | MS_NODEV | MS_NOEXEC,
                              "mode=0700,size=8m")))
                goto out;
        what = "ram-copy";
        img = open(RR_FRP_IMG, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (img < 0) { error = -errno; goto out; }
        if ((error = rr_copy_fd(blk, img, bytes))) goto out;
        close(blk);
        blk = -1;
        what = "verify-copy";
        if ((error = rr_sha_at0(img, img_sha, &n2))) goto out;
        if (n2 != bytes || strcmp(src_sha, img_sha)) { error = -EBADMSG; goto out; }
        if (pread(img, hdr, sizeof(hdr), 0) != (ssize_t)sizeof(hdr) ||
            pread(img, &last, 1, (off_t)(bytes - 1)) != 1) { error = -EIO; goto out; }

        /* loop device on the RAM copy, read-write: writes stay in RAM */
        what = "loop";
        ctl = open("/dev/loop-control", O_RDWR | O_CLOEXEC);
        if (ctl < 0) { error = -errno; goto out; }
        for (int attempt = 0; attempt < 8 && lfd < 0; attempt++) {
                struct loop_config cfg;
                num = ioctl(ctl, LOOP_CTL_GET_FREE);
                if (num < 0) { error = -errno; goto out; }
                snprintf(loopdev, sizeof(loopdev), "/dev/loop%d", num);
                for (int w = 0; w < 100 && access(loopdev, F_OK); w++)
                        usleep(10000);
                lfd = open(loopdev, O_RDWR | O_CLOEXEC);
                if (lfd < 0) { error = -errno; goto out; }
                memset(&cfg, 0, sizeof(cfg));
                cfg.fd = (__u32)img;
                snprintf((char *)cfg.info.lo_file_name, LO_NAME_SIZE, "crownlte-frp-ram-copy");
                if (!ioctl(lfd, LOOP_CONFIGURE, &cfg))
                        break;
                error = -errno;
                close(lfd);
                lfd = -1;
                if (error != -EBUSY)
                        goto out;
        }
        if (lfd < 0) goto out;
        error = 0;

        /* read 3: through the loop device */
        what = "verify-loop";
        if (ioctl(lfd, BLKGETSIZE64, &lbytes)) { error = -errno; goto out; }
        if (lbytes != bytes) { error = -EXDEV; goto out; }
        if ((error = rr_sha_at0(lfd, loop_sha, &n3))) goto out;
        if (n3 != bytes || strcmp(src_sha, loop_sha)) { error = -EBADMSG; goto out; }
        if (fstat(lfd, &st)) { error = -errno; goto out; }

        /* the node init's "symlink .../by-name/PERSISTENT /dev/block/persistent" targets */
        what = "container-node";
        if ((error = rr_mkdirs(RR_FRP_BYNAME, 0755))) goto out;
        snprintf(dst, sizeof(dst), "%s/%s", RR_FRP_BYNAME, RR_FRP_PART);
        if (mknod(dst, S_IFBLK | 0660, st.st_rdev)) { error = -errno; goto out; }
        if (chown(dst, AID_SYSTEM, AID_SYSTEM) || chmod(dst, 0660)) { error = -errno; goto out; }

        rr_log("FRP: real %s (%s, %llu bytes) sha256=%s read read-only (BLKRO=1), copied to a private RAM tmpfs and verified 3x",
               RR_FRP_PART, x->name, bytes, src_sha);
        rr_log("FRP: RAM copy attached read-write as loop%d (%u:%u, file name crownlte-frp-ram-copy); writes stay in RAM; container /dev/block/platform/11120000.ufs/by-name/%s -> loop%d (0660 system:system)",
               num, major(st.st_rdev), minor(st.st_rdev), RR_FRP_PART, num);
        rr_log("FRP: PDB header magic=%02x%02x%02x%02x data_len=%u oem_unlock_byte=%u (informational; nothing is changed)",
               hdr[32], hdr[33], hdr[34], hdr[35],
               (unsigned)hdr[36] << 24 | (unsigned)hdr[37] << 16 | (unsigned)hdr[38] << 8 | hdr[39], last);
out:
        if (blk >= 0) close(blk);
        if (img >= 0) close(img);
        if (lfd >= 0) close(lfd);
        if (ctl >= 0) close(ctl);
        if (error)
                rr_log("FRP: /dev/block/persistent NOT provided: step %s errno=%d (%d %s partitions; src=%s copy=%s loop=%s); PersistentDataBlockService will fail as in v9",
                       what, -error, matches, RR_FRP_PART, src_sha, img_sha, loop_sha);
        return error;
}


#if defined(RR_TEE_T2) || defined(RR_MODEM_PROBE)
/* Binary-safe copy for T2 payload files larger than rr_copy's 256 KiB text buffer.
 * Streams through rr_copy_fd, then re-hashes source and destination in full. */
#define RR_T2_COPY_MAX (4ULL << 20)
static int rr_t2_copy_bin(const char *src, const char *dst, mode_t mode)
{
        char a[65], b[65];
        unsigned long long na = 0, nb = 0;
        struct stat st;
        int error, in, out;
        in = open(src, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (in < 0)
                return -errno;
        if (fstat(in, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 ||
            (unsigned long long)st.st_size > RR_T2_COPY_MAX) {
                close(in);
                return -EFBIG;
        }
        out = open(dst, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode);
        if (out < 0) {
                error = -errno;
                close(in);
                return error;
        }
        error = rr_copy_fd(in, out, (unsigned long long)st.st_size);
        if (!error)
                error = rr_sha_at0(in, a, &na);
        if (!error)
                error = rr_sha_at0(out, b, &nb);
        if (!error && (na != (unsigned long long)st.st_size || nb != na || strcmp(a, b)))
                error = -EIO;
        if (!error && fchmod(out, mode))
                error = -errno;
        close(out);
        close(in);
        if (!error)
                rr_log("T2 copied %s (%llu bytes, sha256 %s)", dst, na, a);
        return error;
}
#endif

#ifdef RR_TEE_T2
/* Only EFS is read, once. The real device is never mounted or exposed. */
static int rr_t2_efs(int nblk)
{
        const struct rr_blk *x = NULL;
        int in = -1, out = -1, ctl = -1, loop = -1, error = -ENOENT, ro = 0;
        char node[64], lnode[64], hash[65];
        unsigned long long bytes = 0, hashed = 0;
        struct stat st;
        for (int i = 0; i < nblk; i++)
                if (rr_blocks[i].partition && !strcmp(rr_blocks[i].partname, "EFS")) {
                        if (x) return -EEXIST;
                        x = &rr_blocks[i];
                }
        if (!x) return -ENOENT;
        if ((error = rr_roset(x, &bytes))) return error;
        if (!bytes || bytes > (64ULL << 20)) return -EFBIG;
        if ((error = rr_mkdirs("/crownlte-t2", 0700))) return error;
        if ((error = rr_mount("tmpfs", "/crownlte-t2", "tmpfs", MS_NOSUID | MS_NODEV, "mode=0700,size=65m"))) return error;
        snprintf(node, sizeof(node), "/dev/%s", x->name);
        in = open(node, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        if (in < 0) { error = -errno; goto done; }
        if (fstat(in, &st) || !S_ISBLK(st.st_mode) || st.st_rdev != makedev(x->major, x->minor) ||
            ioctl(in, BLKROGET, &ro) || ro != 1) { error = -EXDEV; goto done; }
        out = open("/crownlte-t2/efs.img", O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0600);
        if (out < 0) { error = -errno; goto done; }
        if ((error = rr_copy_fd(in, out, bytes))) goto done;
        close(in); in = -1;
        if ((error = rr_sha_at0(out, hash, &hashed))) goto done;
        if (hashed != bytes) { error = -EIO; goto done; }
        close(out);
        out = open("/crownlte-t2/efs.img", O_RDONLY | O_CLOEXEC);
        if (out < 0) { error = -errno; goto done; }
        ctl = open("/dev/loop-control", O_RDWR | O_CLOEXEC);
        if (ctl < 0) { error = -errno; goto done; }
        int num = ioctl(ctl, LOOP_CTL_GET_FREE);
        if (num < 0) { error = -errno; goto done; }
        snprintf(lnode, sizeof(lnode), "/dev/loop%d", num);
        for (int w = 0; w < 100 && access(lnode, F_OK); w++) usleep(10000);
        loop = open(lnode, O_RDONLY | O_CLOEXEC);
        if (loop < 0) { error = -errno; goto done; }
        struct loop_config cfg = {0};
        cfg.fd = out; cfg.info.lo_flags = LO_FLAGS_READ_ONLY;
        if (ioctl(loop, LOOP_CONFIGURE, &cfg)) { error = -errno; goto done; }
        error = rr_mount(lnode, RR_ROOT "/efs", "ext4", MS_RDONLY | MS_NOSUID | MS_NODEV | MS_NOEXEC, "noload");
        if (!error) error = rr_ro_mounted(RR_ROOT "/efs");
        if (!error) rr_log("T2 PASS EFS RAM copy ro,noload bytes=%llu sha256=%s", bytes, hash);
done:
        if (in >= 0) close(in);
        if (out >= 0) close(out);
        if (loop >= 0) close(loop);
        if (ctl >= 0) close(ctl);
        return error;
}
#endif


/* ----------------------------------------------------------------- MODEM */
/*
 * MODEM=m0|m1 builds (kernel Documentation/crownlte/modem-1.md, owner
 * decisions D2-D4, 2026-11-17). Both stages:
 *  - EFS: the whole partition (unique GPT PARTNAME "EFS", BLKROSET=1 as
 *    every sd* node) is read once into a private 0700 tmpfs of this PID1
 *    (outside the container root, never exposed), hashed, attached to a
 *    READ-ONLY loop device, re-hashed through the loop and mounted ext4
 *    ro,noload,nosuid,nodev,noexec on /mnt/vendor/efs. The vendor "on fs"
 *    bind gives /efs the same mount. Every write fails EROFS (D3 M0-M1).
 *    It holds nv_data.bin and factory.prop (D4); only its size and sha256
 *    are logged, no byte leaves RAM.
 *  - with an EFS_RO_DIR list: the listed files are only CHECKED against the
 *    whole copy (sha256) and the kernel calibration feeds read from it; the
 *    file bytes are not in the ramdisk and efs-ro.sh does not run.
 *  - the NV guard (romram-nvcheck.h): rild's own check of nv_data.bin on
 *    the copy, a RIL compatibility check only (an all-zero file passes it).
 *    M1: a failure ends the ROM stage before RADIO exists. M0: logged only.
 *  - M1 only, the NV reference barrier (romram-nvref.h, Sol R2 S6): the
 *    copy's nv_data.bin must equal (size and sha256 of the whole file) the
 *    reference modem-m1-run.sh took on the running 4.9 phone and put in the
 *    last 4 KiB of the flashed RECOVERY image; otherwise the stage ends
 *    before RADIO exists, so no CP is powered. The CP can therefore only get
 *    the NV the 4.9 modem was running with.
 * M1 only (RR_MODEM_RADIO):
 *  - RADIO (CP firmware, D2): the same read-only RAM copy, exposed as the
 *    container block node by-name/RADIO (0440 root:radio) on a read-only
 *    loop device, the path cbd opens (-P platform/11120000.ufs/by-name/RADIO).
 * Any failure ends the ROM stage (no Lineage, no cbd): the real EFS and
 * RADIO are never mounted, exposed or written (UFS SCSI write guard too).
 */
#ifdef RR_MODEM
#if defined(RR_TEE_T2)
#error "MODEM builds cannot be combined with TEE_T2"
#endif
#include <linux/loop.h>
#include "romram-nvcheck.h"

#define RR_MODEM_DIR "/crownlte-modem"
#define RR_MODEM_EFS_MAX (64ULL << 20)
#define RR_MODEM_RADIO_MAX (128ULL << 20)
#define RR_AID_RADIO 1001

/*
 * One partition into RAM, read-only: returns the loop device number.
 * read 1: the real partition (BLKROGET 1) streamed into the image;
 * read 2: the image hashed; read 3: the read-only loop hashed, must match.
 */
static int rr_modem_ram_copy(int nblk, const char *partname, unsigned long long max,
			     const char *img, char hash[65], unsigned long long *bytes)
{
	const struct rr_blk *x = NULL;
	char node[64], lnode[64], lhash[65];
	unsigned long long n2 = 0, n3 = 0;
	int in = -1, out = -1, ctl = -1, loop = -1, ro = 0, num = -1, error;
	struct stat st;

	for (int i = 0; i < nblk; i++)
		if (rr_blocks[i].partition && !strcmp(rr_blocks[i].partname, partname)) {
			if (x)
				return -EEXIST;
			x = &rr_blocks[i];
		}
	if (!x)
		return -ENOENT;
	snprintf(node, sizeof(node), "/dev/%s", x->name);
	in = open(node, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (in < 0)
		return -errno;
	if (fstat(in, &st) || !S_ISBLK(st.st_mode) || st.st_rdev != makedev(x->major, x->minor) ||
	    ioctl(in, BLKROGET, &ro) || ro != 1 || ioctl(in, BLKGETSIZE64, bytes)) {
		error = -EXDEV;
		goto done;
	}
	if (!*bytes || *bytes > max || *bytes % 512) {
		error = -EFBIG;
		goto done;
	}
	out = open(img, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
	if (out < 0) { error = -errno; goto done; }
	if ((error = rr_copy_fd(in, out, *bytes))) goto done;
	close(in); in = -1;
	if ((error = rr_sha_at0(out, hash, &n2))) goto done;
	if (n2 != *bytes) { error = -EIO; goto done; }
	close(out);
	out = open(img, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (out < 0) { error = -errno; goto done; }
	ctl = open("/dev/loop-control", O_RDWR | O_CLOEXEC);
	if (ctl < 0) { error = -errno; goto done; }
	num = ioctl(ctl, LOOP_CTL_GET_FREE);
	if (num < 0) { error = -errno; goto done; }
	snprintf(lnode, sizeof(lnode), "/dev/loop%d", num);
	for (int w = 0; w < 100 && access(lnode, F_OK); w++)
		usleep(10000);
	loop = open(lnode, O_RDONLY | O_CLOEXEC);
	if (loop < 0) { error = -errno; goto done; }
	{
		struct loop_config cfg;

		memset(&cfg, 0, sizeof(cfg));
		cfg.fd = out;
		cfg.info.lo_flags = LO_FLAGS_READ_ONLY;
		snprintf((char *)cfg.info.lo_file_name, sizeof(cfg.info.lo_file_name),
			 "crownlte-%s-ram-copy", partname);
		if (ioctl(loop, LOOP_CONFIGURE, &cfg)) { error = -errno; goto done; }
	}
	if (ioctl(loop, BLKROGET, &ro) || ro != 1) { error = -EROFS; goto done; }
	if ((error = rr_sha_at0(loop, lhash, &n3))) goto done;
	if (n3 != *bytes || strcmp(hash, lhash)) { error = -EBADMSG; goto done; }
	error = num;
done:
	if (in >= 0) close(in);
	if (out >= 0) close(out);
	if (loop >= 0) close(loop);
	if (ctl >= 0) close(ctl);
	return error;
}

#ifdef RR_MODEM_RADIO
#include "romram-nvref.h"
/*
 * The NV reference barrier (romram-nvref.h, Sol R2 S6): the record in the
 * last 4 KiB of this trial's own RECOVERY partition (unique GPT PARTNAME,
 * BLKROGET 1, opened O_RDONLY), put there by modem-m1-run.sh from the
 * running 4.9 phone, against the EFS RAM copy's nv_data.bin (whole file).
 * Returns an RR_NVREF_* verdict; RR_NVREF_OK only on an exact match.
 */
static int rr_modem_nvref(int nblk)
{
	const struct rr_blk *x = NULL;
	unsigned long long bytes = 0;
	char node[64];
	struct stat st;
	int in, nvfd, ro = 0, v;

	for (int i = 0; i < nblk; i++)
		if (rr_blocks[i].partition && !strcmp(rr_blocks[i].partname, "RECOVERY")) {
			if (x)
				return RR_NVREF_READ;
			x = &rr_blocks[i];
		}
	if (!x)
		return RR_NVREF_READ;
	snprintf(node, sizeof(node), "/dev/%s", x->name);
	in = open(node, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (in < 0)
		return RR_NVREF_READ;
	if (fstat(in, &st) || !S_ISBLK(st.st_mode) || st.st_rdev != makedev(x->major, x->minor) ||
	    ioctl(in, BLKROGET, &ro) || ro != 1 || ioctl(in, BLKGETSIZE64, &bytes)) {
		close(in);
		return RR_NVREF_READ;
	}
	nvfd = open(RR_EFS_DST "/nv_data.bin", O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (nvfd < 0) {
		close(in);
		return RR_NVREF_READ;
	}
	v = rr_nvref_verify(in, bytes, nvfd);
	close(nvfd);
	close(in);
	return v;
}
#endif

static int rr_modem_setup(int nblk)
{
	char hash[65], lnode[64];
	unsigned long long bytes = 0;
	int num, error, nv;

	if ((error = rr_mkdirs(RR_MODEM_DIR, 0700)))
		return error;
	if ((error = rr_mount("tmpfs", RR_MODEM_DIR, "tmpfs", MS_NOSUID | MS_NODEV | MS_NOEXEC,
			      "mode=0700,size=200m")))
		return error;

	num = rr_modem_ram_copy(nblk, "EFS", RR_MODEM_EFS_MAX, RR_MODEM_DIR "/efs.img", hash, &bytes);
	if (num < 0) {
		rr_log("modem: EFS RAM copy failed errno=%d", -num);
		return num;
	}
	snprintf(lnode, sizeof(lnode), "/dev/loop%d", num);
	if ((error = rr_mkdirs(RR_EFS_DST, 0771)))
		return error;
	if ((error = rr_mount(lnode, RR_EFS_DST, "ext4",
			      MS_RDONLY | MS_NOSUID | MS_NODEV | MS_NOEXEC, "noload")))
		return error;
	if ((error = rr_ro_mounted(RR_EFS_DST)))
		return error;
	rr_log("modem: EFS RAM copy on read-only loop%d, ext4 ro,noload at /mnt/vendor/efs: bytes=%llu sha256=%s (contents stay in RAM)",
	       num, bytes, hash);

	/* the NV guard: verdict and reason class only, no length, sum or byte */
	nv = rr_nv_check_path(RR_EFS_DST "/nv_data.bin");
#ifdef RR_MODEM_RADIO
	if (nv) {
		rr_log("modem: NV guard FAIL: nv_data.bin fails rild's NV check (%s): RADIO withheld, M1 stops here (no CP boot)",
		       rr_nv_reason(nv));
		return -EBADMSG;
	}
	rr_log("modem: NV guard ok: nv_data.bin passes rild's NV check (RIL compatibility)");
	/* the barrier: exactly the nv_data.bin the 4.9 modem was running with */
	nv = rr_modem_nvref(nblk);
	if (nv) {
		rr_log("modem: NV reference FAIL (%s): RADIO withheld, M1 stops here (no CP boot)",
		       rr_nvref_reason(nv));
		return -EBADMSG;
	}
	rr_log("modem: NV reference ok: nv_data.bin equals the 4.9 reference (size and sha256); RADIO may be exposed");
#else
	rr_log("modem: NV guard (M0, log only): nv_data.bin %s rild's NV check (%s)",
	       nv ? "FAILS" : "passes", rr_nv_reason(nv));
#endif

#ifdef RR_MODEM_RADIO
	num = rr_modem_ram_copy(nblk, "RADIO", RR_MODEM_RADIO_MAX, RR_MODEM_DIR "/radio.img", hash, &bytes);
	if (num < 0) {
		rr_log("modem: RADIO RAM copy failed errno=%d", -num);
		return num;
	}
	{
		char dst[RR_PATH];

		if ((error = rr_mkdirs(RR_FRP_BYNAME, 0755)))
			return error;
		snprintf(dst, sizeof(dst), "%s/RADIO", RR_FRP_BYNAME);
		if (mknod(dst, S_IFBLK | 0440, makedev(7, num)))
			return -errno;
		if (chown(dst, 0, RR_AID_RADIO) || chmod(dst, 0440))
			return -errno;
	}
	rr_log("modem: RADIO RAM copy on read-only loop%d, container by-name/RADIO (0440 root:radio): bytes=%llu sha256=%s",
	       num, bytes, hash);
#else
	rr_log("modem: M0 build: RADIO not provided (cbd cannot load CP firmware)");
#endif
	return 0;
}
#endif /* RR_MODEM */

static int romram_child(void *unused)
{
        char path[RR_PATH * 2], real[PATH_MAX], cmdline[4096], extra[2048];
        const char *stage = "start";
        int error = 0, nblk, idx[3] = { -1, -1, -1 };
        (void)unused;
        if (syscall(SYS_close_range, 0U, ~0U, 0U))
                return 110;
        rr_kmsg = open("/dev/kmsg", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
        if (rr_kmsg < 0)
                return 111;
#define RR_DO(name, expr) do { \
        stage = (name); \
        if ((error = (expr)) < 0) goto out; \
} while (0)
        rr_log("stage begin; inner pid=%ld", (long)getpid());
        if (getpid() != 1) { stage = "inner-pid"; error = -EPERM; goto out; }
        RR_DO("private-root", rr_mount(NULL, "/", NULL, MS_REC | MS_PRIVATE, NULL));
        RR_DO("parse-manifest", rr_parse(&rr_m, RR_PAYLOAD "/manifest.txt"));
        rr_log("manifest: %d entries, %d walks, %d replacements", rr_m.n, rr_m.nwalks, rr_m.nrepl);

        /* 1. The kernel SCSI write guard must be armed for this UFS host. */
        {
                struct stat st;
                stage = "ufs-guard";
                if (stat(RR_GUARD, &st)) { error = -errno; goto out; }
                if (stat(RR_UFS "/driver", &st)) { error = -errno; goto out; }
                rr_log("UFS host bound with crownlte,read-only-diagnostic (SCSI write guard armed)");
        }

#ifdef RR_TEE_T2
        {
                char status[16]; struct stat st;
                stage = "tee-t2-required";
                if (access(RR_PAYLOAD "/tee_t2", R_OK) ||
                    rr_text("/sys/firmware/devicetree/base/tee/status", status, sizeof(status)) < 0 ||
                    (strcmp(status, "okay") && strcmp(status, "ok")) ||
                    stat("/dev/mobicore", &st) || !S_ISCHR(st.st_mode) ||
                    access("/sys/bus/platform/drivers/mcd/tee", F_OK)) {
                        error = -ENODEV; goto out;
                }
                rr_log("T2 PASS TEE present; UFS guard DT and host binding verified");
        }
#else
        /*
         * 1b. Never run Lineage against a live Trustonic TEE: mcDriverDaemon +
         * keymaster could upgrade or rewrap keys (irreversible for 4.9). Refuse
         * if any TEE device node exists or the TEE driver bound a device.
         */
        {
                static const char *const tee_paths[] = {
                        "/dev/mobicore", "/dev/mobicore-user",
                        "/sys/class/misc/mobicore", "/sys/class/misc/mobicore-user",
                        "/sys/bus/platform/drivers/mcd/tee",
                };
                struct stat st;
                stage = "tee-must-be-off";
                for (unsigned int t = 0; t < sizeof(tee_paths) / sizeof(tee_paths[0]); t++)
                        if (!lstat(tee_paths[t], &st)) {
                                rr_log("Trustonic TEE present (%s); refusing ROM-in-RAM", tee_paths[t]);
                                error = -EPERM;
                                goto out;
                        }
                if (!lstat("/sys/firmware/devicetree/base/tee/status", &st)) {
                        char status[16] = "";
                        int fd = open("/sys/firmware/devicetree/base/tee/status", O_RDONLY | O_CLOEXEC);
                        if (fd >= 0) {
                                ssize_t n = read(fd, status, sizeof(status) - 1);
                                close(fd);
                                if (n > 0) status[n] = 0;
                        }
                        if (!strncmp(status, "okay", 4) || !strncmp(status, "ok", 2)) {
                                rr_log("DT /tee status=%s; refusing ROM-in-RAM", status);
                                error = -EPERM;
                                goto out;
                        }
                } else if (!lstat("/sys/firmware/devicetree/base/tee", &st)) {
                        rr_log("DT /tee node without status (defaults to okay); refusing ROM-in-RAM");
                        error = -EPERM;
                        goto out;
                }
                rr_log("Trustonic TEE absent (no /dev/mobicore*, DT /tee not okay)");
        }

#endif

        /* 2. Wait (bounded) for the three partitions, then read-only every sd*. */
        stage = "wait-partitions";
        for (int attempt = 0;; attempt++) {
                int missing = 0;
                nblk = rr_scan(rr_blocks, (int)(sizeof(rr_blocks) / sizeof(rr_blocks[0])));
                if (nblk < 0) { error = nblk; goto out; }
                for (int p = 0; p < 3; p++) {
                        idx[p] = -1;
                        for (int i = 0; i < nblk; i++)
                                if (rr_blocks[i].partition && !strcmp(rr_blocks[i].partname, rr_m.parts[p].name)) {
                                        if (idx[p] >= 0) { stage = "duplicate-partname"; error = -EEXIST; goto out; }
                                        idx[p] = i;
                                }
                        if (idx[p] < 0) missing = 1;
                }
                if (!missing) {
                        /* devtmpfs nodes may lag sysfs: every node must open. */
                        int lag = 0;
                        for (int i = 0; i < nblk; i++) {
                                struct stat st;
                                snprintf(path, sizeof(path), "/dev/%s", rr_blocks[i].name);
                                if (stat(path, &st)) lag = 1;
                        }
                        if (!lag) break;
                }
                if (attempt >= 300) { error = -ETIMEDOUT; goto out; }
                usleep(100000);
        }
        rr_log("found %d sd* nodes; SYSTEM=%s VENDOR=%s ODM=%s", nblk,
               rr_blocks[idx[0]].name, rr_blocks[idx[1]].name, rr_blocks[idx[2]].name);
        stage = "blkroset";
        for (int i = 0; i < nblk; i++) {
                unsigned long long bytes = 0;
#ifdef RR_TEE_T2
                /* Never open whole disks or forbidden partitions, even for an ioctl. */
                if (i != idx[0] && i != idx[1] && i != idx[2]) continue;
#endif
                error = rr_roset(&rr_blocks[i], &bytes);
                if (error) {
                        rr_log("BLKROSET %s failed errno=%d", rr_blocks[i].name, -error);
                        goto out;
                }
                for (int p = 0; p < 3; p++)
                        if (idx[p] == i && bytes != rr_m.parts[p].bytes) {
                                rr_log("%s size %llu != expected %llu", rr_m.parts[p].name, bytes, rr_m.parts[p].bytes);
                                stage = "partition-size";
                                error = -EXDEV;
                                goto out;
                        }
        }
#ifdef RR_TEE_T2
        rr_log("T2 BLKROSET=1 verified on SYSTEM/VENDOR/ODM only; EFS checked separately");
#else
        rr_log("BLKROSET=1 verified on all %d sd* nodes", nblk);
#endif

        /* 3. Read-only mounts. ext4 "noload": never replay a journal. */
        RR_DO("mkdir-rom", mkdir(RR_ROOT, 0755) && errno != EEXIST ? -errno : 0);
        for (int p = 0; p < 3; p++) {
                char node[64];
                snprintf(node, sizeof(node), "/dev/%s", rr_blocks[idx[p]].name);
                snprintf(path, sizeof(path), "%s%s", RR_ROOT, strcmp(rr_m.parts[p].mountpoint, "/") ? rr_m.parts[p].mountpoint : "");
                rr_log("mount %s (%s) on %s ext4 ro noload", node, rr_m.parts[p].name, path);
                RR_DO("mount-rom", rr_mount(node, path, "ext4", MS_RDONLY, "noload"));
                RR_DO("mount-rom-readonly-check", rr_ro_mounted(path));
        }

        /* 4. rc verification + sanitized overlays (bind, read-only). */
        RR_DO("verify-manifest", rr_verify(&rr_m, RR_ROOT, RR_PAYLOAD "/sanitized"));
        rr_log("manifest verified: %u files hashed, every walked rc entry known", rr_m.files_hashed);
        RR_DO("shub-pins", rr_shub_pins());
        for (int i = 0; i < rr_m.n; i++) {
                struct rr_entry *e = &rr_m.e[i];
                char src[RR_PATH];
                if (e->type != 'F' || !strcmp(e->action, "keep"))
                        continue;
                if (!strcmp(e->action, "empty"))
                        snprintf(src, sizeof(src), RR_PAYLOAD "/empty");
                else
                        snprintf(src, sizeof(src), RR_PAYLOAD "/sanitized/%s", e->repl);
                snprintf(path, sizeof(path), "%s%s", RR_ROOT, e->path);
                RR_DO("rc-overlay", rr_bind_ro(src, path));
                rr_log("rc overlay %s -> %s", e->path, e->action);
        }

        /* 5a. /dev (RAM) with the nodes first-stage init creates, plus masks. */
        RR_DO("dev-tmpfs", rr_mount("tmpfs", RR_ROOT "/dev", "tmpfs", MS_NOSUID, "mode=0755,size=512m"));
        {
                static const char *dirs[] = { "/dev/pts", "/dev/socket", "/dev/dm-user", "/dev/crownlte" };
                static const struct { const char *p; mode_t m; unsigned ma, mi; } nodes[] = {
                        { "/dev/kmsg", S_IFCHR | 0600, 1, 11 }, { "/dev/random", S_IFCHR | 0666, 1, 8 },
                        { "/dev/urandom", S_IFCHR | 0666, 1, 9 }, { "/dev/ptmx", S_IFCHR | 0666, 5, 2 },
                        { "/dev/null", S_IFCHR | 0666, 1, 3 },
                };
                /* Regular files occupy these names so ueventd cannot create the
                 * real nodes: watchdog stays kernel-petted, the ACM tty stays
                 * ours, pmsg-ramoops evidence is not overwritten. */
                static const char *shadows[] = { "/dev/watchdog", "/dev/watchdog0", "/dev/ttyGS0",
                        "/dev/ttyGS1", "/dev/ttyGS2", "/dev/ttyGS3", "/dev/pmsg0" };
                for (size_t i = 0; i < sizeof(dirs) / sizeof(dirs[0]); i++) {
                        snprintf(path, sizeof(path), RR_ROOT "%s", dirs[i]);
                        RR_DO("dev-mkdir", mkdir(path, 0755) ? -errno : 0);
                }
                RR_DO("devpts", rr_mount("devpts", RR_ROOT "/dev/pts", "devpts", 0, NULL));
                for (size_t i = 0; i < sizeof(nodes) / sizeof(nodes[0]); i++) {
                        snprintf(path, sizeof(path), RR_ROOT "%s", nodes[i].p);
                        RR_DO("dev-mknod", mknod(path, nodes[i].m, makedev(nodes[i].ma, nodes[i].mi)) ? -errno : 0);
                }
                for (size_t i = 0; i < sizeof(shadows) / sizeof(shadows[0]); i++) {
                        snprintf(path, sizeof(path), RR_ROOT "%s", shadows[i]);
                        RR_DO("dev-shadow", rr_write(path, "", 0, 0400));
                }
        }
        /* 5a-frp. Real FRP block as a verified RAM copy (non-fatal, see rr_frp_setup). */
#ifdef RR_TEE_T2
        /* Keep the legacy helper referenced, but never call it in T2. */
        (void)&rr_frp_setup;
        RR_DO("tee-t2-efs-copy", rr_t2_efs(nblk));
        RR_DO("tee-t2-script", rr_copy(RR_PAYLOAD "/tee-t2.sh", RR_ROOT "/dev/crownlte/tee-t2.sh", 0755));
        RR_DO("tee-t2-runner", rr_t2_copy_bin(RR_PAYLOAD "/tee-t2-run", RR_ROOT "/dev/crownlte/tee-t2-run", 0755));
        /* A read-only regular-file mount permanently occupies the user-session node. */
        RR_DO("tee-t2-no-clients", rr_write(RR_ROOT "/dev/mobicore-user", "", 0, 0000));
        RR_DO("tee-t2-no-clients-mask", rr_mask_file(RR_ROOT "/dev/mobicore-user"));
        /* /dev/block stays a normal container tmpfs: apexd-bootstrap needs loop/dm
         * nodes there (T2c: a RO /dev/block made init reboot at 18 s). Storage
         * nodes cannot appear: the UFS/SCSI sysfs masks below hide them from
         * ueventd, as in every default ROM-RAM run; tee-t2.sh re-checks. */
#else
        (void)rr_frp_setup(nblk);
#endif
        RR_DO("payload-rc", rr_copy(RR_PAYLOAD "/init.diag.rc", RR_ROOT "/dev/crownlte/init.diag.rc", 0644));
        RR_DO("payload-probe", rr_copy(RR_PAYLOAD "/probe.sh", RR_ROOT "/dev/crownlte/probe.sh", 0755));
        RR_DO("payload-user0", rr_copy(RR_PAYLOAD "/init_user0.sh", RR_ROOT "/dev/crownlte/init_user0.sh", 0755));
#ifdef RR_MODEM
        RR_DO("payload-modem-check", rr_copy(RR_PAYLOAD "/modem-check.sh", RR_ROOT "/dev/crownlte/modem-check.sh", 0755));
#endif
#ifdef RR_MODEM_PROBE
        RR_DO("payload-modem-probe", rr_t2_copy_bin(RR_PAYLOAD "/modem-m0-probe", RR_ROOT "/dev/crownlte/modem-m0-probe", 0755));
#endif
        if (!access(RR_PAYLOAD "/bypass_enabled", F_OK))
                RR_DO("payload-bypass", rr_write(RR_ROOT "/dev/crownlte/bypass_enabled", "1\n", 2, 0644));
#ifdef RR_ADB
        /* ADB=1: network/keys script and the host's adb PUBLIC key (one line). */
        RR_DO("payload-adb", rr_copy(RR_PAYLOAD "/adb.sh", RR_ROOT "/dev/crownlte/adb.sh", 0755));
        RR_DO("payload-adb-keys", rr_copy(RR_PAYLOAD "/adb_keys", RR_ROOT "/dev/crownlte/adb_keys", 0644));
        rr_log("ADB payload: adb.sh and adb_keys (public key) copied to container RAM /dev/crownlte");
#endif

        /* androidboot.* for second-stage init; extras first so they win. */
        RR_DO("read-cmdline", rr_text("/proc/cmdline", cmdline, sizeof(cmdline)));
        RR_DO("read-cmdline-extra", rr_text(RR_PAYLOAD "/cmdline-extra", extra, sizeof(extra)));
        cmdline[strcspn(cmdline, "\n")] = 0;
        extra[strcspn(extra, "\n")] = 0;
        {
                char joined[6144];
                int n = snprintf(joined, sizeof(joined), "%s %s\n", extra, cmdline);
                if (n < 0 || (size_t)n >= sizeof(joined)) { stage = "cmdline-join"; error = -E2BIG; goto out; }
                RR_DO("write-cmdline", rr_write(RR_ROOT "/dev/crownlte/cmdline", joined, (size_t)n, 0444));
                rr_log("container /proc/cmdline: %s", joined);
        }

        /* 5b. proc as first-stage mounts it, cmdline substituted, sysrq masked. */
        RR_DO("proc", rr_mount("proc", RR_ROOT "/proc", "proc", 0, "hidepid=2,gid=3009"));
        RR_DO("proc-cmdline", rr_bind_ro(RR_ROOT "/dev/crownlte/cmdline", RR_ROOT "/proc/cmdline"));
        RR_DO("proc-sysrq", rr_mask_file(RR_ROOT "/proc/sysrq-trigger"));
        if (!access("/proc/bootconfig", F_OK))
                RR_DO("proc-bootconfig", rr_mask_file(RR_ROOT "/proc/bootconfig"));

        /* 5c. sysfs + selinuxfs; hide storage control and suspend entry points. */
        RR_DO("sysfs", rr_mount("sysfs", RR_ROOT "/sys", "sysfs", 0, NULL));
        rr_shub_trust();
        RR_DO("selinuxfs", rr_mount("selinuxfs", RR_ROOT "/sys/fs/selinux", "selinuxfs", 0, NULL));
        stage = "realpath-ufs";
        if (!realpath(RR_UFS, real)) { error = -errno; goto out; }
        snprintf(path, sizeof(path), RR_ROOT "%s", real);
        RR_DO("mask-ufs-device", rr_mask_dir(path));
        stage = "realpath-ufs-driver";
        if (!realpath(RR_UFS "/driver", real)) { error = -errno; goto out; }
        snprintf(path, sizeof(path), RR_ROOT "%s", real);
        RR_DO("mask-ufs-driver", rr_mask_dir(path));
        {
                static const char *dirs[] = { "/sys/module/ufs_exynos9810", "/sys/bus/scsi",
                        "/sys/class/scsi_host", "/sys/class/scsi_device", "/sys/class/scsi_disk",
                        "/sys/class/scsi_generic", "/sys/class/bsg", "/sys/class/typec",
                        "/sys/class/usb_role", "/sys/class/dual_role_usb" };
                static const char *files[] = { "/sys/power/state", "/sys/power/wakeup_count",
                        "/sys/power/mem_sleep", "/sys/power/disk", "/sys/power/autosleep" };
                for (size_t i = 0; i < sizeof(dirs) / sizeof(dirs[0]); i++) {
                        snprintf(path, sizeof(path), RR_ROOT "%s", dirs[i]);
                        RR_DO("mask-dir", rr_mask_dir(path));
                }
                for (size_t i = 0; i < sizeof(files) / sizeof(files[0]); i++) {
                        snprintf(path, sizeof(path), RR_ROOT "%s", files[i]);
                        RR_DO("mask-file", rr_mask_file(path));
                }
        }

        /* 5d. RAM-only writable state. */
        RR_DO("mnt", rr_mount("tmpfs", RR_ROOT "/mnt", "tmpfs", MS_NOEXEC | MS_NOSUID | MS_NODEV, "mode=0755,uid=0,gid=1000"));
        RR_DO("mnt-vendor", mkdir(RR_ROOT "/mnt/vendor", 0755) ? -errno : 0);
        RR_DO("mnt-product", mkdir(RR_ROOT "/mnt/product", 0755) ? -errno : 0);
        RR_DO("debug_ramdisk", rr_mount("tmpfs", RR_ROOT "/debug_ramdisk", "tmpfs", MS_NOEXEC | MS_NOSUID | MS_NODEV, "mode=0755,uid=0,gid=0"));
        RR_DO("second_stage_resources", rr_mount("tmpfs", RR_ROOT "/second_stage_resources", "tmpfs", MS_NOEXEC | MS_NOSUID | MS_NODEV, "mode=0755,uid=0,gid=0"));
        RR_DO("data", rr_mount("tmpfs", RR_ROOT "/data", "tmpfs", MS_NOSUID | MS_NODEV, "mode=0771,uid=1000,gid=1000,size=1536m"));
        RR_DO("cache", rr_mount("tmpfs", RR_ROOT "/cache", "tmpfs", MS_NOSUID | MS_NODEV, "mode=0770,uid=1000,gid=2001,size=64m"));

        /* 5e. EFS_RO_DIR builds: /mnt/vendor/efs is a small RAM tmpfs with
         * verified copies of the listed EFS files, then read-only. The EFS
         * partition itself is never opened. The vendor "on fs" action binds
         * /mnt/vendor/efs onto /efs (same mount, as on the phone); the
         * EFS_RO "on fs" action in init.diag.rc runs first: exec_start of
         * efs-ro.sh (rw -> restorecon -> ro, then ro is required; any
         * failure is a namespace reboot via reboot_on_failure). */
#ifdef RR_MODEM
        /* 5e-modem: whole-EFS read-only RAM copy (and RADIO for M1), above. */
        RR_DO("modem-efs-radio", rr_modem_setup(nblk));
        if (!access(RR_EFS_LIST, F_OK)) {
                unsigned efs_n = 0;
                /* the build-time list is only checked: the whole copy is the
                 * phone's own EFS and stays authoritative (non-fatal) */
                error = rr_efs_apply(RR_EFS_LIST, NULL, RR_EFS_DST, RR_EFS_CHECK_COPY, &efs_n);
                if (error) {
                        rr_log("modem: efs-ro list check against the whole-EFS copy: errno=%d after %u files (copy kept, list not used, no calibration import)", -error, efs_n);
                } else {
                        rr_log("modem: efs-ro list: %u files match the whole-EFS copy (sha ok; %d live calibration files by type, owner, mode and size)",
                               efs_n, rr_efs_nlive);
                        /* R6 (Sol R1 S4): only a passing check, which verified the
                         * K files' own entries, feeds the calibration import */
                        rr_efs_kcal(RR_EFS_LIST, RR_EFS_DST);
                }
                error = 0;
        }
#else
        if (!access(RR_EFS_LIST, F_OK)) {
                unsigned efs_n = 0;
#ifdef RR_TEE_T2
                RR_DO("efs-ro-with-tee-t2", -EINVAL);   /* T2 mounts a real EFS copy there */
#endif
                RR_DO("efs-ro-mkdir", mkdir(RR_EFS_DST, 0700) ? -errno : 0);
                RR_DO("efs-ro-tmpfs", rr_mount("tmpfs", RR_EFS_DST, "tmpfs", MS_NOSUID | MS_NODEV | MS_NOEXEC,
                                               "mode=0700,size=256k,nr_inodes=96"));
                RR_DO("efs-ro-populate", rr_efs_apply(RR_EFS_LIST, RR_PAYLOAD "/efs-ro", RR_EFS_DST, 0, &efs_n));
                RR_DO("efs-ro-remount-ro", rr_mount(NULL, RR_EFS_DST, NULL,
                                                    MS_REMOUNT | MS_RDONLY | MS_NOSUID | MS_NODEV | MS_NOEXEC, NULL));
                RR_DO("efs-ro-readonly-check", rr_ro_mounted(RR_EFS_DST));
                RR_DO("efs-ro-recheck", rr_efs_apply(RR_EFS_LIST, NULL, RR_EFS_DST, 1, &efs_n));
                RR_DO("efs-ro-script", rr_copy(RR_PAYLOAD "/efs-ro.sh", RR_ROOT "/dev/crownlte/efs-ro.sh", 0755));
                rr_log("efs-ro: %u files, sha ok", efs_n);
                rr_efs_kcal(RR_EFS_LIST, RR_EFS_DST);
        }
#endif /* RR_MODEM */

#ifdef RR_TEE_T2
        RR_DO("tee-t2-efs-alias", rr_mkdirs(RR_ROOT "/mnt/vendor/efs", 0755));
        RR_DO("tee-t2-efs-bind", rr_bind_ro(RR_ROOT "/efs", RR_ROOT "/mnt/vendor/efs"));
        /* /data, including both registry layouts and TbStorage, is already tmpfs. */
        rr_log("T2 PASS UFS/SCSI sysfs masked (storage nodes hidden from ueventd; tee-t2.sh re-checks /dev/block); FRP real partition never opened");
#endif

        /* 6. Switch root and exec Lineage init's selinux_setup. */
        RR_DO("chdir-rom", chdir(RR_ROOT) ? -errno : 0);
        RR_DO("move-root", rr_mount(".", "/", NULL, MS_MOVE, NULL));
        RR_DO("chroot", chroot(".") ? -errno : 0);
        RR_DO("chdir-root", chdir("/") ? -errno : 0);
        {
                gid_t groups[] = { AID_READPROC };
                RR_DO("setgroups", setgroups(1, groups) ? -errno : 0);
        }
        {
                int in = open("/dev/null", O_RDWR | O_CLOEXEC);
                int log = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
                if (in < 0 || log < 0) { stage = "stdio"; error = -ENODEV; goto out; }
                dup2(in, 0); dup2(log, 1); dup2(log, 2);
        }
        rr_log("exec /system/bin/init selinux_setup (Lineage first-stage handoff emulated)");
        {
                char *const argv[] = { "/system/bin/init", "selinux_setup", NULL };
                char *const envp[] = {
                        "PATH=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin",
                        NULL };
                execve(argv[0], argv, envp);
                stage = "exec-init";
                error = -errno;
        }
out:
        rr_log("ROM stage STOPPED stage=%s errno=%d; namespace exits; no retry", stage, -error);
#undef RR_DO
        return 1;
}
#endif /* !ROMRAM_HOST_TEST */
#endif
