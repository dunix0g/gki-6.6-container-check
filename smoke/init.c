// SPDX-License-Identifier: MIT
// Minimal, non-interactive PID 1 for a disposable, diskless QEMU virt guest.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/seccomp.h>
#include <mqueue.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ipc.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/sem.h>
#include <sys/shm.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef VARIANT
#error "Build with smoke/run.sh"
#endif

#define TEST(expr) do { if (!(expr)) { \
  printf("SMOKE ERROR line %d (%s) errno %d\n", __LINE__, #expr, errno); \
  return 1; } } while (0)

static int success(pid_t child) {
    int status = 0;
    return child > 0 && waitpid(child, &status, 0) == child &&
           WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static int common(void) {
    struct utsname u;
    unsigned action = SECCOMP_RET_ALLOW;
    TEST(uname(&u) == 0);
    printf("SMOKE kernel %s %s %s\n", VARIANT, u.release, u.machine);
    TEST(strcmp(u.machine, "aarch64") == 0 && getpagesize() == 4096);
    TEST(mount("proc", "/proc", "proc", 0, NULL) == 0);
    TEST(mount("sysfs", "/sys", "sysfs", 0, NULL) == 0);
    TEST(access("/proc/self", F_OK) == 0 && access("/sys/kernel", F_OK) == 0);
    TEST(syscall(SYS_seccomp, SECCOMP_GET_ACTION_AVAIL, 0, &action) == 0);
    TEST(unshare(CLONE_NEWNS | CLONE_NEWUTS | CLONE_NEWNET) == 0);
    TEST(mount(NULL, "/", NULL, MS_PRIVATE | MS_REC, NULL) == 0);
    TEST(sethostname("smoke", 5) == 0 && uname(&u) == 0);
    TEST(strcmp(u.nodename, "smoke") == 0);
    puts("SMOKE OK procfs sysfs seccomp-query mount-uts-net");
    return 0;
}

static int pivot(void) {
    // The initial ramfs itself cannot be pivoted. Test two private tmpfs mounts.
    TEST(unshare(CLONE_NEWNS) == 0);
    TEST(mount("tmpfs", "/stage", "tmpfs", 0, "size=1m") == 0);
    TEST(chdir("/stage") == 0 && chroot(".") == 0);
    TEST(mkdir("/next", 0700) == 0);
    TEST(mount("tmpfs", "/next", "tmpfs", 0, "size=1m") == 0);
    TEST(mkdir("/next/previous", 0700) == 0);
    TEST(syscall(SYS_pivot_root, "/next", "/next/previous") == 0);
    TEST(chdir("/") == 0 && umount2("/previous", MNT_DETACH) == 0);
    puts("SMOKE OK pivot_root on private tmpfs");
    return 0;
}

static int tasks(void) {
    TEST(getpid() == 1);
    TEST(unshare(CLONE_NEWNS) == 0);
    TEST(mount("proc", "/proc", "proc", 0, NULL) == 0);
    TEST(access("/proc/1/status", F_OK) == 0);
    TEST(mount("devtmpfs", "/devices", "devtmpfs", 0, NULL) == 0);
    TEST(access("/devices/null", F_OK) == 0);
    int id = shmget(IPC_PRIVATE, 4096, IPC_CREAT | 0600);
    TEST(id >= 0);
    int *data = shmat(id, NULL, 0);
    TEST(data != (void *) -1);
    *data = 0;
    int sem = semget(IPC_PRIVATE, 1, IPC_CREAT | 0600);
    TEST(sem >= 0);
    struct mq_attr attr = { .mq_maxmsg = 2, .mq_msgsize = 32 };
    mqd_t queue = mq_open("/gki-check", O_CREAT | O_EXCL | O_RDWR | O_NONBLOCK,
                          0600, &attr);
    TEST(queue != (mqd_t) -1);
    pid_t sender = fork();
    if (sender == 0) {
        struct sembuf inc = { 0, 1, 0 };
        *data = 42;
        _exit(semop(sem, &inc, 1) || mq_send(queue, "ready", 6, 0));
    }
    TEST(success(sender));
    struct sembuf dec = { 0, -1, IPC_NOWAIT };
    char buf[32] = {0};
    TEST(semop(sem, &dec, 1) == 0 && *data == 42);
    TEST(mq_receive(queue, buf, sizeof(buf), NULL) == 6);
    TEST(strcmp(buf, "ready") == 0);
    TEST(mq_close(queue) == 0 && mq_unlink("/gki-check") == 0);
    TEST(semctl(sem, 0, IPC_RMID) == 0);
    TEST(shmdt(data) == 0 && shmctl(id, IPC_RMID, NULL) == 0);
    puts("SMOKE OK PID1 proc-remount devtmpfs SysV-shm SysV-sem POSIX-mqueue");
    return 0;
}

static int upstream(void) {
    TEST(unshare(CLONE_NEWNS) == 0);
    if (strcmp(VARIANT, "containers") == 0)
        TEST(mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) == 0);
    TEST(mkdir("/dev/pts", 0755) == 0 || errno == EEXIST);
    TEST(mount("devpts", "/dev/pts", "devpts", 0, NULL) == 0);
    TEST(mount("cgroup2", "/sys/fs/cgroup", "cgroup2", 0, NULL) == 0);
    TEST(dup2(STDOUT_FILENO, STDERR_FILENO) >= 0);
    puts("SMOKE CHECK v6.5.0");
    pid_t child = fork();
    if (child == 0) {
        execl("/check65", "droidspaces", "check", (char *)NULL);
        _exit(120);
    }
    TEST(success(child));
    puts("SMOKE CHECK v7.6.0");
    child = fork();
    if (child == 0) {
        execl("/check76", "droidspaces", "check", "--json", (char *)NULL);
        _exit(120);
    }
    TEST(success(child));
    puts("SMOKE CHECK end");
    return 0;
}

