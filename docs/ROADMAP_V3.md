# AGYMonitor 下一阶段演进方案（v2.3 → v3.4 已全部落地）

> 基于 `v2.2.0`（commit `61d3399`）基线制定；**截至 `v3.4.0`，本文档规划的三大阶段及后续多设备云同步、120Hz GPU 引擎、多 Harness UX 重构均已完整交付上线**：
> - ✅ **`v2.3.0`**（第一阶段）：Cost 日期/项目点穿 Top 5 会话、可读黑匣子步骤摘要、只读本地 Git 产出对照
> - ✅ **`v3.0.0`**（第二阶段）：Zero-Python 纯原生 Swift + `mmap` + `libsqlite3` 扫描引擎，彻底退役常驻 Python 子进程
> - ✅ **`v3.1.0` / `v3.1.1`**（第三阶段）：可选多源账本（Codex & Claude Code）、分源归档隔离与配额解析
> - ✅ **`v3.2.0` / `v3.2.1` / `v3.3.0`**（扩展演进）：可选多设备云同步（iCloud Drive / 自定义文件夹）、120Hz ProMotion 纯 GPU `CoreAnimation` 悬停引擎与模块化 `GPUChartEngine`
> - ✅ **`v3.4.0`**（多 Harness 体验定型）：纯矢量品牌图标（含 OpenAI 六瓣交织 Blossom）、7 套主题全色板统一、全局去系统蓝框与 `≈`、Cost/Tokens 单层源切换、Time 单行 `28pt` 工具栏、Plan 平铺直览与居中 Codex `7D` 表盘、Live Tab 适配 `agy2codex` `app-server` v2（只读 `stream.jsonl` 尾流 + 一键 `codex://threads/<id>`）、磁吸曲线 Hover、UTC 归档 v7 与扫描缓存 v4（详见 `docs/MULTI_HARNESS_UX_SPEC.md` 与 `docs/DELEGATION_MANIFEST_SPEC.md`）

---

# 一、背景

「AGYMonitor」在 `v2.0` 至 `v2.2.0` 期间完成了底层状态机形式化重构与 SQLite 深度信号接入，已覆盖「Google Antigravity」（含 `agy` CLI、Desktop 2.0、IDE 三个端面）的开销核算、活跃工时、实时会话雷达、套餐配额预测与「黑匣子」回放

当前核心链路为：**本地落盘日志与状态库（`~/.gemini/` + `state.vscdb`）→ 常驻 Python 扫描子进程与 Swift 实时探针（只读解析）→ 11 组 `AGYCore` 纯状态机归约 → 菜单栏弹窗 /「刘海屏（Notch）」5 个 Tab 呈现**

| 模块 | 当前能力（`v2.2.0`） | 关键代码落点 |
|---|---|---|
| **01 · Cost（开销）** | 按今日 / 本周 / 本月展示 API 等效花费、「钻孔地层图（Borehole Strata）」模型占比、30 天「地形脊线（Topographic Ridge）」及 Top 5 项目开销 | `Views_InstrumentCost.swift`、`Resources/analyze_usage.py` |
| **02 · Tokens（用量）** | 展示「折叠流向图（Folded Token Stream）」、30 天吞吐密度矩阵、`CHECKPOINT` 计费补齐及「缓存断崖（Cache Cliff）」次数与等效损失 | `Views_InstrumentTokens.swift`、`Core_UsageParser.swift` |
| **03 · Time（工时）** | 基于 10 分钟间隔合并算法，提供「24h 极坐标计时盘（Week）」、月度海拔剖面（Month）与「行进正方形年度等高线（Year）」 | `Views_InstrumentTime.swift`、`Core_TimeLogic.swift` |
| **04 · Sessions（会话）** | `libproc` 实时会话发现、`status=9` 审批门禁（`WAIT · <TOOL>`）与报错感知、一键跳终端，以及自适应 20 秒「黑匣子」多轨回放 | `SessionMonitor.swift`、`Views_SessionReplay.swift` |
| **05 · Plan（配额）** | 双 270°「轨道相位盘（Orbital Phase）」、6 样本环形窗口配额耗尽 `ETA` 预测、并发拓扑驱动标签与 Google One AI Credits | `QuotaService.swift`、`Views_InstrumentPlan.swift` |
| **归档与工艺外设** | 按月持久归档、7 套主题、4 语言国际化、「标本卡导出（`⌘E`）」、Force Touch 触觉反馈、44 字节合成和弦与每日等高线壁纸 | `UsageArchive.swift`、`CraftEngine.swift`、`SpecimenExporter.swift` |

**<font style="color:#DF2A3F;">综上所述：「AGYMonitor」已完成「单生态实时态势 + 宏观开销统计」的基础建设，下一阶段不再是补齐基础监控指标，而是解决重度多智能体工作流下的「查账断层」「多工具割裂」与「子进程运行时包袱」</font>**

---

# 二、现状数据

以下数据均采集自 2026-12-03 本机真实开发环境只读勘探（去重口径：会话按唯一 `conversation_id` / 会话文件计，模型回复按 `(conversation_id, step_index)` 去重；不读取任何 Prompt 正文与隐私字段）：

### 1. 本机多工具真实落盘规模

