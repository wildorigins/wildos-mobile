// App cgroups: which app is where in its lifecycle, and what that means for
// its CPU share, its place in the kill order and whether it runs at all.
//
// An app is a scope or service under the user's app.slice whose name
// follows the XDG convention app-<launcher>-<app id>-<random>.scope (or
// app-<launcher>-<app id>@<random>.service). Only launchers named in the
// configuration count, so gnome-session's autostart scopes (the on-screen
// keyboard among them) are never touched.
#include "perfd.h"

#include <dirent.h>
#include <errno.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

struct app apps[MAX_APPS];

#define MAX_BOOST 8
static char boost_paths[MAX_BOOST][512];
static int n_boost_paths;
static bool boost_on;

static void unescape(const char *in, char *out, size_t len)
{
    size_t o = 0;
    for (const char *p = in; *p && o + 1 < len; p++) {
        unsigned v;
        if (p[0] == '\\' && p[1] == 'x' && sscanf(p + 2, "%2x", &v) == 1) {
            out[o++] = (char)v;
            p += 3;
        } else {
            out[o++] = *p;
        }
    }
    out[o] = 0;
}

static bool parse_unit(const char *unit, char *id, size_t len)
{
    if (strncmp(unit, "app-", 4))
        return false;
    const char *launcher = unit + 4;
    const char *dash = strchr(launcher, '-');
    if (!dash)
        return false;
    bool known = false;
    for (int i = 0; i < cfg.n_launchers; i++)
        if ((size_t)(dash - launcher) == strlen(cfg.launchers[i])
            && !strncmp(launcher, cfg.launchers[i], dash - launcher))
            known = true;
    if (!known)
        return false;

    char rest[NAME_LEN];
    snprintf(rest, sizeof rest, "%s", dash + 1);
    char *suffix = strrchr(rest, '.');
    if (!suffix || (strcmp(suffix, ".scope") && strcmp(suffix, ".service")))
        return false;
    bool scope = !strcmp(suffix, ".scope");
    *suffix = 0;
    char *at = strchr(rest, '@');
    if (at) {
        *at = 0;
    } else if (scope) {
        char *last = strrchr(rest, '-');
        if (!last)
            return false;
        *last = 0;
    }
    unescape(rest, id, len);
    return *id != 0;
}

static int cg_write(const struct app *a, const char *file, const char *value)
{
    char path[640];
    snprintf(path, sizeof path, "%s/%s", a->path, file);
    return write_file(path, value);
}

static void set_oom_adj(struct app *a, int adj)
{
    if (a->oom_adj == adj)
        return;
    a->oom_adj = adj;
    char path[640], value[16];
    snprintf(path, sizeof path, "%s/cgroup.procs", a->path);
    snprintf(value, sizeof value, "%d", adj);
    FILE *f = fopen(path, "re");
    if (!f)
        return;
    int pid;
    while (fscanf(f, "%d", &pid) == 1) {
        char p[64];
        snprintf(p, sizeof p, "/proc/%d/oom_score_adj", pid);
        write_file(p, value);
    }
    fclose(f);
}

static void set_freeze(struct app *a, bool on)
{
    if (a->frozen == on)
        return;
    if (cg_write(a, "cgroup.freeze", on ? "1" : "0") == 0) {
        a->frozen = on;
        log_info("%s %s", on ? "froze" : "thawed", a->id);
    }
}

static void set_cpu(struct app *a, int weight, int uclamp_max)
{
    char v[16];
    snprintf(v, sizeof v, "%d", weight);
    cg_write(a, "cpu.weight", v);
    if (have_uclamp) {
        if (uclamp_max >= 100)
            snprintf(v, sizeof v, "max");
        else
            snprintf(v, sizeof v, "%d", uclamp_max);
        cg_write(a, "cpu.uclamp.max", v);
    }
}

// The floor of the app on screen: all of a big core while it opens, since
// that is one thread's work and the clock would otherwise climb during it.
static void set_floor(struct app *a)
{
    char v[16];
    snprintf(v, sizeof v, "%d", a->launch_until ? 100 : boost_on ? cfg.boost_uclamp_min : 0);
    if (have_uclamp)
        cg_write(a, "cpu.uclamp.min", v);
}

void apps_clear(void)
{
    for (int i = 0; i < MAX_APPS; i++) {
        if (!apps[i].used)
            continue;
        set_freeze(&apps[i], false);
        apps[i].used = false;
    }
    n_boost_paths = 0;
}

// systemd only enables the cpu controller below app.slice when a unit asks
// for it; the package's app-.scope drop-in does, and this covers a user
// manager that started before the package was installed.
static void ensure_cpu_controller(void)
{
    char path[600], buf[256];
    snprintf(path, sizeof path, "%s/cgroup.subtree_control", app_slice);
    if (read_file(path, buf, sizeof buf) >= 0 && !strstr(buf, "cpu"))
        write_file(path, "+cpu");
}

