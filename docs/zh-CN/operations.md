# 日常使用

[English](../operations.md) · [回到 README](../../README.zh-CN.md) · [安装](setup.md)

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

定时任务运行的是链接指向的那个 clone。移动 clone 之后，重新运行这两条命令；开了每周试跑的，[升级](#升级)里的两条也要重新运行；隧道则重新运行 `connect`。

服务器坏了、只剩备份时，在新服务器上先 `init`，再把 env 文件里的 `MEMORY_HUB_USER_ID` 改成备份里 `user-id` 的值（不一致时 restore 会停下），然后 `restore`。各台客户端改好 `HostName`，手动 `ssh memory-hub` 一次确认新指纹，再运行 `connect`。备份之后各台机器自己产生的文字和图片会补上；备份之后删除的记忆和图片会重新出现在服务上，以后新接入的机器也会收到。

如果连备份也没有，仍要保留原来的 user id：在新服务器上 `init` 之后、第一次 `up` 之前，把 env 文件里的 `MEMORY_HUB_USER_ID` 改成任意一台客户端 `~/.claude-mem/.env` 里 `CLAUDE_MEM_CLOUD_SYNC_USER_ID` 的值。换了 user id，claude-mem 17.20.9 及更新的版本不会把已有的记忆发给服务。

### 数据会越来越大吗

备份在服务器上最多 7 份，拷出去的最多 5 份，旧的自动删，但每份都是全量，会随数据变大。服务不会删旧记录：上游的同步日志只增不减，每次修改也算一条。看大小：

```bash
./hub.sh compose exec db psql -U postgres -d hub -c "SELECT kind, count(*), pg_size_pretty(sum(length(body::text))::bigint) FROM sync_ops GROUP BY 1"
df -h ~
```

`work_state` 一天多出几万条就不正常。已知的一个原因是上游的问题：两台机器的 `~/.claude-mem/work-view/human-copy.json`（My Work 自动生成的标题）不一样，互相覆盖，每次都记一条。先停 worker，把各台机器的这个文件改名，再启动。

## 换一台服务器

env 文件一起搬，token 和用户编号就都不变。没有做成一条命令，因为它跨几台机器，中间要人确认。

1. **新服务器**：clone 仓库。它原来是客户端的话，先 `systemctl --user disable --now memory-hub-tunnel`，不然端口被隧道占着；它还负责拷备份的话，再 `systemctl --user disable --now memory-hub-pull.timer`。拷来 env 文件，把项目名改成这个账号的，再准备镜像。Docker 下载不了时，按[服务器的 Docker 下载不了镜像](setup.md#服务器的-docker-下载不了镜像)里的办法传，但这时 `ssh memory-hub` 还是旧服务器，要改成传到新服务器的地址（`ssh <新服务器> docker load`），并且不运行最后的 `up`，否则第 3 步不能恢复：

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
5. **备份**：在新服务器上加 crontab 那一行；拷备份的客户端不用改；新服务器原来就是拷备份的那台时，换一台客户端来拷（见[备份和恢复](#备份和恢复)）。
6. 条数和图片都对了，过几天再清旧服务器：env 文件改回原名，运行 `./hub.sh compose down --volumes`。`--volumes` 会删掉旧服务器上的全部数据。然后删掉它的 env 文件，否则 `check` 仍当它是服务器；旧备份不要了，就把整个 `~/.local/share/memory-hub/backups` 目录删掉，只删里面的备份会一直提醒没有备份。

第 6 步之前都可以退回，按这个顺序：

1. 新服务器：`./hub.sh compose stop app`，再把 env 文件改名。
2. 旧服务器：env 文件改回原名，然后 `systemctl --user disable --now memory-hub-tunnel`、`./hub.sh compose start app`、`./hub.sh connect --here`，并加回 crontab 那一行。原来由新服务器拷备份的，在它上面重新运行[备份和恢复](#备份和恢复)里打开拷贝的两条命令。
3. 其他机器（包括新服务器）：改回 `HostName`，运行 `connect`。

## 出问题时

先运行 `./hub.sh check`，照它说的做。常用的两个修复命令都可以重复运行，不会删数据：客户端 `./hub.sh connect`，服务器 `./hub.sh up`（用传过来的镜像时带 `MEMORY_HUB_NO_BUILD=1`）。

| 现象 | 原因和做法 |
|---|---|
| 服务器重启了 | 服务自己启动，隧道自己重连，不用管。正好在备份那几秒重启时，服务可能停着，运行 `up` |
| `up` 说端口已被占用 | 别人的服务或本机的隧道占着；换端口，或停掉隧道 |
| 提示 token 失效，让你去 cmem.ai 重新连接 | 上游写死的文字，对这里不适用，运行 `connect` |
| 某台机器的记忆别处看不到 | 在那台机器上 `check`；两台机器要连同一个服务 |
| 图片打不开 | 在产生它的机器上运行 `connect`，图片会重发。只有一段文字说明的，见[要注意的](setup.md#要注意的)里的“图片” |
| 误删了记忆 | 删除会同步到所有机器，服务上只有 7 天内的备份里还有；没有现成的命令只找回一条 |

### 提醒

- 服务停了或隧道断了：连续失败 5 次或满 15 分钟后，claude-mem 自己在会话开始时说明原因；满 15 分钟后，下面的 `notice.py` 也会提醒，并给出查原因的命令。期间的新记忆存在本机，恢复后最多约 10 分钟自动补传。
- token 不对：claude-mem 在下一次会话开始时就说明，并让人去 cmem.ai 重新连接；这里要做的是运行 `connect`。
- 同步连续失败满 15 分钟，备份超过两天没有新的，或者有升级试跑的结果：把 `notice.py` 加进 `~/.claude/settings.json` 的 `hooks`，它就在 Claude Code 会话开始时提醒。没接入服务的机器上它什么也不说。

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

升级时用 `git fetch --tags && git checkout vX.Y.Z` 换到本仓库新的 [release](https://github.com/ljishen/memory-hub/releases)（它的说明写着改了什么、还要做什么），或者自己把另一个提交写进 `upstream-commit`，然后：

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
(cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version> && CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js)    # 刚装上的版本号
npx claude-mem restart
```

最后在每周试跑的那台机器上运行 `./try-upgrade.sh` 清掉提醒。上游改了图片接口时测试会失败，照 `src/services/media/cloud.ts` 改 `front.ts`。

## 开发

```bash
test/client.sh       # connect、check、定时任务和提醒：几秒，不用 Docker 和网络
test/run.sh          # 用 claude-mem 真实的客户端测服务：要有 Docker，第一次构建要联网
```

Docker 测试覆盖同版本恢复和从固定的旧提交升级。要验证从自己在用的版本升级，把 `MEMORY_HUB_TEST_FROM` 设为升级前的 claude-mem 提交号。每周试跑会自动传入这个值。升级测试保留原数据卷，用旧客户端读写新服务，再恢复旧备份，让新客户端沿用原来的本地数据库。

两个测试都用临时目录，不碰同一台机器上正在运行的服务。

### 发布版本

`main` 最新的提交在 GitHub 上测试通过后，给它打标签并推送：

```bash
git fetch origin
git tag -a --no-sign vX.Y.Z origin/main    # 会打开编辑器，写更新说明
git push origin vX.Y.Z
```

标签的内容就是更新说明；签名也会混进去，所以加 `--no-sign`。写给运行服务的人看：对他们来说改了什么，要做什么。说明用英文，用列表，不用标题：git 会删掉以 `#` 开头的行。GitHub 上的 workflow 会再跑一遍测试，补上 claude-mem 的版本，然后发布。

版本号看升级时要人做什么：

- **X**：要做[升级](#升级)以外的步骤。
- **Y**：有新功能，或换了 claude-mem 的版本。
- **Z**：只有修复。

推送过的标签不要移动，也不要重用：别人可能已经取走，测试跑的也是旧的提交。发下一个版本号。如果 workflow 是因为网络之类的临时原因失败，重新运行它就行。
