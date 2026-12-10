// SPDX-License-Identifier: MIT
/*
 * dc1-kthread-little PREFIX...
 *
 * Restrict every kernel thread whose name starts with one of PREFIX to the
 * CPUs below the highest cpu_capacity (the A55 cluster on the MT8781) and
 * drop its utilization floor (uclamp.min 0). Scheduling policy and RT
 * priority are kept.
 *
 * RT tasks default to uclamp.min 1024 (sched_util_clamp_min_rt_default),
 * and capacity-aware RT placement only accepts CPUs whose capacity covers
 * that floor, so every SCHED_FIFO kthread is woken onto an A76. The mt76
 * SDIO workers block on each SDIO transfer; its completion interrupt runs
 * on CPU0, so each transfer costs an IPI that wakes an A76 out of idle
 * (thousands per second while Wi-Fi carries traffic). Lowering only their
 * clamp does not pin them anywhere: RT wake-up placement keeps a fitting
 * task on its previous CPU and moves it only when that CPU already runs an
 * RT task, so they drift between clusters as they wake each other. The global
 * sysctl moves them, but also drops the boost of every other RT thread
 * (panfrost job IRQ, display commit, touch). Dropping the floor too keeps
 * them from holding the whole A55 cluster at its top clock.
 *
 * Only threads with PF_KTHREAD are touched, never user tasks. Per-CPU
 * kthreads refuse the change (EINVAL) and are skipped. Exits 0 when no
 * thread matches or the system is symmetric.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>
#include <linux/sched.h>
#include <linux/sched/types.h>

#define PF_KTHREAD 0x00200000UL

static long read_long(const char *path)
{
	FILE *f = fopen(path, "r");
	long v = -1;

	if (f) {
		if (fscanf(f, "%ld", &v) != 1)
			v = -1;
		fclose(f);
	}
	return v;
}

static int little_cpus(cpu_set_t *set)
{
	long cap[CPU_SETSIZE], max = -1;
	char path[96];
	int cpu, n = 0, ncpu = 0;

	for (cpu = 0; cpu < CPU_SETSIZE; cpu++) {
		snprintf(path, sizeof(path),
			 "/sys/devices/system/cpu/cpu%d/cpu_capacity", cpu);
		cap[cpu] = read_long(path);
		if (cap[cpu] < 0)
			break;
		if (cap[cpu] > max)
			max = cap[cpu];
		ncpu++;
	}
	CPU_ZERO(set);
	for (cpu = 0; cpu < ncpu; cpu++) {
		if (cap[cpu] < max) {
			CPU_SET(cpu, set);
			n++;
		}
	}
	return n;
}

/* comm and flags of /proc/PID/stat; comm may contain spaces and ')'. */
static int task_info(pid_t pid, char *comm, size_t len, unsigned long *flags)
{
	char buf[1024], path[64], *open_p, *close_p;
	size_t n;
	FILE *f;

	snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
	f = fopen(path, "r");
	if (!f)
		return -1;
	n = fread(buf, 1, sizeof(buf) - 1, f);
	fclose(f);
	buf[n] = '\0';
	open_p = strchr(buf, '(');
	close_p = strrchr(buf, ')');
	if (!open_p || !close_p || close_p < open_p)
		return -1;
	n = (size_t)(close_p - open_p - 1);
	if (n >= len)
		n = len - 1;
	memcpy(comm, open_p + 1, n);
	comm[n] = '\0';
	/* state ppid pgrp session tty_nr tpgid flags */
	if (sscanf(close_p + 2, "%*c %*d %*d %*d %*d %*d %lu", flags) != 1)
		return -1;
	return 0;
}

static int drop_floor(pid_t pid)
{
	struct sched_attr attr;

	memset(&attr, 0, sizeof(attr));
	attr.size = sizeof(attr);
	attr.sched_flags = SCHED_FLAG_KEEP_ALL | SCHED_FLAG_UTIL_CLAMP_MIN;
	attr.sched_util_min = 0;
	return (int)syscall(SYS_sched_setattr, pid, &attr, 0);
}

int main(int argc, char **argv)
{
	char comm[64];
	unsigned long flags;
	struct dirent *de;
	cpu_set_t set;
	int i, moved = 0, rc = 0;
	DIR *d;

	if (argc < 2) {
		fputs("usage: dc1-kthread-little PREFIX...\n", stderr);
		return 2;
	}
	if (little_cpus(&set) == 0)
		return 0;
	d = opendir("/proc");
	if (!d) {
		perror("dc1-kthread-little: /proc");
		return 1;
	}
	while ((de = readdir(d))) {
		char *end;
		long pid = strtol(de->d_name, &end, 10);

		if (*end || pid <= 0)
			continue;
		if (task_info((pid_t)pid, comm, sizeof(comm), &flags) ||
		    !(flags & PF_KTHREAD))
			continue;
		for (i = 1; i < argc; i++) {
			if (strncmp(comm, argv[i], strlen(argv[i])))
				continue;
			if (sched_setaffinity((pid_t)pid, sizeof(set), &set) ||
			    drop_floor((pid_t)pid)) {
				if (errno != EINVAL && errno != ESRCH) {
					fprintf(stderr, "dc1-kthread-little: %ld %s: %s\n",
						pid, comm, strerror(errno));
					rc = 1;
				}
			} else {
				moved++;
			}
			break;
		}
	}
	closedir(d);
	if (moved == 0 && rc == 0)
		fprintf(stderr, "dc1-kthread-little: no thread matched\n");
	return rc;
}
