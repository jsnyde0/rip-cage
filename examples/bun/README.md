# bun recipe

Puts [bun](https://bun.sh), the JavaScript runtime and package manager, in your
image. Add it when a project runs `bun install`, `bun test` or a bun script.

It is not in the base image (ADR-005 D12): nothing in rip-cage uses it, and Claude
Code and pi each ship their own copy.

## Use it

1. Write your own Dockerfile outside every directory a cage config mounts
   (`rc build` refuses one inside, ADR-031 D5(a)), and paste the snippet:

   ```dockerfile
   FROM ghcr.io/jsnyde0/rip-cage:latest
   # ...paste Dockerfile.snippet here...
   ```

   It copies no other file. It installs node only when the image has no npm.

2. Build it:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

3. Set `image: my-cage:latest` in `~/.config/rip-cage/projects/<cage>.yaml`, then
   run `rc up`, or `rc up --replace` for a cage that already exists.

`bun install` downloads from `registry.npmjs.org`. If a cage denies it, `rc doctor
<cage>` prints the line to add.

## Check

Inside the cage, `bun --version` prints the `BUN_VERSION` pinned in the snippet.
