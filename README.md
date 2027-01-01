<p align="center"><img src="assets/logo.svg" width="112" alt="memory-hub logo: a small house joined to three machines"></p>
<h1 align="center">memory-hub</h1>
<p align="center"><b>Your AI agent's memory, on every machine you use, kept on a server you own.</b></p>
<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="docs/setup.md">Setup guide</a> ·
  <a href="docs/operations.md">Running it</a> ·
  <a href="README.zh-CN.md">中文</a>
</p>
<p align="center">
  <a href="https://github.com/ljishen/memory-hub/actions/workflows/tests.yml"><img src="https://github.com/ljishen/memory-hub/actions/workflows/tests.yml/badge.svg?branch=main" alt="Test status"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-14B8A6" alt="License: MIT"></a>
</p>

<p align="center"><img src="assets/journey.svg" width="860" alt="On Monday you tell the agent on your laptop that the tests fail unless Redis is running. The memory goes through your own server. On Tuesday the agent on your desktop starts Redis before it runs the tests."></p>

[claude-mem](https://github.com/thedotmack/claude-mem) gives AI coding agents such as Claude Code a long-term memory. memory-hub is the server that keeps this memory the same on all your machines.

- **Learn once, know everywhere.** Memories, to-do lists and images reach your other machines by themselves.
- **Yours.** They sync through your own server over ssh, in place of claude-mem's paid cloud service, cmem.ai.
- **Works offline.** Each machine has its own copy. What it learns while the server is away is sent later.

## Is it for you?

| You need | Good to know |
|---|---|
| A Linux machine that stays on, with Docker: the **server** | One hub is for one person; [several people](docs/setup.md#one-hub-per-person) each run their own |
| Linux machines where you use claude-mem: the **clients** | macOS is [untested and set up by hand](docs/setup.md#things-to-know) |
| ssh from each client to the server | There is [no web page for your phone](docs/operations.md#looking-at-memories-and-rules), as cmem.ai has |

## Quick start

### Let your agent do it

Paste this into Claude Code, or another agent that can run commands:

```text
Set up memory-hub for me: https://github.com/ljishen/memory-hub
1. Read README.md and docs/setup.md there in full before you run anything.
2. Ask me which machine is the server, which account on it to use, and which machines are clients.
3. Before you change a machine, look for what docs/setup.md warns about: a claude-mem newer than
   memory-hub's, an http_proxy, other users on the machine, and cmem.ai, as the model
   provider or for sync. Tell me what you find. Where cmem.ai did the sync, I close every agent
   and run the commands myself in a terminal.
4. Let me confirm the server's ssh fingerprint myself. Never print the token.
5. After installing claude-mem, run its image self-test. Finish with ./hub.sh check on every machine, and show me the result.
```

### Or do it yourself

> [!IMPORTANT]
> Read [Things to know](docs/setup.md#things-to-know) first if a machine uses a proxy or has users you do not trust, and [Machines that used cmem.ai](docs/setup.md#machines-that-used-cmemai) if yours did. If claude-mem is already installed, step 1 keeps your memories but resets the plugin's options.

**1. On every machine**, get memory-hub:

```bash
git clone https://github.com/ljishen/memory-hub.git && cd memory-hub
```

Compare your claude-mem's version with the one memory-hub works with:

```bash
claude plugin list | grep -A1 claude-mem@    # yours; nothing when it is not installed
curl -fsSL "https://raw.githubusercontent.com/thedotmack/claude-mem/$(./hub.sh commit)/package.json" | grep '"version"'    # memory-hub's
```

If yours is newer, stop here and follow [the setup guide](docs/setup.md#getting-started): claude-mem does not go back to an older version. Otherwise install memory-hub's version:

```bash
claude plugin marketplace remove thedotmack    # an error here is fine: it was not installed
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
(cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version> && CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js)    # the version just installed
```

The last line installs the plugin's own dependencies. A claude-mem that starts without them keeps no images until it is restarted.

Then run the image self-test (*Images* under [Things to know](docs/setup.md#things-to-know)) and come back to this directory. If it fails, claude-mem keeps only a text description of each image until you repair it.

**2. On the server**, start the hub and make a first backup:

```bash
./hub.sh init && ./hub.sh up
./hub.sh connect --here    # only if you also use claude-mem on the server
./hub.sh backup
```

Keep a copy of `~/.config/memory-hub/env` in your password manager. It holds the hub's token.

**3. On each client**, tell ssh where the server is, in `~/.ssh/config`:

```
Host memory-hub
  HostName <the server's address>
  User <your account there>
```

Run `ssh memory-hub` once and confirm that the fingerprint it shows is your server's. It must log in without a password. Then:

```bash
./hub.sh connect
```

**4. On any machine**, check that it works:

```console
$ ./hub.sh check
ok   claude-mem's settings point to the hub
ok   the hub answers on http://127.0.0.1:8787
ok   hub build: <version> (<commit>)
ok   the claude-mem worker answers
ok   worker version: <version> (hub: <version>)
ok   the worker uses these settings
ok   sync: current
     waiting to be sent: 0 records
ok   records set aside because they do not sync: 0
```

The hub reports the upstream commit baked into its image. The worker reports only its running version number.

A line that starts with `BAD` is followed by what to do. On the server, `check` also shows the containers and the backup. Just after a start, a backup or `connect`, wait a little and run it again: containers can still be `starting`, and `sync` can need a few minutes. Now set up the [daily backup](docs/operations.md#backup-and-restore).

## Find your way

| I want to | Read |
|---|---|
| Know what each setup step does, or handle a special case | [Setting up](docs/setup.md) |
| Fix a problem | [When something is wrong](docs/operations.md#when-something-is-wrong) |
| Back up, or restore a backup | [Backup and restore](docs/operations.md#backup-and-restore) |
| Upgrade | [Upgrading](docs/operations.md#upgrading) |
| Move to another server | [Moving to another server](docs/operations.md#moving-to-another-server) |
| Look inside, or change the code | [How it is built](docs/setup.md#how-it-is-built), [Development](docs/operations.md#development) |

## License

[MIT](LICENSE). The image you build contains code from claude-mem, which is under the Apache License 2.0. This project is not affiliated with claude-mem or cmem.ai.