void apps_rescan(void)
{
    for (int i = 0; i < MAX_APPS; i++)
        if (apps[i].used && access(apps[i].path, F_OK) != 0)
            apps[i].used = false;
    if (active_uid == (uid_t)-1)
        return;
    DIR *d = opendir(app_slice);
    if (!d)
        return;
    bool added = false;
    struct dirent *e;
    while ((e = readdir(d))) {
        if (e->d_type != DT_DIR)
            continue;
        char id[NAME_LEN];
        if (!parse_unit(e->d_name, id, sizeof id))
            continue;
        bool known = false;
        for (int i = 0; i < MAX_APPS; i++)
            if (apps[i].used && !strcmp(apps[i].unit, e->d_name))
                known = true;
        if (known)
            continue;
        for (int i = 0; i < MAX_APPS; i++) {
            if (apps[i].used)
                continue;
            struct app *a = &apps[i];
            memset(a, 0, sizeof *a);
            a->used = true;
            snprintf(a->unit, sizeof a->unit, "%s", e->d_name);
            snprintf(a->id, sizeof a->id, "%s", id);
            snprintf(a->path, sizeof a->path, "%s/%s", app_slice, e->d_name);
            a->state = APP_NEW;
            a->oom_adj = -10000;
            added = true;
            break;
        }
    }
    closedir(d);
    if (added)
        ensure_cpu_controller();
}

static bool kept(const char *id)
{
    for (int i = 0; i < shell.n_keep; i++)
        if (!strcmp(shell.keep[i], id))
            return true;
    return false;
}

static int by_recent(const void *x, const void *y)
{
    const struct app *a = *(struct app *const *)x, *b = *(struct app *const *)y;
    return a->bg_since < b->bg_since ? 1 : a->bg_since > b->bg_since ? -1 : 0;
}

// Brings every app to the state the shell's last word implies and returns
// the next time something is due (a freeze, a sample), or 0.
int64_t apps_apply(void)
{
    int64_t now = now_ms(), next = 0;
    struct app *bg[MAX_APPS];
    int n_bg = 0;
    for (int i = 0; i < MAX_APPS; i++) {
        struct app *a = &apps[i];
        if (!a->used)
            continue;
        enum app_state want = shell.screen_on && !strcmp(a->id, shell.foreground) ? APP_FG
                              : kept(a->id)                                     ? APP_KEEP
                                                                                : APP_BG;
        if (want != a->state) {
            if (want == APP_FG) {
                set_freeze(a, false);
                set_cpu(a, cfg.fg_weight, 100);
                a->fg_since = now;
                if (a->state == APP_NEW)
                    a->launch_until = now + cfg.launch_boost_ms;
            } else if (want == APP_KEEP) {
                set_freeze(a, false);
                set_cpu(a, cfg.keep_weight, 100);
            } else {
                set_cpu(a, cfg.bg_weight, cfg.bg_uclamp_max);
                a->bg_since = now;
            }
            a->state = want;
            if (want == APP_FG) {
                set_floor(a);
            } else {
                a->launch_until = 0;
                if (have_uclamp)
                    cg_write(a, "cpu.uclamp.min", "0");
            }
        }
        if (a->state == APP_FG) {
            if (a->launch_until && a->launch_until <= now) {
                a->launch_until = 0;
                set_floor(a);
            } else if (a->launch_until && (!next || a->launch_until < next)) {
                next = a->launch_until;
            }
            set_oom_adj(a, 0);
            if (!a->sampled) {
                int64_t due = a->fg_since + 3000;
                if (due <= now) {
                    a->sampled = true;
                    preload_sample(a);
                } else if (!next || due < next) {
                    next = due;
                }
            }
        } else if (a->state == APP_KEEP) {
            // Android's "perceptible" band: killed only after every cached app.
            set_oom_adj(a, 200);
        } else {
            bg[n_bg++] = a;
            int64_t due = a->bg_since + cfg.freeze_after_ms;
            if (!a->frozen) {
                if (due <= now)
                    set_freeze(a, true);
                else if (!next || due < next)
                    next = due;
            }
        }
    }
    // The app used last is the one most likely to come back: it keeps
    // Android's "previous app" score, older ones fall into the cached band.
    qsort(bg, n_bg, sizeof bg[0], by_recent);
    for (int i = 0; i < n_bg; i++)
        set_oom_adj(bg[i], i == 0 ? 700 : 900 + (i < 99 ? i : 99));
    return next;
}

