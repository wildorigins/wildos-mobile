// wildos-perfd: Android-style app lifecycle and resource policy for a Linux
// phone. One small root daemon, no threads, one epoll loop. See
// docs/performance.md for the policy and the shell interface.
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

#define MAX_APPS 128
#define MAX_LIST 32
#define NAME_LEN 256
#define MAX_STEPS 6

struct config {
    int freeze_after_ms;
    int fg_weight;
    int keep_weight;
    int bg_weight;
    int bg_uclamp_max;
    int boost_uclamp_min;
    int boost_ms;
    char boost_freq[MAX_LIST][64];
    int n_boost_freq;
    char launchers[MAX_LIST][64];
    int n_launchers;
    char nice_names[MAX_LIST][64];
    int nice_values[MAX_LIST];
    int n_nice;
    char protect[MAX_LIST][64];
    int n_protect;
    int psi_stall_ms;
    int kill_available_pct;
    int kill_swap_free_pct;
    int kill_full_avg10;
    int kill_interval_ms;
    char pin[MAX_LIST][256];
    int n_pin;
    int pin_budget_mb;
    int pin_min_ram_mb;
    int preload_after_s;
    int preload_budget_mb;
    int preload_min_available_mb;
    int preload_apps;
    char preload_files[MAX_LIST][256];
    int n_preload_files;
    int sys_uclamp_max;
    int guard_pct;
    int launch_boost_ms;
    char realtime[MAX_LIST][64];
    int n_realtime;
    int guard_window_s;
    int thermal_hysteresis;
    int thermal_chip;
    int thermal_chip_min;
    int n_thermal_steps;
    int thermal_case[MAX_STEPS];
    int thermal_soc[MAX_STEPS];
    int thermal_big[MAX_STEPS + 1];
    int thermal_mid[MAX_STEPS + 1];
    int thermal_gpu[MAX_STEPS + 1];
};

enum app_state { APP_NEW, APP_FG, APP_KEEP, APP_BG };

struct app {
    bool used;
    char unit[NAME_LEN];
    char id[NAME_LEN];
    char path[512];
    enum app_state state;
    int64_t bg_since;
    int64_t fg_since;
    int64_t launch_until;
    bool frozen;
    bool sampled;
    int oom_adj;
};

struct shell_state {
    char foreground[NAME_LEN];
    char keep[MAX_LIST][NAME_LEN];
    int n_keep;
    bool screen_on;
};

extern struct config cfg;
extern struct app apps[MAX_APPS];
extern struct shell_state shell;
extern uid_t active_uid;
extern char app_slice[512];
extern bool have_uclamp;

int64_t now_ms(void);
void log_info(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void log_warn(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
int write_file(const char *path, const char *value);
int read_file(const char *path, char *buf, size_t len);

void config_load(void);

// apps.c
void apps_rescan(void);
void apps_clear(void);
int64_t apps_apply(void);
void apps_boost(bool on);
struct app *apps_victim(void);
void apps_kill(struct app *a, const char *why);
void processes_tune(void);

// boost.c
void boost_open_all(int epfd);
void boost_device_added(int epfd, const char *name);
bool boost_handle(int fd);
void boost_cpufreq(bool on);

// memory.c
int psi_open(void);
void psi_handle(void);
void pin_start(void);
void idle_priority(void);
long meminfo(const char *key);

// thermal.c
void thermal_start(void);
void thermal_stop(void);
int64_t thermal_next(void);
void thermal_run(int64_t now);
void thermal_screen_on(void);

// preload.c
void preload_sample(const struct app *a);
void preload_start(void);
