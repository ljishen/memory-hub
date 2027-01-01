# Running it

[中文](zh-CN/operations.md) · [Back to the README](../README.md) · [Setting up](setup.md)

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

If the server is lost and only a backup is left: run `init` on a new server, set `MEMORY_HUB_USER_ID` in its env file to the value in the backup's `user-id` (restore stops when they differ), and run `restore`. On each client, change `HostName`, run `ssh memory-hub` once by hand to confirm the new fingerprint, and run `connect`. Text and images the machines made after the backup are sent again; memories and images deleted after the backup come back on the hub, and machines connected later receive them.

If no backup is left either, still keep the user id: after `init` on the new server and before the first `up`, set `MEMORY_HUB_USER_ID` in its env file to the `CLAUDE_MEM_CLOUD_SYNC_USER_ID` in any client's `~/.claude-mem/.env`. Under a new user id, claude-mem 17.20.9 and newer keep the memories they already have back from the hub.

### Does the data keep growing?

There are at most 7 backups on the server and 5 on the client that copies them, and older ones are deleted, but each is a full copy and grows with the data. The hub never deletes old records: upstream's sync log is append-only, and every change is an entry. To see the size:

```bash
./hub.sh compose exec db psql -U postgres -d hub -c "SELECT kind, count(*), pg_size_pretty(sum(length(body::text))::bigint) FROM sync_ops GROUP BY 1"
df -h ~
```

Tens of thousands of new `work_state` entries a day are not normal. One known cause is upstream's: when `~/.claude-mem/work-view/human-copy.json` (the generated titles of My Work) differs between two machines, they keep overwriting each other's, one entry each time. Stop the workers, rename that file on every machine, and start them again.

## Moving to another server

The env file moves too, so the token and the user id stay the same. This is not a single command, because it spans several machines and you have to confirm things on the way.

1. **New server**: clone the repository. If the machine was a client, first run `systemctl --user disable --now memory-hub-tunnel`, or the tunnel holds the port, and if it copied the backups, also `systemctl --user disable --now memory-hub-pull.timer`. Copy the env file, set the project name to this account's, and prepare the images. If its Docker cannot download, send the images as described in [When the server's Docker cannot download images](setup.md#when-the-servers-docker-cannot-download-images), with two differences: `ssh memory-hub` is still the old server, so load them with `ssh <new server> docker load`; and leave out the final `up`, or step 3 cannot restore.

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

## When something is wrong

Run `./hub.sh check` first and do what it says. The two usual repairs can be repeated and delete nothing: `./hub.sh connect` on a client, `./hub.sh up` on the server (with `MEMORY_HUB_NO_BUILD=1` if you sent the images).

| What you see | Cause and what to do |
|---|---|
| The server was restarted | The hub starts and the tunnel reconnects by themselves. If it happened during the few seconds of a backup, the hub can be stopped; run `up` |
| `up` says the port is in use | Someone else's service or this machine's tunnel has it; choose another port or stop the tunnel |
| A message that the token is invalid and to reconnect at cmem.ai | Fixed text of upstream's that does not apply here; run `connect` |
| A machine's memories do not show up elsewhere | Run `check` on that machine; both must use the same hub |
| An image does not open | Run `connect` on the machine that made it, which sends its images again. If there is only a text description, see Images under [Things to know](setup.md#things-to-know) |
| You deleted a memory by mistake | The deletion reaches every machine, and only backups up to 7 days old still have it; there is no ready command to get back a single one |

### Reminders

- The hub or the tunnel is down: after 5 failures in a row or 15 minutes, claude-mem itself says so when a session starts, and so does `notice.py` (below) after 15 minutes, with the command that finds the cause. New memories stay on the machine, and are sent within about 10 minutes after the hub is back.
- The token is wrong: claude-mem says so when the next session starts, and sends you to cmem.ai. Run `connect` instead.
- The sync has failed for 15 minutes, there is no new backup for two days, or the weekly upgrade trial has a result: `notice.py` says so when a Claude Code session starts, if you add it to the `hooks` in `~/.claude/settings.json`. It says nothing on a machine that does not use the hub.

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

To upgrade, check out a newer [release](https://github.com/ljishen/memory-hub/releases) of this repository with `git fetch --tags && git checkout vX.Y.Z` (its notes say what changed and what else to do), or write another commit to `upstream-commit` yourself. Then:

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
(cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version> && CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js)    # the version just installed
npx claude-mem restart
```

Finally run `./try-upgrade.sh` on the machine with the weekly trial, to clear its reminder. When upstream changes the image interface, the tests fail; adapt `front.ts` to `src/services/media/cloud.ts`.

## Development

```bash
test/client.sh       # connect, check, the scheduled jobs and the reminder: seconds, no Docker or network
test/run.sh          # the hub with claude-mem's real client: needs Docker, and the network for the first build
```

The Docker test runs both a same-version restore and an upgrade from a fixed earlier claude-mem commit. Set `MEMORY_HUB_TEST_FROM` to the commit you run before upgrading to test that path. The weekly trial supplies it automatically. The upgrade keeps the volumes, checks the old client against the new hub, then restores the old backup and upgrades the clients on their existing databases.

Both use temporary directories and stay away from a hub that runs on the same machine.

### Releasing

When the tests of the newest commit on `main` have passed on GitHub, tag it and push the tag:

```bash
git fetch origin
git tag -a --no-sign vX.Y.Z origin/main    # opens an editor for the release notes
git push origin vX.Y.Z
```

The tag's message becomes the release notes; a signature would end up in them, hence `--no-sign`. Write for the people who run a hub: what changed for them, and what they must do. Use lists, not headings: git drops lines that start with `#`. The workflow runs the tests again, adds the claude-mem version and publishes the release.

Choose the number by what an upgrade asks of people:

- **X**: a step beyond those under [Upgrading](#upgrading).
- **Y**: a new feature, or another claude-mem version.
- **Z**: only fixes.

Never move or reuse a pushed tag: people may have it already, and the tests ran on the old commit. Release the next number instead. If the workflow failed for a passing reason such as the network, rerun it.