| 本地数据源 | 落盘路径 | 会话文件数 | 磁盘占用 | 当前「AGYMonitor」可见度 |
|---|---|---:|---:|---|
| **Google Antigravity（CLI + Desktop）** | `~/.gemini/antigravity*/conversations/*.db` + `brain/` | **697 个** DB（**682 个**唯一会话） | **6,233.22 MB**（约 **6.09 GB**） | **100%** 已接入（累计核算 **27,648 轮**回复、等效 **$3,444.85**） |
| **OpenAI Codex** | `~/.codex/sessions/**/*.jsonl` | **517 个**会话 JSONL | **1,895.16 MB**（约 **1.85 GB**） | **0%**（完全盲区，开销、工时与活跃会话均未纳入） |
| **Claude Code** | `~/.claude/projects/**/*.jsonl` | **0 个**活跃会话（装有 **4,289 个**插件/技能文件，占 **113.17 MB**） | **114.47 MB** | **0%**（本机当前未产生项目会话，验证了不同用户工具组合差异极大） |

### 2. 运行时开销与链路可达性现状

| 观测维度 | `v2.2.0` 实测数值 | 对比基准 / 口径说明 |
|---|---|---|
| **常驻进程总内存（RSS）** | 主进程 **99.45 MB**（物理 dirty **49.0 MB**）+ Python 子进程 **44.94 MB** | `ps -axo rss` 实测 `/Applications/AGYMonitor.app` 与常驻 `analyze_usage.py --server`；Python 子进程独占近 **31%** 驻留内存 |
| **全量冷扫描耗时** | **3,114.63 ms**（热缓存单次 **132.09 ms**，内存常驻命中 **2.49 ms**） | 扫描本机 **682 个** Antigravity 会话；若直接把 **1.85 GB** Codex 日志塞进现有 Python 脚本，冷启动将突破 **4.5 s** |
| **账单异常集中度** | **235 个**会话（占总数 **34.46%**）贡献了全部 **925 次**「缓存断崖」（等效损耗 **$608.01**）；Top 1 项目独占 **$989.55**（占总开销 **28.73%**） | 来自 `wave2_corpus_backtest.json` 全量回测；开销高度集中在少数重度任务与长会话 |
| **从「开销尖峰」点穿到「具体会话」的点击步数** | **不可达（∞）** | `Cost` 与 `Tokens` 页无任何会话级下钻入口；「黑匣子」仅支持按时间倒序逐个点 `‹` / `›` 翻页 |
| **「黑匣子」可读动作信息密度** | **0 个**文件名 / **0 条**命令名 / **0 条**Git 提交关联 | 瀑布图仅渲染 `thinking` / `tool` / `retryLoop` / `humanWait` 四色色块与总耗时，宽度仅约 **220 pt** |

**<font style="color:#DF2A3F;">综上所述：本机除 6.09 GB Antigravity 数据外已并存 1.85 GB Codex 真实会话，且不同工具装机状态差异显著；同时在已接入的 $3,444.85 账单中，用户看得到宏观尖峰却点不进具体任务，进得了「黑匣子」却看不懂具体干了什么，底下还背着一个 44.94 MB 的常驻 Python 进程</font>**

---

# 三、问题分析

**<font style="color:#DF2A3F;">核心判断：当前产品卡在「有宏观数字、无微观解释；有单端深度、无多端弹性；有原生外壳、无纯原生底座」三个断点上</font>**

## 问题一：「黑匣子」只有心电图色块，且与账单完全断联 —— 查不了账，也看不明白过程

类比银行信用卡账单：如果你月底看到周二刷出去 ¥1,300，正常的账单一定允许你点开周二，看到是哪三笔消费、在什么商户买了什么。但现在的「AGYMonitor」就像一张只画了每日消费柱状图却不给交易明细的对账单；而「黑匣子」则像一段擦掉了字幕的监控录像——只看到进度条上红绿块在闪，却不知道里面发生了什么

> 「我看到周二突然烧了 $180，到底是哪几个任务烧掉的？总不能让我去黑匣子里按左箭头连翻 40 次自己对日期吧」（场景示意）
> 「这个 worker 轨道显示跑了 15 分钟、花了 $14、中间还红了一截重试，它当时到底在改哪几个文件、跑哪条命令卡住了？」（场景示意）

**<font style="color:#DF2A3F;">因此：必须打通「日期/项目开销 → Top 会话列表 → 黑匣子」的点穿路径，并让「黑匣子」悬停直接展示可读的文件、命令与报错摘要</font>**

## 问题二：项目花费只有「投入」没有「产出」 —— 分不清高产推进还是原地空转

类比汽车仪表盘：如果仪表盘只显示「今天烧了 40 升油」，却不显示「开了 500 公里还是原地怠速堵了 6 小时」，驾驶者根本无法判断这箱油花得值不值。在 Agent 越来越自治的背景下，后台跑完 **$150** 的任务，既可能是顺畅合入了 **20 个** Commit，也可能是反复改坏测试最后全被 `git reset` 清空

> 「列表告诉我这周在 AGYMonitor 仓库花了 $989，但这笔钱到底沉淀成了多少真实提交，还是有一半都在跟编译报错死磕？」（场景示意）

**<font style="color:#DF2A3F;">因此：项目开销旁需补齐纯只读的本地 Git 产出对照（提交数与代码净变动），让「花费」与「工程成果」同屏闭环</font>**

## 问题三：多工具并存时状态栏割裂，但强行默认大杂烩又会稀释纯粹性

类比双卡手机的信号栏：重度开发者往往主力用「Antigravity」，同时搭配「Codex」或「Claude Code」（如本机同时存有 **697 个** AGY 会话与 **517 个** Codex 会话）。如果每个工具各挂一个菜单栏 App，状态栏会挤满重复图标，全天真实编程时长也被切成碎片；但反过来，如果把所有用户界面强行改成大杂烩（比如本机并未产生「Claude Code」项目会话，却硬塞一个空的 Claude 配额盘和筛选标签），又会让纯 Antigravity 用户觉得界面变脏、定位失焦

