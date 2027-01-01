#include "perfd.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <pwd.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/inotify.h>
#include <sys/signalfd.h>
#include <sys/stat.h>
#include <sys/timerfd.h>
#include <sys/wait.h>
#include <systemd/sd-daemon.h>
#include <systemd/sd-login.h>
#include <time.h>
#include <unistd.h>

struct config cfg;
struct shell_state shell = {.screen_on = true};
uid_t active_uid = (uid_t)-1;
char app_slice[512];
bool have_uclamp;

static char state_dir[256];
static int inotify_fd = -1;
static int wd_state = -1, wd_apps = -1, wd_input = -1;
static int64_t retry_at;
static int64_t preload_at;

enum { EV_SIGNAL = 1, EV_TIMER, EV_INOTIFY, EV_LOGIN, EV_PSI, EV_INPUT_BASE = 1000 };

int64_t now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void vlog(const char *level, const char *fmt, va_list ap)
{
    fputs(level, stderr);
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
}

void log_info(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vlog(SD_INFO, fmt, ap);
    va_end(ap);
}

void log_warn(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vlog(SD_WARNING, fmt, ap);
    va_end(ap);
}

int write_file(const char *path, const char *value)
{
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0)
        return -errno;
    ssize_t n = write(fd, value, strlen(value));
    int err = n < 0 ? -errno : 0;
    close(fd);
    return err;
}

int read_file(const char *path, char *buf, size_t len)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return -errno;
    ssize_t n = read(fd, buf, len - 1);
    close(fd);
    if (n < 0)
        return -errno;
    buf[n] = 0;
    return (int)n;
}

static char *trim(char *s)
{
    while (isspace((unsigned char)*s))
        s++;
    char *e = s + strlen(s);
    while (e > s && isspace((unsigned char)e[-1]))
        *--e = 0;
    return s;
}

static int split_words(char *value, char out[][64], int max)
{
    int n = 0;
    for (char *w = strtok(value, " \t"); w && n < max; w = strtok(NULL, " \t"))
        snprintf(out[n++], 64, "%s", w);
    return n;
}

// "39 41 43 45" into out; the count read.
static int int_list(const char *value, int *out, int max)
{
    int n = 0;
    char copy[256];
    snprintf(copy, sizeof copy, "%s", value);
    for (char *w = strtok(copy, " 	"); w && n < max; w = strtok(NULL, " 	"))
        out[n++] = atoi(w);
    return n;
}

static void config_defaults(void)
{
    memset(&cfg, 0, sizeof cfg);
    cfg.freeze_after_ms = 10000;
    cfg.fg_weight = 1000;
    cfg.keep_weight = 100;
    cfg.bg_weight = 20;
    cfg.bg_uclamp_max = 40;
    cfg.boost_uclamp_min = 50;
    cfg.boost_ms = 250;
    cfg.launch_boost_ms = 1500;
    cfg.n_launchers = 2;
    strcpy(cfg.launchers[0], "wild");
    strcpy(cfg.launchers[1], "flatpak");
    cfg.psi_stall_ms = 100;
    cfg.kill_available_pct = 8;
    cfg.kill_swap_free_pct = 15;
    cfg.kill_full_avg10 = 25;
    cfg.kill_interval_ms = 1000;
    cfg.pin_budget_mb = 64;
    cfg.pin_min_ram_mb = 3000;
    cfg.preload_after_s = 30;
    cfg.preload_budget_mb = 256;
    cfg.preload_min_available_mb = 1024;
    cfg.preload_apps = 6;
    cfg.sys_uclamp_max = 15;
    cfg.guard_pct = 50;
    cfg.guard_window_s = 30;
    cfg.thermal_hysteresis = 2;
    cfg.thermal_chip = 0;
    cfg.thermal_chip_min = 40;
    {
        static const int cases[] = {39, 41, 43, 45}, socs[] = {65, 72, 78, 84};
        static const int bigs[] = {100, 75, 55, 35, 20}, mids[] = {100, 100, 75, 55, 40},
                         gpus[] = {100, 100, 80, 55, 30};
        cfg.n_thermal_steps = 4;
        memcpy(cfg.thermal_case, cases, sizeof cases);
        memcpy(cfg.thermal_soc, socs, sizeof socs);
        memcpy(cfg.thermal_big, bigs, sizeof bigs);
        memcpy(cfg.thermal_mid, mids, sizeof mids);
        memcpy(cfg.thermal_gpu, gpus, sizeof gpus);
    }
}

