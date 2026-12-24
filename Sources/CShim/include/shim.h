#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <sys/types.h>

// --- SMC (reads work unprivileged, writes need root) ---
typedef struct { char name[5]; uint32_t code, size, type; } dt_smc_key;
bool dt_smc_open(void);
bool dt_smc_lookup(const char *name, dt_smc_key *out);
bool dt_smc_read(const dt_smc_key *key, double *out);
bool dt_smc_write(const dt_smc_key *key, double value);
/// Fills `out` with keys whose first letter is `prefix`; returns the count.
int dt_smc_list(char prefix, dt_smc_key *out, int max);

// --- Processes ---
typedef struct { uint64_t energy_nj, cpu_ns, footprint, start; } dt_proc_usage;
bool dt_proc_read(pid_t pid, dt_proc_usage *out);
pid_t dt_responsible_pid(pid_t pid);

// --- Disk usage ---
typedef struct { uint64_t bytes, files, denied; } dt_dir_usage;
/// Allocated size of everything under `path`. Stays on one volume, never follows
/// links and never downloads iCloud placeholders. Set *cancel non-zero to stop.
dt_dir_usage dt_dir_size(const char *path, const volatile int32_t *cancel);