> 「我平时 AGY 和 Codex 换着用，不想菜单栏挂两个监控软件；但我没在用的工具你也别默认摆在面板上占地方，最好设置里让我自己勾选开哪个」（场景示意）

**<font style="color:#DF2A3F;">因此：「跨工具账本」必须采用「底层统一模型 + 设置页显式开关」机制，默认只开 Antigravity，勾选开启后才在各 Tab 动态浮现对应数据源</font>**

## 问题四：常驻 Python 子进程拖累内存、冷启动与零依赖分发体验

类比机械表机芯里塞了一块外挂电子电池：主体界面明明用纯 `swiftc` 和 `libproc` 做到了极致轻量，却为了复用早期脚本保留了一个 **44.94 MB** 的 Python `--server` 进程，不仅让每个核心模型要在 Swift 和 Python 两头对齐防漂移（`test_model_parity.py`），还在新装未配齐开发工具链的 Mac 上存在 `/usr/bin/python3` 弹窗隐患

**<font style="color:#DF2A3F;">因此：在接入 GB 级多工具日志前，应彻底退役 Python 子进程，收敛为纯原生单二进制扫描引擎</font>**

### 问题归因

| 问题 | 本质 | 用户内心 OS（场景示意） |
|---|---|---|
| ❶ 账单与黑匣子断联、色块无语义 | 宏观聚合层与微观步骤层缺少索引桥接与动作提炼 | 「看到某天很贵却点不进去，点进回放也看不懂干了啥」 |
| ❷ 只有花费没有产出参考 | 观测停留在日志目录内，未关联工作区 `.git` 结果快照 | 「花了 $200 到底是交付了功能还是白折腾了一下午？」 |
| ❸ 多工具割裂 vs 单工具纯粹性矛盾 | 缺少按数据源解耦的可选插件层与分片归档隔离 | 「混用工具时想一屏看全，不用的工具别出来碍眼」 |
| ❹ 双语言架构与 Python 常驻开销 | 早期原型期的脚本妥协延续到了生产期 | 「一个原生菜单栏小工具为什么后台还挂着 45 MB 的 Python？」 |

**<font style="color:#DF2A3F;">综上所述：下一阶段演进的核心，是在严守「零侵入只读」与「现有 5-Tab 紧凑体积」的前提下，向下做纯原生单二进制底座，向内打通「账单 → 会话 → 步骤 / Git 产出」的解释链条，向外通过设置开关按需接管主流本地 Agent 数据源</font>**

---

# 四、设计原则

### 1. 绝对只读观察者 ≠ 反向控制 Agent

「AGYMonitor」是精密天文望远镜，不是方向盘。随着沙箱隔离与 Harness 自治能力快速成熟，人工逐条点审批、手动发信号踩刹车都属于过渡期的短命需求，且一旦介入进程控制就会与 Harness 协议强耦合

所以：
- ✅ 所有外部数据库、日志与 `.git` 仓库一律以严格只读方式打开（`?mode=ro` / `?mode=ro&immutable=1` / `mmap(PROT_READ)` / `git --no-optional-locks`）
- ✅ 卸载或退出「AGYMonitor」对任何正在运行的 Agent 会话产生 **0 副作用**
- ❌ 不做「刘海屏原地点击放行/驳回权限审批」（不注入 PTY / 不调写操作 RPC）
- ❌ 不做「失控会话自动熔断器」（不向 Agent 进程发送 `SIGSTOP` / `SIGINT`）
- ❌ 不做「反向暴露本地 Socket / MCP 让 Agent 查询配额自限流」

### 2. 默认纯粹，按需扩容 ≠ 强行全家桶

好工具应当「开箱即克制，打开开关即强大」。就像专业相机默认界面极简，只有拨开自定义拨杆才会露出扩展标尺

所以：
- ✅ 默认状态下仅启用「Antigravity」单一数据源，界面不出现任何多余的来源切换条或空白配额盘
- ✅ 在 `⋯` 菜单提供独立的「数据源（Data Sources）」多选开关，开启某个外部工具后，5 个 Tab 与刘海屏自动融合其数据；关闭开关后**无损、即时**恢复原状，绝不污染原有归档
- ❌ 不为了展示多工具能力而默认扫描用户未授权开启的 `~/.claude` 或 `~/.codex` 目录

### 3. 原地穿透解释 ≠ 另起炉灶开重型大窗或自造分享格式

用户查账的诉求是「5 秒看懂」，不是打开一套复杂的专业分析软件，更不是导出自定义数据包发给别人

所以：
- ✅ 严守 **5 个 Tab** 与现有面板高度预算（菜单栏 `<= 820 pt`、刘海屏 `<= 860 pt`），在面板内部完成「日期/项目 → Top 会话 → 可读黑匣子」的闭环跳转
- ✅ 继续保留并精进图片级「标本卡导出（`⌘E`）」满足社交分享
- ❌ 不新增第 6 个 Tab，也不引入常驻内存的重型独立分析大窗
- ❌ 不做无人使用的「`.agytrace` 脱敏轨迹文件导出与在线检视器」

### 4. 零额外 Token 消耗 & 零外部运行时依赖

所以：
- ✅ 所有步骤摘要、文件改动统计与 Git 产出对齐均由确定性本地规则计算，消耗 **0 个** LLM Token
- ✅ 最终收敛为单二进制原生 App（总常驻内存目标 **`< 28 MB`**，空闲 CPU **`0.0%`**，**0 个**后台脚本子进程）
- ❌ 绝不调用任何大模型 API 去「总结会话内容」

---

# 产品思考

#### Q1：为什么「跨工具账本」要做成设置里的开关，而不是默认自动扫描所有已安装工具？

