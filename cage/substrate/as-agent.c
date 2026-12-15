/*
 * as-agent — the floor's pane helper: whoever runs it ends as agent's login
 * shell, or nothing runs (rip-cage-sk79 D5, ADR-002 D12).
 *
 * Installed root:root 4755 at /usr/local/lib/rip-cage/as-agent, its sha256
 * recorded beside it (as-agent.sha256, 0444) and checked by the floor probe.
 * A multiplexer run as a declared non-root user points its pane shell here, so
 * each pane runs as agent and stays the multiplexer's direct child.
 *
 * The contract, in order:
 *   1. close every fd above 2;
 *   2. initgroups(agent), setresgid, setresuid — every return checked;
 *   3. verify all three uids and gids are agent's and the group list is
 *      agent's exactly; verify setuid(0), setgid(0), seteuid(0) all fail;
 *   4. clear the environment, then set HOME, USER, LOGNAME, SHELL, PATH;
 *   5. chdir to agent's home;
 *   6. execv agent's passwd shell as a login shell.
 * Any failure exits 1 WITHOUT exec. That covers a setuid bit that was not
 * honoured (NoNewPrivs, a nosuid mount, a traced caller): the helper then runs
 * as its caller and initgroups fails, so the caller never gets a shell that
 * claims to be agent's.
 *
 * It reads no argv and no environment variable, and never forks: the exec
 * keeps the caller's pid, which is how dotpi finds the calling pane.
 *
 * Linked dynamically: a static build crashed in glibc NSS (getpwnam). The
 * dynamic loader ignores LD_* variables for a non-root caller (AT_SECURE).
 * A root caller already holds everything this program could grant.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <grp.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

#define AGENT "agent"
#define AGENT_PATH "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
#define MAX_GROUPS 256

static void die(const char *what) {
  /* fd 2 is the caller's; nothing above 2 is open any more. */
  fprintf(stderr, "as-agent: %s: refusing, no shell started\n", what);
  _exit(1);
}

static int cmp_gid(const void *a, const void *b) {
  gid_t x = *(const gid_t *)a, y = *(const gid_t *)b;
  return (x > y) - (x < y);
}

/* Sort and drop duplicates in place; returns the new count. */
static int norm_groups(gid_t *g, int n) {
  int i, m = 0;
  qsort(g, (size_t)n, sizeof *g, cmp_gid);
  for (i = 0; i < n; i++)
    if (m == 0 || g[m - 1] != g[i]) g[m++] = g[i];
  return m;
}

int main(void) {
  struct passwd *pw;
  uid_t uid, r, e, s;
  gid_t gid, rg, eg, sg;
  char *home, *shell, *login;
  gid_t want[MAX_GROUPS], have[MAX_GROUPS];
  int nwant = MAX_GROUPS, nhave, i;

  /* 1. No inherited fd survives past stderr. */
  if (close_range(3, ~0U, 0) != 0) die("close_range");

  /* Read agent from passwd while still privileged; copy out of NSS's buffer. */
  errno = 0;
  pw = getpwnam(AGENT);
  if (pw == NULL) die("no passwd entry for " AGENT);
  uid = pw->pw_uid;
  gid = pw->pw_gid;
  if (uid == 0 || gid == 0) die(AGENT " has uid or gid 0");
  if (pw->pw_dir[0] != '/' || pw->pw_shell[0] != '/') die(AGENT "'s home or shell is not absolute");
  home = strdup(pw->pw_dir);
  shell = strdup(pw->pw_shell);
  if (home == NULL || shell == NULL) die("strdup");
  /* "-<basename>" marks a login shell. */
  {
    const char *base = strrchr(shell, '/') + 1;
    login = malloc(strlen(base) + 2);
    if (login == NULL) die("malloc");
    login[0] = '-';
    strcpy(login + 1, base);
  }
  if (getgrouplist(AGENT, gid, want, &nwant) < 0) die("getgrouplist");

  /* 2. Drop: groups first, then gid, then uid (uid last, while still able). */
  if (initgroups(AGENT, gid) != 0) die("initgroups");
  if (setresgid(gid, gid, gid) != 0) die("setresgid");
  if (setresuid(uid, uid, uid) != 0) die("setresuid");

  /* 3. Verify the drop took, in every slot. */
  if (getresuid(&r, &e, &s) != 0 || r != uid || e != uid || s != uid) die("uid not agent's in all three slots");
  if (getresgid(&rg, &eg, &sg) != 0 || rg != gid || eg != gid || sg != gid) die("gid not agent's in all three slots");
  nhave = getgroups(MAX_GROUPS, have);
  if (nhave < 0) die("getgroups");
  nwant = norm_groups(want, nwant);
  nhave = norm_groups(have, nhave);
  if (nhave != nwant) die("group list is not agent's");
  for (i = 0; i < nhave; i++)
    if (have[i] != want[i]) die("group list is not agent's");
  if (setuid(0) == 0) die("setuid(0) succeeded after the drop");
  if (setgid(0) == 0) die("setgid(0) succeeded after the drop");
  if (seteuid(0) == 0) die("seteuid(0) succeeded after the drop");

  /* 4. Nothing of the caller's environment reaches the shell. */
  if (clearenv() != 0) die("clearenv");
  if (setenv("HOME", home, 1) != 0 || setenv("USER", AGENT, 1) != 0 ||
      setenv("LOGNAME", AGENT, 1) != 0 || setenv("SHELL", shell, 1) != 0 ||
      setenv("PATH", AGENT_PATH, 1) != 0)
    die("setenv");

  /* 5. */
  if (chdir(home) != 0) die("chdir to agent's home");

  /* 6. Exec, never fork. NSS may have opened fds since step 1; close them. */
  if (close_range(3, ~0U, 0) != 0) die("close_range");
  {
    char *const argv[] = {login, NULL};
    execv(shell, argv);
  }
  die("execv agent's shell");
  return 1;
}
