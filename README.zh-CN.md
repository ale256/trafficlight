<div align="center">

<img src="docs/hero.svg" alt="TrafficLight —— macOS 菜单栏里的一排彩色圆点，每个活跃的 agent session 一盏灯" width="880">

### macOS 菜单栏里的一排灯，一个 session 一盏。

支持 Claude Code · Codex · Cursor —— 包括 Cursor 的 Remote-SSH 窗口。<br>
没有常驻进程，不联网，不上报任何数据。两个小二进制文件加一个 JSON 目录。

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-1d1d1f?logo=apple&logoColor=white)](#安装)
[![tests](https://github.com/ale256/trafficlight/actions/workflows/test.yml/badge.svg)](https://github.com/ale256/trafficlight/actions/workflows/test.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-2f81f7)](LICENSE)
[![dependencies: none](https://img.shields.io/badge/dependencies-none-2ea043)](#工作原理)

[English](README.md) · **简体中文**

</div>

---

## 它解决什么问题

四个窗口开着四个 agent。三个在干活，还有一个九十秒前就跑完了，一直安静地等在
那里等你。而你要等到下一次挨个切窗口的时候才会发现。

TrafficLight 把这件事挪到你的余光里。

```
🟢 正在跑    🟡 刚跑完，等你回来    🔴 等你输入    🟣 出错    ⚪ 空闲 / 失联
```

按真正的红绿灯来读：**绿灯**表示它在自己往前开，你可以不管它；**黄灯**表示它停下
来了，等你回去；**红灯**表示不回答它就一步都动不了。

灯按紧急程度排序，所以卡着等你的那个永远在最左边。空闲的 session 在菜单栏里不占
灯位 —— 那只会变成一排没有意义的白点 —— 但它们仍然列在下拉菜单和悬浮窗里。同时
忙碌的 session 超过八个时，多出来的折叠成 `+N`。

## 安装

需要 macOS 13 或更新版本，以及 Xcode 命令行工具（`xcode-select --install`）。除此
之外什么都不需要 —— 不用 Homebrew，不用运行时，不用 SDK。

```bash
git clone https://github.com/ale256/trafficlight.git
cd trafficlight
./install.sh
```

这一步会编译两个二进制、把 `tl` 装到 `~/.local/bin`、把 `TrafficLight.app` 放进
`~/Applications`、接好 agent 的 hook，并注册一个登录项，这样重启之后灯会自己回来。
改完 `src/` 里的代码随时可以重跑 —— 它是幂等的。

菜单栏上的点会立刻出现：没有任何东西在跑的时候是一个暗淡的 `○`。启动一个 agent，
它就亮起来了。

<details>
<summary><strong>它会动你机器上的哪些东西</strong></summary>

| 路径 | 放什么 |
|---|---|
| `~/.local/bin/tl` | hook 调用的上报程序 |
| `~/Applications/TrafficLight.app` | 菜单栏应用 |
| `~/Library/LaunchAgents/io.github.ale256.trafficlight.plist` | 登录项 |
| `~/.claude/settings.json` | Claude Code 的 hook 配置，合并进已有内容，不覆盖 |
| `~/.codex/config.toml` | 一行 `notify`，仅当 `~/.codex` 已存在时才写 |
| `~/.trafficlight/` | session 状态、你给灯起的名字、事件日志 |

没有任何东西离开这台机器，也不会写到 home 目录之外。

</details>

### 卸载

```bash
./install.sh --uninstall
```

上面列的全部清掉，包括它自己加过的 hook 配置 —— 而且只清它自己加的那些，
`settings.json` 里别的 hook 原样保留。

## 每盏灯的含义

| 灯 | 状态 | 含义 |
|:--:|---|---|
| 🟢 | 正在跑 | agent 在自己往前开，你可以不看 |
| 🟡 | 刚完成 | 它停下来了，等你回去 |
| 🔴 | 等你输入 | 权限确认或者提问 —— 不回答它动不了 |
| 🟣 | 出错 | 某次工具调用返回了错误 |
| ⚪ | 空闲 / 失联 | 开着但没在做事，或者已经安静了 15 分钟 |

黄灯**不会**自己衰减。它会一直黄到你回到那个 session 为止；只有真正的通知事件才会
把一盏灯变红。刚跑完的灯会闪六秒钟抓一下你的注意力，然后转为常亮。

## 桌面悬浮窗

一个浮在所有窗口之上、跟着你跨越所有 Space、而且永远不抢焦点的 HUD 面板。在菜单栏
的 **桌面悬浮窗** 里开关。

- **拖动**：面板上任何空白处都能拖；位置在重启后保留，如果它所在的屏幕被拔掉了会
  自动复位。
- **按软件聚类**：同一个 agent 的行排在一起，每一块顶上有自己的小标题，于是两个
  Claude Code session 加一个 Cursor 窗口读起来是两块，而不是打散的一列。块与块之间
  仍然按紧急程度排序 —— 灯最响的那一块还是在最上面 —— 而且只有面板上出现了不止一个
  软件时才会显示这些小标题。
- **调整大小**：拖右下角的手柄，横向调宽度，纵向调面板最多显示几行。高度本身不归你
  管 —— 面板永远正好是它当前那些行的高度 —— 所以往下拖是把行数上限抬高，等 session
  多起来面板自己会长到那么高。宽度和行数都在重启后保留；右键菜单里的 *恢复悬浮窗默认
  大小* 可以还原。
- **单击**一行，在 Finder 里显示那个 session 的目录。
- **右键**一行：清掉这盏灯、重命名…、在 Finder 中显示，以及面板级别的菜单项。菜单
  栏里也有同样的逐个操作列表，在 **清掉某一盏灯** 和 **重命名某一盏灯** 下面。
- **空闲时自动隐藏**：没有任何东西在忙的时候把面板收起来。

## 给灯起名字

默认情况下一行按 session 所在的目录命名 —— 一旦两个 session 共用同一个仓库，这个
名字就没用了。右键点面板上的一行，或者用菜单栏的 *重命名某一盏灯*，输入你想要的
名字；留空就退回目录名。

名字存在 `~/.trafficlight/names.json` 里，按状态文件为键 —— 而不是存在状态文件本身
里，因为 `tl` 每次 hook 都会把状态文件整个重写。所以名字能撑过 session 的整个生命
周期，也能撑过"清掉这盏灯"（下一次 hook 它会带着名字回来），只有在记录 12 小时后
被彻底清理时才一起丢掉。Claude 的 session 按 session id 建键，所以名字属于那一个
session；Codex 没有 session id，所以名字属于那个目录。Cursor 的灯按对话建键，而且
本身就自带 Cursor 给的名字 —— 重命名会覆盖它。

清掉一盏灯就是删掉它的状态文件。还活着的 session 会在下一次 hook 时重新亮起来 ——
这正是它的用意：等它有新东西要说的时候再回来。

## 命令行

```bash
tl list     # 以文本形式打印当前状态
tl log      # hook 实际上报了什么，最新的在最后
tl cursor   # 扫一遍 Cursor 的状态数据库（菜单栏应用会自动跑）
tl clear    # 清掉所有灯
tl dir      # 状态文件放在哪
```

灯的状态看起来不对时，先看 `tl log`：hook 是在你看不见的地方触发的，这是唯一能区分
"状态写错了"和"事件根本没到"的办法。

## 界面语言

界面默认英文，系统语言是中文时自动切成简体中文。用 `TL_LANG` 可以强制指定：

```bash
TL_LANG=zh ~/Applications/TrafficLight.app/Contents/MacOS/trafficlight
```

加一种语言只需要往 [`src/strings.m`](src/strings.m) 里加一张表 —— 英文原文就是键，
所以没翻到的字符串会退回英文，而不是变成空白。欢迎提 PR。

## 工作原理

两个部分，故意不直接对话：

- **[`src/tl.m`](src/tl.m)** —— agent 从 hook 里调用的上报程序。每次调用往
  `~/.trafficlight/sessions/<agent>-<session>.json` 写一个 JSON 文件然后退出。没有
  常驻进程，没有加锁，没有 IPC。没有自己项目目录的 session —— 比如 hook 没带 cwd，
  兜底落到了配置目录 `~/.claude` 上 —— 仍然会有一盏灯，但它叫 *无目录* 而不是
  `.claude`，而且没有可以在 Finder 里打开的路径。
- **[`src/trafficlight.m`](src/trafficlight.m)** + **[`src/hud.m`](src/hud.m)** ——
  菜单栏应用和它的悬浮窗。每秒轮询那个目录两次并渲染。它从不写状态文件 —— 只清理
  死掉的，以及把你给灯起的名字存在自己的一个 sidecar 里 —— 所以卡死的 agent 卡不死
  界面，杀掉任何一边另一边照常工作。它唯一主动发起的动作是每三秒跑一次
  `tl cursor`，因为 Cursor 没有任何 hook 能调到我们（见下文）；即便如此，它也是去
  拉起上报程序，而不是自己写记录。

状态由触发的是哪个 hook 推导出来：

| hook 事件 | 灯 |
|---|---|
| `SessionStart` | ⚪ 空闲 |
| `UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PreCompact` | 🟢 正在跑 |
| `PostToolUse` 且 `tool_response` 里有错误 | 🟣 出错 |
| `Notification`（权限确认、闲置提醒） | 🔴 等你输入 |
| `Stop`、turn 结束后的 `SubagentStop`、Codex 的 `agent-turn-complete` | 🟡 刚完成 |
| `SessionEnd` | 灯被移除 |

每条记录还带着这一**轮对话（turn）**是否还在进行：`UserPromptSubmit` 开始一轮，
`Stop` 结束一轮。这件事很关键，因为 turn 结束之后 hook 还会继续触发 —— 后台命令、
正在收尾的 subagent —— 把这些当成"正在跑"，正是一个已经停下来的 session 还在发绿光
的原因。所以一旦 turn 结束，后台事件就不能把 🟡 或 🔴 拉回 🟢；只有你的下一句话
可以。

每行显示的时间是"它保持这个状态多久了"，而不是"最后一次听到它的消息是什么时候"。
每个 hook 都会重写记录，所以"最后更新时间"每次工具调用都会重置 —— 当时钟用毫无意义。
因此每条记录另外带一个 `since`，只在灯真正改变含义、或者新一轮对话开始时才盖章。

两条基于时间的规则，不需要额外进程就能让这排灯保持诚实：

- 🟢 正在跑 → ⚪ 失联：安静 15 分钟之后（agent 大概率已经死了）
- 任何超过 12 小时的文件直接删掉

## Cursor

Cursor 的灯不是从 hook 来的。也来不了：Cursor 会去读 Claude Code 的
`~/.claude/settings.json` 并把自己的事件映射到 Claude 的事件名上，但它是在窗口后端
所在的那台机器上做这件事的 —— 所以 **Remote-SSH 窗口是去服务器上找我们的 hook 的**，
找不到，于是什么都不上报。它自己的日志说得很清楚：

```
Claude user config path: /home/you/.claude/settings.json
No user hooks configuration found
```

本地怎么配都改不了这一点，而且也不该为了修这个去服务器上装东西。但窗口的*界面*是
本地的，哪怕后端不是 —— 所以 Cursor 在这台机器上的一个数据库里，为每个打开的对话
（包括远程的）都留了一行：

```
~/Library/Application Support/Cursor/User/globalStorage/state.vscdb
```

`tl cursor` 以只读方式从里面读 `composerHeaders`，写出和 hook 一模一样的记录：

| 字段 | 灯 |
|---|---|
| `hasBlockingPendingActions` | 🔴 等你输入 |
| `unfinishedRunAt` | 🟢 正在跑 |
| `hasUnreadMessages` | 🟡 刚完成 |
| 都没有 | 不亮灯 —— 你已经读过了，就不算新消息 |

即使是本地窗口，这也是更好的数据源。Cursor 的事件映射表里根本没有 `Notification`
和 `PermissionRequest` 的位置，所以靠 hook 喂的 Cursor 灯永远不可能变红；
`hasBlockingPendingActions` 可以。这一行还带着 `name` —— Cursor 自己给对话起的标题，
比把两个共用一个目录的 session 都按目录命名强得多 —— 以及 `subtitle`，会变成明细行。
远程 workspace 不带 cwd，因为那个路径在这台机器上没有意义，也没有什么可以打开的。

因为 Cursor 把这些标志维护得很诚实，它的灯不需要手动清：你一读那个对话，它就不再是
一盏灯了。Cursor 不再认领的记录会在下一轮扫描中被清走，所以 `tl cursor` 每次跑出来
都是关于 Cursor 的全部真相，而不是在上一次结果上做增量。

菜单栏应用每三秒跑一次 —— 它本来就每秒醒两次，所以由它来问，但写记录的仍然是 `tl`。
`updated` 跟的是这一行自己的脉搏（`lastUpdatedAt`，加上工具跑动时不断变化的
subtitle），而不是墙上的时钟，所以一个跑到一半被丢下的对话 —— `unfinishedRunAt` 还
留着，但什么都没动 —— 会按普通的 15 分钟规则老化掉，而不是永远发绿光。

Cursor 的 hook 事件照样会到，但会被直接丢掉。两个写入方争一条记录，只会在时钟上
打架。

## Codex

Codex 没有按轮次触发的 hook，只有一个 `notify` 程序，所以它的灯会在一轮结束时变
🟡，但干活的时候不会是 🟢。它也不传 session id 和工作目录，所以上报程序退回到
`basename-hash(cwd)` —— 一个项目目录一盏灯，而不是一个 session 一盏灯。

## 接入别的 agent

任何能在事件发生时执行一条命令的东西都能点亮一盏灯。上报程序从 stdin 或者末尾的一个
JSON 参数读取载荷，本身没有任何 Claude 专属的东西：

```bash
tl report --agent myagent --event UserPromptSubmit --session abc123 --cwd "$PWD"
tl report --agent myagent --state waiting --session abc123    # 直接指定状态
tl end    --agent myagent --session abc123                    # 移除这盏灯
```

`--state` 接受 `idle`、`running`、`done`、`waiting`、`error`。不带 `--state` 时，
状态按上面那张表从 `--event` 推导。

## 开发

```bash
make build     # 把两个二进制编译到 build/
make test      # 单元测试 + hook 序列回放
make install   # 等价于 ./install.sh
```

[`test/title_test.m`](test/title_test.m) 覆盖菜单栏标题的逻辑（排序、闪烁窗口、
`+N` 折叠、空闲不占灯位的规则）、名字与目录的回退，以及衰减规则 —— 应用那个编译单元
在编译时把 `main()` 改了名，这样测试可以提供自己的入口并链接真正的函数。
[`test/turn_test.sh`](test/turn_test.sh) 针对一个临时的 `TL_DIR` 回放 hook 序列并
检查状态机，包括后台活动不能把一个已完成的 session 拉回"正在跑"，以及 hook 重写记录
不会丢掉你给那盏灯起的名字。它还会造一个 `composerHeaders` 数据库并把
`TL_CURSOR_DB` 指过去，检查每一个会变成灯的字段、Remote-SSH 对话会亮灯但没有可打开
的路径、subagent 和已归档的行不算你的 session，以及 Cursor 不再认领的灯会被清走。

两个二进制都认 `TL_DIR`，所以你可以跑一整套互不干扰的灯，完全不碰真实的那一套。

## 许可

[MIT](LICENSE)。