static int check(void) {
    TEST(common() == 0);
    if (access("/check65", X_OK) == 0) {
        pid_t probe = fork();
        if (probe == 0) _exit(upstream());
        TEST(success(probe));
    }
    pid_t child = fork();
    if (child == 0) _exit(pivot());
    TEST(success(child));
    if (strcmp(VARIANT, "baseline") == 0) {
        TEST(unshare(CLONE_NEWPID) == -1 && errno == EINVAL);
        TEST(unshare(CLONE_NEWIPC) == -1 && errno == EINVAL);
        TEST(shmget(IPC_PRIVATE, 4096, IPC_CREAT | 0600) == -1 && errno == ENOSYS);
        TEST(mq_open("/gki-check", O_RDONLY) == (mqd_t)-1 && errno == ENOSYS);
        puts("SMOKE OK expected absence of PID IPC SysV POSIX-mqueue");
    } else {
        TEST(unshare(CLONE_NEWIPC | CLONE_NEWPID) == 0);
        child = fork();
        if (child == 0) _exit(tasks());
        TEST(success(child));
        puts("SMOKE OK PID and IPC namespaces");
    }
    return 0;
}

int main(void) {
    if (getpid() != 1 || getuid() != 0 || access("/gki-test-guest", F_OK))
        return 2;
    if (mknod("/dev/ttyAMA0", S_IFCHR | 0600, makedev(204, 64)) < 0) return 3;
    int fd = open("/dev/ttyAMA0", O_WRONLY | O_NOCTTY);
    if (fd < 0 || dup2(fd, STDOUT_FILENO) < 0) return 4;
    setvbuf(stdout, NULL, _IONBF, 0);
    pid_t child = fork();
    if (child == 0) _exit(check());
    int ok = success(child);
    if (ok && strcmp(VARIANT, "containers") == 0) {
        child = fork();
        if (child == 0) _exit(unshare(CLONE_NEWUSER) != 0);
        ok = success(child);
        if (ok) puts("SMOKE OK user namespace");
    }
    printf("SMOKE %s %s\n", ok ? "PASS" : "FAIL", VARIANT);
    usleep(150000);
    reboot(RB_POWER_OFF);
    return 1;
}