**A1：做成默认关闭的显式开关，才能同时保住「AGYMonitor 的品牌纯粹性」与「多工具用户的统一视图」，且避免无预期的跨目录磁盘扫描**

1. **体验零噪音**：本机实测 `~/.claude` 目录虽存在（装有插件与技能），但项目会话数为 **0**。若靠检测目录存在就自动开启，界面上会凭空多出空的 `Claude` 筛选项与无数据的配额区；交给用户显式勾选，开哪个就只渲染哪个
2. **隐私边界透明**：部分用户装了多个 CLI 但只想用「AGYMonitor」盯 Antigravity，显式开关意味着「未经勾选绝不触碰 `~/.codex` 或 `~/.claude`」
3. **可逆不脏数据**：配合按数据源分片存储的归档结构，用户随时试开或关掉某个工具，历史统计秒级重算，不会把几家账单永久糊成一锅粥

#### Q2：开启多个工具后，5 个 Tab 分别展示什么？只是后台存起来还是前台全打通？

**A2：前台 5 个 Tab 与刘海屏全部打通展示，后台按数据源独立分片归档**

1. **菜单栏 / 刘海屏 / `Sessions`**：合并展示所有已开启工具的活跃会话与实时总 TPS，会话行左侧用极简等宽角标区分来源（`AGY` / `CDX` / `CC`），点击照常跳去对应终端窗口
2. **`Cost` / `Tokens`**：仅当已开启数据源 `>= 2` 时，顶部浮现紧凑来源筛选条（如 `ALL · AGY · CODEX`）；选 `ALL` 看合并总账与堆叠占比，选单个来源则全页所有图表联动切为该工具视图
3. **`Time`**：合并所有已开启数据源的活跃区间再做 10 分钟间隔去重合并（避免同一时段左手开 AGY、右手开 Codex 导致一天算出 30 小时工时的双计错误）
4. **`Plan`**：对所有已开启的数据源提供完整的一等公民额度视图——当已开启数据源 `>= 2` 时，顶部常驻紧凑的「多源额度速览条」（同屏横向对比 `AGY` / `CODEX` / `CLAUDE` 的 `5H` 剩余百分比与最短耗尽 `ETA`），下方点击对应来源胶囊即可切换查看该工具完整的 270°「轨道相位盘」（含 `5H`、`7D`、子模型限额及 AI Credits / Extra Usage）

#### Q3：为什么砍掉之前讨论过的「Notch 原地审批」「失控断路器」和「`.agytrace` 脱敏分享」？

**A3：前两者越界侵入了 Harness 职责且属于短命需求，后者属于脱离真实习惯的伪需求**

**方案演进记录（已定稿）**：初版头脑风暴曾提出刘海屏审批拦截、进程熔断、本地预算 Socket 与 `.agytrace` 格式；经产品边界审视后全部剔除：
1. **不替 Harness 当保姆**：权限分级放行与死循环自愈是各家 CLI / IDE 内核正在快速内置的能力，外部工具强行接管既脆弱又很快过时
2. **不造没人传的文件格式**：开发者日常只发截图或「标本卡」图片，不存在互传自定义二进制轨迹包的使用习惯

#### Q4：研发顺序为什么是「先做查账穿透与 Git 对照（v2.3）→ 再去 Python 原生化（v3.0）→ 最后接多工具开关（v3.1）」，而不是先接多工具？

**A4：避免把 Codex / Claude 解析器在 Python 和 Swift 里重复写两遍，同时让用户在第一个小版本就拿到可感知的体验升级**

1. **第一阶段不碰重底座就能快速出彩**：「账单点穿」「可读黑匣子」与「Top 项目 Git 对照」主要落在现有的纯 Swift 层（`Core_Replay.swift`、`SessionReplayService.swift`、`Views_InstrumentCost.swift`），无需往即将退役的 `analyze_usage.py` 里堆大段新逻辑
2. **先换引擎再扩容，省掉双倍返工**：本机仅 `AGY + Codex` 落盘体积已达 **8.13 GB**（**1,214 个**会话库/文件）。如果先在 Python 里写一遍 Codex / Claude 扫描器，冷启动会直接劣化到 **4.5 秒以上**，到了 `v3.0` 还得全部推倒用 Swift 重写一遍；因此先在 `v3.0` 完成纯原生扫描引擎替换，再在 `v3.1` 基于原生 `AgentSourceAdapter` 协议一次性接入多工具，工程损耗最小

#### Q5：Git 产出对照怎么算才诚实？如果一个会话跨多个仓库、或者代码还没 `commit` 怎么办？

**A5：严格按「工作区目录 + 会话活跃时间窗」匹配本地 Git 提交记录，未提交改动单独标为工作区未落盘状态，绝不硬凑虚假归因**

1. **只认真实落盘 Commit（默认聚合全部本地分支）**：对 `Cost` 页展示的 Top 工作区，在选中时间范围（Today / Week / Month）内默认执行只读 `git -C <repo> --no-optional-locks log --branches --no-merges --since=... --until=... --shortstat --format=%H`（按 Commit SHA 去重聚合全部本地分支，覆盖多 git worktree 并行开发而不漏计），提取真实 `commits` 数与 `+insertions / -deletions`
2. **明确口径是「项目周期产出对照」而非「单轮因果证明」**：UI 上呈现为项目名右侧的伴随指标（如 `$142.80 · 18c +2.4k/-680`），诚实表达「这段时间你在该仓库投了多少算力、该仓库同期落了多少提交」，不去伪造细粒度到单行代码的归因

---

# 方案设计

### 术语统一

