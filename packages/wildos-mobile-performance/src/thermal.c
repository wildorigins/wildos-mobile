// Keeping the phone cool to hold, as a Pixel's thermal service does, and
// keeping background work cheap whatever it does wrong.
//
// - System services ask for at most sys_uclamp_max percent of a big core
//   (system.slice cpu.uclamp.max), so the scheduler keeps them on the small
//   cores at low clocks. A daemon that loops costs a small core, not a big
//   one at full speed. Services that must be quick (the fingerprint stack,
//   Android) run in wildos-fast.slice instead.
// - The runaway guard: a background service that averages guard_pct of a
//   core for two windows in a row is held to the slowest small core and
//   named in the journal, until it restarts.
// - Thermal steps: the battery's temperature stands in for the case's, the
//   hottest other zone for the chip's. Each step lowers the big and middle
//   clusters' and the GPU's top speed; the kernel's own trips (75 to 110 C)
//   only protect the chip, never the hand holding it.
// - Where a device sets thermal_chip, the chip has a controller instead of
//   steps. A chip heats and cools by 30 C within seconds, so fixed steps
//   swung the 6T between full speed and a fifth of it under load; holding
//   it at one temperature did 23% more work, evenly.
#include "perfd.h"

#include <dirent.h>
#include <glob.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MAX_POLICIES 8
#define MAX_GUARDED 256

struct policy {
    char dir[96];
    long hwmax;
    int capacity;
};

static struct policy policies[MAX_POLICIES];
static int n_policies;
static int big = -1, mid = -1;
// The first CPU of the smallest cluster, where a runaway is put.
static char little_cpu[8];
static char gpu_max[160];
static long gpu_hwmax;
static int level;

struct guarded {
    char path[400];
    unsigned long long usage;
    int strikes;
    bool capped;
    bool seen;
};

static struct guarded guarded[MAX_GUARDED];
static int64_t guard_last;
static int64_t thermal_at, guard_at, uclamp_at;
// The big cluster's top speed under the chip controller, in percent.
static int chip_pct = 100;
static int chip_c;

static long read_long(const char *path)
{
    char buf[64];
    if (read_file(path, buf, sizeof buf) <= 0)
        return LONG_MIN;
    return strtol(buf, NULL, 10);
}

static void find_policies(void)
{
    glob_t g;
    n_policies = 0;
    if (glob("/sys/devices/system/cpu/cpufreq/policy*", 0, NULL, &g) == 0) {
        for (size_t i = 0; i < g.gl_pathc && n_policies < MAX_POLICIES; i++) {
            struct policy *p = &policies[n_policies];
            char path[160], cpus[64];
            snprintf(p->dir, sizeof p->dir, "%s", g.gl_pathv[i]);
            snprintf(path, sizeof path, "%s/cpuinfo_max_freq", p->dir);
            p->hwmax = read_long(path);
            snprintf(path, sizeof path, "%s/related_cpus", p->dir);
            if (p->hwmax <= 0 || read_file(path, cpus, sizeof cpus) <= 0)
                continue;
            snprintf(path, sizeof path, "/sys/devices/system/cpu/cpu%d/cpu_capacity", atoi(cpus));
            long cap = read_long(path);
            p->capacity = cap > 0 ? (int)cap : 1024;
            n_policies++;
        }
        globfree(&g);
    }
    // The cluster with the most capacity is the big one, the next the
    // middle one; the smallest is never slowed.
    big = mid = -1;
    for (int i = 0; i < n_policies; i++)
        if (big < 0 || policies[i].capacity > policies[big].capacity)
            big = i;
    for (int i = 0; i < n_policies; i++)
        if (i != big && (mid < 0 || policies[i].capacity > policies[mid].capacity))
            mid = i;
    if (n_policies < 3)
        mid = -1;
    little_cpu[0] = 0;
    int little = -1;
    for (int i = 0; i < n_policies; i++)
        if (little < 0 || policies[i].capacity < policies[little].capacity)
            little = i;
    if (little >= 0) {
        char path[160], cpus[64];
        snprintf(path, sizeof path, "%s/related_cpus", policies[little].dir);
        if (read_file(path, cpus, sizeof cpus) > 0)
            snprintf(little_cpu, sizeof little_cpu, "%d", atoi(cpus));
    }
    if (n_policies < 2)
        big = -1;

    gpu_max[0] = 0;
    if (glob("/sys/class/devfreq/*gpu*/max_freq", 0, NULL, &g) == 0) {
        snprintf(gpu_max, sizeof gpu_max, "%s", g.gl_pathv[0]);
        char path[200];
        snprintf(path, sizeof path, "%s", gpu_max);
        strcpy(strrchr(path, '/'), "/available_frequencies");
        char freqs[512];
        gpu_hwmax = 0;
        if (read_file(path, freqs, sizeof freqs) > 0)
            for (char *w = strtok(freqs, " \n"); w; w = strtok(NULL, " \n"))
                if (atol(w) > gpu_hwmax)
                    gpu_hwmax = atol(w);
        if (gpu_hwmax <= 0)
            gpu_max[0] = 0;
        globfree(&g);
    }
}

