# memory-hub

[中文](README.zh-CN.md)

A self-hosted sync server for [claude-mem](https://github.com/thedotmack/claude-mem), in place of cmem.ai's Cloud Sync: the memories, to-do lists and images of all your machines go through it. One hub serves one person (for more people see [One hub per person](#one-hub-per-person)). claude-mem's source code is not changed. This project is not affiliated with claude-mem or cmem.ai.

```
claude-mem (each machine) ──> 127.0.0.1:8787 ──ssh tunnel──> front (8787) ─┬─ /v1/sync/* ─> upstream's sync-api ─> Postgres
                                                                           └─ images     ─> images volume
```

`front/front.ts` is the part written here. It checks the token, answers the calls sync-api makes to cmem.ai, and stores and serves images: upstream publishes no image server, so this follows its client, `src/services/media/cloud.ts`. sync-api and the image conversion code are taken from one fixed claude-mem commit when the image is built (`./hub.sh commit` prints it).

## Getting started

There are two kinds of machine. The **server** runs the hub; it needs Docker with compose and buildx, and should stay on. A **client** is any machine where you use claude-mem; there can be any number, and the server can be one too.

The scripts are for Linux. Every machine needs bash, python3 (3.8 or later), curl, a clone of this repository, and a working claude-mem of the version the hub is built from. The hub's machine and those that keep copies of its backups also need rsync. Run all commands below in the clone.

```bash
git clone https://github.com/ljishen/memory-hub.git && cd memory-hub
```

claude-mem does not go back to an older version. If yours is newer than the one in `upstream-commit`, write the commit of your version to that file in every clone before you go on, and run `test/run.sh` once (see [Upgrading](#upgrading)).

```bash
claude plugin marketplace remove thedotmack      # when it was added before; an error if not, which does no harm
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
```

Removing the marketplace also removes the claude-mem plugin and the plugin options Claude Code saved for it. The last command installs the plugin again. The memories, in `~/.claude-mem`, stay.

**1. The server:**

```bash
./hub.sh init && ./hub.sh up
```

`init` writes `~/.config/memory-hub/env` with the token and the database password. The file is in neither the repository nor the backups, so keep a copy in a password manager. If you lose it you can make a new one, but its user id must be the one in the backup. If port 8787 is taken, make the first command `MEMORY_HUB_PORT=8790 ./hub.sh init`.

If you use claude-mem on the server too, also run `./hub.sh connect --here`. Then set up the daily backup, see [Backup and restore](#backup-and-restore).

**2. Each client:** add this to `~/.ssh/config`, so that `ssh memory-hub` logs in without a password to the account that runs the hub:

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

Each line starts with `ok` or `BAD`, and under a `BAD` line it says what to do. Just after connecting, `sync` can be `unknown` or `catching-up`; the number of records waiting to be sent goes down to 0.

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
- **Images**: claude-mem 17.20.1 installs without the image library's binaries for your platform and then keeps only a text description of each image. To see whether a machine is affected, run its self-test:

  ```bash
  cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version>
  ~/.bun/bin/bun --no-install scripts/worker-service.cjs media-smoke
  ```

  If it reports `failed`, add the binaries in the same directory. Every update of claude-mem needs this again:

  ```bash
  T=$(mktemp -d)
  npm install --prefix "$T" "sharp@$(node -p 'require("./node_modules/sharp/package.json").version')"
  mkdir -p node_modules/@img && cp -a "$T/node_modules/@img/." node_modules/@img/
  npx claude-mem restart
  ```

- **What a new machine receives**: every memory the hub has. Memories on an old machine that never connected are not among them.

### Machines that used cmem.ai

If claude-mem on a machine also uses cmem.ai's model gateway (its model address is `https://cmem.ai/api/inference/v1`), choose another model provider in claude-mem's settings first: once connected to a hub, claude-mem no longer sends the gateway its key, and makes no new memories.

Run `connect` on every one of them. A machine only sends the memories it made itself; early records that upstream leaves out, and copies that came from other machines, are not sent. Compare the counts afterwards, and fill gaps with upstream's export and import scripts. Do not delete the data on cmem.ai before your subscription ends. If a machine that made images is gone, download those from cmem.ai before then.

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

## Looking at memories and rules

The hub has no web page. claude-mem on each machine has its own: `npx claude-mem status` shows its port. Open `http://127.0.0.1:<port>/` to switch and edit rules under My Rules, and `/viewer` to search memories. It reads the machine's own database, so it works while the hub is down.

What you lose without cmem.ai: `cmem.ai/work` on a phone or another browser, sharing your focus areas, TeamBrain, the memory connector for claude.ai, and live updates (here each machine asks every 30 seconds).

## Backup and restore

```bash
./hub.sh backup              # stops writes for a few seconds; keeps 7 in ~/.local/share/memory-hub/backups/, named by the time in UTC
./hub.sh restore <backup>    # in place of the first `up`; not on a hub that was started before
```

For a daily backup, add this to `crontab -e` on the server, with the path of your clone. The time is the server's; a day on which it is off is skipped:

```
0 4 * * * $HOME/memory-hub/hub.sh backup >/dev/null
```

Those backups are on the same disk as the hub, so let one client copy them every day. It keeps the newest 5, in the same directory on its own disk. One such client is enough. No other machine knows which one it is; on that client `check` prints one more line, about the backups. The time is in `memory-hub-pull.timer`, in that machine's time zone, and must be later than the server's backup. If the machine is off at that time, it copies after it starts:

```bash
systemctl --user link --force "$PWD/memory-hub-pull.service"
systemctl --user enable --force --now "$PWD/memory-hub-pull.timer"
```

The units run the clone they are linked from. After moving the clone, run these commands again, those for the weekly trial too if you use it (see [Upgrading](#upgrading)), and `connect` for the tunnel.

If the server is lost and only a backup is left: run `init` on a new server, set `MEMORY_HUB_USER_ID` in its env file to the value in the backup's `user-id` (restore stops when they differ), and run `restore`. On each client, change `HostName`, run `ssh memory-hub` once by hand to confirm the new fingerprint, and run `connect`. Text and images the machines made after the backup are sent again; images deleted after the backup come back on the hub.

### Does the data keep growing?

There are at most 7 backups on the server and 5 on the client that copies them, and older ones are deleted, but each is a full copy and grows with the data. The hub never deletes old records: upstream's sync log is append-only, and every change is an entry. To see the size:

```bash
./hub.sh compose exec db psql -U postgres -d hub -c "SELECT kind, count(*), pg_size_pretty(sum(length(body::text))::bigint) FROM sync_ops GROUP BY 1"
df -h ~
```

Tens of thousands of new `work_state` entries a day are not normal. One known cause is upstream's: when `~/.claude-mem/work-view/human-copy.json` (the generated titles of My Work) differs between two machines, they keep overwriting each other's, one entry each time. Stop the workers, rename that file on every machine, and start them again.

## Moving to another server

The env file moves too, so the token and the user id stay the same. This is not a single command, because it spans several machines and you have to confirm things on the way.

1. **New server**: clone the repository. If the machine was a client, first run `systemctl --user disable --now memory-hub-tunnel`, or the tunnel holds the port, and if it copied the backups, also `systemctl --user disable --now memory-hub-pull.timer`. Copy the env file, set the project name to this account's, and prepare the images. If its Docker cannot download, send the images as described above, with two differences: `ssh memory-hub` is still the old server, so load them with `ssh <new server> docker load`; and leave out the final `up`, or step 3 cannot restore.

   ```bash
   mkdir -p -m 700 ~/.config/memory-hub ~/.local/share/memory-hub/backups
   scp -p <old server>:.config/memory-hub/env ~/.config/memory-hub/
   sed -i '/^MEMORY_HUB_PROJECT=/d' ~/.config/memory-hub/env
   echo "MEMORY_HUB_PROJECT=memory-hub-u$(id -u)" >> ~/.config/memory-hub/env
   ./hub.sh build                        # not when you sent the images
   ```

2. **Old server**: first delete the daily backup from its crontab, because a backup starts the hub again when it is done. Then run `./hub.sh backup --last`. The hub stays stopped and takes no more data; until the move is over, new memories wait on each machine. It prints the backup's directory.
3. **New server**: copy the backup and restore it.

   ```bash
   scp -rp <old server>:<backup directory> ~/.local/share/memory-hub/backups/
   ./hub.sh restore ~/.local/share/memory-hub/backups/<backup>   # after MEMORY_HUB_NO_BUILD=1 when you sent the images
   ./hub.sh connect --here               # if you use claude-mem on the new server
   ```

4. **Every client**, the old server included: change the `HostName` of `memory-hub` in `~/.ssh/config` to the new server, run `ssh memory-hub` once by hand to confirm the new fingerprint, run `connect`, then `check`. On the old server rename its env file first, or `check` still takes it for the server.
5. **Backups**: add the crontab line on the new server. The client that copies the backups needs no change, unless it is the new server; then choose another one (see [Backup and restore](#backup-and-restore)).
6. When the counts and images are right, wait a few days, then clean up the old server: give its env file its old name back and run `./hub.sh compose down --volumes`. `--volumes` deletes all data on the old server. Then delete its env file, or `check` still takes it for the server. If you do not need its old backups, delete the whole `~/.local/share/memory-hub/backups` directory; deleting only the backups in it leads to a lasting reminder that there is no backup.

Until step 6 you can go back, in this order:

1. New server: run `./hub.sh compose stop app`, then rename the env file.
2. Old server: give the env file its old name back, then run `systemctl --user disable --now memory-hub-tunnel`, `./hub.sh compose start app` and `./hub.sh connect --here`, and put the crontab line back. If the new server used to copy the backups, run the two commands that turn this on again there.
3. The other machines, the new server included: change `HostName` back and run `connect`.

## One hub per person

A hub has one token and one user id. Giving someone the token means sharing one set of memories. When several people use one server, each follows [Getting started](#getting-started) in an account of their own, with a hub and a port of their own:

```bash
MEMORY_HUB_PORT=8790 ./hub.sh init && ./hub.sh up
```

`init` gives each account another Docker project name, so containers, data and backups are separate; `connect` reads the port from the env file. An account that can use Docker can read the others' data, so do this only among people who trust each other; otherwise use separate servers.

## When something is wrong

Run `./hub.sh check` first and do what it says. The two usual repairs can be repeated and delete nothing: `./hub.sh connect` on a client, `./hub.sh up` on the server (with `MEMORY_HUB_NO_BUILD=1` if you sent the images).

| What you see | Cause and what to do |
|---|---|
| The server was restarted | The hub starts and the tunnel reconnects by themselves. If it happened during the few seconds of a backup, the hub can be stopped; run `up` |
| `up` says the port is in use | Someone else's service or this machine's tunnel has it; choose another port or stop the tunnel |
| A message that the token is invalid and to reconnect at cmem.ai | Fixed text of upstream's that does not apply here; run `connect` |
| A machine's memories do not show up elsewhere | Run `check` on that machine; both must use the same hub |
| An image does not open | Run `connect` on the machine that made it, which sends its images again. If there is only a text description, see Images under [Things to know](#things-to-know) |
| You deleted a memory by mistake | The deletion reaches every machine, and only backups up to 7 days old still have it; there is no ready command to get back a single one |

### Reminders

- The hub or the tunnel is down: after 5 failures in a row or 15 minutes, claude-mem itself says so when a session starts. New memories stay on the machine, and are sent within about 10 minutes after the hub is back.
- The token is wrong: claude-mem says so when the next session starts, and sends you to cmem.ai. Run `connect` instead.
- There is no new backup for two days, or the weekly upgrade trial has a result: `notice.py` says so when a Claude Code session starts, if you add it to the `hooks` in `~/.claude/settings.json`. It says nothing on a machine that does not use the hub.

  ```json
  "SessionStart": [
    { "hooks": [ { "type": "command", "command": "\"$HOME\"/memory-hub/notice.py" } ] }
  ]
  ```

## Upgrading

The hub and claude-mem on every machine run the same claude-mem commit, the one in the file `upstream-commit`. Only go forward: claude-mem does not replace a running newer version with an older one.

One machine that can build the image can try the tests with claude-mem's newest release every week. It only reports the result, and changes nothing in use:

```bash
systemctl --user link --force "$PWD/memory-hub-upgrade.service"
systemctl --user enable --force --now "$PWD/memory-hub-upgrade.timer"
```

To upgrade, `git pull` a newer version of this repository, or write another commit to `upstream-commit` yourself. Then:

```bash
test/run.sh          # with upstream's real client: sync, images, backup, restore, a move to an empty hub
./hub.sh backup      # on the server, with the same version of this repository
./hub.sh up
```

Then bring each machine's clone and its claude-mem to the same commit:

```bash
claude plugin marketplace remove thedotmack
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
npx claude-mem restart
```

Finally run `./try-upgrade.sh` on the machine with the weekly trial, to clear its reminder. When upstream changes the image interface, the tests fail; adapt `front.ts` to `src/services/media/cloud.ts`.

## Development

```bash
test/client.sh       # connect, check, the scheduled jobs and the reminder: seconds, no Docker or network
test/run.sh          # the hub with claude-mem's real client: needs Docker, and the network for the first build
```

Both use temporary directories and stay away from a hub that runs on the same machine.

## License

[MIT](LICENSE). The image you build contains code from claude-mem, which is under the Apache License 2.0.
