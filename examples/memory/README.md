# memory recipe

Give a cage a memory tool's store: one host folder, mounted read-write, that the tool inside the cage reads and writes. Notes the cage writes land on the host; notes already in the folder are readable in the cage.

Not floor, never on by default. `rc` names no memory tool and ships no memory line ([ADR-005](../../docs/decisions/ADR-005-ecosystem-tools.md) D12); the shipped template carries neither line below. This is the "a memory tool's store" row of [ADR-027](../../docs/decisions/ADR-027-agent-substrate-projection.md) D5: a recipe, with a host folder mounted `rw` as the recommended shape. Claude's own per-project memory is not this recipe: it rides the template's project-key mount.

**Read [section 3](#3-read-this-before-you-compose-it-the-cage-trusts-the-folder-and-the-host-trusts-what-the-cage-writes) before you merge anything:** the cage reads every note in the folder, and a prompt-injected cage can write a note a host agent later trusts.

The lines to merge are in [`cage.yaml.fragment`](cage.yaml.fragment). Placeholders: `<ABSOLUTE_PATH_TO_YOUR_MEMORY_FOLDER>`, `<STORE_VARIABLE>`.

## 1. The mount and the store variable

One `mounts:` line, read-write, and one `env:` line that tells your memory tool where its store is (the guest path `/home/agent/memory`). Create the host folder first; msb refuses an absent source.

## 2. The tool

Installing the memory tool is a line in your own Dockerfile (`FROM ghcr.io/jsnyde0/rip-cage:latest`, then your install), built with `rc build --file <path>`. Pick whichever tool you use; this recipe names none.

## 3. Read this before you compose it: the cage trusts the folder, and the host trusts what the cage writes

**The cage reads every note in that folder.** Anything in it becomes context for the caged agent, including notes you wrote for other projects. Mount a folder holding only what this cage should see.

**Host agents later read what the cage writes.** [ADR-024](../../docs/decisions/ADR-024-prompt-injection-threat-model.md) D3 vector 4 covers files written by other agents and read by the caged one. This recipe adds the opposite direction, which ADR-024 does not name: a prompt-injected caged agent (a hostile README, web page or MCP output it read) can write a note, and a host agent that later loads the folder may trust it as your own memory. The cage's egress allowlist does not stop this; the path is a mounted folder. If you compose the recipe you accept that knowingly. Reduce it by reviewing new notes on the host before host agents load them (for example a separate folder per cage, merged by hand), or do not mount the folder your host agents read.

## 4. Alternatives: host folder, named volume, forge clone

| | Host folder (this recipe) | Named volume | Forge clone |
|---|---|---|---|
| Crash loss | none: writes land on the host as made | notes stay in the volume until you copy them out; a lost volume loses them | notes since the last push are lost |
| Host visibility | immediate, in a normal folder | none until synced out | after a push and pull |
| Host-read risk | yes, immediate (section 3) | none until you sync | yes, after pull |
| Needs | a host folder | a `named:` mount ([workbench](../workbench/README.md) shows the form) | a forge account and a scoped token |

The host folder is the recommended shape because it loses nothing on a crash and needs no forge account. Choose a named volume or a clone when you want the cage's notes held apart from the host's until you review them.

## Done when

`rc up --dry-run --conf <your config>` exits 0. In the cage, `touch /home/agent/memory/probe` succeeds, and `ls <ABSOLUTE_PATH_TO_YOUR_MEMORY_FOLDER>/probe` on the host shows the file. Then delete it (`rm <ABSOLUTE_PATH_TO_YOUR_MEMORY_FOLDER>/probe`) so the probe does not stay in your real memory folder.