static void cap_policy(int i, int pct)
{
    if (i < 0)
        return;
    char path[160], value[32];
    snprintf(path, sizeof path, "%s/scaling_max_freq", policies[i].dir);
    snprintf(value, sizeof value, "%ld", policies[i].hwmax * pct / 100);
    write_file(path, value);
}

static void apply_level(int l)
{
    int pct = cfg.thermal_big[l];
    cap_policy(big, pct < chip_pct ? pct : chip_pct);
    cap_policy(mid, cfg.thermal_mid[l]);
    if (gpu_max[0]) {
        char value[32];
        snprintf(value, sizeof value, "%ld", gpu_hwmax * cfg.thermal_gpu[l] / 100);
        write_file(gpu_max, value);
    }
}

// The step a reading is on. Going up takes the threshold itself; coming
// down takes the hysteresis below it, so the clocks do not hunt.
static int step_for(int value, const int *steps, int n, int current)
{
    int raw = 0, held = 0;
    while (raw < n && value >= steps[raw])
        raw++;
    while (held < n && value >= steps[held] - cfg.thermal_hysteresis)
        held++;
    if (raw >= current)
        return raw;
    return held >= current ? current : held;
}

// The phone's own battery: by name, or by type where the gauge is named after
// its chip (bq27411-0 on the 6T). Scope Device is a mouse's or a pen's.
static long battery_temp(void)
{
    long bat = LONG_MIN;
    glob_t g;
    if (glob("/sys/class/power_supply/*battery*/temp", 0, NULL, &g) == 0) {
        bat = read_long(g.gl_pathv[0]);
        globfree(&g);
        return bat;
    }
    if (glob("/sys/class/power_supply/*/temp", 0, NULL, &g) != 0)
        return bat;
    for (size_t i = 0; i < g.gl_pathc && bat == LONG_MIN; i++) {
        char path[300], value[32];
        int dir = (int)(strrchr(g.gl_pathv[i], '/') - g.gl_pathv[i]);
        snprintf(path, sizeof path, "%.*s/type", dir, g.gl_pathv[i]);
        if (read_file(path, value, sizeof value) <= 0 || strncmp(value, "Battery", 7))
            continue;
        snprintf(path, sizeof path, "%.*s/scope", dir, g.gl_pathv[i]);
        if (read_file(path, value, sizeof value) > 0 && !strncmp(value, "Device", 6))
            continue;
        bat = read_long(g.gl_pathv[i]);
    }
    globfree(&g);
    return bat;
}