static void config_file(const char *path)
{
    FILE *f = fopen(path, "re");
    if (!f)
        return;
    char line[1024];
    while (fgets(line, sizeof line, f)) {
        char *s = trim(line);
        if (!*s || *s == '#')
            continue;
        char *eq = strchr(s, '=');
        if (!eq)
            continue;
        *eq = 0;
        char *key = trim(s), *value = trim(eq + 1);
        int v = atoi(value);
        if (!strcmp(key, "freeze_after_ms")) cfg.freeze_after_ms = v;
        else if (!strcmp(key, "fg_weight")) cfg.fg_weight = v;
        else if (!strcmp(key, "keep_weight")) cfg.keep_weight = v;
        else if (!strcmp(key, "bg_weight")) cfg.bg_weight = v;
        else if (!strcmp(key, "bg_uclamp_max")) cfg.bg_uclamp_max = v;
        else if (!strcmp(key, "boost_uclamp_min")) cfg.boost_uclamp_min = v;
        else if (!strcmp(key, "boost_ms")) cfg.boost_ms = v;
        else if (!strcmp(key, "launch_boost_ms")) cfg.launch_boost_ms = v;
        else if (!strcmp(key, "boost_freq")) cfg.n_boost_freq = split_words(value, cfg.boost_freq, MAX_LIST);
        else if (!strcmp(key, "launchers")) cfg.n_launchers = split_words(value, cfg.launchers, MAX_LIST);
        else if (!strcmp(key, "protect")) cfg.n_protect = split_words(value, cfg.protect, MAX_LIST);
        else if (!strcmp(key, "nice")) {
            char words[MAX_LIST][64];
            int n = split_words(value, words, MAX_LIST);
            cfg.n_nice = 0;
            for (int i = 0; i < n; i++) {
                char *colon = strchr(words[i], ':');
                if (!colon)
                    continue;
                *colon = 0;
                snprintf(cfg.nice_names[cfg.n_nice], 64, "%s", words[i]);
                cfg.nice_values[cfg.n_nice++] = atoi(colon + 1);
            }
        }
        else if (!strcmp(key, "psi_stall_ms")) cfg.psi_stall_ms = v;
        else if (!strcmp(key, "kill_available_pct")) cfg.kill_available_pct = v;
        else if (!strcmp(key, "kill_swap_free_pct")) cfg.kill_swap_free_pct = v;
        else if (!strcmp(key, "kill_full_avg10")) cfg.kill_full_avg10 = v;
        else if (!strcmp(key, "kill_interval_ms")) cfg.kill_interval_ms = v;
        else if (!strcmp(key, "pin")) {
            cfg.n_pin = 0;
            for (char *w = strtok(value, " \t"); w && cfg.n_pin < MAX_LIST; w = strtok(NULL, " \t"))
                snprintf(cfg.pin[cfg.n_pin++], 256, "%s", w);
        }
        else if (!strcmp(key, "realtime")) {
            cfg.n_realtime = 0;
            for (char *w = strtok(value, " \t"); w && cfg.n_realtime < MAX_LIST; w = strtok(NULL, " \t"))
                snprintf(cfg.realtime[cfg.n_realtime++], sizeof cfg.realtime[0], "%s", w);
        }
        else if (!strcmp(key, "pin_budget_mb")) cfg.pin_budget_mb = v;
        else if (!strcmp(key, "pin_min_ram_mb")) cfg.pin_min_ram_mb = v;
        else if (!strcmp(key, "preload_after_s")) cfg.preload_after_s = v;
        else if (!strcmp(key, "preload_budget_mb")) cfg.preload_budget_mb = v;
        else if (!strcmp(key, "preload_min_available_mb")) cfg.preload_min_available_mb = v;
        else if (!strcmp(key, "preload_apps")) cfg.preload_apps = v;
        else if (!strcmp(key, "sys_uclamp_max")) cfg.sys_uclamp_max = v;
        else if (!strcmp(key, "guard_pct")) cfg.guard_pct = v;
        else if (!strcmp(key, "guard_window_s")) cfg.guard_window_s = v > 5 ? v : 5;
        else if (!strcmp(key, "thermal_hysteresis")) cfg.thermal_hysteresis = v;
        else if (!strcmp(key, "thermal_chip")) cfg.thermal_chip = v;
        else if (!strcmp(key, "thermal_chip_min")) cfg.thermal_chip_min = v;
        else if (!strcmp(key, "thermal_case")) cfg.n_thermal_steps = int_list(value, cfg.thermal_case, MAX_STEPS);
        else if (!strcmp(key, "thermal_soc")) int_list(value, cfg.thermal_soc, MAX_STEPS);
        else if (!strcmp(key, "thermal_big")) int_list(value, cfg.thermal_big, MAX_STEPS + 1);
        else if (!strcmp(key, "thermal_mid")) int_list(value, cfg.thermal_mid, MAX_STEPS + 1);
        else if (!strcmp(key, "thermal_gpu")) int_list(value, cfg.thermal_gpu, MAX_STEPS + 1);
        else if (!strcmp(key, "preload_files")) {
            cfg.n_preload_files = 0;
            for (char *w = strtok(value, " \t"); w && cfg.n_preload_files < MAX_LIST; w = strtok(NULL, " \t"))
                snprintf(cfg.preload_files[cfg.n_preload_files++], 256, "%s", w);
        }
        else log_warn("%s: unknown key %s", path, key);
    }
    fclose(f);
}

