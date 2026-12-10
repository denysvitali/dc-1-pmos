// SPDX-License-Identifier: MIT
/*
 * dc1-uclamp [-b BOOST -t SECONDS] MIN PROGRAM [ARG...]
 *
 * Request a utilization floor (uclamp.min, 0-1024) for this task and exec
 * PROGRAM, which inherits it together with every thread and child it
 * creates. A task may raise its own clamp without privileges.
 *
 * schedutil sizes the clock to a task's average load, so a compositor that
 * renders a few milliseconds every 16.7 ms frame settles near the A55
 * cluster's lowest operating points and each frame runs about three times
 * longer than it would at full clock. The floor only applies while the task
 * is runnable; an idle task costs nothing.
 *
 * With -b and -t, PROGRAM starts with the higher floor BOOST instead, and a
 * detached watcher lowers it to MIN after SECONDS. A fresh process has no
 * load history, so its start-up otherwise runs on an A55 at a low clock until
 * PELT catches up; BOOST 1024 puts it on the A76s at full clock. A clamp is
 * inherited and never decays on its own, so the watcher resets every task
 * that still carries BOOST in PROGRAM's process tree, and in processes
 * started since then that were reparented to init, to MIN (orphans to 0).
 * Launch boosts that other programs hand out with the same value are cut
 * short at that point, which only ends them early; tasks of PROGRAM's tree
 * that such a boost's cleanup left below MIN are lifted back to it. Only
 * fair-class tasks are read or changed.
 *
 * Fails open: if a floor is invalid or the kernel refuses it (no
 * CONFIG_UCLAMP_TASK, seccomp, a policy change), PROGRAM still runs, just
 * without it. Without a watcher there is no boost. Only a failed exec is an
 * error.
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <linux/sched.h>
#include <linux/sched/types.h>
#include <sys/syscall.h>
#include <sys/wait.h>

static int parse_floor(const char *text, long *value)
{
	char *end;

	errno = 0;
	*value = strtol(text, &end, 10);
	return !errno && end != text && !*end && *value >= 0 && *value <= 1024;
}

static int set_floor(pid_t tid, long floor)
{
	struct sched_attr attr;

	memset(&attr, 0, sizeof(attr));
	attr.size = sizeof(attr);
	attr.sched_flags = SCHED_FLAG_KEEP_ALL | SCHED_FLAG_UTIL_CLAMP_MIN;
	attr.sched_util_min = (unsigned int)floor;
	return (int)syscall(SYS_sched_setattr, tid, &attr, 0);
}

/*
 * The requested uclamp.min of a fair-class task, or -1. The kernel reports
 * 1024 for a real-time task that never set a clamp, so those are never
 * touched.
 */
static long get_floor(pid_t tid)
{
	struct sched_attr attr;

	memset(&attr, 0, sizeof(attr));
	if (syscall(SYS_sched_getattr, tid, &attr, sizeof(attr), 0) != 0)
		return -1;
	if (attr.sched_policy != SCHED_NORMAL && attr.sched_policy != SCHED_BATCH &&
	    attr.sched_policy != SCHED_IDLE)
		return -1;
	return (long)attr.sched_util_min;
}

/* Parent pid (field 4) and start time in ticks (field 22) of /proc/PID/stat. */
static int proc_stat(long pid, long *ppid, unsigned long long *start)
{
	char path[64], buf[512], *field;
	ssize_t length;
	int fd, i;

	snprintf(path, sizeof(path), "/proc/%ld/stat", pid);
	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return -1;
	length = read(fd, buf, sizeof(buf) - 1);
	close(fd);
	if (length <= 0)
		return -1;
	buf[length] = '\0';
	/* The command name may contain spaces; fields resume after ')'. */
	field = strrchr(buf, ')');
	if (!field)
		return -1;
	for (i = 2; field && i < 4; ++i)
		field = strchr(field + 1, ' ');
	if (!field)
		return -1;
	*ppid = strtol(field + 1, NULL, 10);
	for (; field && i < 22; ++i)
		field = strchr(field + 1, ' ');
	if (!field)
		return -1;
	*start = strtoull(field + 1, NULL, 10);
	return 0;
}

static int in_tree(long pid, long root)
{
	unsigned long long start;
	long ppid;
	int depth;

	for (depth = 0; depth < 64 && pid > 1; ++depth) {
		if (pid == root)
			return 1;
		if (proc_stat(pid, &ppid, &start) != 0)
			return 0;
		pid = ppid;
	}
	return 0;
}