static void chip_tick(int soc_c)
{
    int over = soc_c - cfg.thermal_chip, next = chip_pct;
    if (over > 0)
        next -= over > 5 ? 12 : 2 + 2 * over;
    else if (over < -3)
        next += 4;
    if (next < cfg.thermal_chip_min)
        next = cfg.thermal_chip_min;
    if (next > 100)
        next = 100;
    if (next == chip_pct)
        return;
    if (chip_pct == 100)
        log_info("chip at %d C: easing the big cores to hold %d C", soc_c, cfg.thermal_chip);
    else if (next == 100)
        log_info("chip at %d C: big cores at full speed again", soc_c);
    chip_pct = next;
    apply_level(level);
}

static void thermal_tick(void)
{
    long bat = battery_temp();
    glob_t g;
    long soc = LONG_MIN;
    if (glob("/sys/class/thermal/thermal_zone*", 0, NULL, &g) == 0) {
        for (size_t i = 0; i < g.gl_pathc; i++) {
            char path[160], type[64];
            snprintf(path, sizeof path, "%s/type", g.gl_pathv[i]);
            if (read_file(path, type, sizeof type) <= 0 || strstr(type, "battery"))
                continue;
            snprintf(path, sizeof path, "%s/temp", g.gl_pathv[i]);
            long t = read_long(path);
            if (t > soc)
                soc = t;
        }
        globfree(&g);
    }
    // power_supply temps are in tenths of a degree, thermal zones in
    // thousandths.
    int bat_c = bat == LONG_MIN ? 0 : (int)(bat / 10);
    int soc_c = soc == LONG_MIN ? 0 : (int)(soc / 1000);
    int l = step_for(bat_c, cfg.thermal_case, cfg.n_thermal_steps, level);
    int s = 0;
    chip_c = soc_c;
    if (cfg.thermal_chip)
        chip_tick(soc_c);
    else
        s = step_for(soc_c, cfg.thermal_soc, cfg.n_thermal_steps, level);
    int next = l > s ? l : s;
    if (next == level)
        return;
    level = next;
    apply_level(level);
    log_info("thermal step %d (battery %d C, chip %d C): big %d%%, middle %d%%, GPU %d%% of top speed",
             level, bat_c, soc_c, cfg.thermal_big[level], cfg.thermal_mid[level], cfg.thermal_gpu[level]);
}

static struct guarded *guard_entry(const char *path)
{
    struct guarded *free_slot = NULL;
    for (int i = 0; i < MAX_GUARDED; i++) {
        if (guarded[i].path[0] && !strcmp(guarded[i].path, path))
            return &guarded[i];
        if (!guarded[i].path[0] && !free_slot)
            free_slot = &guarded[i];
    }
    if (free_slot) {
        memset(free_slot, 0, sizeof *free_slot);
        snprintf(free_slot->path, sizeof free_slot->path, "%s", path);
        free_slot->usage = ~0ULL;
    }
    return free_slot;
}

static bool protected_unit(const char *unit)
{
    if (!strncmp(unit, "wildos-perfd", 12))
        return true;
    for (int i = 0; i < cfg.n_protect; i++)
        if (!strncmp(unit, cfg.protect[i], strlen(cfg.protect[i])))
            return true;
    return false;
}

static void guard_one(const char *path, int64_t window_us)
{
    const char *unit = strrchr(path, '/') + 1;
    if (protected_unit(unit))
        return;
    char stat_path[440], buf[512];
    snprintf(stat_path, sizeof stat_path, "%s/cpu.stat", path);
    if (read_file(stat_path, buf, sizeof buf) <= 0)
        return;
    unsigned long long usage = strtoull(buf + strlen("usage_usec "), NULL, 10);
    struct guarded *e = guard_entry(path);
    if (!e)
        return;
    e->seen = true;
    if (e->usage != ~0ULL && usage >= e->usage && window_us > 0 && !e->capped) {
        int pct = (int)((usage - e->usage) * 100 / (unsigned long long)window_us);
        e->strikes = pct >= cfg.guard_pct ? e->strikes + 1 : 0;
        if (e->strikes >= 2) {
            // No CFS bandwidth (cpu.max) in this kernel, and none needed:
            // the lowest clock, one small core, and only when nothing else
            // wants it. A stuck loop then costs tens of milliwatts.
            char attr[440];
            int ok = 0;
            snprintf(attr, sizeof attr, "%s/cpu.uclamp.max", path);
            ok |= write_file(attr, "1.00") == 0;
            snprintf(attr, sizeof attr, "%s/cpu.idle", path);
            ok |= write_file(attr, "1") == 0;
            if (little_cpu[0]) {
                snprintf(attr, sizeof attr, "%s/cpuset.cpus", path);
                ok |= write_file(attr, little_cpu) == 0;
            }
            if (ok) {
                e->capped = true;
                log_warn("%s used %d%% of a core for %d s in the background: held to the slowest small core until it restarts",
                         unit, pct, (int)(2 * window_us / 1000000));
            }
        }
    }
    e->usage = usage;
}

