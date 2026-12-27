# 安装

[English](../setup.md) · [回到 README](../../README.zh-CN.md) · [日常使用](operations.md)

完整的安装说明，包括 README 的简短步骤里省略的内容。

## 从零开始

两种机器：**服务器**运行 memory-hub，要有 Docker（带 compose 和 buildx），能一直开着；**客户端**是你用 agent 的机器，数量不限，服务器自己也可以是。

脚本在 Linux 上用。每台机器都要有 bash、python3（3.8 以上）、curl、本仓库的 clone 和已经能用的 claude-mem，版本和服务一致；服务器和拷备份的机器还要有 rsync。下面的命令都在 clone 里运行。

```bash
git clone https://github.com/ljishen/memory-hub.git && cd memory-hub
```

claude-mem 不会退回旧版本。你的版本比 `upstream-commit` 里的新时（比较的命令在 [README](../../README.zh-CN.md#自己动手)），先把你那个版本的提交写进每个 clone 的这个文件，运行一次 `test/run.sh`，再往下做（见[升级](operations.md#升级)）。

用过 cmem.ai 的机器，运行下面的命令之前先看[原来用 cmem.ai 的机器](#原来用-cmemai-的机器)。

```bash
claude plugin marketplace remove thedotmack      # 以前加过才需要；没加过会报错，没有影响
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
(cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version> && CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js)    # 刚装上的版本号
```

移除插件市场会一并移除 claude-mem 插件和它保存的插件选项，第三条命令再装回来，最后一条安装插件自己的依赖：claude-mem 启动时如果还没有这些依赖，到下次重启之前都存不下图片。记忆在 `~/.claude-mem`，不受影响。

**1. 服务器**，一行部署：

```bash
./hub.sh init && ./hub.sh up
```

`init` 生成 `~/.config/memory-hub/env`（token、数据库密码）。它不进仓库，也不在备份里，自己另存一份到密码管理器；丢了可以重新生成，但用户编号要和备份一致。8787 端口有人用时，第一次写成 `MEMORY_HUB_PORT=8790 ./hub.sh init`。

服务器自己也用 claude-mem 时，再运行 `./hub.sh connect --here`。再运行一次 `./hub.sh backup`，否则 `check` 会报 `BAD  no backup`；然后按[备份和恢复](operations.md#备份和恢复)加上每天的备份。

**2. 每台客户端**：先看[要注意的](#要注意的)里“代理”和“同机的其他人”两条。然后在 `~/.ssh/config` 里加一段，让 `ssh memory-hub` 不用输密码就能登录到服务器上运行服务的那个账号：

```
Host memory-hub
  HostName <服务器地址>
  User <账号>
```

手动 `ssh memory-hub` 一次，确认服务器指纹，然后一行接入：

```bash
./hub.sh connect
```

**3. 检查**，在哪台机器上都行：

```bash
./hub.sh check
```

每行是 `ok` 或 `BAD`，`BAD` 下面写着怎么办。刚启动或刚备份后的几秒，容器可能是 `starting`。刚接入时 `sync` 可能是 `unknown` 或 `catching-up`，等待发送的条数会慢慢变成 0。

### connect 做了什么

建隧道（用户级 systemd 服务 `memory-hub-tunnel`），确认服务认这个 token，把下面五行写进 `~/.claude-mem/.env`（只有本人可读，原有的其他行不动），重启 claude-mem 的 worker（它在后台记录和同步记忆），再把本机产生的图片重发一遍。可以重复运行。

```
CLAUDE_MEM_CLOUD_SYNC_HUB_URL=http://127.0.0.1:8787
CLAUDE_MEM_CLOUD_SYNC_TOKEN=<MEMORY_HUB_TOKEN>
CLAUDE_MEM_CLOUD_SYNC_USER_ID=<MEMORY_HUB_USER_ID>
CLAUDE_MEM_CLOUD_SYNC_KEEP_PULLING=true
CMEM_PRO_ORIGIN=http://127.0.0.1:8787
```

最后一行管图片，缺了它图片会发往 cmem.ai。这些值优先于 claude-mem 的 `settings.json`。退出 memory-hub：删掉这五行，运行 `npx claude-mem stop` 和 `npx claude-mem start`；本机的记忆都还在，之后用 `settings.json` 里的服务。

### 要注意的

- **代理**：设了 `http_proxy` 的机器，`no_proxy` 里必须有 `127.0.0.1`，否则请求连同 token 会明文发给代理。`connect` 会检查当前 shell；启动 agent 的环境也要一样。
- **同机的其他人**：服务或隧道停着时，机器上谁都能占用这个端口，收到 token。服务器上能用 Docker 的人能读到全部记忆。只在信得过的机器上用。
- **退出登录**：用户级服务在最后一个会话退出后停止，隧道也就断了。只用 ssh 登录的机器运行一次 `loginctl enable-linger`。断开时记忆先留在本机，连上后补传。
- **没有 systemd 的机器**（如 macOS）：`connect` 用不了。自己保持 `ssh -N -L 127.0.0.1:8787:127.0.0.1:8787 memory-hub`，手动写上面五行，运行 `npx claude-mem stop` 和 `npx claude-mem start`，再运行一次 `./requeue-images.py` 重发图片。这种用法没有测过。
- **图片**：claude-mem 加载不了图片库时，每张图片只留下一段文字说明。看一台机器有没有这个问题，运行它的自检：

  ```bash
  cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version>
  ~/.bun/bin/bun --no-install scripts/worker-service.cjs media-smoke
  ```

  报 `failed` 就在同一个目录里重新安装插件的依赖：

  ```bash
  rm -rf node_modules
  CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js
  npx claude-mem restart
  ```

  用过 cmem.ai、还没接入的机器不要运行最后一行，`connect` 会重新启动 claude-mem。

- **新机器收到什么**：服务上有的全部记忆。从没接入过的旧机器上的记忆不在其中。

### 原来用 cmem.ai 的机器

如果某台机器的 claude-mem 还用着 cmem.ai 的模型网关（模型地址是 `https://cmem.ai/api/inference/v1`），先在 claude-mem 的设置里换一个模型服务：接入 memory-hub 后，claude-mem 不再把密钥发给那个网关，也就不会产生新记忆。

也是运行 `connect`，每台原来的机器都要接入，而且要赶在 17.20.9 或更新的 claude-mem 第一次带着 cmem.ai 的设置运行之前：从那时起，claude-mem 不再把一个账号下产生的记忆发给别的账号，`connect` 一条也不会重发。所以先关掉这台机器上所有 AI 助手，在普通终端里运行 `npx claude-mem stop`，装上本仓库用的 claude-mem 版本，运行 `connect`，然后才重新打开 AI 助手。这样的版本已经带着 cmem.ai 的设置运行过的机器，`connect` 发不出旧记忆：在那台机器上用上游的脚本导出，再到一台已接入、而且这样的版本从没带着 cmem.ai 的设置运行过的机器上导入。之后那台旧机器上，这些记忆会显示两份。

每台机器只重发自己产生的记忆，上游排除的早期记录和别的机器传来的副本不会重发。接入后核对条数，缺的用上游的导出、导入脚本补。订阅到期前先别删 cmem.ai 上的数据；产生图片的机器如果已经不在了，要在到期前从 cmem.ai 取回图片。

### 服务器的 Docker 下载不了镜像

例如没有给它配代理，而配代理要重启 Docker。在另一台机器上构建再传过去，升级时也一样：

```bash
# 服务器上：看项目名；没有这一行就是 memory-hub
./hub.sh init; grep PROJECT ~/.config/memory-hub/env
# 能下载的机器上：
export MEMORY_HUB_PROJECT=<上面的项目名>
export MEMORY_HUB_ENV=$(mktemp -u)               # 构建只要有 env 文件，不用正式的密钥
./hub.sh init && ./hub.sh build && rm "$MEMORY_HUB_ENV"
docker pull postgres:17-alpine
docker save "$MEMORY_HUB_PROJECT-app" postgres:17-alpine | gzip | ssh memory-hub docker load
# 服务器上：
MEMORY_HUB_NO_BUILD=1 ./hub.sh up       # restore 也要带这个变量
```

## 每人一套

一套服务只有一个 token 和一个用户编号，把 token 给别人就是共用同一份记忆。几个人用同一台服务器时，每人用自己的系统账号、自己的一套服务，照[从零开始](#从零开始)做，端口各选一个：

```bash
MEMORY_HUB_PORT=8790 ./hub.sh init && ./hub.sh up
```

`init` 按账号起不同的 Docker 项目名，容器、数据、备份互不相干；客户端的 `connect` 从 env 文件读到端口。能用 Docker 的账号能读到别人的数据，所以只适合互相信任的人；不行就各用各的服务器。

## 内部结构

```
claude-mem（每台机器）──> 127.0.0.1:8787 ──ssh 隧道──> front（8787）─┬─ /v1/sync/*  ─> 上游的 sync-api ─> Postgres
                                                               └─ 图片接口    ─> images 卷
```

不改 claude-mem 的源码。`front/front.ts` 是我们自己写的部分：核对 token、替 cmem.ai 给 sync-api 回执、收发图片（上游没有公开图片服务端，接口照客户端 `src/services/media/cloud.ts` 实现）。sync-api 和图片转换代码构建时从上游固定的那个提交取（`hub.sh commit` 打印它）。