| 术语 | 产品含义 | 技术 / 数据映射 |
|---|---|---|
| **数据源（Agent Source）** | 产生本地会话与开销的编码 Agent 工具种类 | `enum AgentSource: String, Codable, CaseIterable, Sendable`（`.antigravity`、`.codex`、`.claudeCode`） |
| **跨工具账本（Multi-Harness Ledger）** | 开启外部数据源开关后，多工具合并核算与分源筛选能力 | `EnabledSourcesState` + 分源归档结构 `UsageArchiveData`（`schemaVersion = 3`） |
| **账单点穿（Cost Drill-Down）** | 从 `Cost` / `Tokens` 的某一天或某项目点击展开 Top 会话并跳入回放 | `CostDrillDownState`（纯状态机，归属 `Core_UIState.swift`）+ `SessionSummaryDigest` |
| **动作摘要卡（Step Digest）** | 「黑匣子」中悬停或点击某段色块时展示的可读操作摘要 | `ReplayStepDigest`（提取工具名、脱敏相对路径文件名、命令首词/退出码、错误类型） |
| **Git 产出对照（Git Outcome）** | 项目周期开销旁并列展示的本地只读 Git 提交与行变动统计 | `WorkspaceGitOutcome`（`commitCount`、`insertions`、`deletions`、`isGitRepo`） |
| **纯原生扫描引擎（Native Scanner）** | 替代 `analyze_usage.py` 的单二进制 `mmap` + 只读 SQLite 增量扫描器 | `Core_NativeScanner.swift`（纯解析逻辑）+ `NativeUsageScanner.swift`（I/O 外壳） |

### 页面与交互结构总览（Before / After）

严守现有 **5 个 Tab + 刘海屏 + 底栏 `⋯` 菜单**，不增加顶层导航层级：

| 区域 | Before（`v2.2.0`） | After（`v2.3 → v3.1`） |
|---|---|---|
| **底栏 `⋯ → 数据与快捷键`** | 仅全局快捷键开关 + 本地历史归档开关 | 新增「扩展数据源」分组：`☑ Codex (~/.codex)`、`☑ Claude Code (~/.claude)`（默认均关闭） |
| **01 · Cost / 02 · Tokens** | 仅看总体与模型分布；日期柱与项目行不可点击 | ① 开启多源时顶部出现 `ALL · AGY · CODEX · CLAUDE` 胶囊条<br/>② 点击任意日期脊线或项目行，原位展开 **Top 5 高开销会话抽屉**，支持一键跳入对应「黑匣子」<br/>③ Top 项目行右侧追加只读 Git 产出标签（如 `18c · +2.4k/-680`） |
| **03 · Time** | 仅统计 Antigravity 活跃区间 | 按已开启数据源做跨源区间并集（Union）后再跑 10 分钟间隔合并，真实反映全天 AI 协作总时长 |
| **04 · Sessions（Live & Black Box）** | Live 仅展示 AGY；黑匣子仅靠 `‹` `›` 盲翻，悬停色块无具体动作内容 | ① Live 合并已开启工具的活跃会话（带 `AGY`/`CDX`/`CC` 微标）与终端跳转<br/>② 黑匣子顶部支持按日期/项目过滤定位，悬停瀑布图色块弹出「动作摘要卡」（改了什么文件、跑了什么命令、报了什么错） |
| **05 · Plan** | 仅展示 Antigravity 双轨道盘与 Google One AI Credits | 开启多源时顶部常驻「多源 `5H` 水位速览条」，下方支持按 `AGY · CODEX · CLAUDE` 切换完整的 270°「轨道相位盘」与 `7D` / Extra Usage 明细 |
| **后台进程模型** | `AGYMonitor` + 常驻 `Python analyze_usage.py --server`（双进程约 **144 MB** RSS） | 单一 `AGYMonitor` 原生进程（**0** 子进程，目标常驻 RSS **`< 28 MB`**） |

---

### 模块 1：「账单点穿」与「可读黑匣子」（`v2.3`）

1. **账单点穿交互流（`Cost` → 会话抽屉 → `Black Box`）**
   - **触发入口**：在 `Cost` 页点击「30 天地形脊线」上的某一天，或点击下方「Top Workspaces」中的某一个项目行（再次点击同一目标或按 `Esc` 收起）
   - **原位内联抽屉**：在被点击模块下方平滑展开紧凑列表（最多展示开销最高的 **5 条**会话，高度受 `PanelHeightBudget` 约束自动进入内部滚动），每行展示：`[拓扑微标] 会话标题（脱敏截断） · 模型微标 · 耗时 · $花费 · [▶ 回放]`
   - **一键直达回放**：点击任意会话行，面板自动切至 `04 · Sessions → BLACK BOX` 并直接加载该 `conversation_id` 的时间轴（无需再按 `‹` `›` 盲翻）

2. **黑匣子「动作摘要卡（Step Digest）」**
   - **数据提取口径（纯本地只读，零正文泄露）**：在 `SessionReplayService.swift` 解析 `conversations/<cid>.db` 与 `transcript.jsonl` 时，按时间段聚合工具调用元数据：
     - 文件操作（`read_file` / `edit_file` / `write_file`）：仅保留工作区相对路径或 `basename`（严格剥离 `/Users/<name>` 前缀），合并同类项（如 `编辑 QuotaService.swift 等 3 个文件`）
     - 终端命令（`run_command`）：仅提取可执行程序首词与子命令（如 `swift test`、`git status`、`bash scripts/check.sh`），剥离环境变量、Token 参数与长管道内联脚本
     - 异常与审批（`step_type=17` / `status=9`）：展示错误状态码/类别与等待审批的工具名
   - **悬停与点选呈现**：鼠标悬停或用 `←` / `→` 步进停留在瀑布图某一段时，在瀑布图底部固定信息槽原位刷新两行等宽摘要（不弹遮挡视线的大浮窗，防止越出面板边界）