struct app *apps_victim(void)
{
    struct app *pick = NULL;
    for (int i = 0; i < MAX_APPS; i++) {
        struct app *a = &apps[i];
        if (a->used && a->state == APP_BG && (!pick || a->bg_since < pick->bg_since))
            pick = a;
    }
    return pick;
}

void apps_kill(struct app *a, const char *why)
{
    log_info("closed %s to free memory (%s, in the background %llds)", a->id, why,
             (long long)((now_ms() - a->bg_since) / 1000));
    cg_write(a, "cgroup.kill", "1");
    a->used = false;
}

static void boost_write(const char *dir, const char *value)
{
    char path[600];
    snprintf(path, sizeof path, "%s/cpu.uclamp.min", dir);
    write_file(path, value);
}

void apps_boost(bool on)
{
    boost_on = on;
    if (!have_uclamp)
        return;
    char v[16];
    snprintf(v, sizeof v, "%d", on ? cfg.boost_uclamp_min : 0);
    for (int i = 0; i < n_boost_paths; i++)
        boost_write(boost_paths[i], v);
    for (int i = 0; i < MAX_APPS; i++)
        if (apps[i].used && apps[i].state == APP_FG)
            set_floor(&apps[i]);
}

static bool listed(const char *comm, char list[][64], int n, int *index)
{
    for (int i = 0; i < n; i++) {
        if (!strcmp(comm, list[i])) {
            if (index)
                *index = i;
            return true;
        }
    }
    return false;
}

static void remember_cgroup(int pid)
{
    char path[64], buf[512];
    snprintf(path, sizeof path, "/proc/%d/cgroup", pid);
    if (read_file(path, buf, sizeof buf) < 0 || strncmp(buf, "0::", 3))
        return;
    buf[strcspn(buf, "\n")] = 0;
    char dir[512];
    snprintf(dir, sizeof dir, "/sys/fs/cgroup%s", buf + 3);
    for (int i = 0; i < n_boost_paths; i++)
        if (!strcmp(boost_paths[i], dir))
            return;
    if (n_boost_paths < MAX_BOOST)
        snprintf(boost_paths[n_boost_paths++], sizeof boost_paths[0], "%s", dir);
}

// The lowest real-time priority, for the main thread alone and not for what
// it starts. The kernel would also run a real-time task at full clock speed
// whenever it wakes; a floor of 0 leaves that to the touch boost.
static int set_realtime(int pid)
{
    struct {
        uint32_t size, policy;
        uint64_t flags;
        int32_t nice;
        uint32_t priority;
        uint64_t runtime, deadline, period;
        uint32_t util_min, util_max;
    } attr = {.size = sizeof attr, .policy = SCHED_RR, .priority = 1};
    attr.flags = 0x01 /* RESET_ON_FORK */ | (have_uclamp ? 0x20 /* UTIL_CLAMP_MIN */ : 0);
    return (int)syscall(SYS_sched_setattr, pid, &attr, 0);
}

// The compositor and the shell draw every frame the user sees: they run at
// a better nice level than apps (Android gives its UI threads -10) and are
// the last thing the kernel's OOM killer would pick.
void processes_tune(void)
{
    if (active_uid == (uid_t)-1)
        return;
    n_boost_paths = 0;
    DIR *d = opendir("/proc");
    if (!d)
        return;
    struct dirent *e;
    while ((e = readdir(d))) {
        int pid = atoi(e->d_name);
        if (pid <= 0)
            continue;
        char path[64], comm[64];
        struct stat st;
        snprintf(path, sizeof path, "/proc/%d", pid);
        if (stat(path, &st) != 0 || st.st_uid != active_uid)
            continue;
        snprintf(path, sizeof path, "/proc/%d/comm", pid);
        if (read_file(path, comm, sizeof comm) < 0)
            continue;
        comm[strcspn(comm, "\n")] = 0;
        int index;
        bool tuned = false;
        if (listed(comm, cfg.nice_names, cfg.n_nice, &index)) {
            char task_dir[64];
            snprintf(task_dir, sizeof task_dir, "/proc/%d/task", pid);
            DIR *t = opendir(task_dir);
            struct dirent *te;
            while (t && (te = readdir(t)))
                if (atoi(te->d_name) > 0)
                    setpriority(PRIO_PROCESS, (id_t)atoi(te->d_name), cfg.nice_values[index]);
            if (t)
                closedir(t);
            tuned = true;
        }
        if (listed(comm, cfg.realtime, cfg.n_realtime, NULL) && set_realtime(pid) != 0)
            log_warn("real-time priority for %s: %m", comm);
        if (listed(comm, cfg.protect, cfg.n_protect, NULL)) {
            snprintf(path, sizeof path, "/proc/%d/oom_score_adj", pid);
            write_file(path, "-800");
            tuned = true;
        }
        if (tuned)
            remember_cgroup(pid);
    }
    closedir(d);
}