// Package defaults first, then the device's values, then the owner's.
void config_load(void)
{
    config_defaults();
    config_file("/usr/lib/wildos/performance.conf");
    config_file("/usr/lib/wildos/performance.d/device.conf");
    config_file("/etc/wildos/performance.conf");
}

// On a Pixel 6 nothing else votes the memory interface, and at its boot rate
// (2028 MHz) a dark phone drew 75 mA more than at 546 MHz (gs101-power,
// kernel patch 0113). Other devices have no such parameter.
static void memory_rate(bool screen_on)
{
    int err = write_file("/sys/module/gs101_power/parameters/mif_khz",
                         screen_on ? "0" : "546000");
    if (err && err != -ENOENT)
        log_warn("memory rate: %s", strerror(-err));
}

// The shell's half of the interface, one key=value per line:
//   foreground=<app id>     the app on screen, empty for home or lock
//   screen=on|off
//   keep=<app id> ...       apps that must keep running in the background
//                           (playing audio, navigating, in a call)
static void state_read(void)
{
    char path[300], buf[4096];
    snprintf(path, sizeof path, "%s/perf-state", state_dir);
    struct shell_state next = {.screen_on = true};
    if (read_file(path, buf, sizeof buf) >= 0) {
        for (char *line = strtok(buf, "\n"); line; line = strtok(NULL, "\n")) {
            char *eq = strchr(line, '=');
            if (!eq)
                continue;
            *eq = 0;
            char *key = trim(line), *value = trim(eq + 1);
            if (!strcmp(key, "foreground"))
                snprintf(next.foreground, NAME_LEN, "%s", value);
            else if (!strcmp(key, "screen"))
                next.screen_on = strcmp(value, "off") != 0;
            else if (!strcmp(key, "keep")) {
                char *save;
                for (char *w = strtok_r(value, " \t", &save); w && next.n_keep < MAX_LIST;
                     w = strtok_r(NULL, " \t", &save))
                    snprintf(next.keep[next.n_keep++], NAME_LEN, "%s", w);
            }
        }
    }
    if (strcmp(next.foreground, shell.foreground) || next.screen_on != shell.screen_on)
        log_info("foreground %s, screen %s", *next.foreground ? next.foreground : "(shell)",
                 next.screen_on ? "on" : "off");
    if (next.screen_on != shell.screen_on)
        memory_rate(next.screen_on);
    if (next.screen_on && !shell.screen_on)
        thermal_screen_on();
    shell = next;
}

// A group's floor counts only up to its parents', which start at 0, so the
// boost needs them open. Only where the groups below have a floor of their
// own: without the cpu controller they would take this one, all the time.
static void open_floor(const char *dir)
{
    char path[640], buf[256];
    snprintf(path, sizeof path, "%s/cgroup.subtree_control", dir);
    write_file(path, "+cpu");
    bool below = false;
    if (read_file(path, buf, sizeof buf) >= 0)
        for (char *w = strtok(buf, " \n"); w; w = strtok(NULL, " \n"))
            below |= !strcmp(w, "cpu");
    snprintf(path, sizeof path, "%s/cpu.uclamp.min", dir);
    write_file(path, below ? "max" : "0");
}