3. **空值兜底矩阵（模块 1）**

| 元素 / 场景 | 完整 SQLite + JSONL 会话 | 仅有 SQLite（无 `transcript.jsonl`） | 历史归档旧日期（原始会话已从磁盘清理） |
|---|---|---|---|
| **日期 / 项目点击抽屉** | 展示 Top 5 会话明细与 `[▶ 回放]` 按钮 | 正常展示（从 `conversations/<cid>.db` 提取标题与花费） | 展示单行灰字提示：「原始会话日志已清理，仅保留日度汇总账单」 |
| **黑匣子文件 / 命令摘要** | 展示工具名 + 相对文件名 / 命令首词 | 从 `steps.metadata` protobuf 提取工具名（`ToolCall.f2`），无路径时仅展示工具名与次数 | 不可进入回放（按钮置灰隐藏） |
| **报错段（`retryLoop`）说明** | 展示脱敏错误类别 + 重试次数 + 耗时 | 展示 `STEP_ERROR` 状态码 + 耗时 | 同左 |

---

### 模块 2：项目级「Git 产出对照」（`v2.3`）

1. **计算规则**
   - 扫描范围仅限当前周期（Today / Week / Month）排名前 **5** 的本地工作区目录（最多 **5 次**轻量只读查询，结果按 `(repoPath,HEAD_mtime,rangeKey)` 内存缓存）
   - 使用只读无锁参数调用 `/usr/bin/git -C <workspace_path> --no-optional-locks log --branches --no-merges --since=<start> --until=<end> --shortstat --format=%H`（按 Commit SHA 去重），汇总 `commitCount`、`insertions`、`deletions`
   - 单次查询设 **150 ms** 硬超时保护，大型单仓超时则静默降级不阻塞 UI

2. **展示规则与空值兜底矩阵（模块 2）**

| 工作区状态 | Top Workspaces 行展示格式 | 悬停补充说明 |
|---|---|---|
| **正常 Git 仓库且周期内有提交** | `AGYMonitor` 居左，右侧展示 `$142.80 · 18c +2.4k/-680` | 展示完整周期提交数、新增行数、删除行数及平均每 Commit 等效成本 |
| **正常 Git 仓库但周期内 0 提交** | 仅展示 `$38.20 · 0 commits`（弱化灰字） | 若工作区存在未提交改动（`git status --porcelain` 非空），标注「含未提交本地改动」 |
| **非 Git 目录（如 `~` 或普通文件夹）** | 仅展示 `$19.50`（隐藏 Git 字段，不显示报错或占位横线） | 仅展示会话数与 Token 总量 |
| **目录已移动或删除** | 仅展示 `$64.00`（隐藏 Git 字段） | 标注「本地目录已移除」 |

---

### 模块 3：纯原生「零 Python 扫描内核」（`v3.0`）

1. **架构替换路径**
   - 移除 `Resources/analyze_usage.py` 与 `Sources/UsageScriptClient.swift`，新增纯算法层 `Sources/Core_NativeScanner.swift` 与轻量文件调度壳 `Sources/NativeUsageScanner.swift`
   - **JSONL 解析**：复用并扩展 `Core_Transcript.swift` 已验证的 `memchr` + 8 字节 SWAR 零拷贝 UTF-8 扫描器，配合 `mmap(PROT_READ)` 顺序预读（`POSIX_MADV_SEQUENTIAL`），跳过无关行（`GENERIC` / `SYSTEM_MESSAGE` 前缀字节短路）后仅解构计费与时间戳字段
   - **SQLite 补充解析**：直接链接 macOS 系统自带 `libsqlite3.dylib`，沿用 `AGYLocator.sqliteReadOnlyURIs` 双级只读回退（`?mode=ro` → `?mode=ro&immutable=1`），批量提取 `gen_metadata` 中的 `cache_write`、`CHECKPOINT` 与 `conversation_summaries.db` 工作区映射
   - **增量缓存兼容与升级**：保留 `~/Library/Caches/AGYMonitor/scan-cache-v3.bin`（紧凑二进制或确定性 JSON 缓存，按 `(inode, mtime_ns, size)` 命中），热扫描在后台 `DispatchQueue(qos: .utility)` 内 `< 1.5 ms` 完成

2. **等价性与安全护栏**
   - 在退役 `analyze_usage.py` 前，将 `analyze_usage.py` 移入 `Tests/Fixtures/reference_scanner.py` 作为测试期黄金参照（Golden Oracle），在本机语料与合成边界用例上验证「原生引擎 vs 参考脚本」在总金额、模型分档、跨日时区切分（含夏令时跳变 `CE-09a/b`）与「缓存断崖」计数上 **100% 逐位一致**，打包 `.app` 时完全剔除任何 `.py` 文件

---

### 模块 4：可开关的「跨工具账本」（`v3.1`）

1. **开关设计与状态机**
   - 入口位置：`⋯ → 数据与快捷键（Data & Shortcuts） → 扩展数据源（Additional Sources）`：
     - `Antigravity`（内置常开，显示灰钩 `✓ Antigravity` 作为基准说明）
     - `Codex (~/.codex)`（默认未勾选）
     - `Claude Code (~/.claude)`（默认未勾选）
   - 状态管理：在 `Core_UsageState.swift` 新增 `DataSourceSelectionState`（持久化于 `UserDefaults`），切换开关立即触发增量重聚合与 `FSEvents` 监听目录动态增减（关闭某数据源时立即停止监听其目录，保持 **0%** 额外唤醒）

2. **三大数据源只读适配口径**