static unsigned long long boot_ticks(void)
{
	struct timespec now;
	unsigned long long hz = (unsigned long long)sysconf(_SC_CLK_TCK);

	clock_gettime(CLOCK_BOOTTIME, &now);
	return (unsigned long long)now.tv_sec * hz +
		(unsigned long long)now.tv_nsec * hz / 1000000000ULL;
}

static void end_boost(long root, long boost, long floor, unsigned long long since)
{
	unsigned long long start;
	struct dirent *process, *task;
	char path[64];
	DIR *proc, *tasks;
	long pid, tid, ppid, value;
	int mine;

	proc = opendir("/proc");
	if (!proc)
		return;
	while ((process = readdir(proc))) {
		pid = strtol(process->d_name, NULL, 10);
		if (pid <= 1 || proc_stat(pid, &ppid, &start) != 0)
			continue;
		mine = in_tree(pid, root);
		if (!mine && !(ppid == 1 && start >= since))
			continue;
		snprintf(path, sizeof(path), "/proc/%ld/task", pid);
		tasks = opendir(path);
		if (!tasks)
			continue;
		while ((task = readdir(tasks))) {
			tid = strtol(task->d_name, NULL, 10);
			value = tid > 0 ? get_floor((pid_t)tid) : -1;
			if (value < 0)
				continue;
			/*
			 * In PROGRAM's tree, also lift tasks below the floor:
			 * other launch boosts (plasma-mobile's 0004,
			 * dc1-launch-boost) reset every task started since their
			 * launch that carries 1024, which includes threads this
			 * boost started, to the launched app's prior floor.
			 * Orphans have no known floor and go back to 0.
			 */
			if (mine && (value == boost || value < floor))
				set_floor((pid_t)tid, floor);
			else if (!mine && value == boost)
				set_floor((pid_t)tid, 0);
		}
		closedir(tasks);
	}
	closedir(proc);
}

/*
 * Fork the watcher twice so that it is reparented to init: PROGRAM never
 * sees an unknown child, and the watcher holds none of its descriptors.
 * Returns 0 once the watcher is running.
 */
static int spawn_watcher(long root, long boost, long floor, unsigned int seconds)
{
	unsigned long long since = boot_ticks();
	pid_t child;
	int status, fd;

	/* One tick early: /proc start times are truncated to whole ticks. */
	if (since)
		--since;
	child = fork();
	if (child < 0)
		return -1;
	if (child == 0) {
		if (fork() != 0)
			_exit(0);
		setsid();
		if (chdir("/") != 0)
			_exit(1);
		for (fd = (int)sysconf(_SC_OPEN_MAX) - 1; fd >= 0; --fd)
			close(fd);
		set_floor(0, 0);
		while (seconds)
			seconds = sleep(seconds);
		end_boost(root, boost, floor, since);
		_exit(0);
	}
	if (waitpid(child, &status, 0) != child || !WIFEXITED(status) ||
	    WEXITSTATUS(status) != 0)
		return -1;
	return 0;
}

static void usage(void)
{
	fputs("usage: dc1-uclamp [-b BOOST -t SECONDS] MIN PROGRAM [ARG...]\n", stderr);
}

int main(int argc, char **argv)
{
	long floor, boost = -1, seconds = 0;
	int arg = 1, valid;

	while (arg + 1 < argc && argv[arg][0] == '-' && argv[arg][1] && !argv[arg][2]) {
		char *end;

		if (argv[arg][1] == 'b') {
			if (!parse_floor(argv[arg + 1], &boost))
				boost = -1;
		} else if (argv[arg][1] == 't') {
			errno = 0;
			seconds = strtol(argv[arg + 1], &end, 10);
			if (errno || end == argv[arg + 1] || *end || seconds < 0 || seconds > 3600)
				seconds = 0;
		} else {
			usage();
			return 2;
		}
		arg += 2;
	}
	if (argc - arg < 2) {
		usage();
		return 2;
	}
	valid = parse_floor(argv[arg], &floor);
	if (!valid)
		fprintf(stderr, "dc1-uclamp: invalid floor '%s', running unclamped\n", argv[arg]);
	else if (boost > floor && seconds > 0 &&
		 spawn_watcher((long)getpid(), boost, floor, (unsigned int)seconds) == 0 &&
		 set_floor(0, boost) == 0)
		valid = 0; /* boosted; the watcher lowers it to the floor */
	if (valid && set_floor(0, floor) != 0)
		fprintf(stderr, "dc1-uclamp: sched_setattr: %s, running unclamped\n",
			strerror(errno));
	execvp(argv[arg + 1], argv + arg + 1);
	fprintf(stderr, "dc1-uclamp: %s: %s\n", argv[arg + 1], strerror(errno));
	return 127;
}