static void watch_user(void)
{
    if (wd_state >= 0)
        inotify_rm_watch(inotify_fd, wd_state);
    if (wd_apps >= 0)
        inotify_rm_watch(inotify_fd, wd_apps);
    wd_state = wd_apps = -1;
    retry_at = 0;
    if (active_uid == (uid_t)-1)
        return;

    // The runtime directory belongs to the user; the shell's state file
    // lives in a folder of its own there, made for it if missing.
    char runtime[64];
    snprintf(runtime, sizeof runtime, "/run/user/%u", (unsigned)active_uid);
    snprintf(state_dir, sizeof state_dir, "%s/wildos", runtime);
    struct stat st;
    if (stat(runtime, &st) == 0 && stat(state_dir, &st) != 0) {
        struct passwd *pw = getpwuid(active_uid);
        if (mkdir(state_dir, 0700) == 0 && pw && chown(state_dir, pw->pw_uid, pw->pw_gid) != 0)
            log_warn("chown %s: %m", state_dir);
    }
    wd_state = inotify_add_watch(inotify_fd, state_dir, IN_CLOSE_WRITE | IN_MOVED_TO | IN_DELETE);

    snprintf(app_slice, sizeof app_slice,
             "/sys/fs/cgroup/user.slice/user-%u.slice/user@%u.service/app.slice",
             (unsigned)active_uid, (unsigned)active_uid);
    wd_apps = inotify_add_watch(inotify_fd, app_slice, IN_CREATE | IN_DELETE | IN_ONLYDIR);
    if (wd_state < 0 || wd_apps < 0)
        retry_at = now_ms() + 2000;

    // Group uclamp needs CONFIG_UCLAMP_TASK_GROUP; without it the touch
    // boost raises cpufreq floors instead.
    char probe[600];
    snprintf(probe, sizeof probe, "%s/cpu.uclamp.min", app_slice);
    have_uclamp = access(probe, F_OK) == 0;

    if (have_uclamp) {
        char dir[560];
        snprintf(dir, sizeof dir, "%.*s/session.slice",
                 (int)(strrchr(app_slice, '/') - app_slice), app_slice);
        open_floor(dir);
        snprintf(dir, sizeof dir, "%s", app_slice);
        do {
            open_floor(dir);
            *strrchr(dir, '/') = 0;
        } while (strcmp(dir, "/sys/fs/cgroup"));
    }
}

static void login_changed(void)
{
    uid_t uid = (uid_t)-1;
    if (sd_seat_get_active("seat0", NULL, &uid) < 0)
        uid = (uid_t)-1;
    if (uid == active_uid && wd_apps >= 0 && wd_state >= 0)
        return;
    if (uid != active_uid) {
        log_info("active user %d", (int)uid);
        apps_clear();
        preload_at = uid == (uid_t)-1 ? 0 : now_ms() + (int64_t)cfg.preload_after_s * 1000;
    }
    active_uid = uid;
    watch_user();
    state_read();
    apps_rescan();
    processes_tune();
}

static void handle_inotify(int epfd)
{
    char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    bool state = false, scopes = false;
    for (;;) {
        ssize_t n = read(inotify_fd, buf, sizeof buf);
        if (n <= 0)
            break;
        for (char *p = buf; p < buf + n;) {
            struct inotify_event *ev = (struct inotify_event *)p;
            if (ev->wd == wd_state && ev->len && !strcmp(ev->name, "perf-state"))
                state = true;
            else if (ev->wd == wd_apps)
                scopes = true;
            else if (ev->wd == wd_input && ev->len && (ev->mask & IN_CREATE))
                boost_device_added(epfd, ev->name);
            if (ev->mask & IN_IGNORED) {
                if (ev->wd == wd_state)
                    wd_state = -1;
                if (ev->wd == wd_apps)
                    wd_apps = -1;
                retry_at = now_ms() + 2000;
            }
            p += sizeof *ev + ev->len;
        }
    }
    if (state) {
        state_read();
        // The shell writes its state when it starts, so this is also when
        // a restarted shell or compositor gets its priority back.
        processes_tune();
    }
    if (scopes)
        apps_rescan();
}

static void arm(int tfd, int64_t at)
{
    struct itimerspec its = {0};
    if (at > 0) {
        its.it_value.tv_sec = at / 1000;
        its.it_value.tv_nsec = (at % 1000) * 1000000;
    }
    timerfd_settime(tfd, TFD_TIMER_ABSTIME, &its, NULL);
}

