# Draft request to microsandbox: a size limit on named volumes in a config file

**Status: DRAFT, not posted.** Posting it is the maintainer's call (`rip-cage-p4ss.6`). Before posting, search the microsandbox issues for a duplicate and re-run the four checks on the current msb release.

---

**Title:** Allow `quota` on a named volume in a `--conf` file

**What I want to do.** Run a sandbox from a config file and put a ceiling on how much host disk it can use.

**What works today (msb 0.8.5, Linux).** A bind mount takes `quota=` in its config string, and one without it stops at 4 GiB of growth per run:

```yaml
mounts:
  - "/home/me/project:/workspace:quota=20G"
```

**What does not.** A named volume in the same file has no ceiling, and I found no way to give it one:

1. A volume written as a config row grows until the host disk is full. The 4 GiB default for bind mounts does not apply to it.
2. The map form of the row rejects both `quota` and `size`.
3. On the command line, `--mount-named NAME:/path:quota=64M` works only when that call creates the volume.
4. That flag cannot be combined with a config row for the same guest path, so a launcher cannot add the limit from outside the file.

**Why it matters.** A sandbox that runs untrusted code can fill the host disk through a volume, although every bind mount beside it is limited.

**Suggested shape.** Accept `quota` on a volume row, with the same meaning as on a bind mount, for a volume that already exists as well as a new one. A default limit for volumes, like the one bind mounts have, would close the gap for configs that name none.

**Also useful, smaller:** a config key for the root disk size. Today only `--root-disk` sets it.
