#include "shim.h"
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>

// MARK: SMC

typedef struct { uint8_t a, b, c, r; uint16_t rel; } smc_ver;
typedef struct { uint16_t v, l; uint32_t c, g, m; } smc_plimit;
typedef struct { uint32_t size, type; uint8_t attr; } smc_info;
typedef struct {
    uint32_t key; smc_ver ver; smc_plimit plimit; smc_info info;
    uint8_t result, status, cmd; uint32_t index; uint8_t bytes[32];
} smc_msg;
_Static_assert(sizeof(smc_msg) == 80, "AppleSMC expects an 80 byte message");

static io_connect_t conn;

#define FCC(a, b, c, d) ((uint32_t)(a) << 24 | (uint32_t)(b) << 16 | (uint32_t)(c) << 8 | (uint32_t)(d))

static uint32_t code_of(const char *s) {
    return FCC((uint8_t)s[0], (uint8_t)s[1], (uint8_t)s[2], (uint8_t)s[3]);
}

static bool smc_call(smc_msg *in, smc_msg *out) {
    size_t size = sizeof *out;
    memset(out, 0, sizeof *out);
    return IOConnectCallStructMethod(conn, 2, in, sizeof *in, out, &size) == KERN_SUCCESS && out->result == 0;
}

bool dt_smc_open(void) {
    if (conn) return true;
    io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!s) return false;
    kern_return_t r = IOServiceOpen(s, mach_task_self(), 0, &conn);
    IOObjectRelease(s);
    return r == KERN_SUCCESS;
}

static bool lookup_code(uint32_t code, dt_smc_key *out) {
    smc_msg in = {0}, res;
    in.key = code; in.cmd = 9;
    if (!smc_call(&in, &res)) return false;
    *out = (dt_smc_key){ .code = code, .size = res.info.size, .type = res.info.type };
    for (int i = 0; i < 4; i++) out->name[i] = (char)(code >> (24 - 8 * i));
    return true;
}

bool dt_smc_lookup(const char *name, dt_smc_key *out) {
    return strlen(name) == 4 && dt_smc_open() && lookup_code(code_of(name), out);
}

static bool read_raw(const dt_smc_key *key, uint8_t bytes[32]) {
    smc_msg in = {0}, res;
    in.key = key->code; in.info.size = key->size; in.cmd = 5;
    if (!smc_call(&in, &res)) return false;
    memcpy(bytes, res.bytes, 32);
    return true;
}

bool dt_smc_read(const dt_smc_key *key, double *out) {
    uint8_t b[32];
    if (!dt_smc_open() || !read_raw(key, b)) return false;
    if (key->type == FCC('f','l','t',' ')) { float f; memcpy(&f, b, 4); *out = f; }
    else if (key->type == FCC('s','p','7','8')) *out = (int16_t)(b[0] << 8 | b[1]) / 256.0;
    else if (key->type == FCC('f','p','e','2')) *out = (b[0] << 8 | b[1]) / 4.0;
    else if (key->type == FCC('u','i','8',' ')) *out = b[0];
    else return false;
    return true;
}

bool dt_smc_write(const dt_smc_key *key, double value) {
    if (!dt_smc_open()) return false;
    smc_msg in = {0}, res;
    in.key = key->code; in.info.size = key->size; in.cmd = 6;
    if (key->type == FCC('f','l','t',' ')) { float f = (float)value; memcpy(in.bytes, &f, 4); }
    else if (key->type == FCC('u','i','8',' ')) in.bytes[0] = (uint8_t)value;
    else if (key->type == FCC('f','p','e','2')) { uint16_t v = (uint16_t)(value * 4); in.bytes[0] = v >> 8; in.bytes[1] = v & 0xff; }
    else return false;
    return smc_call(&in, &res);
}