static void add(int epfd, int fd, uint32_t events, uint64_t tag)
{
    struct epoll_event ev = {.events = events, .data.u64 = tag};
    epoll_ctl(epfd, EPOLL_CTL_ADD, fd, &ev);
}

int main(void)
{
    config_load();

    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGTERM);
    sigaddset(&mask, SIGINT);
    sigaddset(&mask, SIGHUP);
    sigaddset(&mask, SIGCHLD);
    sigprocmask(SIG_BLOCK, &mask, NULL);

    int epfd = epoll_create1(EPOLL_CLOEXEC);
    int sfd = signalfd(-1, &mask, SFD_CLOEXEC | SFD_NONBLOCK);
    int tfd = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
    inotify_fd = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
    sd_login_monitor *monitor = NULL;
    if (sd_login_monitor_new("seat", &monitor) < 0) {
        log_warn("cannot follow logins");
        return 1;
    }
    add(epfd, sfd, EPOLLIN, EV_SIGNAL);
    add(epfd, tfd, EPOLLIN, EV_TIMER);
    add(epfd, inotify_fd, EPOLLIN, EV_INOTIFY);
    add(epfd, sd_login_monitor_get_fd(monitor), (uint32_t)sd_login_monitor_get_events(monitor), EV_LOGIN);

    int psi = psi_open();
    if (psi >= 0)
        add(epfd, psi, EPOLLPRI, EV_PSI);

    wd_input = inotify_add_watch(inotify_fd, "/dev/input", IN_CREATE);
    boost_open_all(epfd);
    login_changed();
    thermal_start();
    sd_notify(0, "READY=1");

    bool boosted = false;
    int64_t last_input = 0;
    for (;;) {
        int64_t next = apps_apply();
        int64_t now = now_ms();
        if (boosted) {
            int64_t end = last_input + cfg.boost_ms;
            if (end <= now) {
                apps_boost(false);
                boost_cpufreq(false);
                boosted = false;
            } else if (!next || end < next) {
                next = end;
            }
        }
        if (retry_at && (!next || retry_at < next))
            next = retry_at;
        if (preload_at && (!next || preload_at < next))
            next = preload_at;
        int64_t th = thermal_next();
        if (!next || th < next)
            next = th;
        arm(tfd, next);

        struct epoll_event evs[16];
        int n = epoll_wait(epfd, evs, 16, -1);
        if (n < 0 && errno != EINTR)
            break;
        for (int i = 0; i < n; i++) {
            uint64_t tag = evs[i].data.u64;
            if (tag == EV_SIGNAL) {
                struct signalfd_siginfo si;
                while (read(sfd, &si, sizeof si) == sizeof si) {
                    if (si.ssi_signo == SIGHUP) {
                        config_load();
                        thermal_stop();
                        thermal_start();
                        log_info("configuration reloaded");
                    } else if (si.ssi_signo == SIGCHLD) {
                        while (waitpid(-1, NULL, WNOHANG) > 0)
                            ;
                    } else {
                        apps_clear();
                        thermal_stop();
                        if (boosted)
                            boost_cpufreq(false);
                        sd_notify(0, "STOPPING=1");
                        return 0;
                    }
                }
            } else if (tag == EV_TIMER) {
                uint64_t ticks;
                if (read(tfd, &ticks, sizeof ticks) < 0) {
                    // Nothing to drain; the deadlines are recomputed below.
                }
                now = now_ms();
                if (retry_at && retry_at <= now) {
                    retry_at = 0;
                    watch_user();
                    state_read();
                    apps_rescan();
                    processes_tune();
                }
                thermal_run(now);
                if (preload_at && preload_at <= now) {
                    preload_at = 0;
                    pin_start();
                    preload_start();
                }
            } else if (tag == EV_INOTIFY) {
                handle_inotify(epfd);
            } else if (tag == EV_LOGIN) {
                sd_login_monitor_flush(monitor);
                login_changed();
            } else if (tag == EV_PSI) {
                psi_handle();
            } else if (tag >= EV_INPUT_BASE) {
                if (boost_handle((int)(tag - EV_INPUT_BASE))) {
                    last_input = now_ms();
                    if (!boosted) {
                        apps_boost(true);
                        boost_cpufreq(true);
                        boosted = true;
                    }
                }
            }
        }
    }
    return 0;
}