static void guard_dir(const char *pattern, int64_t window_us)
{
    glob_t g;
    if (glob(pattern, GLOB_ONLYDIR, NULL, &g) != 0)
        return;
    for (size_t i = 0; i < g.gl_pathc; i++)
        guard_one(g.gl_pathv[i], window_us);
    globfree(&g);
}

static void guard_tick(int64_t now)
{
    int64_t window_us = guard_last ? (now - guard_last) * 1000 : 0;
    guard_last = now;
    for (int i = 0; i < MAX_GUARDED; i++)
        guarded[i].seen = false;
    // System services, and the session's services other than the shell and
    // the compositor (session.slice). App scopes are apps.c's to manage.
    guard_dir("/sys/fs/cgroup/system.slice/*.service", window_us);
    guard_dir("/sys/fs/cgroup/user.slice/user-*.slice/user@*.service/app.slice/*.service", window_us);
    guard_dir("/sys/fs/cgroup/user.slice/user-*.slice/user@*.service/background.slice/*.service", window_us);
    for (int i = 0; i < MAX_GUARDED; i++)
        if (guarded[i].path[0] && !guarded[i].seen)
            guarded[i].path[0] = 0;
}

static void system_uclamp(const char *value)
{
    const char *path = "/sys/fs/cgroup/system.slice/cpu.uclamp.max";
    if (access(path, W_OK) == 0)
        write_file(path, value);
}

void thermal_start(void)
{
    find_policies();
    level = 0;
    chip_pct = 100;
    thermal_at = guard_at = now_ms();
    // The start is system services: they get the big cores until it is over.
    uclamp_at = thermal_at + 20000;
    log_info("thermal: %d clusters (big %d, middle %d)%s, system services at most %d%% of a big core",
             n_policies, big, mid, gpu_max[0] ? ", GPU" : "", cfg.sys_uclamp_max);
}

void thermal_stop(void)
{
    chip_pct = 100;
    apply_level(0);
    system_uclamp("max");
}

int64_t thermal_next(void)
{
    int64_t next = thermal_at < guard_at ? thermal_at : guard_at;
    return uclamp_at && uclamp_at < next ? uclamp_at : next;
}

// The next reading was set for a dark phone, up to 30 s away.
void thermal_screen_on(void)
{
    thermal_at = now_ms();
}

void thermal_run(int64_t now)
{
    if (uclamp_at && now >= uclamp_at) {
        char value[16];
        snprintf(value, sizeof value, "%d.00", cfg.sys_uclamp_max);
        system_uclamp(value);
        uclamp_at = 0;
    }
    if (now >= thermal_at) {
        thermal_tick();
        // Every few seconds while the screen is on (a game heats the phone
        // fast); with it off nothing heats it quickly but charging.
        // A warm chip under the controller is read every second.
        bool warm = cfg.thermal_chip && (chip_pct < 100 || chip_c >= cfg.thermal_chip - 25);
        thermal_at = now + (warm ? 1000 : shell.screen_on ? 5000 : 30000);
    }
    if (now >= guard_at) {
        guard_tick(now);
        guard_at = now + cfg.guard_window_s * 1000;
    }
}
