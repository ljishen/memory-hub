<p align="center"><img src="assets/logo.svg" width="112" alt="memory-hub 标志：一座小房子连着三台机器"></p>
<h1 align="center">memory-hub</h1>
<p align="center"><b>让 AI 助手的记忆跟着你走到每台电脑，数据放在你自己的服务器上。</b></p>
<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="docs/zh-CN/setup.md">安装说明</a> ·
  <a href="docs/zh-CN/operations.md">日常使用</a> ·
  <a href="README.md">English</a>
</p>
<p align="center">
  <a href="https://github.com/ljishen/memory-hub/actions/workflows/tests.yml"><img src="https://github.com/ljishen/memory-hub/actions/workflows/tests.yml/badge.svg?branch=main" alt="测试状态"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-14B8A6" alt="许可证：MIT"></a>
</p>

<p align="center"><img src="assets/journey.zh-CN.svg" width="860" alt="周一，你在笔记本上告诉 AI 助手：不启动 Redis，测试就会失败。这条记忆经过你自己的服务器。周二，台式机上的 AI 助手会先启动 Redis 再跑测试。"></p>

[claude-mem](https://github.com/thedotmack/claude-mem) 给 Claude Code 这类 AI 编程助手加上长期记忆。memory-hub 是一个服务器程序，让你所有电脑上的这份记忆保持一致。

- **教一次，处处都会。** 记忆、待办和图片自动同步到你的其他电脑。
- **数据归你。** 同步走 ssh，经过你自己的服务器，代替 claude-mem 的付费云服务 cmem.ai。
- **断网也能用。** 每台电脑都有完整的一份；服务器不在线时记下的内容，连上后补传。

## 适合你吗

| 你需要 | 事先知道 |
|---|---|
| 一台一直开着、装了 Docker 的 Linux 机器，做**服务器** | 一套服务给一个人用；[几个人用](docs/zh-CN/setup.md#每人一套)就各装一套 |
| 你平时用 claude-mem 的 Linux 电脑，做**客户端** | macOS [没有测过，要手动配置](docs/zh-CN/setup.md#要注意的) |
| 每台客户端都能用 ssh 登录服务器 | 不像 cmem.ai 那样[能用手机打开网页看](docs/zh-CN/operations.md#看记忆管规则) |

## 快速开始

### 让 AI 助手替你装

把这段话粘贴给 Claude Code，或者别的能运行命令的 AI 助手：

```text
帮我安装 memory-hub：https://github.com/ljishen/memory-hub
1. 先完整读完仓库里的 README.zh-CN.md 和 docs/zh-CN/setup.md，再运行任何命令。
2. 问我：哪台机器做服务器、用上面的哪个账号、哪些机器是客户端。
3. 改动一台机器之前，先查 docs/zh-CN/setup.md 里提醒的情况：已装的 claude-mem 比
   memory-hub 用的新、设了 http_proxy、机器上有其他用户、模型服务或同步用的是 cmem.ai。查到什么都告诉我。
   同步用过 cmem.ai 的机器，由我关掉所有 AI 助手，自己在终端里运行命令。
4. 服务器的 ssh 指纹让我自己确认。任何时候都不要把 token 打印出来。
5. 装好 claude-mem 后运行它的图片自检。最后在每台机器上运行 ./hub.sh check，把结果给我看。
```

### 自己动手

> [!IMPORTANT]
> 电脑上设了代理，或者有你信不过的其他用户，先看[要注意的](docs/zh-CN/setup.md#要注意的)；用过 cmem.ai，先看[原来用 cmem.ai 的机器](docs/zh-CN/setup.md#原来用-cmemai-的机器)。已经装了 claude-mem 的，第 1 步会保留记忆，但会清掉插件选项。

**1. 每台机器上**，下载 memory-hub：

```bash
git clone https://github.com/ljishen/memory-hub.git && cd memory-hub
```

比较你的 claude-mem 和 memory-hub 用的版本：

```bash
claude plugin list | grep -A1 claude-mem@    # 你的版本；没装过就没有输出
curl -fsSL "https://raw.githubusercontent.com/thedotmack/claude-mem/$(./hub.sh commit)/package.json" | grep '"version"'    # memory-hub 用的版本
```

你的更新时，先停在这里，照[安装说明](docs/zh-CN/setup.md#从零开始)做：claude-mem 不会退回旧版本。否则装上 memory-hub 用的版本：

```bash
claude plugin marketplace remove thedotmack    # 以前没装过会报错，没有影响
claude plugin marketplace add "thedotmack/claude-mem#$(./hub.sh commit)"
claude plugin install claude-mem@thedotmack
(cd ~/.claude/plugins/cache/thedotmack/claude-mem/<version> && CLAUDE_PLUGIN_ROOT=$PWD node scripts/version-check.js)    # 刚装上的版本号
```

最后一行安装插件自己的依赖。claude-mem 启动时如果还没有这些依赖，到下次重启之前都存不下图片。

再运行一次图片自检（见[要注意的](docs/zh-CN/setup.md#要注意的)里的“图片”），再回到这个目录。没通过的话，修好之前每张图片只会留下一段文字说明。

**2. 服务器上**，启动服务，做第一次备份：

```bash
./hub.sh init && ./hub.sh up
./hub.sh connect --here    # 服务器自己也用 claude-mem 时才需要
./hub.sh backup
```

把 `~/.config/memory-hub/env` 另存一份到密码管理器，里面有这套服务的 token（访问凭证）。

**3. 每台客户端上**，在 `~/.ssh/config` 里写明服务器在哪：

```
Host memory-hub
  HostName <服务器地址>
  User <你在服务器上的账号>
```

运行一次 `ssh memory-hub`，确认显示的指纹是你服务器的；要能不输密码就登录。然后：

```bash
./hub.sh connect
```

**4. 任意一台机器上**，检查是否正常：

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

服务端报告构建镜像时使用的上游提交，客户端后台进程只报告运行中的版本号。

`BAD` 开头的行，下面会写明怎么办。在服务器上，`check` 还会显示容器和备份的情况。刚启动、刚备份或刚接入时，稍等一下再运行一次：容器可能还在 `starting`，`sync` 可能要几分钟。接下来设好[每天的备份](docs/zh-CN/operations.md#备份和恢复)。

## 想做什么，看哪里

| 我想 | 看 |
|---|---|
| 了解每一步做了什么，或处理特殊情况 | [安装](docs/zh-CN/setup.md) |
| 解决问题 | [出问题时](docs/zh-CN/operations.md#出问题时) |
| 备份，或从备份恢复 | [备份和恢复](docs/zh-CN/operations.md#备份和恢复) |
| 升级 | [升级](docs/zh-CN/operations.md#升级) |
| 换一台服务器 | [换一台服务器](docs/zh-CN/operations.md#换一台服务器) |
| 了解内部结构，或改代码 | [内部结构](docs/zh-CN/setup.md#内部结构)、[开发](docs/zh-CN/operations.md#开发) |

## 许可证

[MIT](LICENSE)。构建出的镜像里有 claude-mem 的代码，它用的是 Apache License 2.0。本项目和 claude-mem、cmem.ai 没有隶属关系。
