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
 *      agent's exactly, with no gid 0 anywhere in it; clear the inheritable
 *      and ambient capability sets and verify every set but the bounding set
 *      is empty; verify setuid(0), setgid(0), seteuid(0) all fail;
 *   4. clear the environment, then set HOME, USER, LOGNAME, SHELL, PATH,
 *      LANG=C.UTF-8 and TERM (the caller's if it matches
 *      ^[A-Za-z0-9._+-]{1,64}$, else xterm-256color);
 *   5. chdir, as agent, to the cwd the caller had, else (getcwd failed, or
 *      agent cannot enter that path) to agent's home; set PWD to the directory
 *      entered (rip-cage-sk79.20);
 *   6. execv agent's passwd shell as a login shell.
 * Any failure exits 1 WITHOUT exec. That covers a setuid bit that was not
 * honoured (NoNewPrivs, a nosuid mount, a traced caller): the helper then runs
 * as its caller and initgroups fails, so the caller never gets a shell that
 * claims to be agent's.
 *
 * It reads no argv, one environment variable, TERM, kept only when it is a
 * plain name (rip-cage-sk79.15 F4, so a TUI renders in a pane), and the
 * caller's cwd, so a multiplexer's pane --cwd works. The cwd is entered by its
 * path, which agent must be able to search; chdir("/proc/self/cwd") would jump
 * past a parent directory closed to agent. It never
 * forks: the exec keeps the caller's pid, which is how dotpi finds the calling
 * pane.
 *
 * The bounding set is left as the caller had it: agent's sudo (the sysctl
 * grants, ADR-002 D12) gains its capabilities through it.
 *
 * Linked dynamically: a static build crashed in glibc NSS (getpwnam). The
 * dynamic loader ignores LD_* variables for a non-root caller (AT_SECURE).
 * A root caller already holds everything this program could grant.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <grp.h>
#include <limits.h>
#include <linux/capability.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>

#define AGENT "agent"
#define AGENT_PATH "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
#define MAX_GROUPS 256
#define TERM_DEFAULT "xterm-256color"
#define TERM_MAX 64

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

/* A TERM worth passing: 1..TERM_MAX bytes of [A-Za-z0-9._+-]. A slash would
 * let a terminfo lookup leave the system database; anything else is not a
 * terminal name. */
static int term_ok(const char *t) {
  size_t n = 0;
  if (t == NULL) return 0;
  for (; t[n] != '\0'; n++) {
    char c = t[n];
    if (n >= TERM_MAX) return 0;
    if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
          c == '.' || c == '_' || c == '+' || c == '-'))
      return 0;
  }
  return n > 0;
}

int main(void) {
  struct passwd *pw;
  uid_t uid, r, e, s;
  gid_t gid, rg, eg, sg;
  char *home, *shell, *login;
  gid_t want[MAX_GROUPS], have[MAX_GROUPS];
  int nwant = MAX_GROUPS, nhave, i;
  char term[TERM_MAX + 1];
  char cwd[PATH_MAX];
  const char *at;
  struct __user_cap_header_struct caphdr = {_LINUX_CAPABILITY_VERSION_3, 0};
  struct __user_cap_data_struct caps[_LINUX_CAPABILITY_U32S_3];

  /* 1. No inherited fd survives past stderr. */
  if (close_range(3, ~0U, 0) != 0) die("close_range");

  /* The caller's cwd, for step 5. Empty when there is no usable path: deleted,
   * outside the root, or longer than PATH_MAX. */
  if (getcwd(cwd, sizeof cwd) == NULL || cwd[0] != '/') cwd[0] = '\0';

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
  for (i = 0; i < nhave; i++)
    if (have[i] == 0) die("gid 0 is in the group list");
  nwant = norm_groups(want, nwant);
  nhave = norm_groups(have, nhave);
  if (nhave != nwant) die("group list is not agent's");
  for (i = 0; i < nhave; i++)
    if (have[i] != want[i]) die("group list is not agent's");
  /* The uid drop emptied permitted, effective and ambient; inheritable
   * survives it. Lowering a set needs no privilege. Ambient is a subset of
   * permitted and inheritable, so both empty keeps it empty. */
  if (prctl(PR_CAP_AMBIENT, PR_CAP_AMBIENT_CLEAR_ALL, 0, 0, 0) != 0) die("clear the ambient set");
  memset(caps, 0, sizeof caps);
  if (syscall(SYS_capset, &caphdr, caps) != 0) die("capset");
  if (syscall(SYS_capget, &caphdr, caps) != 0) die("capget");
  for (i = 0; i < _LINUX_CAPABILITY_U32S_3; i++)
    if (caps[i].effective != 0 || caps[i].permitted != 0 || caps[i].inheritable != 0)
      die("a capability set is not empty after the drop");
  if (setuid(0) == 0) die("setuid(0) succeeded after the drop");
  if (setgid(0) == 0) die("setgid(0) succeeded after the drop");
  if (seteuid(0) == 0) die("seteuid(0) succeeded after the drop");

  /* 4. Nothing of the caller's environment reaches the shell but a TERM
   * that is a plain name. */
  {
    const char *t = getenv("TERM");
    strcpy(term, term_ok(t) ? t : TERM_DEFAULT);
  }
  if (clearenv() != 0) die("clearenv");
  if (setenv("HOME", home, 1) != 0 || setenv("USER", AGENT, 1) != 0 ||
      setenv("LOGNAME", AGENT, 1) != 0 || setenv("SHELL", shell, 1) != 0 ||
      setenv("PATH", AGENT_PATH, 1) != 0 || setenv("LANG", "C.UTF-8", 1) != 0 ||
      setenv("TERM", term, 1) != 0)
    die("setenv");

  /* 5. After the drop, so agent enters nothing it could not enter itself. */
  if (cwd[0] != '\0' && chdir(cwd) == 0) {
    at = cwd;
  } else {
    if (chdir(home) != 0) die("chdir to agent's home");
    at = home;
  }
  if (setenv("PWD", at, 1) != 0) die("setenv PWD");

  /* 6. Exec, never fork. NSS may have opened fds since step 1; close them. */
  if (close_range(3, ~0U, 0) != 0) die("close_range");
  {
    char *const argv[] = {login, NULL};
    execv(shell, argv);
  }
  die("execv agent's shell");
  return 1;
}
