# memory-hub

[English](README.md)

自建的 [claude-mem](https://github.com/thedotmack/claude-mem) 同步服务，代替 cmem.ai 的 Cloud Sync：各台机器的记忆、待办和图片经它同步。一套服务给一个人用（几个人用见“每人一套”），不改 claude-mem 的源码。本项目和 claude-mem、cmem.ai 没有隶属关系。

```
claude-mem（每台机器）──> 127.0.0.1:8787 ──ssh 隧道──> front（8787）─┬─ /v1/sync/*  ─> 上游的 sync-api ─> Postgres
                                                               └─ 图片接口    ─> images 卷
```

`front/front.ts` 是我们自己写的部分：核对 token、替 cmem.ai 给 sync-api 回执、收发图片（上游没有公开图片服务端，接口照客户端 `src/services/media/cloud.ts` 实现）。sync-api 和图片转换代码构建时从上游固定的那个提交取（`hub.sh commit` 打印它）。

## 从零开始

两种机器：**服务器**运行 memory-hub，要有 Docker（带 compose 和 buildx），能一直开着；**客户端**是你用 agent 的机器，数量不限，服务器自己也可以是。

脚本在 Linux 上用。每台机器都要有 bash、python3（3.8 以上）、curl、本仓库的 clone 和已经能用的 claude-mem，版本和服务一致；服务器和拷备份的机器还要有 rsync。下面的命令都在 clone 里运行。

```bash
git clone https://github.com/ljishen/memory-hub.git && cd memory-hub
```

claude-mem 不会退回旧版本。你的版本比 `upstream-commit` 里的新时，先把你那个版本的提交写进每个 clone 的这个文件，运行一次 `test/run.sh`，再往下做（见“升级”）。

```bash
claude plugin marketplace remove thedotmack      # 以前加过才需要；没加过会报错，没有影响
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
```

移除插件市场会一并移除 claude-mem 插件和它保存的插件选项，最后一条命令再装回来；记忆在 `~/.claude-mem`，不受影响。

**1. 服务器**，一行部署：

```bash
./hub.sh init && ./hub.sh up
```

`init` 生成 `~/.config/memory-hub/env`（token、数据库密码）。它不进仓库，也不在备份里，自己另存一份到密码管理器；丢了可以重新生成，但用户编号要和备份一致。8787 端口有人用时，第一次写成 `MEMORY_HUB_PORT=8790 ./hub.sh init`。

服务器自己也用 claude-mem 时，再运行 `./hub.sh connect --here`。然后按“备份和恢复”一节加上每天的备份。

**2. 每台客户端**：先在 `~/.ssh/config` 里加一段，让 `ssh memory-hub` 不用输密码就能登录到服务器上运行服务的那个账号：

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

每行是 `ok` 或 `BAD`，`BAD` 下面写着怎么办。刚接入时 `sync` 可能是 `unknown` 或 `catching-up`，等待发送的条数会慢慢变成 0。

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
- **图片**：claude-mem 17.20.1 安装时漏掉了图片库在你的平台上的二进制包，结果每张图片只留下一段文字说明。看一台机器有没有这个问题，运行它的自检：

  ```bash
  cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version>
  ~/.bun/bin/bun --no-install scripts/worker-service.cjs media-smoke
  ```

  报 `failed` 就在同一个目录里补上。claude-mem 每次更新后都要再补一次：

  ```bash
  T=$(mktemp -d)
  npm install --prefix "$T" "sharp@$(node -p 'require("./node_modules/sharp/package.json").version')"
  mkdir -p node_modules/@img && cp -a "$T/node_modules/@img/." node_modules/@img/
  npx claude-mem restart
  ```

- **新机器收到什么**：服务上有的全部记忆。从没接入过的旧机器上的记忆不在其中。

### 原来用 cmem.ai 的机器

如果某台机器的 claude-mem 还用着 cmem.ai 的模型网关（模型地址是 `https://cmem.ai/api/inference/v1`），先在 claude-mem 的设置里换一个模型服务：接入 memory-hub 后，claude-mem 不再把密钥发给那个网关，也就不会产生新记忆。

也是运行 `connect`，每台原来的机器都要接入：每台机器只重发自己产生的记忆，上游排除的早期记录和别的机器传来的副本不会重发。接入后核对条数，缺的用上游的导出、导入脚本补。订阅到期前先别删 cmem.ai 上的数据；产生图片的机器如果已经不在了，要在到期前从 cmem.ai 取回图片。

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

## 看记忆、管规则

memory-hub 没有自己的网页。每台机器的 claude-mem 自带网页，`npx claude-mem status` 显示它的端口，打开 `http://127.0.0.1:<端口>/`：My Rules 里开关、修改规则，Memory（`/viewer`）里搜索记忆。它读本机的数据库，服务停着也能用。

离开 cmem.ai 后没有的：用手机或别的浏览器看 `cmem.ai/work`、把关注方向分享给别人、TeamBrain、claude.ai 的记忆连接器、实时推送（这里每 30 秒取一次）。

## 备份和恢复

```bash
./hub.sh backup                # 停写几秒，存到 ~/.local/share/memory-hub/backups/，留最近 7 份，名字是 UTC 时间
./hub.sh restore <备份目录>     # 代替第一次 up，不能用在启动过的服务上
```

每天自动备份，在服务器上加进 `crontab -e`（按 clone 的实际位置改）。时间按服务器的时区算，关着机的那天不补：

```
0 4 * * * $HOME/memory-hub/hub.sh backup >/dev/null
```

备份在同一块盘上，所以要有一台客户端每天拷一份，存在它自己的同一个目录，留最近 5 份。只要一台开着就够；哪台开了，别的机器不知道，在开了的那台上 `check` 会多一行备份的情况。时间在 `memory-hub-pull.timer` 里，按这台机器的时区算，要晚于服务器的备份。关着机时不拷，开机后补一次：

```bash
systemctl --user link --force "$PWD/memory-hub-pull.service"
systemctl --user enable --force --now "$PWD/memory-hub-pull.timer"
```

定时任务运行的是链接指向的那个 clone。移动 clone 之后，重新运行这两条命令；开了每周试跑的，“升级”里的两条也要重新运行；隧道则重新运行 `connect`。

服务器坏了、只剩备份时，在新服务器上先 `init`，再把 env 文件里的 `MEMORY_HUB_USER_ID` 改成备份里 `user-id` 的值（不一致时 restore 会停下），然后 `restore`。各台客户端改好 `HostName`，手动 `ssh memory-hub` 一次确认新指纹，再运行 `connect`。备份之后各台机器自己产生的文字和图片会补上；备份之后删除的图片会重新出现在服务上。

### 数据会越来越大吗

备份在服务器上最多 7 份，拷出去的最多 5 份，旧的自动删，但每份都是全量，会随数据变大。服务不会删旧记录：上游的同步日志只增不减，每次修改也算一条。看大小：

```bash
./hub.sh compose exec db psql -U postgres -d hub -c "SELECT kind, count(*), pg_size_pretty(sum(length(body::text))::bigint) FROM sync_ops GROUP BY 1"
df -h ~
```

`work_state` 一天多出几万条就不正常。已知的一个原因是上游的问题：两台机器的 `~/.claude-mem/work-view/human-copy.json`（My Work 自动生成的标题）不一样，互相覆盖，每次都记一条。先停 worker，把各台机器的这个文件改名，再启动。

## 换一台服务器

env 文件一起搬，token 和用户编号就都不变。没有做成一条命令，因为它跨几台机器，中间要人确认。

1. **新服务器**：clone 仓库。它原来是客户端的话，先 `systemctl --user disable --now memory-hub-tunnel`，不然端口被隧道占着；它还负责拷备份的话，再 `systemctl --user disable --now memory-hub-pull.timer`。拷来 env 文件，把项目名改成这个账号的，再准备镜像。Docker 下载不了时，按上面的办法传，但这时 `ssh memory-hub` 还是旧服务器，要改成传到新服务器的地址（`ssh <新服务器> docker load`），并且不运行最后的 `up`，否则第 3 步不能恢复：

   ```bash
   mkdir -p -m 700 ~/.config/memory-hub ~/.local/share/memory-hub/backups
   scp -p <旧服务器>:.config/memory-hub/env ~/.config/memory-hub/
   sed -i '/^MEMORY_HUB_PROJECT=/d' ~/.config/memory-hub/env
   echo "MEMORY_HUB_PROJECT=memory-hub-u$(id -u)" >> ~/.config/memory-hub/env
   ./hub.sh build               # 传镜像的不用这一行
   ```

2. **旧服务器**：先删掉 crontab 里每天备份那一行（它做完备份会启动服务），再运行 `./hub.sh backup --last`。备份后服务保持停止，不再收新数据；这期间各台机器的记忆先留在本机。它打印出备份目录。
3. **新服务器**：拷来备份并恢复。

   ```bash
   scp -rp <旧服务器>:<备份目录> ~/.local/share/memory-hub/backups/
   ./hub.sh restore ~/.local/share/memory-hub/backups/<备份名>   # 传镜像的前面加 MEMORY_HUB_NO_BUILD=1
   ./hub.sh connect --here      # 新服务器自己也用 claude-mem 时
   ```

4. **每台客户端**（包括旧服务器）：把 `~/.ssh/config` 里 `memory-hub` 的 `HostName` 改成新服务器，手动 `ssh memory-hub` 一次确认新指纹，运行 `connect`，再 `check`。旧服务器先把自己的 env 文件改名，否则 `check` 仍当它是服务器。
5. **备份**：在新服务器上加 crontab 那一行；拷备份的客户端不用改；新服务器原来就是拷备份的那台时，换一台客户端来拷（见“备份和恢复”）。
6. 条数和图片都对了，过几天再清旧服务器：env 文件改回原名，运行 `./hub.sh compose down --volumes`。`--volumes` 会删掉旧服务器上的全部数据。然后删掉它的 env 文件，否则 `check` 仍当它是服务器；旧备份不要了，就把整个 `~/.local/share/memory-hub/backups` 目录删掉，只删里面的备份会一直提醒没有备份。

第 6 步之前都可以退回，按这个顺序：

1. 新服务器：`./hub.sh compose stop app`，再把 env 文件改名。
2. 旧服务器：env 文件改回原名，然后 `systemctl --user disable --now memory-hub-tunnel`、`./hub.sh compose start app`、`./hub.sh connect --here`，并加回 crontab 那一行。原来由新服务器拷备份的，在它上面重新运行“备份和恢复”里打开拷贝的两条命令。
3. 其他机器（包括新服务器）：改回 `HostName`，运行 `connect`。

## 每人一套

一套服务只有一个 token 和一个用户编号，把 token 给别人就是共用同一份记忆。几个人用同一台服务器时，每人用自己的系统账号、自己的一套服务，照“从零开始”做，端口各选一个：

```bash
MEMORY_HUB_PORT=8790 ./hub.sh init && ./hub.sh up
```

`init` 按账号起不同的 Docker 项目名，容器、数据、备份互不相干；客户端的 `connect` 从 env 文件读到端口。能用 Docker 的账号能读到别人的数据，所以只适合互相信任的人；不行就各用各的服务器。

## 出问题时

先运行 `./hub.sh check`，照它说的做。常用的两个修复命令都可以重复运行，不会删数据：客户端 `./hub.sh connect`，服务器 `./hub.sh up`（用传过来的镜像时带 `MEMORY_HUB_NO_BUILD=1`）。

| 现象 | 原因和做法 |
|---|---|
| 服务器重启了 | 服务自己启动，隧道自己重连，不用管。正好在备份那几秒重启时，服务可能停着，运行 `up` |
| `up` 说端口已被占用 | 别人的服务或本机的隧道占着；换端口，或停掉隧道 |
| 提示 token 失效，让你去 cmem.ai 重新连接 | 上游写死的文字，对这里不适用，运行 `connect` |
| 某台机器的记忆别处看不到 | 在那台机器上 `check`；两台机器要连同一个服务 |
| 图片打不开 | 在产生它的机器上运行 `connect`，图片会重发。只有一段文字说明的，见“要注意的”里的“图片” |
| 误删了记忆 | 删除会同步到所有机器，服务上只有 7 天内的备份里还有；没有现成的命令只找回一条 |

### 提醒

- 服务停了或隧道断了：连续失败 5 次或满 15 分钟后，claude-mem 自己在会话开始时说明原因。期间的新记忆存在本机，恢复后最多约 10 分钟自动补传。
- token 不对：claude-mem 在下一次会话开始时就说明，并让人去 cmem.ai 重新连接；这里要做的是运行 `connect`。
- 备份超过两天没有新的，或者有升级试跑的结果：把 `notice.py` 加进 `~/.claude/settings.json` 的 `hooks`，它就在 Claude Code 会话开始时提醒。没接入服务的机器上它什么也不说。

  ```json
  "SessionStart": [
    { "hooks": [ { "type": "command", "command": "\"$HOME\"/memory-hub/notice.py" } ] }
  ]
  ```

## 升级

服务和各台机器的 claude-mem 用同一个上游提交，写在 `upstream-commit` 文件里。只往前升：claude-mem 不会用旧版本替换正在运行的新版本。

可以让一台能构建镜像的机器每周用上游最新的正式版试跑测试，只报告结果，不动正在用的版本：

```bash
systemctl --user link --force "$PWD/memory-hub-upgrade.service"
systemctl --user enable --force --now "$PWD/memory-hub-upgrade.timer"
```

升级时 `git pull` 本仓库的新版本，或者自己把另一个提交写进 `upstream-commit`，然后：

```bash
test/run.sh          # 用上游真实的客户端代码测同步、图片、备份、恢复、换到空服务
./hub.sh backup      # 在服务器上，用同一个版本的本仓库
./hub.sh up
```

再把每台机器的 clone 和 claude-mem 带到同一个提交：

```bash
claude plugin marketplace remove thedotmack
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
npx claude-mem restart
```

最后在每周试跑的那台机器上运行 `./try-upgrade.sh` 清掉提醒。上游改了图片接口时测试会失败，照 `src/services/media/cloud.ts` 改 `front.ts`。

## 开发

```bash
test/client.sh       # connect、check、定时任务和提醒：几秒，不用 Docker 和网络
test/run.sh          # 用 claude-mem 真实的客户端测服务：要有 Docker，第一次构建要联网
```

两个测试都用临时目录，不碰同一台机器上正在运行的服务。

## 许可证

[MIT](LICENSE)。构建出的镜像里有 claude-mem 的代码，它用的是 Apache License 2.0。