int dt_smc_list(char prefix, dt_smc_key *out, int max) {
    dt_smc_key k; uint8_t b[32];
    if (!dt_smc_lookup("#KEY", &k) || !read_raw(&k, b)) return 0;
    uint32_t total = FCC(b[0], b[1], b[2], b[3]);
    int n = 0;
    for (uint32_t i = 0; i < total && n < max; i++) {
        smc_msg in = {0}, res;
        in.cmd = 8; in.index = i;
        if (!smc_call(&in, &res) || (char)(res.key >> 24) != prefix) continue;
        if (lookup_code(res.key, &out[n])) n++;
    }
    return n;
}

// MARK: Processes

bool dt_proc_read(pid_t pid, dt_proc_usage *out) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    struct rusage_info_v6 r;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&r) != 0) return false;
    out->energy_nj = r.ri_energy_nj;
    out->cpu_ns = (r.ri_user_time + r.ri_system_time) * tb.numer / tb.denom;
    out->footprint = r.ri_phys_footprint;
    out->start = r.ri_proc_start_abstime;
    return true;
}

pid_t dt_responsible_pid(pid_t pid) {
    static pid_t (*fn)(pid_t);
    static bool looked;
    if (!looked) { fn = (pid_t (*)(pid_t))dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"); looked = true; }
    pid_t r = fn ? fn(pid) : pid;
    return r > 0 ? r : pid;
}

// MARK: Disk usage

#define BUF_SIZE (64 * 1024)

static void walk(int fd, dt_dir_usage *u, const volatile int32_t *cancel, int depth) {
    char *buf = malloc(BUF_SIZE);
    if (!buf) return;
    struct attrlist al = {0};
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_ERROR | ATTR_CMN_OBJTYPE;
    al.dirattr = ATTR_DIR_MOUNTSTATUS;
    al.fileattr = ATTR_FILE_ALLOCSIZE;
    for (;;) {
        if (cancel && *cancel) break;
        int n = getattrlistbulk(fd, &al, buf, BUF_SIZE, 0);
        if (n < 0) { u->denied++; break; }
        if (n == 0) break;
        char *entry = buf;
        for (int i = 0; i < n; i++) {
            uint32_t len; memcpy(&len, entry, 4);
            char *p = entry + 4;
            attribute_set_t got; memcpy(&got, p, sizeof got); p += sizeof got;
            uint32_t err = 0, mount = 0; fsobj_type_t type = VNON; const char *name = NULL;
            if (got.commonattr & ATTR_CMN_ERROR) { memcpy(&err, p, 4); p += 4; }
            if (got.commonattr & ATTR_CMN_NAME) {
                attrreference_t ref; memcpy(&ref, p, sizeof ref);
                name = p + ref.attr_dataoffset; p += sizeof ref;
            }
            if (got.commonattr & ATTR_CMN_OBJTYPE) { memcpy(&type, p, 4); p += 4; }
            if (err) { u->denied++; entry += len; continue; }
            if (type == VDIR) {
                if (got.dirattr & ATTR_DIR_MOUNTSTATUS) memcpy(&mount, p, 4);
                if (name && !(mount & DIR_MNTSTATUS_MNTPOINT) && depth < 200) {
                    int sub = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
                    if (sub >= 0) { walk(sub, u, cancel, depth + 1); close(sub); }
                    else u->denied++;
                }
            } else if (got.fileattr & ATTR_FILE_ALLOCSIZE) {
                off_t size; memcpy(&size, p, 8);
                u->bytes += (uint64_t)size; u->files++;
            }
            entry += len;
        }
    }
    free(buf);
}

dt_dir_usage dt_dir_size(const char *path, const volatile int32_t *cancel) {
    dt_dir_usage u = {0};
    int old = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    struct stat st;
    if (lstat(path, &st) == 0) {
        if (S_ISDIR(st.st_mode)) {
            int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (fd >= 0) { walk(fd, &u, cancel, 0); close(fd); } else u.denied++;
        } else { u.bytes = (uint64_t)st.st_blocks * 512; u.files = 1; }
    } else u.denied++;
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, old < 0 ? IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT : old);
    return u;
}
