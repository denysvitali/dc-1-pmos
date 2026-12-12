// SPDX-License-Identifier: MIT
/*
 * dc1-launch-boost: start desktop applications on the fast cores.
 *
 * A freshly exec'd program has no load history, so schedutil and energy-aware
 * placement run its start-up (dynamic linking, QML compilation, the first
 * frame) on an A55 at a low clock until PELT catches up. This daemon listens
 * to the kernel's process-event connector for exec events and, when a user
 * session (uid >= 1000) execs the binary named by the Exec= line of a visible
 * application in /usr/share/applications or /usr/local/share/applications,
 * raises that task's uclamp.min to 1024 for BOOST_MS. Threads and children
 * the app creates in the window inherit the boost; at expiry every task of
 * that user started since the launch that still carries exactly 1024 is put
 * back to the app's previous floor. An inherited clamp never decays on its
 * own, so the expiry is what keeps the boost bounded in time.
 *
 * This covers launches that plasma-mobile's ShellUtil::launchApp boost does
 * not see: KRunner/Milou search results and notification "open with" (KIO
 * forks from plasmashell), xdg-open/KIO::OpenUrlJob/kioclient/gtk-launch from
 * other programs, plasma-open-settings, and terminals. A task that already
 * carries the full boost (inherited from the shell's launcher) is left to its
 * owner.
 *
 * Exec events are all this subscribes to; nothing polls while idle. Not
 * boosted: NoDisplay/Hidden entries (daemons such as plasmashell, kiod6 or
 * the portals), shells and interpreters (an Exec=sh -c ... entry would
 * otherwise match every shell), script launchers (their interpreter is what
 * execs), and repeats: one boost per binary per COOLDOWN_S, at most
 * RATE_MAX boosts per RATE_WINDOW_S.
 *
 * Fails safe: without the process connector, without uclamp, or without the
 * privileges (CAP_NET_ADMIN to listen, CAP_SYS_NICE and CAP_SYS_PTRACE to
 * inspect and clamp other users' tasks) it logs one line and exits 0. On
 * SIGTERM/SIGINT pending boosts are cleared before exiting. -v logs each
 * boost and its expiry to stderr; -l prints the device:inode of every
 * matched binary and exits.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/cn_proc.h>
#include <linux/connector.h>
#include <linux/netlink.h>
#include <linux/sched.h>
#include <linux/sched/types.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#define BOOST 1024U
#define BOOST_MS 2000
#define COOLDOWN_S 5
#define RATE_MAX 12
#define RATE_WINDOW_S 60
#define MAX_APPS 512
#define MAX_ACTIVE 8
#define MIN_UID 1000U

static const char *const app_dirs[] = {
	"/usr/share/applications",
	"/usr/local/share/applications",
};
#define N_DIRS (sizeof(app_dirs) / sizeof(app_dirs[0]))

/* Exec= programs that run other things: matching them would boost unrelated
 * work. */
static const char *const launchers[] = {
	"sh", "ash", "bash", "dash", "zsh", "busybox", "env", "python", "python3",
	"perl", "ruby", "lua", "node", "java", "flatpak", "bwrap", "xdg-open",
	"kde-open", "kioclient", "gio", "gtk-launch", "sudo", "doas", "su",
	"pkexec", "dbus-send", "gdbus", "qdbus", "qdbus6", "kstart", "kcmshell6",
	"plasma-open-settings", "plasmawindowed", NULL,
};

struct app {
	dev_t dev;
	ino_t ino;
	time_t last; /* monotonic seconds of the last boost; 0 = never */
};

struct boost {
	pid_t pid;      /* nonzero while active */
	pid_t launched;
	uid_t uid;
	unsigned int prior;
	unsigned long long leader_start; /* exec preserves the original fork time */
	unsigned long long since; /* boot clock ticks, one tick early */
	double until;             /* monotonic seconds */
};

static struct app apps[MAX_APPS];
static size_t n_apps;
static struct timespec dir_mtime[N_DIRS];
static double last_scan_check = -1;
static struct boost active[MAX_ACTIVE];
static double rate[RATE_MAX];
static volatile sig_atomic_t stop;
static long clk_tck;
static int verbose;

