// SPDX-License-Identifier: MIT
/*
 * dc1-uclamp MIN PROGRAM [ARG...]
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
 * Fails open: if the floor is invalid or the kernel refuses it (no
 * CONFIG_UCLAMP_TASK, seccomp, a policy change), PROGRAM still runs, just
 * without the floor. Only a failed exec is an error.
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <linux/sched.h>
#include <linux/sched/types.h>
#include <sys/syscall.h>

int main(int argc, char **argv)
{
	struct sched_attr attr;
	char *end;
	long min;

	if (argc < 3) {
		fputs("usage: dc1-uclamp MIN PROGRAM [ARG...]\n", stderr);
		return 2;
	}
	errno = 0;
	min = strtol(argv[1], &end, 10);
	if (errno || end == argv[1] || *end || min < 0 || min > 1024) {
		fprintf(stderr, "dc1-uclamp: invalid floor '%s', running unclamped\n", argv[1]);
	} else {
		memset(&attr, 0, sizeof(attr));
		attr.size = sizeof(attr);
		attr.sched_flags = SCHED_FLAG_KEEP_ALL | SCHED_FLAG_UTIL_CLAMP_MIN;
		attr.sched_util_min = (unsigned int)min;
		if (syscall(SYS_sched_setattr, 0, &attr, 0) != 0)
			fprintf(stderr, "dc1-uclamp: sched_setattr: %s, running unclamped\n",
				strerror(errno));
	}
	execvp(argv[2], argv + 2);
	fprintf(stderr, "dc1-uclamp: %s: %s\n", argv[2], strerror(errno));
	return 127;
}