| 数据源 | 会话与 Token 账单来源 | 活跃会话（Live）发现机制 | 配额（Plan）只读来源 |
|---|---|---|---|
| **Antigravity** | `~/.gemini/antigravity*/brain/**/transcript.jsonl` + `conversations/*.db` | `libproc` 扫描 `presence/*.lock` + `conversation_summaries.db` | Cloud Code PA 接口 + `state.vscdb` OAuth 兜底 |
| **Codex** | `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`（解析 `token_count` / `turn_context` 事件，按 `cached_input_tokens` 拆算缓存命中） | `libproc` 扫描运行中 `codex` 进程打开的活跃 `.jsonl` / CWD + 文件尾 `mtime` 活性判定 | 读取本地会话最新落盘的 `rate_limits` 快照（`primary` 5h 窗口 + `secondary` 7d 窗口剩余百分比与 `resets_at`）及 `~/.codex/auth.json` 账号套餐信息 |
| **Claude Code** | `~/.claude/projects/**/*.jsonl`（按 `message.id` + `requestId` 去重计费，区分 `cache_creation_input_tokens` 与 `cache_read_input_tokens`） | `libproc` 扫描运行中 `claude` 进程 TTY / CWD + 活跃项目 JSONL 尾状态 | 复用「CCCostMonitor」已验证方案：通过 `CredentialLocator` 探测 `CLAUDE_CODE_OAUTH_TOKEN`、`~/.claude/.credentials.json` 或 Keychain `Claude Code-credentials*`（属性探测不带 `-w` 零无故弹窗，按 `mdat` 选最新项），查询 `api.anthropic.com/api/oauth/usage`（5 分钟缓存 + `429 Retry-After` 冷却），展示 `5h`、`7d`、`7d Sonnet/Opus` 与 Extra Usage |

3. **分源无损归档（`UsageArchive` Schema v3）**
   - 将 `~/Library/Application Support/AGYMonitor/archive/YYYY-MM.json` 从「扁平日汇总」升级为「按 `AgentSource` 分桶存储」（旧 `v2` 归档在首次启动时无损自动迁移至 `.antigravity` 桶下，不丢历史）
   - 视图层展示时按当前勾选的 `enabledSources` 实时求和：打开 `Codex` 立即合入历史与当月 Codex 账单；关掉 `Codex` 立即只显示 Antigravity 账单，两边历史数据互不覆盖

4. **空值兜底矩阵（模块 4）**

| 场景 | `Cost` / `Tokens` 顶部筛选条 | `Sessions` 实时列表 | `Plan` 配额页 |
|---|---|---|---|
| **仅默认开启 Antigravity** | **完全隐藏筛选条**（0 像素占用，与现版视觉完全一致） | 仅展示 Antigravity 会话，不显示多余 `AGY` 来源角标 | 仅展示现有 Antigravity 双轨道盘 + AI Credits |
| **勾选了某外部源，但本机无会话或未登录订阅** | 筛选条展示该标签，切过去时显示「未检测到本地会话记录（`~/.claude`）」引导态 | 无影响，不渲染空分组 | 顶部速览条与切换项保留该数据源，未检测到订阅凭据（如纯 API Key 或未执行 `claude login` / `codex login`）时明确展示「未检测到订阅凭据」引导态，不静默吞没 |
| **勾选开启 `>= 2` 个有效数据源** | 显示 `ALL · AGY · CODEX · CLAUDE`，支持键盘或点击秒切 | 统一按活跃优先级排序，标题前带 `[AGY]` / `[CDX]` / `[CC]` 等宽微标 | 顶部同屏并排展示各源 `5H` 剩余水位与耗尽 `ETA`，下方按选中源完整渲染 270°「轨道相位盘」与 `7D` / Extra Usage 详情 |

---

# 数据依赖总表

### 1. 外部只读数据源映射表

| 数据内容 | 物理路径 / 系统接口 | 读取方式 | 消费模块 |
|---|---|---|---|
| **AGY 会话步骤与生成元数据** | `~/.gemini/{antigravity-cli,antigravity,antigravity-ide}/conversations/*.db` | `sqlite3_open_v2` 只读双 URI 回退 | 原生扫描器、「可读黑匣子」、实时门禁感知 |
| **AGY 工作区与摘要索引** | `~/.gemini/<surface>/conversation_summaries.db` + `transcript.jsonl` | 只读 SQLite + `mmap` SWAR 扫描 | 项目归属、「账单点穿」、工时合并 |
| **Codex 历史轨迹与额度快照**（开关控制） | `~/.codex/sessions/**/*.jsonl` + `~/.codex/auth.json` | `mmap` 只读扫描（仅开关开启时触发） | 跨工具 Cost / Tokens / Time / Plan / Live |
| **Claude Code 历史轨迹与订阅配额**（开关控制） | `~/.claude/projects/**/*.jsonl` + `.credentials.json` / Keychain `Claude Code-credentials*` | `mmap` 只读扫描 + `/usr/bin/security` 属性探测 + OAuth Usage 接口 | 跨工具 Cost / Tokens / Time / Plan / Live |
| **本地 Git 周期提交统计** | `<workspace>/.git` | `/usr/bin/git --no-optional-locks log --shortstat`（150 ms 超时） | `Cost` 页 Top Workspaces 产出对照 |
| **活跃终端进程与文件句柄** | Darwin `libproc`（`proc_listpids` / `proc_pidinfo`） | 纯内存系统调用（0 子进程派生） | 多工具活跃会话发现与点击跳终端 |

### 2. 核心代码与状态机改造清单（遵守 `AGENTS.md` 纯洁性契约）

