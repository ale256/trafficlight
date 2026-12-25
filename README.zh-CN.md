<div align="center">

<img src="docs/hero.svg" alt="TrafficLight —— macOS 菜单栏里的一排彩色圆点，每个活跃的 agent session 一盏灯" width="880">

### macOS 菜单栏里的一排灯，一个 session 一盏。

支持 Claude Code · Codex · Cursor —— 包括 Cursor 的 Remote-SSH 窗口。<br>
没有常驻进程，不上报任何数据，你不开口它就不碰网络。<br>
两个小二进制文件加一个 JSON 目录。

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
忙碌的 session 超过八个时，多出来的折叠成 `+N` —— 但**每个 agent 至少保住一盏灯**，
所以某一个 agent 底下的一大堆 session 不会把别的 agent 整个挤出去。没有这条规则的
话，五个每隔几秒重启一次的 Claude session 会占掉整排：它们总是排在 "running" 的最
前面，而那个已经稳稳跑了十分钟的 Cursor 对话会掉进 `+N` 里 —— 而那恰恰是你想看的
那盏。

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
| `~/.trafficlight/serve-token` | 手机页面的钥匙，第一次跑 `tl serve` 时生成 |

没有任何东西离开这台机器，也不会写到 home 目录之外。唯一会开监听端口的是
`tl serve`，而且只在你亲手跑它的时候。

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

- **每一行就是它那盏灯**：行的背景是它状态色的淡色。开着键盘灯环时，灯环正在显示的那一行用饱和的全色，一看就知道灯环指的是哪个任务。
- **拖动**：面板上任何空白处都能拖；位置在重启后保留，如果它所在的屏幕被拔掉了会
  自动复位。
- **按软件聚类**：同一个 agent 的行排在一起，每一块顶上有自己的小标题，于是两个
  Claude Code session 加一个 Cursor 窗口读起来是两块，而不是打散的一列。块与块之间
  仍然按紧急程度排序 —— 灯最响的那一块还是在最上面 —— 而且只有面板上出现了不止一个
  软件时才会显示这些小标题。灯比行多的时候，行是一轮一轮发下去的，每一块都拿到一行
  之后才有块能拿第二行：十个 Claude session 没法占满一个十行的面板、把 Cursor 那一块
  连标题一起挤掉。
- **调整大小**：拖右下角的手柄，横向调宽度，纵向调面板最多显示几行。高度本身不归你
  管 —— 面板永远正好是它当前那些行的高度 —— 所以往下拖是把行数上限抬高，等 session
  多起来面板自己会长到那么高。宽度和行数都在重启后保留；右键菜单里的 *恢复悬浮窗默认
  大小* 可以还原。
- **单击**一行，在 Finder 里显示那个 session 的目录。
- **右键**一行：清掉这盏灯、重命名…、在 Finder 中显示，以及面板级别的菜单项。菜单
  栏里也有同样的逐个操作列表，在 **清掉某一盏灯** 和 **重命名某一盏灯** 下面。
- **空闲时自动隐藏**：没有任何东西在忙的时候把面板收起来。

## 键盘灯环