static double now_mono(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static unsigned long long boot_ticks(void)
{
	struct timespec t;
	clock_gettime(CLOCK_BOOTTIME, &t);
	return (unsigned long long)t.tv_sec * (unsigned long long)clk_tck +
		(unsigned long long)t.tv_nsec * (unsigned long long)clk_tck / 1000000000ULL;
}

static int set_util_min(pid_t tid, unsigned int value)
{
	struct sched_attr attr;

	memset(&attr, 0, sizeof(attr));
	attr.size = sizeof(attr);
	attr.sched_flags = SCHED_FLAG_KEEP_ALL | SCHED_FLAG_UTIL_CLAMP_MIN;
	attr.sched_util_min = value;
	return (int)syscall(SYS_sched_setattr, tid, &attr, 0);
}

/*
 * The requested uclamp.min of a fair-class task. The kernel reports 1024 for
 * a real-time or deadline task that never set its own clamp
 * (sched_util_clamp_min_rt_default), so those count as errors: never boost
 * them, and never "restore" them to a fair task's floor.
 */
static int get_util_min(pid_t tid, unsigned int *value)
{
	struct sched_attr attr;

	memset(&attr, 0, sizeof(attr));
	if (syscall(SYS_sched_getattr, tid, &attr, sizeof(attr), 0) != 0)
		return -1;
	if (attr.sched_policy != SCHED_NORMAL && attr.sched_policy != SCHED_BATCH &&
	    attr.sched_policy != SCHED_IDLE)
		return -1;
	*value = attr.sched_util_min;
	return 0;
}

/* Field 22 of a /proc stat file: start time in clock ticks since boot. */
static unsigned long long start_ticks(const char *path)
{
	char buf[512];
	const char *field;
	ssize_t len;
	int fd, i;

	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return 0;
	len = read(fd, buf, sizeof(buf) - 1);
	close(fd);
	if (len <= 0)
		return 0;
	buf[len] = '\0';
	field = strrchr(buf, ')');
	for (i = 2; field && i < 22; i++)
		field = strchr(field + 1, ' ');
	return field ? strtoull(field + 1, NULL, 10) : 0;
}

static int is_launcher(const char *path)
{
	const char *base = strrchr(path, '/');
	size_t i;

	base = base ? base + 1 : path;
	for (i = 0; launchers[i]; i++)
		if (!strcmp(base, launchers[i]))
			return 1;
	/* python3.12, lua5.4, ... */
	return !strncmp(base, "python", 6) || !strncmp(base, "lua", 3);
}

/* First word of an Exec= value, unquoted; skips an "env VAR=value" prefix. */
static int exec_program(const char *exec, char *out, size_t size)
{
	char word[PATH_MAX];
	const char *p = exec;
	int is_env;

	for (;;) {
		size_t n = 0;
		char quote = 0;

		while (*p == ' ' || *p == '\t')
			p++;
		if (!*p)
			return -1;
		if (*p == '"' || *p == '\'')
			quote = *p++;
		while (*p && (quote ? *p != quote : (*p != ' ' && *p != '\t'))) {
			if (n + 1 >= sizeof(word))
				return -1;
			word[n++] = *p++;
		}
		if (quote && *p)
			p++;
		word[n] = '\0';
		is_env = !strcmp(word, "env") || !strcmp(word, "/usr/bin/env");
		if (is_env) {
			/* Skip the assignments that follow. */
			for (;;) {
				const char *q;

				while (*p == ' ' || *p == '\t')
					p++;
				q = p;
				while (*q && *q != ' ' && *q != '\t' && *q != '=')
					q++;
				if (*q != '=')
					break;
				while (*p && *p != ' ' && *p != '\t')
					p++;
			}
			continue;
		}
		break;
	}
	if (word[0] == '/') {
		if (strlen(word) >= size)
			return -1;
		strcpy(out, word);
		return 0;
	} else {
		static const char *const path[] = {
			"/usr/local/sbin", "/usr/local/bin", "/usr/sbin", "/usr/bin",
			"/sbin", "/bin", NULL,
		};
		size_t i;

		if (strchr(word, '/'))
			return -1;
		for (i = 0; path[i]; i++) {
			if ((size_t)snprintf(out, size, "%s/%s", path[i], word) >= size)
				return -1;
			if (access(out, X_OK) == 0)
				return 0;
		}
	}
	return -1;
}

static void add_app(const char *exec)
{
	char program[PATH_MAX], resolved[PATH_MAX];
	struct stat st;
	char magic[4];
	size_t i;
	int fd;

	if (n_apps >= MAX_APPS || exec_program(exec, program, sizeof(program)))
		return;
	if (is_launcher(program) || !realpath(program, resolved) || is_launcher(resolved))
		return;
	if (stat(resolved, &st) || !S_ISREG(st.st_mode))
		return;
	/* Only ELF binaries: a script's exec image is its interpreter. */
	fd = open(resolved, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return;
	i = (size_t)read(fd, magic, sizeof(magic));
	close(fd);
	if (i != sizeof(magic) || memcmp(magic, "\177ELF", 4))
		return;
	for (i = 0; i < n_apps; i++)
		if (apps[i].dev == st.st_dev && apps[i].ino == st.st_ino)
			return;
	apps[n_apps].dev = st.st_dev;
	apps[n_apps].ino = st.st_ino;
	apps[n_apps].last = 0;
	n_apps++;
}

static void load_desktop_file(int dirfd, const char *name)
{
	char line[4096], exec[4096] = "";
	int in_entry = 0, application = 0, hidden = 0;
	FILE *f;
	int fd;

	fd = openat(dirfd, name, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return;
	f = fdopen(fd, "r");
	if (!f) {
		close(fd);
		return;
	}
	while (fgets(line, sizeof(line), f)) {
		line[strcspn(line, "\r\n")] = '\0';
		if (line[0] == '[') {
			in_entry = !strcmp(line, "[Desktop Entry]");
			continue;
		}
		if (!in_entry)
			continue;
		if (!strcmp(line, "Type=Application"))
			application = 1;
		else if (!strcmp(line, "NoDisplay=true") || !strcmp(line, "Hidden=true"))
			hidden = 1;
		else if (!strncmp(line, "Exec=", 5) && !exec[0])
			snprintf(exec, sizeof(exec), "%s", line + 5);
	}
	fclose(f);
	if (application && !hidden && exec[0])
		add_app(exec);
}

/* Reload the application list when a directory changed; at most every 2 s. */
static void refresh_apps(double now)
{
	struct timespec mtime[N_DIRS];
	struct app old[MAX_APPS];
	size_t i, j, n_old;
	int changed = 0;

	if (last_scan_check >= 0 && now - last_scan_check < 2)
		return;
	last_scan_check = now;
	for (i = 0; i < N_DIRS; i++) {
		struct stat st;

		memset(&mtime[i], 0, sizeof(mtime[i]));
		if (!stat(app_dirs[i], &st))
			mtime[i] = st.st_mtim;
		if (mtime[i].tv_sec != dir_mtime[i].tv_sec ||
		    mtime[i].tv_nsec != dir_mtime[i].tv_nsec)
			changed = 1;
	}
	if (!changed && n_apps)
		return;
	memcpy(old, apps, sizeof(old));
	n_old = n_apps;
	n_apps = 0;
	for (i = 0; i < N_DIRS; i++) {
		struct dirent *e;
		DIR *dir;

		dir_mtime[i] = mtime[i];
		dir = opendir(app_dirs[i]);
		if (!dir)
			continue;
		while ((e = readdir(dir))) {
			size_t len = strlen(e->d_name);

			if (len > 8 && !strcmp(e->d_name + len - 8, ".desktop"))
				load_desktop_file(dirfd(dir), e->d_name);
		}
		closedir(dir);
	}
	/* Keep cool-downs across reloads. */
	for (i = 0; i < n_apps; i++)
		for (j = 0; j < n_old; j++)
			if (apps[i].dev == old[j].dev && apps[i].ino == old[j].ino)
				apps[i].last = old[j].last;
}

/* An exec can arrive many ticks after fork, especially after refreshing
 * desktop entries. Include that exact original process without widening
 * the window for unrelated tasks. A recycled PID is a different process. */
static int boost_candidate(const struct boost *b, long id, unsigned long long start,
			   unsigned long long limit)
{
	if (!start)
		return 0;
	if (id == b->launched)
		return start == b->leader_start;
	return start >= b->since && start < limit;
}

static void end_boost(struct boost *b)
{
	unsigned long long limit = ~0ULL;
	char path[64];
	struct dirent *pe;
	DIR *proc;
	size_t i;
	int reset = 0;

	b->pid = 0;
	/* Tasks started since a later, still running boost are left to it. */
	for (i = 0; i < MAX_ACTIVE; i++)
		if (active[i].pid && active[i].uid == b->uid && active[i].since < limit)
			limit = active[i].since;
	proc = opendir("/proc");
	if (!proc)
		return;
	while ((pe = readdir(proc))) {
		long pid = strtol(pe->d_name, NULL, 10);
		struct dirent *te;
		struct stat st;
		DIR *tasks;

		if (pid <= 0)
			continue;
		snprintf(path, sizeof(path), "/proc/%ld", pid);
		if (stat(path, &st) || st.st_uid != b->uid)
			continue;
		snprintf(path, sizeof(path), "/proc/%ld/stat", pid);
		if (!boost_candidate(b, pid, start_ticks(path), ~0ULL))
			continue;
		snprintf(path, sizeof(path), "/proc/%ld/task", pid);
		tasks = opendir(path);
		if (!tasks)
			continue;
		while ((te = readdir(tasks))) {
			long tid = strtol(te->d_name, NULL, 10);
			unsigned long long start;
			unsigned int value;

			if (tid <= 0 || get_util_min((pid_t)tid, &value) || value != BOOST)
				continue;
			snprintf(path, sizeof(path), "/proc/%ld/task/%ld/stat", pid, tid);
			start = start_ticks(path);
			if (boost_candidate(b, tid, start, limit) &&
			    !set_util_min((pid_t)tid, b->prior))
				reset++;
		}
		closedir(tasks);
	}
	closedir(proc);
	if (verbose)
		fprintf(stderr, "dc1-launch-boost: ended boost of %d, %d tasks back to %u\n",
			(int)b->launched, reset, b->prior);
}

static int rate_allows(double now)
{
	size_t i, oldest = 0;

	for (i = 1; i < RATE_MAX; i++)
		if (rate[i] < rate[oldest])
			oldest = i;
	if (rate[oldest] > 0 && now - rate[oldest] < RATE_WINDOW_S)
		return 0;
	rate[oldest] = now;
	return 1;
}

static void on_exec(pid_t pid)
{
	char path[64];
	struct stat proc_st, exe_st;
	struct boost *slot = NULL;
	unsigned int prior;
	double now = now_mono();
	size_t i;

	snprintf(path, sizeof(path), "/proc/%d", pid);
	if (stat(path, &proc_st) || proc_st.st_uid < MIN_UID || proc_st.st_uid == 65534)
		return;
	snprintf(path, sizeof(path), "/proc/%d/exe", pid);
	if (stat(path, &exe_st))
		return;
	refresh_apps(now);
	for (i = 0; i < n_apps; i++)
		if (apps[i].dev == exe_st.st_dev && apps[i].ino == exe_st.st_ino)
			break;
	if (i == n_apps)
		return;
	if (apps[i].last && now - (double)apps[i].last < COOLDOWN_S)
		return;
	for (size_t k = 0; k < MAX_ACTIVE; k++)
		if (!active[k].pid) {
			slot = &active[k];
			break;
		}
	/* Already boosted (the shell's own launch boost), or not ours to touch. */
	if (!slot || get_util_min(pid, &prior) || prior >= BOOST)
		return;
	snprintf(path, sizeof(path), "/proc/%d/stat", pid);
	slot->leader_start = start_ticks(path);
	if (!slot->leader_start || !rate_allows(now))
		return;
	slot->since = boot_ticks() - 1; /* start times are truncated to ticks */
	if (set_util_min(pid, BOOST))
		return;
	apps[i].last = (time_t)now;
	slot->pid = pid;
	slot->launched = pid;
	if (verbose)
		fprintf(stderr, "dc1-launch-boost: boosted %d (prior %u)\n", pid, prior);
	slot->uid = proc_st.st_uid;
	slot->prior = prior;
	slot->until = now + BOOST_MS / 1000.0;
}

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static int listen_exec(int sock)
{
	struct __attribute__((aligned(NLMSG_ALIGNTO))) {
		struct nlmsghdr hdr;
		struct __attribute__((packed)) {
			struct cn_msg msg;
			struct proc_input input;
		} body;
	} req;

	memset(&req, 0, sizeof(req));
	req.hdr.nlmsg_len = sizeof(req);
	req.hdr.nlmsg_type = NLMSG_DONE;
	req.hdr.nlmsg_pid = (uint32_t)getpid();
	req.body.msg.id.idx = CN_IDX_PROC;
	req.body.msg.id.val = CN_VAL_PROC;
	req.body.msg.len = sizeof(req.body.input);
	req.body.input.mcast_op = PROC_CN_MCAST_LISTEN;
	/* Kernels before 6.6 ignore the filter and send every event. */
	req.body.input.event_type = PROC_EVENT_EXEC;
	return send(sock, &req, sizeof(req), 0) < 0 ? -1 : 0;
}

int main(int argc, char **argv)
{
	struct sockaddr_nl addr;
	struct sigaction sa;
	unsigned int probe;
	int sock;

	verbose = argc > 1 && !strcmp(argv[1], "-v");
	if (argc > 1 && !strcmp(argv[1], "-l")) {
		refresh_apps(now_mono());
		for (size_t i = 0; i < n_apps; i++)
			printf("%llu:%llu\n", (unsigned long long)apps[i].dev,
			       (unsigned long long)apps[i].ino);
		return 0;
	}
	clk_tck = sysconf(_SC_CLK_TCK);
	if (clk_tck <= 0)
		clk_tck = 100;
	if (get_util_min(0, &probe) || set_util_min(0, probe)) {
		fprintf(stderr, "dc1-launch-boost: no utilization clamping (%s), exiting\n",
			strerror(errno));
		return 0;
	}
	sock = socket(PF_NETLINK, SOCK_DGRAM | SOCK_CLOEXEC, NETLINK_CONNECTOR);
	memset(&addr, 0, sizeof(addr));
	addr.nl_family = AF_NETLINK;
	addr.nl_groups = CN_IDX_PROC;
	if (sock < 0 || bind(sock, (struct sockaddr *)&addr, sizeof(addr)) ||
	    listen_exec(sock)) {
		fprintf(stderr, "dc1-launch-boost: process connector unavailable (%s), exiting\n",
			strerror(errno));
		return 0;
	}

	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_signal;
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);
	refresh_apps(now_mono());

	while (!stop) {
		char buf[8192] __attribute__((aligned(NLMSG_ALIGNTO)));
		struct sockaddr_nl from;
		socklen_t from_len = sizeof(from);
		struct pollfd pfd = { .fd = sock, .events = POLLIN };
		double now = now_mono(), next = -1;
		struct nlmsghdr *h;
		ssize_t len;
		size_t i;

		for (i = 0; i < MAX_ACTIVE; i++) {
			if (!active[i].pid)
				continue;
			if (active[i].until <= now)
				end_boost(&active[i]);
			else if (next < 0 || active[i].until < next)
				next = active[i].until;
		}
		if (poll(&pfd, 1, next < 0 ? -1 : (int)((next - now) * 1000) + 1) <= 0)
			continue;
		len = recvfrom(sock, buf, sizeof(buf), 0, (struct sockaddr *)&from, &from_len);
		/* ENOBUFS: events were dropped; carry on with the next ones. */
		if (len <= 0 || from.nl_pid != 0)
			continue;
		for (h = (struct nlmsghdr *)buf; NLMSG_OK(h, (size_t)len); h = NLMSG_NEXT(h, len)) {
			struct cn_msg *msg = NLMSG_DATA(h);
			struct proc_event *ev = (struct proc_event *)msg->data;

			if (h->nlmsg_type == NLMSG_ERROR || h->nlmsg_type == NLMSG_NOOP)
				continue;
			if (msg->id.idx != CN_IDX_PROC || msg->id.val != CN_VAL_PROC ||
			    msg->len < sizeof(*ev))
				continue;
			if (ev->what == PROC_EVENT_EXEC &&
			    ev->event_data.exec.process_pid == ev->event_data.exec.process_tgid)
				on_exec(ev->event_data.exec.process_pid);
		}
	}
	for (size_t i = 0; i < MAX_ACTIVE; i++)
		if (active[i].pid)
			end_boost(&active[i]);
	return 0;
}
