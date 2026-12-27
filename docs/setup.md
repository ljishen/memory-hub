# Setting up

[中文](zh-CN/setup.md) · [Back to the README](../README.md) · [Running it](operations.md)

The whole installation, with everything the short version in the README leaves out.

## Getting started

There are two kinds of machine. The **server** runs the hub; it needs Docker with compose and buildx, and should stay on. A **client** is any machine where you use claude-mem; there can be any number, and the server can be one too.

The scripts are for Linux. Every machine needs bash, python3 (3.8 or later), curl, a clone of this repository, and a working claude-mem of the version the hub is built from. The hub's machine and those that keep copies of its backups also need rsync. Run all commands below in the clone.

```bash
git clone https://github.com/ljishen/memory-hub.git && cd memory-hub
```

claude-mem does not go back to an older version. If yours is newer than the one in `upstream-commit` ([the README](../README.md#or-do-it-yourself) has the commands to compare them), write the commit of your version to that file in every clone before you go on, and run `test/run.sh` once (see [Upgrading](operations.md#upgrading)).

On a machine that used cmem.ai, read [Machines that used cmem.ai](#machines-that-used-cmemai) before the next commands.

```bash
claude plugin marketplace remove thedotmack      # when it was added before; an error if not, which does no harm
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
(cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version> && CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js)    # the version just installed
```

Removing the marketplace also removes the claude-mem plugin and the plugin options Claude Code saved for it. The third command installs the plugin again, and the last its own dependencies: a claude-mem that starts without them keeps no images until it is restarted. The memories, in `~/.claude-mem`, stay.

**1. The server:**

```bash
./hub.sh init && ./hub.sh up
```

`init` writes `~/.config/memory-hub/env` with the token and the database password. The file is in neither the repository nor the backups, so keep a copy in a password manager. If you lose it you can make a new one, but its user id must be the one in the backup. If port 8787 is taken, make the first command `MEMORY_HUB_PORT=8790 ./hub.sh init`.

If you use claude-mem on the server too, also run `./hub.sh connect --here`. Run `./hub.sh backup` once, or `check` reports `BAD  no backup`, and then set up the daily one, see [Backup and restore](operations.md#backup-and-restore).

**2. Each client:** first read the points on proxies and other users under [Things to know](#things-to-know). Then add this to `~/.ssh/config`, so that `ssh memory-hub` logs in without a password to the account that runs the hub:

```
Host memory-hub
  HostName <the server's address>
  User <the account>
```

Run `ssh memory-hub` once by hand to confirm the server's fingerprint, then connect:

```bash
./hub.sh connect
```

**3. Check**, on any of the machines:

```bash
./hub.sh check
```

Each line starts with `ok` or `BAD`, and under a `BAD` line it says what to do. For some seconds after a start or a backup, the containers can be `starting`. Just after connecting, `sync` can be `unknown` or `catching-up`; the number of records waiting to be sent goes down to 0.

### What connect does

It sets up the tunnel (a systemd user service, `memory-hub-tunnel`), checks that the hub accepts the token, and writes the five lines below to `~/.claude-mem/.env`, which only you can read; other lines in the file stay. It then restarts claude-mem's worker, the background process that records and syncs memories, and has this machine's images sent again. You can run it as often as you like.

```
CLAUDE_MEM_CLOUD_SYNC_HUB_URL=http://127.0.0.1:8787
CLAUDE_MEM_CLOUD_SYNC_TOKEN=<MEMORY_HUB_TOKEN>
CLAUDE_MEM_CLOUD_SYNC_USER_ID=<MEMORY_HUB_USER_ID>
CLAUDE_MEM_CLOUD_SYNC_KEEP_PULLING=true
CMEM_PRO_ORIGIN=http://127.0.0.1:8787
```

The last line is for images; without it they go to cmem.ai. These values win over claude-mem's `settings.json`. To leave the hub, delete the five lines and run `npx claude-mem stop` and `npx claude-mem start`. The memories stay on the machine, which from then on uses the service in `settings.json`.

### Things to know

- **Proxy**: where `http_proxy` is set, `no_proxy` must contain `127.0.0.1`, or requests go to the proxy in clear text with the token in them. `connect` checks the shell it runs in; the environment that starts your agent must be right too.
- **Other users of a machine**: while the hub or the tunnel is down, any user of the machine can take its port and receive the token. On the server, anyone who can use Docker can read all memories. Use only machines whose users you trust.
- **Logging out**: systemd stops user services when your last session ends, and the tunnel with them. On a machine you only reach over ssh, run `loginctl enable-linger` once. Memories made while disconnected stay on the machine and are sent later.
- **Machines without systemd** (such as macOS): `connect` does not work there. Keep `ssh -N -L 127.0.0.1:8787:127.0.0.1:8787 memory-hub` running, write the five lines yourself, run `npx claude-mem stop` and `npx claude-mem start`, then `./requeue-images.py` once to send the images again. This is untested.
- **Images**: when claude-mem cannot load its image library, it keeps only a text description of each image. To see whether a machine is affected, run its self-test:

  ```bash
  cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version>
  ~/.bun/bin/bun --no-install scripts/worker-service.cjs media-smoke
  ```

  If it reports `failed`, install the plugin's dependencies again in the same directory:

  ```bash
  rm -rf node_modules
  CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js
  npx claude-mem restart
  ```

  On a machine that used cmem.ai and is not connected yet, leave out the last line: `connect` starts claude-mem again.

- **What a new machine receives**: every memory the hub has. Memories on an old machine that never connected are not among them.

### Machines that used cmem.ai

If claude-mem on a machine also uses cmem.ai's model gateway (its model address is `https://cmem.ai/api/inference/v1`), choose another model provider in claude-mem's settings first: once connected to a hub, claude-mem no longer sends the gateway its key, and makes no new memories.

Run `connect` on every one of them, before claude-mem 17.20.9 or newer first runs there with cmem.ai's settings: from then on claude-mem keeps the memories made under one account back from any other, and `connect` sends none of them. So close every agent on the machine and, in a plain terminal, run `npx claude-mem stop`, install this repository's claude-mem version, run `connect`, and only then open an agent again. From a machine where such a version has already run with cmem.ai, `connect` cannot send the old memories: export them there with upstream's script, and import them on a connected machine where no such version ever ran with cmem.ai. The old machine then shows them twice.

A machine only sends the memories it made itself; early records that upstream leaves out, and copies that came from other machines, are not sent. Compare the counts afterwards, and fill gaps with upstream's export and import scripts. Do not delete the data on cmem.ai before your subscription ends. If a machine that made images is gone, download those from cmem.ai before then.

### When the server's Docker cannot download images

For example because it has no proxy configured, and configuring one means restarting Docker. Build on another machine and send the images over; do the same when upgrading:

```bash
# On the server: see the project name; if there is no such line, it is memory-hub
./hub.sh init; grep PROJECT ~/.config/memory-hub/env
# On a machine that can download:
export MEMORY_HUB_PROJECT=<that project name>
export MEMORY_HUB_ENV=$(mktemp -u)       # the build only needs an env file, not the real secrets
./hub.sh init && ./hub.sh build && rm "$MEMORY_HUB_ENV"
docker pull postgres:17-alpine
docker save "$MEMORY_HUB_PROJECT-app" postgres:17-alpine | gzip | ssh memory-hub docker load
# On the server:
MEMORY_HUB_NO_BUILD=1 ./hub.sh up        # restore needs this variable too
```

## One hub per person

A hub has one token and one user id. Giving someone the token means sharing one set of memories. When several people use one server, each follows [Getting started](#getting-started) in an account of their own, with a hub and a port of their own:

```bash
MEMORY_HUB_PORT=8790 ./hub.sh init && ./hub.sh up
```

`init` gives each account another Docker project name, so containers, data and backups are separate; `connect` reads the port from the env file. An account that can use Docker can read the others' data, so do this only among people who trust each other; otherwise use separate servers.

## How it is built

```
claude-mem (each machine) ──> 127.0.0.1:8787 ──ssh tunnel──> front (8787) ─┬─ /v1/sync/* ─> upstream's sync-api ─> Postgres
                                                                           └─ images     ─> images volume
```

claude-mem's source code is not changed. `front/front.ts` is the part written here. It checks the token, answers the calls sync-api makes to cmem.ai, and stores and serves images: upstream publishes no image server, so this follows its client, `src/services/media/cloud.ts`. sync-api and the image conversion code are taken from one fixed claude-mem commit when the image is built (`./hub.sh commit` prints it).