| 层级 | 新增 / 修改文件 | 核心职责与不变量约束 |
|---|---|---|
| **纯 Foundation 核心（`AGYCore`）** | `Core_Models.swift`、`Core_UsageArchive.swift` | 引入 `AgentSource`、`SessionSummaryDigest`、`WorkspaceGitOutcome`；归档升级至 `schemaVersion = 3` 分源无损结构 |
| **纯 Foundation 核心（`AGYCore`）** | `Core_UIState.swift`、`Core_UsageState.swift` | 新增 `CostDrillDownState`（单点互斥展开、切 Tab 自动复位）与 `DataSourceSelectionState`（零阴影布尔值） |
| **纯 Foundation 核心（`AGYCore`）** | `Core_Replay.swift` | 扩展 `ReplaySegment` 挂载脱敏 `ReplayStepDigest`（路径强制相对化、命令参数强制剥离） |
| **纯 Foundation 核心（`AGYCore`）** | `Core_NativeScanner.swift`、`Core_ExternalParsers.swift`、`Core_CredentialLocator.swift`（新增） | 纯字节输入输出的多源 JSONL / Protobuf 计费、缓存断崖、时区切分与外部凭据定位编码逻辑（`import Foundation` only，同步注册进 `Package.swift` `sources:`） |
| **App I/O 外壳层** | `NativeUsageScanner.swift`、`GitOutcomeService.swift`（新增，同步加入 `Package.swift` `exclude:`）及 `QuotaService.swift` 扩展 | 封装 `mmap`、`sqlite3` C API、带超时的只读 `git log` 与按数据源隔离的多源 `QuotaService` 调度；退役 `UsageScriptClient.swift` 与 `Resources/analyze_usage.py` |
| **视图与菜单层** | `Views_Menus.swift`、`Views_InstrumentCost.swift`、`Views_SessionReplay.swift`、`Views_Plan.swift`、`Localization.swift` | 落地数据源开关、账单点穿抽屉、黑匣子摘要槽、多源筛选条与 4 语言（简/繁/英/日）完整词条对齐 |

---

# 开发节奏与验收标准

整体分 **3 个独立可发布阶段**推进，每个阶段结束均保持主干随时可打包 Release 的稳定状态：

| 阶段 | 版本号 | 核心交付内容 | 为什么排在这一步 |
|---|---|---|---|
| **第一阶段：查账闭环** | **`v2.3.0`** | ① `Cost` 日期/项目一键点穿展开 Top 5 会话并直达回放<br/>② 「黑匣子」悬停展示脱敏文件、命令与报错摘要<br/>③ Top 5 工作区补齐只读 Git 提交与行变动对照 | 纯 Swift 视图与回放层改造，研发周期最短、用户每天查账体感提升最直接，且不往即将退役的 Python 脚本里写重复代码 |
| **第二阶段：纯血原生底座** | **`v3.0.0`** | ① 纯 Swift + C `sqlite3` + `mmap` 扫描内核全面替代 `analyze_usage.py`<br/>② 彻底移除常驻 Python `--server` 子进程<br/>③ 建立针对历史黄金脚本的逐位等价回归测试集 | 在引入多工具 GB 级日志前先把引擎换成毫秒级纯原生架构，一步砍掉 **44.94 MB** 子进程内存，为多数据源铺平高性能接口 |
| **第三阶段：跨工具账本开关** | **`v3.1.0`** | ① `⋯ → 数据与快捷键` 上线 `Codex` / `Claude Code` 显式开关<br/>② `UsageArchive` v3 分源无损归档自动迁移<br/>③ 5 个 Tab 与刘海屏支持多源融合展示、`ALL/单源` 切换及终端跳转 | 直接在 `v3.0` 原生 `AgentSourceAdapter` 协议上一次性实现多源解析，开箱保持纯粹，开启即接管本机 **1.85 GB+** Codex 等全量轨迹 |

### 验收指标与工程门禁

| 层级 | 指标项 | 硬门禁标准 | 验证手段 |
|---|---|---|---|
| **结果指标（用户体验）** | 异常账单归因路径 | 从看到某日/某项目费用尖峰，到看清具体烧钱会话及关键修改文件/报错命令，全流程 **<= 2 次点击、<= 5 秒** | 真实会话端到端走查 + `docs/render_mockups.swift` 视觉验收 |
| **结果指标（多源隔离性）** | 开关可逆与零污染 | 默认状态与 `v2.2.0` 视觉完全一致；反复开关 `Codex` / `Claude Code` **10 次**，单源金额与工时误差为 **$0.0000 / 0 秒** | 新增分源归档属性测试 |
| **性能与资源门禁** | 常驻进程数与内存预算 | 后台子进程数 **= 0**（`v3.0+`）；应用冷启动后热态总物理内存 footprint **`<= 32 MB`**（较 `v2.2.0` 双进程下降 **> 50%**），空闲 CPU **`0.0%`** | `vmmap -summary`、`ps`、`scripts/benchmark.py` |
| **性能与资源门禁** | 大语料扫描耗时 | 本机 **8.13 GB**（AGY **697 DB** + Codex **517 JSONL**）全开状态下：冷扫描 **`< 350 ms`**（较 Python 提速 **> 8x**），热增量扫描 **`< 2.0 ms`** | `scripts/benchmark.py` 实测门禁 |
| **界面与安全门禁** | 面板高度、隐私与形式化验证 | 菜单栏面板高度 **`<= 820 pt`**、刘海屏 **`<= 860 pt`**（**0 pt** 溢出）；脱敏测试集 **0 条** `/Users/<name>` 或命令行密钥泄露；新增状态机全部通过 `FormalInvariantTests.swift` 穷举 BFS 无死锁证明；4 语言词条对齐 **100%** 通过 `bash scripts/check.sh --build` | CI 与本地 `scripts/check.sh --build` 全量门禁 |