有些键盘本身也能当一盏灯。TrafficLight 按 USB 编号认键盘，不需要手动选择：接上之后
菜单栏会显示认出的型号，比如 *键盘：Angry Miao ATM 98*，并且只列出这把键盘支持的功能。
目前支持 ATM 98，以及没有灯环、但有 [Codex 键](#codex-键) 的 MelGeek MADE90；加别的键盘的步骤在 [`docs/keyboards`](docs/keyboards/README.md)。

旋钮外面那圈灯环在 **键盘灯环** 里打开。

灯环轮流显示每个在忙的任务，按菜单栏里灯点的顺序，每个 1 秒，中间短暂熄灭，这样两个相邻
的绿色也分得清；只有一个任务在忙时就常亮。任务一完成，灯环打断轮播，白灯快闪 3 秒提示你，
之后这个任务以黄色加入轮播。没有任何东西在忙的时候，灯环亮白光，一看就知道它开着；关掉这个
开关或退出应用时，恢复成你原来的灯效。不会往键盘里保存灯效，重新插拔就能还原。

它下面的 **旋钮切换任务灯** 把旋钮从调音量改成选灯。每转一格选下一盏在忙的灯：灯环
先暗一下，再换成它的颜色，菜单栏显示它的名字和序号，比如 `two 2/3`。五秒不动旋钮，
灯环就回到最紧急的那盏。Fn 加旋钮的功能不变。

这一项 *会* 存进键盘，因为 VIA 改按键没有别的办法。关掉开关或退出应用时会改回音量，
所以把键盘接到别的电脑之前要先这么做；如果开着的时候直接拔走，旋钮在别处不会有反应，
直到再接回这台机器。旋钮实际发送的是 F16 和 F17，开着时这两个键归 TrafficLight 用。

**旋钮小步滚动** 和切换任务灯二选一。每格通过 F16/F17 发送两次方向键，逆时针 ↑，顺时针 ↓。没有辅助功能权限或快捷键被占用时，每格保留一步。按住 Fn 保留原有整页翻动。关闭滚动即可恢复音量。

## 小键盘操作盘

任何键盘的小键盘都可以用来打开任务，而不是打数字。在菜单栏打开 **小键盘操作盘**，
之后用 **Num** 键（苹果键盘上是 *Clear*）在两种模式之间切换；操作盘模式下菜单栏会
多一个 `⌨`。

| 按键 | 打开什么 |
|---|---|
| `1`–`9` | 对应编号的任务 |
| `0` | 最紧急的那个 |
| `.` | 清掉灯环当前指示的灯。按一次，鼠标所在屏幕中央会弹出任务名，3 秒内再按一次清灯。对话和任务保留。 |
| `Enter` | 灯环此刻正在显示的那个 |
| `/` `*` `-` | Claude、ChatGPT、Cursor |
| `+` | 在 Claude 或 ChatGPT 里新建对话：优先当前在最前面的那个应用，否则是最近用过的那个。Cursor 没有新建对话的链接，只会切到前台 |

一个任务只要灯还在，编号就不变，不管灯怎么排序。只要这个功能开着，悬浮窗每一行最左边
都会显示它的编号；切到操作盘模式后，菜单栏的灯点和菜单里也会标出编号。Claude 和 ChatGPT 应用里的任务会直接打开那个对话。Cursor 没有通到单个
对话的链接，只能把应用调到前面；跑在终端里的 Claude 会话只能响一声。

用 ATM 98 时，操作盘模式下按键背光整片变成青色呼吸灯，大约每分钟 15 次，和人静息时的呼吸一样，用最高亮度；退出操作盘模式时恢复你原来的亮度。这些都不会写进键盘，
也不需要任何权限：退出 TrafficLight，小键盘就照常打数字。

开启旋钮小步滚动后，用数字键打开 Codex 对话时，TrafficLight 会尝试把焦点移到消息区，方便直接滚动。这一步需要在 macOS「隐私与安全性 → 辅助功能」中允许 TrafficLight。程序不会移动鼠标或模拟点击。

## Codex 键

MelGeek MADE90 插线使用时，有几个能单独亮灯的按键和一条大灯，原本是给 OpenAI 的 Codex
用的。在菜单栏打开 **Codex 键显示并打开任务**，它们就会显示 TrafficLight 认得的所有
agent，不只是 Codex：

- **`1`–`9`** 各显示自己编号的任务，按下就打开它。`1`–`6` 每键一种颜色；`7`–`9` 只能
  共用一种颜色，状态不同时显示最紧急的那种，其余的显示背光。按下的键会变暗，
  松手后再亮回来。
- **大灯** 显示整体状态，也就是最紧急的那个任务：红色是在等你的，紫色是出错的，这两种会
  呼吸；绿色是在跑的，黄色是跑完的；没事时是缓慢变化的蓝紫色。有任务跑完时闪三秒白光。
  菜单里的 **灯带显示整体状态** 关掉后，大灯一直是蓝紫色，只闪白光，状态看数字键。
- **右边的旋钮** 在亮着的数字键之间一个个移动，选中的键变白，保持五秒；按下旋钮就打开它。
- **左边的旋钮** 调整把键盘的亮度：大灯、背光和数字键一起变亮变暗，可以一直调到全灭。
  显示任务的数字键一直是最亮的，整体低于 30% 时才跟着变暗。其他灯到最亮以后，再往上拧只加亮大灯。
  按一下，`O`、`P` 周围会亮起一颗红心，跳两下，再向外扩散消失；只是好看，不代表任何状态。
- **背光** 换成不带红黄绿的灯效，免得和状态混在一起。
- **其余按键** 和上面的操作盘模式一样。
- **旋钮旁边的两个按键** 设成 F18 和 F20 之后可以用：第一个依次打开需要你处理的任务，
  卡住的在前、跑完的在后，每按一次换一个；第二个显示或隐藏桌面面板。第一个也可以改成打开你选的应用：
  在菜单栏的 **A 键打开** 里选，每台电脑各选各的。
  [设置方法](docs/keyboards/303a-8360.md#the-two-buttons)。

先按 `Fn`+`Num Lock` 让键盘进入 Codex 模式。这一项开着的时候，ChatGPT 应用用不了这些键
和灯；关掉或退出后就还给它。大灯、背光和 `7`–`9` 的颜色是存在键盘里的设置：TrafficLight
改之前会记下原值，在关掉、退出，或插着线切到标准模式时改回去，亮度则保持你最后调的样子。如果直接拔线，灯会停在当时的样子，
下次插线才会恢复。哪些已经实测过，见
[`docs/keyboards/303a-8360.md`](docs/keyboards/303a-8360.md)。

## 给灯起名字

一行叫什么，看它的窗口叫什么。Claude 桌面端会在第一轮之后给 session 起标题（你也
可以在那里改名，或在终端里用 `/rename`），Codex 桌面端给每个线程起名，Cursor 给每
个对话起标题 —— 灯就用这个名字，目录用小字跟在旁边，因为同一个仓库里开四个 session，
否则就是四行一模一样的 `dpsk`。没有自己标题的 session 才按目录命名。右键点面板上的
一行，或者用菜单栏的 *重命名某一盏灯*，输入你想要的名字；留空就退回窗口自己的名字。

名字存在 `~/.trafficlight/names.json` 里，按状态文件为键 —— 而不是存在状态文件本身
里，因为 `tl` 每次 hook 都会把状态文件整个重写。所以名字能撑过 session 的整个生命
周期，也能撑过"清掉这盏灯"（下一次 hook 它会带着名字回来），只有在记录 12 小时后
被彻底清理时才一起丢掉。Claude 的 session 按 session id 建键，所以名字属于那一个
session；Codex 的灯按线程建键，Cursor 的灯按对话建键。重命名会覆盖窗口自己的名字。

清掉一盏灯就是删掉它的状态文件。还活着的 session 会在下一次 hook 时重新亮起来 ——
这正是它的用意：等它有新东西要说的时候再回来。

## 手机

同样这几盏灯，在浏览器里，走你自己的局域网。手机上不装任何东西，也不需要签名：

```bash
tl serve
```

它会打印一个二维码并占住终端。拿相机一扫，页面就活了：顶上一排点，下面一行一个
session，顺序和颜色跟菜单栏完全一致。**分享 › 添加到主屏幕**就是全屏应用，一台旧
iPhone 架在支架上，花一个支架的钱就得到一盏桌面灯。

- **点顶栏**循环亮度：全亮、一半、几乎看不见。桌上的一盏灯在半夜只会被问一个问题，
  就是「暗一点」。
- **点行尾的 ✕** 消掉那盏灯，含义和菜单栏里完全一样：session 要是还活着，下一次
  hook 它就会回来。
- 页面在前台时会一直保持屏幕常亮。

它是一块屏幕，不是通知。Safari 切到后台，灯就不再送达；把手机唤醒，一秒内就全回来。
想让灯出现在锁屏上，需要一个签名的 app 和 Live Activity，那是另一个工程。

页面每秒收到一帧，一旦超过三秒没有声音，它就把自己的颜色抽干——整体变灰，右上角
一个红色的 *disconnected*。这还是那条 15 分钟失联规则，而且在这里更重要：房间另一头
的手机没有别的办法告诉你它已经不再听了，而一盏信誓旦旦却是错的灯，比没有灯更糟。

### 它开了什么口

这是 TrafficLight 唯一碰网络的部分。没有任何东西会替你启动它——安装脚本不会，登录项
也不会——Ctrl-C 就停。

它在所有网卡上监听 8787 端口，所以同一个 Wi-Fi 下的任何设备都能连到这个端口。因此
URL 里带一个 token，第一次使用时生成，存在 `~/.trafficlight/serve-token`；没带 token
的请求只会拿到一个 401。明文 HTTP 上的一个共享密钥，对家里或者办公桌够用，但别拿去
咖啡馆的 Wi-Fi 上跑。

```bash
tl serve --port 9000        # 换个端口
tl serve --no-qr            # 只打印 URL，不画二维码
```

## 命令行

```bash
tl list     # 以文本形式打印当前状态
tl log      # hook 实际上报了什么，最新的在最后
tl cursor   # 扫一遍 Cursor 的状态数据库（菜单栏应用会自动跑）
tl serve    # 把灯开在浏览器里，给同一网络下的手机看
tl clear    # 清掉所有灯
tl dir      # 状态文件放在哪
```

灯的状态看起来不对时，先看 `tl log`：hook 是在你看不见的地方触发的，这是唯一能区分
"状态写错了"和"事件根本没到"的办法。

### 脚本里的 `claude -p`

`claude -p` 答完一个问题就退出，一个脚本可能连着跑几百个，所以默认不给它们亮灯。想盯着
某一个 —— 比如你用这种方式起的长任务 —— 就在启动时设上 `TL_SHOW_HEADLESS`：

```bash
TL_SHOW_HEADLESS=1 claude -p "把失败的测试修好"
```

从那里启动的东西都会继承它，所以加在脚本前面，脚本跑的每个 `claude -p` 都会显示。被隐藏
的那些各在 `tl log` 里留一行 `hidden (claude -p)`。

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
  `.claude`，而且没有可以在 Finder 里打开的路径。`claude -p` 不亮灯；`tl` 靠触发 hook
  的那个 Claude Code 进程的启动命令认出它。
- **[`src/trafficlight.m`](src/trafficlight.m)** + **[`src/hud.m`](src/hud.m)** ——
  菜单栏应用和它的悬浮窗。每秒轮询那个目录两次并渲染。它从不写状态文件 —— 只清理
  死掉的，以及把你给灯起的名字存在自己的一个 sidecar 里 —— 所以卡死的 agent 卡不死
  界面，杀掉任何一边另一边照常工作。它唯一主动发起的动作是每三秒跑一次
  `tl cursor`，因为 Cursor 没有任何 hook 能调到我们（见下文）；即便如此，它也是去
  拉起上报程序，而不是自己写记录。[`src/ring.m`](src/ring.m) 管键盘灯环，通过 USB
  走 VIA 的 raw HID 协议，不需要驱动；[`src/approval.m`](src/approval.m) 找出
  正在等批准的 Codex 对话；[`src/pad.m`](src/pad.m) 管小键盘和每个键打开
  什么；[`src/deck.m`](src/deck.m) 管 Codex 键，走 Codex Micro 的协议；
  [`src/hive.m`](src/hive.m) 管 MADE90 其余的灯，走它自家驱动 Hive 的协议。

状态由触发的是哪个 hook 推导出来：

| hook 事件 | 灯 |
|---|---|
| `SessionStart` | ⚪ 空闲 |
| `UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PreCompact` | 🟢 正在跑 |
| `PostToolUse` 且 `tool_response` 里有错误 | 🟣 出错 |
| `Notification`（权限确认、闲置提醒） | 🔴 等你输入 |
| `AskUserQuestion` 或 `ExitPlanMode` 的 `PreToolUse` | 🔴 等你输入 |
| 桌面 app 自己的授权请求（控制某个 app、整个屏幕、网站、文件夹）的 `PreToolUse` | 🔴 等你输入 |
| `Stop`、turn 结束后的 `SubagentStop`、Codex 的 `agent-turn-complete` | 🟡 刚完成 |
| `SessionEnd` | 灯被移除 |

一个问题问出来的那一刻就是红灯。`AskUserQuestion` 等你回答的时候这一轮还没结束 ——
不会有 `Stop`，闲置的 `Notification` 也要一分钟之后才来 —— 但 agent 已经动不了了，
这正是红灯的意思；这一行会直接显示它问的问题。你的回答就是把它变回绿灯的那个
`PostToolUse`。等待批准的计划是同一盏灯。

桌面 app 请求控制某个 app 或整个屏幕、在它的浏览器里打开网站、读取某个文件夹时，也是
同一盏灯。这些工具的授权框是在调用内部自己弹出来的，Claude Code 看不到权限确认，
也就永远不会发 `Notification`；`tl` 靠名字认出它们。

行上的名字也是每次 hook 都读一遍。Claude Code 会把你在侧边栏看到的标题以一行
`custom-title` 写进这个 session 的 transcript，每轮重写一次；每次 hook 都带着
transcript 的路径，所以 `tl` 从文件尾部读最后一条 —— 只有对一个它没有记录的 session
的第一次 hook 才会整个文件读一遍。这就是为什么标题比灯晚一轮才出现，改名也要到下一次
hook 才显示出来。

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

### 还在跑的东西

数据库对"活得比启动它的那一轮更久的命令"只字不提 —— 而那恰恰是你最想被告知的一件
事：对话安静下来了，灯变成 🟡，可它一小时前甩出去的那个训练还在跑。

Cursor 会把 agent 跑的每一条命令单独写成一个文件：

```
~/.cursor/projects/<项目>/terminals/<shell>.txt
```

开头是一小段 front matter —— pid、cwd、command、title、`started_at` —— 后面就是这条
命令的输出，边跑边写。这段头是按固定宽度写的，结束时原地重写，所以 `status:` 会在
命令结束的那一刻出现，而底下的输出一个字节都不用挪。**有 command、没有 status**，
就是这个文件自己在说它还在跑；它会变成同一个目录下每盏灯的明细行：
`仍在跑:Training a model`，多于一条时是 `2 个仍在跑:…`。匹配用的是命令所在的目录，
而不是项目文件夹的名字 —— 那个名字是路径的一种改写，我们得一模一样地复现出来才行，
而文件里写着路径本身。

光有这句话还不够。Cursor 在命令跑到一半时退出，会留下一个永远写着"在跑"的文件，
所以 pid 也要问一遍 —— 而且要问对：pid 是会被回收的，这种文件能比它的进程多活好几个
月，所以现在占着这个号的东西，必须在命令启动的时候就已经存在了。上次写入早于本次
开机的文件直接跳过，连开都不开，这也是让三秒一轮的轮询不去碰那几百个死文件的原因。

只能是本地的命令：Remote-SSH 窗口的这些文件写在对面那台机器上。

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

TrafficLight 每 3 秒只读查询一次 `~/.codex/state_*.sqlite` 和同目录下的
`thread_history_1.sqlite`，读取线程名称和最新一轮的状态。运行中亮绿灯，完成亮黄灯，
失败亮紫灯。灯环、小键盘和菜单栏共用同一个对话编号。若本地数据库结构不兼容，
仍可通过 `notify` 接收完成通知。

运行中的 Codex 对话需要批准时，TrafficLight 通过 macOS 辅助功能识别界面上的审批标记和授权按钮。匹配到的对话优先亮红灯，提示消失后恢复原状态。无法匹配对话的授权卡片显示通用 Codex 红灯。隐藏的提示或无法识别的文案可能漏报。程序不会代为批准，也不保存界面文字。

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
`+N` 折叠、空闲不占灯位的规则）、名字与目录的回退、衰减规则，以及键盘灯环和 Codex 键显示什么 —— 应用那个编译单元
在编译时把 `main()` 改了名，这样测试可以提供自己的入口并链接真正的函数。
[`test/turn_test.sh`](test/turn_test.sh) 针对一个临时的 `TL_DIR` 回放 hook 序列并
检查状态机，包括后台活动不能把一个已完成的 session 拉回"正在跑"，以及 hook 重写记录
不会丢掉你给那盏灯起的名字。它还会造一个 `composerHeaders` 数据库并把
`TL_CURSOR_DB` 指过去，检查每一个会变成灯的字段、Remote-SSH 对话会亮灯但没有可打开
的路径、subagent 和已归档的行不算你的 session，以及 Cursor 不再认领的灯会被清走。

[`test/serve_test.sh`](test/serve_test.sh) 在真实 socket 上起一个 `tl serve`，问它
浏览器会问的那些问题：帧是否按共享规则排好序并做过衰减、token 不对是否只拿到 401、
流是否真的在发帧，以及一次 dismiss 是否只删掉它指名的那一个状态文件、删不掉任何它
没指名的路径。

一盏灯该怎么读——文件在哪、绿灯多久算失联、哪个颜色压过哪个——都在
[`src/session.m`](src/session.m) 里，两个二进制都链接它。菜单栏和手机没有地方可以
各说各话。

两个二进制都认 `TL_DIR`，所以你可以跑一整套互不干扰的灯，完全不碰真实的那一套。

## 许可

[MIT](LICENSE)。
