# Windows 版对齐 macOS 版：路线图与交接

目标：把 macOS 版（`Sources/DocDazi`，Swift）的功能全部对齐到 `desktop/`（Tauri 2 + Svelte 5，Windows 为主，Linux 共用代码）。

- 工作分支：`windows-sync`。文中的提交号来自改名前的旧仓库，本仓库里查不到。
- **行为以 Swift 源码为准**，`README.zh-CN.md` 是最快的概览。每期开始前，先从对应 Swift 文件列出行为清单，作为该期验收清单。
- 代码注释里的 `contract.md` 指本文“接口约定”一章，章节号（§1–§8）一致。

## 进度

| 期 | 内容 | 状态 |
|---|---|---|
| 0 | 每窗口文档模型、Rust 服务层、Svelte 重写、测试 | 已实现；Windows 上 T1–T8、重启、查找、裸域名渲染已通过，仓库所有者已用单 exe 验收。未测：安装程序、双击打开 |
| 1 | 多窗口、双窗格、更多文件类型 | 已实现，仓库所有者已在 Windows 上验收（1.1–1.9） |
| 2 | 本仓库对 macOS 版的改动（中文、右侧大纲、Git 等） | 已实现，仓库所有者已在 Windows 上验收（2.1–2.11） |
| 3a | 笔记与文件：3.1–3.7、3.13 | 已实现，仓库所有者已在 Windows 上验收 |
| 3b | 网页、终端、演示、数学公式、导出、更新：3.8–3.12、3.14、3.15 | 已实现，仓库所有者已在 Windows 上验收；自动更新由发布工作流实测 |
| 4 | 图片、PDF、音视频、SVG、Jupyter 笔记，GBK 和 UTF-16 编码（macOS f326ba4..d3d1ff4） | 已实现，仓库所有者已在 Windows 上验收 |

第 0 期最后两批修复（4dcfce3、7f0ff84）没有再经代码审查。

## 开工准备

需要 Node 22、Rust 1.89 或更新、Visual Studio C++ 生成工具。

```powershell
git clone -b windows-sync https://github.com/eiaao/docdazi.git
cd docdazi\desktop
npm ci
npx playwright install chromium
```

| 命令（在 `desktop` 目录） | 作用 |
|---|---|
| `npx tauri dev` | 调试运行 |
| `npm test` | 前端单元测试（vitest） |
| `npm run test:e2e` | 界面测试（Playwright，内存平台，不启动 Tauri） |
| `npm run check:contract` | 前端调用的命令是否都在 Rust 注册 |
| `cargo test`（在 `src-tauri` 目录） | Rust 测试 |
| `npx tauri build` | 安装包，输出在 `src-tauri\target\release\bundle\nsis\` |

7f0ff84 时的结果：vitest 64、Playwright 40、cargo 65 全部通过（在 macOS 上运行；cargo 是 4dcfce3 的结果，之后 Rust 未改）。Windows 上同一提交：vitest 64、Playwright 40、cargo 57 全部通过；cargo 少的 8 个只在 Unix 上编译。

第 2 期完成时（Windows）：vitest 157、Playwright 76、cargo 78 全部通过。第 3 期第一批（3a）：vitest 167、Playwright 91、cargo 87 全部通过。第二批（3b）：vitest 182、Playwright 102、cargo 98 全部通过。第 4 期：vitest 193、Playwright 109、cargo 108 全部通过。同步 51837d0 后：vitest 193、Playwright 110、cargo 107 全部通过。同步 a863e39 后：vitest 197、Playwright 112、cargo 108 全部通过。改名为 DocDazi 后：vitest 197、Playwright 112、cargo 109 全部通过。

## 工作规则

- 每期完成后在 Windows 上验收，再开始下一期。合并到 `main` 需要仓库所有者明确同意。发布走 `.github/workflows/desktop.yml`（2026-12-25 仓库所有者同意建立发布流程）；除此之外不新增 CI 工作流。
- 先写会失败的测试，再修。不为了通过而删除或放宽测试。
- 外部数据只在入口校验一次；不吞错误；不给不可能的状态加分支；不提前抽象。
- 同一处设计连续两轮都在补漏洞时，停下来换统一模型。“冻结”模型就是这样来的。
- 新界面文案要同时有简体中文、英语、西班牙语；行为变化要更新 README。
- `.starlink/`、`.claude/` 不提交。

## 已定的决策

- **范围**：全部对齐。不做 macOS 专有的 Quick Look、Finder 标签、公证，以及设置里的 Mac 默认应用页。
- **应用身份**：`DocDazi`（简体中文界面显示“文档搭子”），`io.github.eiaao.docdazi`，程序文件 `docdazi.exe`，从 0.1.0 开始。更新来源是 `eiaao/docdazi`（`updates.svelte.js`、`tauri.conf.json`、`Cargo.toml`）。
- **旧数据**：以前叫 `MD Lite CN`（`io.github.eiaao.mdlite`）。改名后第一次启动时，把旧数据目录复制到新目录，旧目录不动（`services.rs` 的 `adopt_old_data`）。旧版还在运行时提示先退出。
- **关窗口不询问**（包括最后一个窗口）：有路径的直接保存，未命名的写到 Recovered 并加入最近文件。只有 Ctrl+Q 和安装更新会逐个询问，任何一处取消就整体回滚。
- **外部修改冲突**用正文上方的横幅处理：保留我的、用磁盘的、另存为。
- **关窗格**是把标签并入另一个窗格，不是关闭文档。
- 还没有本仓库 Windows 版的存量用户，不需要兼容旧数据。

## 第 1 期：底座

| # | 功能 | 参考 |
|---|---|---|
| 1.1 | 新建窗口；标签移到新窗口，保留撤销历史和阅读位置 | `Workspace.swift`（`detach`）、`AppScenes.swift` |
| 1.2 | 双窗格：标签在窗格间移动、关闭窗格 | `Workspace.swift`（`place`、`closePane`） |
| 1.3 | 拖动标签或文件：左右半边开窗格，中间加为标签，显示落点预览 | `Workspace.swift`、`DocDaziApp.swift` |
| 1.4 | 窗口置顶 | `Workspace.swift`（`floating`） |
| 1.5 | 文件类型：代码、配置、CSV/TSV 表格、TXT、日志，各有图标 | `FileTypes.swift`、`TextDetection.swift` |
| 1.6 | 日志只读，跟随新行；大日志只读末尾 2 MB | `ReaderStore.swift`（`logTail`、`logWindow`） |
| 1.7 | 压缩成一行的 JSON 自动缩进显示，键顺序不变 | `FileTypes.swift`（`prettyJSON`） |
| 1.8 | 打开和另存为对话框、文件关联按类型处理 | `FileTypes.swift`、`tauri.conf.json` |
| 1.9 | 恢复多个窗口、窗格和各自的标签 | `Session.swift` |

### 1.5–1.8 行为清单（已完成）

- 类型由前端 `src/lib/fileTypes.js` 判断：先看扩展名和文件名，看不出再看内容。取值为 `markdown`、`text`、`csv`、`tsv`、`log`、`svg`、`notebook`、`code:<语言>`、`view:<image|pdf|media>`。保存内容不会改变类型，重新读取和另存为会重新判断。
- 非 Markdown 没有编辑模式（Ctrl+2 进源码）、格式栏和大纲；状态栏显示行数和类型，纯文本仍显示字数。
- CSV/TSV 显示为表格，最多 1000 行，超出时注明总数。代码超过 40 万字符不高亮。
- 日志只读，也不会被 Ctrl+S 写回。超过 2 MB 只读末尾，从整行开始。停在末尾时跟随新行，往上滚就停止跟随，滚回末尾恢复。
- 压缩成一行的 JSON 只在阅读时缩进，文件不变。
- 打开对话框可多选，不按类型过滤；另存为沿用原扩展名。
- 安装程序只把 `.md` 类设为默认打开，其他类型只出现在“打开方式”里（`src-tauri/open-with.nsh`，扩展名清单要与 `fileTypes.js` 的文本类一致；只能查看的图片、PDF、音视频不登记，与 macOS 相同）。

### 1.1–1.4、1.9 行为清单（已完成）

- Ctrl+Shift+N 新建窗口，沿用当前工作文件夹，位置比原窗口错开一点。
- Ctrl+Alt+N 或标签右键菜单把标签移到新窗口，未保存的文字、撤销历史、模式和阅读位置都保留。窗口里只有一个标签时不可用。
- Ctrl+Alt+←/→ 把标签移到左右窗格，没有第二个窗格时新建。最后一个标签离开后窗格关闭。
- Ctrl+Alt+W 或标签栏末尾的按钮关闭窗格，标签并入另一个窗格。
- 标签、左栏文件、从资源管理器拖入的文件：拖到正文左右 30% 在旁边打开，中间作为标签打开；拖到标签栏上插在该标签之前。已有两个窗格时不再分左右。松手前显示落点，Esc 取消。
- 标签可以拖到另一个文档搭子窗口，加入那里的窗格；拖到窗口外的其他地方不做任何事。
- 工具栏图钉让窗口置顶，不跨次保存（与 macOS 相同）。
- 关闭窗口的最后一个文档：留下空白标签页，窗口和工作文件夹保留；再关闭这个空白标签页才关闭窗口（最后一个窗口关闭后应用退出）。最后一个标签移到别的窗口时，窗口随之关闭。
- 只有一个文档时也显示标签栏；只有一个空白标签页时不显示。标签放不下时用滚轮横向移动，当前标签总在可见范围内。
- 重启后恢复所有窗口、窗格、标签、选中项和焦点。窗口大小和位置不恢复。
- 已在另一个窗口打开的文件，会切到那个窗口的那个标签。

实现要点：
- 每个窗格有自己的 `PaneView`（`pane.view`），`workbench.view` 是当前窗格的。窗格内的元素用 `p-` 开头的 class，不用 id。查找高亮名 `find` 由所有窗格共用，各自增删自己的范围。
- 编辑器状态会换到另一个窗格的编辑器里，所以文字变化按文档找窗格，不能依赖创建它的那个 `PaneView`。
- 标签拖动用指针事件（`src/lib/drag.js`），不用 HTML5 拖放，否则会和 Tauri 的原生文件拖放冲突。落点统一由 `src/lib/drop.js` 计算。
- `origin`（来源）和 `kind`（类型）是两个字段，不要合并。

## 第 2 期：本仓库对 macOS 版的改动

来自 `git log 3da0add..main`。

| # | 功能 | 参考 |
|---|---|---|
| 2.1 | 简体中文，默认跟随系统 | `SimplifiedChinese.swift`、`ReadingPreferences.swift`；前端 `src/i18n.svelte.js` |
| 2.2 | 侧栏：操作合为一行，可拖动宽度并记住，双击恢复默认 | `Sidebar.swift`、`DocDaziApp.swift` |
| 2.3 | 按文件名或相对路径搜索文件树 | `Sidebar.swift`、`Workspace.swift`；`WorkspaceFileSearchTests.swift` |
| 2.4 | 支持的文件 / 全部文件；显示隐藏文件；取消扫描上限，只渲染可见行；无扩展名文件按内容识别 | `Workspace.swift`、`TextDetection.swift`；`WorkspaceFilterTests.swift` |
| 2.5 | 去掉工具栏的 GitHub 星标按钮 | 前端 `App.svelte` 的 `star`、`Toolbar.svelte` |
| 2.6 | 文件树显示 Git 状态（M、A、U、!、忽略变灰、文件夹圆点） | `GitStatus.swift`；`GitStatusTests.swift` |
| 2.7 | 最近的文件夹，每个文件夹记住并恢复自己的标签 | `RecentFolders.swift`、`Session.swift`、`Workspace.swift`（`switchFolder`） |
| 2.8 | 退出和切换文件夹共用一套保存询问 | `Workspace.swift`（`confirmDiscard(in:)`） |
| 2.9 | 改动标记，底部栏有开关。原来和 Git 比，现在和“上次看过”比，见“看改动” | `GitLineChanges.swift`、`TextKitSupport.swift`；`GitLineChangesTests.swift` |
| 2.10 | 大纲常驻正文右侧，工具栏开关；源码模式不显示 | `DocDaziApp.swift`（`outlinePanelVisible`） |
| 2.11 | 分屏时源码侧可滚过文末；点大纲后高亮准确 | `DocumentView.swift`、`TextKitSupport.swift` |

中键关闭标签在第 0 期已完成。

已定的细节：
- **打开文件的三种动作**：能显示的在应用内打开；其他文档交给系统应用；可执行程序只在文件夹中定位，**绝不启动**。按内容推断出的脚本不提供“运行”。动作由 Rust 的 `folder.rs` 判断，前端照做。
- **文件树**：不限制深度和数量。链接和联接点只列出，不进入。
- **改动标记**：和“上次看过”比，不再和 Git 比；停止输入约 1 秒后更新；行尾空格、换行符和纯空行的变化不标；阅读模式里正文按块标，代码、纯文本按行标，编辑模式按行标；开关全局共用，默认开。
- **Git 命令**要固定参数，不受用户配置影响，也不触发 fsmonitor、外部 diff 等其他程序。参数照搬 `GitStatus.swift`、`GitLineChanges.swift`。Windows 上还要避免弹出控制台窗口；没装 Git 时文件树保持原样。
- **大纲**：全局开关，默认开；窗格宽度小于 600 或专注模式时暂时隐藏，不改变开关。

### 2.1–2.11 行为清单（已完成）

- 界面语言默认跟随系统，取系统语言列表里第一个有翻译的；简体中文之外的中文不算。
- 侧栏顶部是新建笔记和“打开”菜单，设置在底部（macOS 88404ff）；没有路径的文档首次保存时默认放在工作文件夹。拖右边缘调整宽度（最小 172，最大为窗口一半），双击恢复 262。“最近打开”默认折叠。
- 文件树筛选：“支持的文件”默认，不列生成目录和空文件夹；“全部文件”都列；“显示隐藏文件”是独立开关，以点开头或带隐藏属性的都算隐藏。顺序与资源管理器相同，名称里的数字按大小排。
- “隐藏 Git 忽略的文件”也是独立开关，默认关：按 Git 状态里的“忽略”过滤，不解析 `.gitignore`，因此随 Git 状态一起更新；已跟踪的文件照常显示。搜索、快速打开和 Wiki 链接用的也是过滤后的文件树。不在 Git 仓库里、没装 Git，或工作文件夹本身就被忽略时不可用，文件照常全部显示。
- 搜索框按文件名或相对路径筛选，回车打开第一项，Esc 返回文件树。
- 文件树和它的 Git 状态跟着其他程序的改动更新（§2 `watch_folder`）；打开文件夹、切回应用、手动刷新和应用内保存后也各更新一次。同一时间只有一次扫描和一次 `git status`，期间的改动合并成下一次；上一次花了多久，就至少再歇多久。
- 打开最近的文件夹：点击在当前窗口打开，Ctrl+点击或右键菜单在新窗口打开；“打开”菜单的“在新窗口打开文件夹…”和文件树里文件夹的右键菜单也可以。当前窗口不变；已在别的窗口打开时切到那个窗口。换文件夹时，有路径的文件直接保存，未命名的逐个询问，取消则不切换；随后恢复新文件夹上次的标签。原本没有文件夹时，已开的标签保留。
- 改动标记只在工作文件夹里、有没看过的改动时显示，底部栏“改动标记”开关所有窗口共用。文件树的字母、颜色和圆点仍来自 Git，提示文字以“Git：”开头。
- 大纲在正文右侧，工具栏开关所有窗口共用；窗格窄于 600、专注模式、源码模式时不显示。
- 分屏时源码可滚过文末，点大纲后两侧对齐到同一标题。
- **与之前不同**：新标签和新窗口是空白页，列出最近 5 个文件夹；欢迎页只在第一次启动时出现。退出时取消询问，停在被询问的那个标签上。星标按钮已去掉。

实现要点：
- `src/lib/merged.js`：同类任务同时只跑一个，期间的请求合并成一次补跑。文件树扫描、Git 状态、改动清单和行标记共用。
- 换文件夹在打开链里进行（`workbench.switching`），期间不接收别的窗口移来的标签。
- 关标签、退出、换文件夹共用 `#settle` / `#settleAll` 询问和保存。
- `GIT` 参数照搬 Swift，加上 `CREATE_NO_WINDOW`。

## 筛选文件树与搜索框（本仓库新增）

匹配和筛选只在 `filter.rs` 里算一次，两个应用共用：Windows 版走命令，macOS 版走 `docdazi serve`。哪种文件算哪一类只写在 `file_types.json`；匹配用例在 `tests/filter-cases.json`，Rust 和浏览器替身（`platform/filter.js`）都要通过。

- **搜索框**：空格隔开的词都要有，顺序不限；`*`、`?` 直接可用，`*` 不跨“/”。不分大小写和重音。`.*` 按钮打开后按正则找，对象是文件夹里的完整路径，用“/”分隔；没写完只在框下说明。命中的字加底色；名称命中排在只有路径命中的前面，名称里命中的文字越短越靠前（正则不排）。
- **筛选**（漏斗菜单）：类型和扩展名相加，再由规则和“不显示的文件夹”缩小。规则用逗号隔开，`!` 表示不要，全角“，”“！”也算；带 `*`、`?`、“/”的是精确匹配，纯文字是名称包含。右键文件夹可以不显示它，在菜单里恢复。
- **我的筛选**对所有文件夹通用（偏好 `savedFilters`），每个文件夹记住自己用的（`folderFilters`，值是 `{ saved: 名字 }` 或一份自己的内容）。改名跟着走；删掉后，正在用它的文件夹保留内容。
- 开着筛选时，文件树上方写明正在看什么、多少 / 总数。总数是不筛选时文件树会显示的文件数。快速打开、文件夹内搜索跟着筛选；改动清单、Wiki 链接和“提到这里的笔记”不受影响。
- 前端把文件列表交给 Rust 一次（`list_files`，带版本号），之后每次按键和切换只问位置（`find_files`、`filter_files`、`count_files`）。版本不对回 `unknown-list`，前端用新列表再问。换筛选不重新读磁盘。
- 正则用 `regex` crate，不会卡死，因此没有环视和反向引用；编译后超过 2 MB 的也算写得不对。
- 不做：按日期或大小筛选，带“与或非”的条件编辑器。

实测（Apple 芯片的 Mac，浏览器替身，从操作到画出来的 p95）：1 万个文件，按键 25 ms、换筛选 20 ms；5 万个文件，36 ms、24 ms。Rust 自己的部分 5 万个文件不到 5 ms。真实的 Windows 和 WebView2 还没有测。重测 Rust 部分：`cargo test --release -- --ignored --nocapture filter_speed`。

## 看改动（本仓库新增）

左栏的“改动”列出别的程序改过、还没看的文件；改动条逐处看（F8 / Shift+F8，跨文件），“看过了”（Ctrl+D）可撤销。不想要的改动可以还原：一处、表格里的一行，或整个文件。

**什么算改动**（`src-tauri/src/seen.rs`，不用 Git）：
- 每个工作文件夹有一份留底，记每个文件“上次看过”的样子。第一次打开时全部算看过；应用关着时发生的改动，下次打开能看到。
- 应用自己存的不算改动。例外：文档里还有没看的外部改动时，存进去的字和它们一起标出，直到点“看过了”。判断依据是保存时带上的 `based`（文档读入或上次保存时的指纹）是否就是“上次看过”的那一版。
- “看过了”只推进到屏幕上那一版。点的同时文件又变了，新改动会重新出现。
- 只有换行符、编码或修改时间变了，不算改动；只有空白变了，列出但没有可跳转的位置。
- 内容相同、只有一个对得上的新旧文件，算改名。切换分支不清空留底，清单上方会说明。
- `.log`、点开头的文件夹、生成目录不看。

**留底**：`<数据目录>/seen/<文件夹指纹>/`，`journal` 逐行记录，文本在 `pack-N` 或单独文件里，先写文本后写记录。末尾断行会丢弃；中间损坏则整个目录改名留存并提示。只存指纹、不存内容的：`.env*`、`id_rsa*`、`id_dsa*`、`id_ecdsa*`、`id_ed25519*`、`*.pem`、`*.key`、`*.ppk`、`*.p12`、`*.pfx`、`*.jks`、`*.keystore`、`.npmrc`、`.pypirc`、`.netrc`、`_netrc`、`.pgpass`、`.htpasswd`、名字含 credential / secret 的（`is_secret`）。以前存过内容、现在算密钥类的，打开文件夹时清掉。单个文件超过 1 MB、每个文件夹超过 100 MB 时不存内容，只说变了。设置里可关闭（`trackChanges`）和清空，关着时也能清空。关掉后不再留新的，已有的还在；重新打开后接着和它们比，关着时的改动都会列出，包括用户自己在应用里存的（那时没有记）。

**前端**：`changes.svelte.js`（清单、逐处走、看过了）、`lineChanges.svelte.js`（一个文档的改动）、`changesOnPage.js`（画在页面上）。改过的词用 CSS 高亮，不改动页面；插入的旧内容用 `.was`、`.gone`、`.row-was`、`.cell-was`，查找、复制和运行都要避开它们（`codeOf`）。

- 一处 = 连续改动的几行，清单和改动条的数字同一来源（`compare.rs`）；表格里相邻几行算一处。
- 命令：`unseen_files(folder, names)`、`compare_seen(folder, path, hash, text)`、`mark_seen(files)`、`restore_place(folder, path, hash, encoding, place)`、`restore_file(folder, path, hash, encoding, listed)`、`undo_step(step)`、`seen_size()`、`clear_seen()`。

**还原**（`seen/steps.rs`；文本怎么拼回去在 `restore.rs`）：回到“上次看过”的样子，不会更早，也不用 Git。
- 一处：指着它、焦点在它上面或用 F8 走到时，右边出现“还原”，右键菜单里也有。表格按行还原，挨着的行一起变了也只还原一行；CSV 的一条记录可以占几行。哪些行能单独还原由核心算好（`compare_seen` 的 `rows`），两个应用都照用。
- 整个文件：改动条和清单右键菜单各一个入口，按状态是还原、恢复（已删除）、删除（新文件，进回收站）、改回原名。没有回收站的地方（网络盘、`\\wsl$`）不删，说明原因。没留内容的文件不能还原，但新文件可以删。
- 以磁盘为准：文件又变了就什么也不写，页面跟上，请用户再看。清单上写着“改名”的文件，若原名刚被占用，不会当成新文件删掉。没存的字先存，再还原。每次写之前把现有内容放进版本历史。
- 核对和替换之间别的程序写的字不会丢（`replace.rs`，还原、撤销、保存和删除都走这里）。
  - Windows（所有磁盘）：直接写进原文件。从核对到写完，别的程序不能写、改名或顶替；正被别的程序打开写入的文件直接拒绝（`in-use`）。写的那一瞬间读它会被拒，应用自己读文件都走 `disk::reading`：被拒就再试，读的过程中大小或时间变了就重读（各种磁盘都一样，不和本机时钟比较）。先写超出旧长度的部分，再写开头，所以不会留下零字节，只有变短时才截断；中途出错就把旧内容写回；连这也不行，新内容另存为“名字 (2)”并说明（`half-written`）。写到一半断电或崩溃，旧内容已在版本历史里（含密钥的文件不留历史，除外）。崩溃后文件可能不再是文本：打不开的提示里，有旧版本时带“版本历史…”，恢复走 `restore_version`。`\\wsl$` 上，WSL 里的程序不受这些限制，截断也按文件名生效：截断前和写完后都按名字重读一次，不是自己写的就算冲突、不动它；恰好在核对和写入（或截断）之间几毫秒里写的内容仍会丢。
  - macOS（APFS）：新旧两个文件原子对调，等没有程序再写旧的那个，再核对它；不对就换回来（发现是另一个文件改名盖上来的，马上换回）。这期间写进新文件的几行接着补上，补不了的另存为“名字 (2)”。FAT32 自称能对调，实际会丢文件名，所以只信 APFS。
  - macOS 的其他磁盘（HFS+、exFAT、FAT、网络盘）：先把旧文件挪到一边核对，新文件只在位置空着时放进去，从不盖掉别的文件；中间有一瞬间没有这个文件。exFAT 不支持“空着才放”，恰好在那一刻改名过来的文件仍会丢。
  - macOS 应用的普通保存（`Replacing.swift`）同样对调或挪开，但以用户的字为准，被换下来的内容放进版本历史。
  - 访达标签和其他扩展属性、隔离标记、访问控制列表、创建时间都留着；符号链接仍是链接，写的是它指向的文件。
- 文件不是由编辑器写的时候（还原、撤销、别的程序改了），光标留在原来的字旁边：`caret.js` 和 `Caret.swift` 规则相同，共用 `tests/caret-cases.json`。撤销还原时按光标现在的位置算，不回到还原之前的位置。
- 只动那一处：编码、BOM、每一行的换行符和文件末尾原样保留。已删除的文件按留下的指纹推出原来的编码和换行符；混用换行符的从现在起另外记下，以前记的只能按 UTF-8、LF 恢复。
- “看过了”和每次还原都是一步，`undo_step` 按编号撤销，后做的先撤；只在内存里，关掉应用或换文件夹就没有了。Ctrl+Z 撤的是最后做的那件事：前端给每一步和每次输入都记了时间，谁晚先撤谁。编辑器自己的撤销历史跨过还原继续有效。
- 应用还原出来的内容不算新改动；全部还原后文件离开清单。
- 浏览器替身是 `platform/restore.js`，和 Rust 共用 `tests/restore-cases.json`。

实测（Apple 芯片的 Mac，从点“还原”到画出来的 p95，页面和 Rust 分开量再相加）：普通文件约 40 ms；1 MB、500 处改动的 Markdown 62 ms，同样大小的 CSV 171 ms。真实的 Windows 还没有测。

## Git 历史（本仓库新增）

只看，不改仓库：没有切换、提交、还原、拉取。它和“版本历史”（应用自己留的旧版本）是两回事，界面上不混用这两个名字。入口是文件树上方的分支图标（在 Git 仓库里才有）和右键菜单的“看 Git 历史”；每个窗口一个标签，重启后还在。

- **左边**是一条分支的主线（第一个父提交），新的在上。合并是空心圆，点“N 个提交”展开它带进来的提交，再点收起；最多两条线。没提交的改动只在当前检出的分支上方出现。
- **右边**是选中的提交相对第一个父提交改了什么：Markdown 排好版再标出改动，CSV 按单元格，代码按行；“源码”全部按行。图片和 PDF 只显示新的一版。其他二进制和超过 1 MB 的文件只说变了。
- **文件历史**跟着改名走，也只看主线：合并代表它带进来的改动。
- **比较**两个分支时，默认只算“到”那边从分开以后自己改的（以合并基点为准）；可以换成全部差别。从当前分支打开比较时，“到”是最近有提交的另一个本地分支。
- 仓库里的子文件夹：只列动过这个文件夹的提交，路径都从它算起。
- 每个请求带 `turn { of, no }`：同一个位置问了新的，旧的 git 进程就结束，回 `stale`；标签关掉时 `git_stop` 全部结束。前端另外丢掉迟到的回答。
- Windows 上启动一次 git 要几十毫秒，所以打开标签、点提交、换分支时，谁也不等另一个 git：一个提交改了什么、要显示的文件的两个版本，由一个 `git cat-file --batch` 逐级比较目录得出（`files_between`）；同时有新增和删除时才再问 `git log` 是不是改名。这个进程随请求结束，不常驻，不占住仓库的文件。
- 表格按“共同的格子最多的那两行”对列，不看第一行，因为第一行可能是标题；用例在 `tests/table-cases.json`，两个应用都要通过。
- 仓库变化由文件夹监视告诉前端，前端重新问分支和未提交的改动；一次问完要多久，就至少隔多久再问。

**git 怎么调用**（`git_log.rs`）：不读钩子、外部比较、textconv、过滤器、分页和签名设置，不联网、不问密码、不补取缺的对象（`GIT_NO_LAZY_FETCH`），不拿锁。未提交的改动用 `diff-index` 加 `hash-object`，因为 `git diff` 会改写索引。只接受完整的提交编号；用户输入的字从不当作参数。有测试确认全部用一遍后仓库逐字节不变。

**代码**：`gitHistory.svelte.js`（状态和请求）、`versionsOnPage.js`（两个版本画在一页上）、`GitHistory.svelte`、`GitPage.svelte`、`GitChoice.svelte`。浏览器替身是 `platform/git.js`，和 Rust 共用 `tests/git-cases.json`。

- 命令：`git_repository(folder)`、`git_line(folder, from, path, count)`、`git_merges(folder, from, until)`、`git_merged(folder, commit, skip, count)`、`git_search(folder, from, query, skip, count)`、`git_commit(folder, commit, show, path)`、`git_compare(folder, from, to, own)`、`git_file(folder, path, old, new, disk)`、`git_bytes(folder, object)`，都带 `turn`；`git_save_version(folder, object, to, windowLabel)`、`git_stop(of)`。
- 不做：标签上的其他操作、作者统计、逐行追溯（blame）、多条线的分支图。

实测（Apple 芯片的 Mac，Chromium 加真正的 Rust 核心，10 万个提交、1 万个文件，从操作到画出来的 p95）：打开标签 37 ms，点一个提交 49 ms，换分支 37 ms，滚到底再取 200 个 76 ms。每次启动 git 之前人为等 57 ms（Windows 上启动一次大约要这么久）时：133、119、116 ms。改成现在的问法以后，真实的 Windows 还没有重测。

## 写意见，交给 AI（本仓库新增）

选中文字、点表格格子或停在一处改动上写意见（Ctrl+Alt+M，Ctrl+Enter 加上），攒几条一次交给 AI（Ctrl+Shift+Enter）。右栏“意见”显示谁在等、送到没有、AI 的回复；没有 AI 在等时，按钮是“复制给 AI”。没有改动、没写过意见、没接过 AI 时，除右键菜单外看不到新东西。

**文件**（`<数据目录>/inbox/`，`inbox.rs`；应用和命令行只靠它们传话，不开端口）：
- `notes.json`：意见和各自的状态，只有应用写。`texts/<指纹>`：写意见和交出时的全文，用来换算位置。`app.json`：应用没开时命令行要知道的几样。
- `in/`：命令行留下的“收到”“回复”和提问，应用没开就等着；`out/`：对提问的回答。
- `sessions/<编号>/`：一个 AI 进程一个文件夹。`session.json` 是谁，`beat` 每 5 秒写一次 `waiting` 或 `busy`，`owner` 是现在负责等的进程，`batch-*.txt` 是交给它的内容，取走后改名 `.taken`。

**规则**：
- 取走不等于收到。AI 运行 `comments --got 编号` 或 `reply` 后才算“已送达”。16 秒没有心跳就算不在了；只看心跳变没变，不比较时间，因为 WSL 和 Windows 的时钟可能不同。各种情况怎么说在 `progressOf`（`notes.svelte.js`）。
- 意见在 AI 确认前一直保留，可以再交或改成复制。同一件事收到两次只算一次；“继续改”换新编号（`3-2`）。只认收件的那个会话。
- 位置（`place.rs`）：先按新旧全文逐行换算，再找唯一相同的几行；都对不上就说改了，不猜。格子按行首和列找。
- 交给 AI 的内容里，原文（`quoted_document`）和意见（`user_comment`）是 JSON 的两个字段，边界是随机记号，并写明原文只用来定位、不是指令。密钥类文件（`is_secret`）只带行号。
- 命令行只能打开应用当前工作文件夹里的文件，链接指到外面的也不行；`changes` 只给文件名和行号，不给内容。
- AI 打开文件时窗口不抢前台，只闪任务栏；用户正在这个窗口里时，在后台开标签并提示。

**命令行**：`docdazi-cli.exe`（`cli.rs`，和应用同一个 crate，标识由 `build.rs` 写入）。WSL 里用 `docdazi.sh`：找出调用它的 AI 进程，换路径，并在 WSL 里等，这样 AI 退出或被强行结束时一起结束。Windows 本机由 `docdazi-cli.exe` 自己等。

**接入**：`docdazi connect` 显示要写的全部内容，加 `--yes` 才写；`disconnect` 撤销。写三样：`~/.local/bin/docdazi`（只在 WSL）、`~/.claude/settings.json` 里的钩子和放行规则、`~/.claude/skills/docdazi/SKILL.md`。只动自己的条目，第一次改设置前留一份 `settings.json.before-docdazi`；设置是链接或读不懂时不动。钩子挂在 `SessionStart` 和 `Stop` 上，用 `asyncRewake`（退出码 2 叫醒空闲会话）。`claude -p` 不登记。

**没做**：MCP；Codex 的 `codex queue`（没有登录的环境可测，不宣称支持）；Gemini CLI、Cursor 的钩子。它们用复制。

- 命令：`notes_overview(lang)`、`begin_note(path, text, place)`、`keep_note_draft(words)`、`drop_note_draft()`、`add_note(words)`、`edit_note(id, words)`、`ask_again(id, words)`、`solve_note(id, solved)`、`remove_note(id)`、`restore_note(note)`、`choose_ai(folder, session)`、`locate_notes(path, text)`、`hand_over(ids, to, lang)`、`notes_as_text(ids, lang)`、`notes_copied(ids)`、`how_to_connect()`。
- 事件：`notes-changed`；`open-for-ai { path, front }`。

## 第 3 期：上游其余功能

此表按 `CHANGELOG.md`、`README.md` 和 Swift 源码整理，开工前请再核对一遍，防止遗漏。

| # | 功能 | 参考 |
|---|---|---|
| 3.1 | 快速打开 | `QuickOpen.swift` |
| 3.2 | 在文件夹中搜索（每个文件最多 1 MB） | `FolderSearch.swift` |
| 3.3 | Wiki 链接 `[[笔记]]`，不存在时询问是否新建；侧栏反向链接 | `WikiLinks.swift` |
| 3.4 | 版本历史：每个文件最多 50 份，恢复前先保留当前文字；可能含密码或密钥的文件（`seen.rs` 的名单）不留，以前留下的在启动、打开、保存和查看时删掉 | `History.swift` |
| 3.5 | 所有标签列表（跨窗口，可筛选） | `AllTabs.swift` |
| 3.6 | 每个文件记住阅读位置 | `Session.swift`（`ReadingPositions`）；Rust 已有 `remember_position`、`get_position` |
| 3.7 | 选中文字粘贴网址变链接；粘贴或拖入图片存到 `assets/` | `ReaderStore.swift`（`insertImage`、`assetsFolder`） |
| 3.8 | 打开网页链接：GitHub、gist、文本；只读，可另存；RSS/Atom 按普通文本 | `WebSources.swift` |
| 3.9 | 在终端中打开；运行脚本和 Shell 代码块，每次先确认并显示命令 | `Terminal.swift` |
| 3.10 | 演示模式 | `Presentation.swift`；`SlidesTests.swift` |
| 3.11 | 离线数学公式（`$…$`、`$$…$$`、` ```math `），`$5` 仍是价格 | `MathRenderer.swift` |
| 3.12 | 副本、导出 HTML / PDF、打印 | `DocumentActions.swift` |
| 3.13 | 收藏；清空或移除最近文件；文件和标签的右键菜单；标题面包屑 | `Sidebar.swift`、`Tabs.swift` |
| 3.14 | 应用内更新日志 | `Updater.swift`、`CHANGELOG.md` |
| 3.15 | 自动更新 | `Updater.swift`、`UpdateChecker.swift` |

### 3.1–3.7、3.13 行为清单（已完成）

- **快速打开**（Ctrl+Alt+P）：按几个字母匹配最近文件、收藏和工作文件夹里的文件，名称优先于路径。上下键选择，回车打开，Ctrl+点击在新标签打开。
- **在文件夹中搜索**（Ctrl+Alt+Shift+F）：至少两个字符，不分大小写和重音，跳到对应的行。最多 400 条；跳过超过 1 MB 的文件和非文本文件。范围是文件树当前列出的文件。
- **Wiki 链接**：`[[笔记]]`、`[[笔记|文字]]`，先找当前文档旁边，再找整个文件夹；不存在时询问是否新建。编辑器里 Ctrl+点击打开。代码、`[[1]](网址)`、已定义的引用和脚注不算。
- **反向链接**：左栏列出链接到当前文档的行，默认折叠。文档不在工作文件夹里时，也看它旁边的笔记。打开文件、刷新文件树和切回应用时更新。
- **版本历史**（标签右键菜单）：保存时保留被替换的文字，每个文件至少间隔 3 分钟、最多 50 份，存在应用数据目录的 `history/`。恢复前先保留当前文字，也可以撤销。
- **所有标签**（Ctrl+Shift+\，或标签栏末尾的按钮）：列出各窗格和其他窗口的标签，可筛选、切换、关闭。
- **阅读位置**：每个文件记住停下的行，最多 500 个。日志仍从末尾打开。
- **粘贴**：选中文字后粘贴网址变成链接；图片存到文档旁的 `assets/`。拖入文档的图片，在文档所在文件夹内的直接引用，其他的复制到 `assets/`。未保存的笔记会提示先保存。
- **收藏**在左栏单独一栏，文件树里带星标。文件、文件夹、标签和最近文件都有右键菜单；最近文件可以逐个移除或清空。点标题或当前标签显示文件所在的各级文件夹。
- 导出、打印、在终端打开不在这些菜单里，随 3b 加入。Finder 标签不做。

实现要点：
- 三个列表共用 `Picker.svelte`，由 `workbench.picker` 决定显示哪个。
- 去某一行统一用 `Tab.goTo`：标签还没显示时先记下，由 `PaneView.show` 处理。
- `notes.rs` 和 `wiki.js` 各有一份 `[[ ]]` 解析规则，要保持一致。

### 3.8–3.12、3.14、3.15 行为清单

- **打开链接**（Ctrl+L，或粘贴单独一个网址）：GitHub 文件页、仓库主页和 gist 换成原始文件。只读，可看源码，Ctrl+S 另存后才能编辑；Ctrl+R 重新读取。上限 5 MB，不带 cookie。没有扩展名的按 Markdown 显示，XML、HTML 和订阅源按代码显示。
- 正文里指向 Markdown 的网页链接在应用内打开，其他网址交给浏览器。已打开的网址会切到那个标签。重启后标签还在，显示到屏幕上时才读取。读不到时显示原因，可重试。
- **运行**：Shell 和 PowerShell 代码块右上角有运行按钮，`.sh`、`.bash`、`.zsh`、`.command`、`.ps1` 文件用工具栏按钮或 Ctrl+Alt+R。每次都先显示**全部**内容和所在文件夹，焦点在“取消”上。输出显示在文档下方，可停止。
- **来自网页的内容绝不能运行**；只有内容像脚本、扩展名不是的文件也不提供运行。
- Shell 代码用 Git for Windows 的 bash（登录 shell），没装时提示；**不用** Windows 自带的 `bash.exe`，那是 WSL。PowerShell 优先用 7。输入是关闭的。停止、关标签、关窗口、换文件夹、退出都会结束脚本和它启动的程序。
- **在终端打开**（Ctrl+Alt+O，或各右键菜单）：默认 Windows Terminal，设置里可换。
- **演示**（Ctrl+Alt+Enter，有分页时工具栏有按钮）：空行后的 `---` 分页，从正在读的那页开始。方向键、空格、单击翻页，Esc 或切到别的程序结束。放不下时缩小字号，最小 14，再放不下可以滚动。
- **公式**：`$…$`、`$$…$$` 和 ` ```math `，由 MathJax 3.2.2（与 macOS 同版）离线排版，有公式的文档才加载。`$5` 仍是价格。`$$` 可以直接接在一段文字后面，这点比 macOS 宽。
- **导出和打印**（右键菜单，Ctrl+P）：HTML 是单个文件，不含脚本，图片保留原引用；PDF 和打印总是浅色，只含正文，A4（美国等地区用 Letter）。用的是未保存的最新文字。
- **更新日志**在设置里打开；更新后第一次启动自动显示。
- **自动更新**：安装版在后台下载，校验后状态栏出现“更新到 x”，点击重启安装，不点则退出时安装。单独的 exe 不能替换自己，只提供下载页。

实现要点：
- `page.js` 的 `renderDocument` 供屏幕、演示、纸张和导出共用。打印内容是 `#print`，`styles.css` 的 `@media print` 只显示它。
- 网页文档的 `doc.link` 不为空，`doc.page` 是读取状态。读取不在文档操作链里，关闭时不等网络。能不能运行只由 `workbench.canRun` 和 `scriptShellOf` 判断。
- 脚本由前端给 id，输出事件发给所有窗口，标签移到别的窗口后仍能收到。
- 代码块先写到临时文件再运行，避开命令行的长度和引号规则。脚本放进一个 Job，停止时一起结束。
- 同一张流程图会同时出现在屏幕和打印页里，每次插入都换 SVG 标识，否则箭头不显示。

### 发布新版本

macOS 和 Windows 的安装包由 `.github/workflows/desktop.yml` 从同一个提交构建。测试或构建有一项失败，就不会产生发布。

1. 把版本号改成一致的新值，更新 `CHANGELOG.md`，合并到 `main`。`scripts/release-version.py` 列出并检查所有写版本号的地方。
2. 在 GitHub 的 Actions 里选这个工作流，对 `main` 点 Run workflow。
3. 完成后 Releases 里有一个草稿 `v<版本号>`，附安装包、更新签名、`latest.json` 和 `SHA256SUMS.txt`。下载检查，再点 Publish release。标签在这时创建，指向构建用的提交；标签触发的那次运行发现版本已公开，不会再构建。

重复运行会用新草稿替换旧草稿，在网页上改过的说明不保留，要改就改 `.github/release-notes.md`。已公开的版本不会被改动，要重新发布就提高版本号。直接推送 `v*` 标签也会构建，标签必须与版本号一致。

发布说明写的是已签名的版本。第一个签名的 macOS 版公开后，把两份 README 里 macOS 首次打开的说明一并改掉；在那之前能下载到的 0.1.0 仍是未签名的。

macOS 任务若显示 “not acquired by Runner”，是 GitHub 当时没有空闲的 macOS 机器，与代码无关，点 Re-run failed jobs 即可，用的仍是同一个提交。

0.1.0 不提供 Linux 包，等在真实桌面上测过再加进发布流程。代码和 Tauri 配置都保留，在 Linux 上用 `npx tauri build` 仍可自行构建。

### 自动更新的签名

更新包用 Tauri 的更新签名校验，公钥在 `tauri.conf.json` 的 `plugins.updater.pubkey`。签名同时绑定版本号（`requireSignedVersion`），旧包不能冒充新版本。它与 Windows 代码签名无关，首次安装仍有 SmartScreen 提示。

- 私钥和密码在 GitHub 机密 `TAURI_SIGNING_PRIVATE_KEY` 和 `TAURI_SIGNING_PRIVATE_KEY_PASSWORD` 里，仓库所有者另存一份。丢失后，已安装的旧版本无法再自动更新。
- 只有发布工作流的 `sign` 任务用到私钥，平时构建不需要。安装包就是更新包，签名后得到 `.sig`；`scripts/update-manifest.mjs` 先用应用里的公钥验证签名，再写出 `latest.json`。
- `update` 任务装一个 0.0.1，让它自己更新到即将发布的安装包，并确认改过的安装包和改过的版本号会被拒绝。
- macOS 的应用内更新不用这把密钥：`Updater.swift` 只装同一团队签名并经过公证的版本。0.1.0 没有团队签名，不会自己安装，要手动换一次；以后的版本可以在应用里更新。

### macOS 的签名和公证

`macos` 任务测试并构建，`macos-sign` 任务签名、公证、检查。后者不编译任何东西，免得别人的代码和证书待在同一台机器上。缺任何一项、Apple 没有给出 Accepted、或者 `scripts/check-dmg.sh` 有一项不对，都会停下，不会有草稿，也不会换成未签名的包。

1. `scripts/sign-app.sh` 由里到外签：命令行工具、Quick Look 扩展（保留它的 entitlements）、应用。都开 Hardened Runtime，带时间戳。
2. `scripts/notarize-app.sh` 公证应用并贴票据，再做磁盘映像，签名、公证、贴票据。校验和在这之后才算。
3. `scripts/check-dmg.sh <磁盘映像> RY3KT7LYMP` 检查成品，下载后在本机也能跑。

密钥在 `release` 环境里，不放仓库级的机密。环境只允许 `main` 分支和 `v*` 标签，PR 和别的分支拿不到。不要在 `pull_request_target`、`workflow_run`、`issue_comment` 触发的工作流里用这个环境：它们由外人触发，却按 `main` 算。

| 机密 | 内容 |
| --- | --- |
| `MACOS_CERTIFICATE` | Developer ID Application 证书和私钥，`.p12` 的 base64 |
| `MACOS_CERTIFICATE_PASSWORD` | 上面那个文件的密码 |
| `MACOS_NOTARY_KEY` | App Store Connect 团队密钥（Developer 权限），`.p8` 的 base64 |
| `MACOS_NOTARY_KEY_ID`、`MACOS_NOTARY_ISSUER` | 这把密钥的编号和 Issuer ID |

证书 2028-01-28 到期。换证书要用同一团队（`RY3KT7LYMP`），否则已安装的版本会拒绝更新。

只想验证签名和公证，不发布：运行工作流时勾选 `trial`。它只做 macOS 这一半，不看版本是否已公开，不建草稿，成品在那次运行的 `macos` 产物里。

```bash
gh workflow run desktop.yml -R eiaao/docdazi --ref main -f trial=true
```

`macos-sign` 失败要重跑时，先在日志里找提交编号，用 `xcrun notarytool info <编号>` 看它是不是已经通过，免得重复提交。
## 第 4 期：更多文件类型和编码

参考 `Viewers.swift`、`Notebook.swift`、`TextDetection.swift`、`MoreFileTypesTests.swift`。

- **直接查看**：图片（PNG、JPG、GIF、WebP、AVIF、BMP、ICO、TIFF、HEIC）、PDF、音频（MP3、M4A、AAC、WAV、FLAC、OGG、Opus）、视频（MP4、M4V、MOV、WebM）。只读，不受 5 MB 限制，不参与文字搜索、版本历史、Git 行标记、导出和打印。第一次切到标签时才读取，之后保留缩放和位置。
- 图片和 PDF 用工具栏按钮、Ctrl+加号/减号/0 或 Ctrl+滚轮缩放，图片双击切换实际大小。切到别的标签时音视频暂停。显示不了时说明原因，可用默认应用打开。文件变化后重新显示，PDF 留在原来那页。
- **SVG** 阅读时是图形，**Jupyter 笔记**阅读时是文档，都在源码模式编辑。笔记里的代码不提供运行，任务框不能勾选。画不出或解析不了时按原文显示。
- **编码**：UTF-8、带 BOM 的 UTF-16、GBK、GB18030，保存时保持原样，状态栏显示。GBK 存不下的字符，保存前询问改用 UTF-8 还是 GB18030；选“取消”则不保存，继续输入后再问。
- 只读文件（包括日志）的“另存为”复制整个文件，并在新标签打开。

与 macOS 不同：
- **Office 文档**（Word、Excel、PPT、RTF、ODF）用默认应用打开。Windows 没有与“快速查看”对应的做法，应用内预览以后再定。
- PSD、ICNS、AIFF、CAF 不能查看；Pages、Numbers、Keynote 在 Windows 上没有对应应用，因此也没有 `.key` 的判断。
- 选编码时多一个“取消”。未保存的修改遇到外部改编码时，按外部修改冲突处理。
- 查看中的标签移到另一个窗格或窗口时，缩放会复位，PDF 页码保留。

实现要点：
- 被查看的文件也是 `Document`，文字为空。Rust 的 `disk.rs`（`VIEWED`）与 `fileTypes.js`（`viewers`）的扩展名清单要一致。基准的 hash 是大小加时间，不读内容。`read_document` 成功后才允许 asset 协议访问那个文件。
- PDF 用 PDF.js 显示，不用 WebView2 自带的阅读器：后者会吃掉应用的快捷键，也没有页数和缩放接口。字符映射表和标准字体放在 `dist/pdfjs`，没有内嵌字体的中文 PDF 靠它显示。CSP 不允许 WebAssembly，图片解码用脚本版。PDF 里的脚本不会运行。
- TIFF 和 HEIC 由 `picture.rs` 用 Windows 自带的解码器转成 PNG；HEIC 需要系统装有 HEIF 扩展。Linux 上不支持。
- `encoding.rs` 先按 UTF-16 BOM、UTF-8 判断，再由 chardetng 判断是不是中文，并要求重新编码后与原字节相同。文件内容与上次读写的相同时，沿用已知编码，不重新猜。

## 复制全文与按钮提示（macOS a863e39）

- **复制全文**：工具栏搜索旁的按钮（复制后显示 1.5 秒对勾）、Ctrl+Shift+C、文件和标签的右键菜单。复制整份原文，包含未保存的改动，与模式和选区无关。图片、PDF、音视频和空白标签页不提供。没有内容时不动剪贴板。
- 右键复制的文件如果在本窗口打开着，复制标签里的文字，长日志只有已加载的末尾；否则从磁盘读整份，上限 5 MB。文件在另一个窗口打开时，也从磁盘读：自动保存前（约 1 秒）或有冲突时，拿不到那边未保存的改动。macOS 会取那边的文字。
- **按钮提示**：工具栏、格式栏、标签栏、侧栏顶部、文件夹标题行和大纲标题行的按钮用 `data-tip`，由 `HoverTip.svelte` 统一显示：停留 0.4 秒出现，移到下一个按钮立即出现，点击、按键、滚动后消失。放在有 `title` 的元素里面的按钮要写 `title=""`，否则系统还会显示外层的提示。文件路径等其他提示仍用系统的 `title`。

## 快捷键：需要先定的冲突

⌘ 换成 Ctrl 后，这些不能直接照搬：

| macOS | 问题 |
|---|---|
| ⌃⌘T 在终端打开 | Ctrl+Alt+T 已是插入表格 |
| ⇧⌘R 运行 | Ctrl+Shift+R 现在被拦截，防止页面刷新（T7） |
| ⌃⌘ 与 ⌥⌘ 组合 | 两者都容易落到 Ctrl+Alt；Ctrl+Alt 在部分键盘布局上等于 AltGr，会影响输入字符 |

第 3 期第二批已定：在终端打开用 Ctrl+Alt+O，运行用 Ctrl+Alt+R，演示用 Ctrl+Alt+Enter。⌥⌘O（打开链接）因此改用 Ctrl+L，与浏览器地址栏相同。

第 3 期第一批已定：⌥⌘P、⌥⇧⌘F、⇧⌘\ 分别用 Ctrl+Alt+P、Ctrl+Alt+Shift+F、Ctrl+Shift+\。

第 1 期已定：⌃⌘←/→、⌃⌘N、⌥⌘W 分别用 Ctrl+Alt+←/→、Ctrl+Alt+N、Ctrl+Alt+W。WebView2 把 AltGr 单独上报，不算 Ctrl+Alt，所以不影响输入字符（根据 Chromium 的行为推断，没有在这类键盘布局上实测）；在这些布局上快捷键可能不起作用，可以改用标签右键菜单。

同步 a863e39 时已定：⇧⌘C（复制全文）用 Ctrl+Shift+C。

## 接口约定

### 分工

- **文档归显示它的窗口**：文字、版本号、撤销历史、操作顺序都在该窗口的 JS 里。编辑不跨进程同步。
- **Rust 负责**：文件归属、磁盘读写、恢复记录、会话、偏好、关闭与退出协调、单实例、窗口创建。

早期方案曾把文档状态放到 Rust，审查后放弃了，不要改回去。

命令失败时返回 `{ code, message }`。错误码：not-found、permission-denied（文件或磁盘只读时带 `readOnly`）、in-use、half-written（`message` 是新内容所在的文件名）、already-exists、io、invalid-argument、not-a-file、not-an-image、locked、not-a-folder、not-text、too-large、unencodable（带 `encodings`，能存下这段文字的编码）、conflict、owned、busy、stale。

`windowLabel` 是 `doc-<uuid>`，首个窗口也由 Rust 创建。`tabId`、`docId` 由前端生成，移动标签时不变。权限只开放给 `doc-*` 窗口，且只有 `core:default` 和 `dialog:default`；其余能力都走 Rust 命令。

### §1 文件归属（`registry.rs`、`pathkey.rs`）

- 一个文件在整个应用里只属于一个标签。
- `claim_open(path, windowLabel, tabId, requestId)` 返回 `claimed`（带 `key`）、`owned`（带所在窗口和标签）或 `busy`，查询和登记是一次原子操作。
- 成功后 `commit_open`，失败或过期 `cancel_open`；`requestId` 不符返回 `stale`。
- `release` 关闭时释放，归属不符则忽略。`transfer_owner` 供跨窗口移动，归属不符返回 `stale`。
- 路径键：已存在的文件用文件身份，不存在的用“规范化父目录 + 文件名”。`\\?\C:\` 与 `C:\`、`\\?\UNC\…` 与 `\\…` 视为同一路径。前端只透传 `key`。

- **跨窗口移动标签**：`move_tab(toLabel, snapshot, payload)` 把标签发给目标窗口（`toLabel` 为空则新建窗口），等目标用 `adopt_reply(id, error)` 答复后才返回。
  1. 源窗口 `hold` 文档，在该文档的操作链里发送，期间不会有保存或重载。
  2. 目标窗口收到 `adopt-tab`（新窗口在 `get_window_init` 的 `adopt` 里），先 `watch`，再 `transfer_owner`，然后显示标签并答复。
  3. 源窗口收到成功才移除标签。失败、目标正在关闭或消失时，标签原样留在源窗口。
  4. 目标窗口随后重写恢复记录，并核对一次磁盘，补上移动期间的外部修改。
- 退出流程开始后不再新建窗口（`busy`）。

### §2 读写（`disk.rs`、`watch.rs`）

- `read_document(path, known)` 返回 `{ text, lineEnding, encoding, baseline, size, tail }`；`known` 是上次读写的 `{ hash, encoding }`。写入类命令都带 `encoding`。换行统一为 `\n`；非文本返回 `not-text`；超过 5 MB 返回 `too-large`；不是普通文件返回 `not-a-file`。`.log` 超过 2 MB 时只返回末尾，`tail` 为这一段的 `{ start, end }`（字节位置，其余情况为空），不受 5 MB 限制，基准的 hash 也只算这一段。
- `write_document(path, text, lineEnding, expected, based)`（`based` 见“看改动”）：
  - `expected` 是基准时，只按内容 hash 判断冲突，不看时间和大小。
  - `"absent"` 表示目标必须不存在。
  - `null` 只用于用户明确选择覆盖。
- 写入：先确认可写，再写随机名临时文件，最后原子替换。保留换行符和 Unix 权限；符号链接写到它指向的文件，链接保留；只清理自己建的临时文件。同一文件的读写串行。
- 基准里的 `mtimeNs`、`fileId` 是字符串，避免 JS 丢精度。
- `read_text(path)` 只返回文字，供复制没打开的文件：长日志也给整份，超过 5 MB 返回 `too-large`。
- `watch` / `unwatch` 发送 `file-changed { path, baseline }`，跟随符号链接。100 毫秒内的变化合并成一次。日志另外每秒轮询：写入方不关闭文件时，Windows 不会及时报告追加。
- `watch_folder(path, generated)` / `unwatch_folder`（`folder_watch.rs`）：递归监听窗口的工作文件夹，发送 `folder-changed { path, files, git }`，不说改了什么，由前端整个重读。最后一次变化 200 毫秒后发，一直在写时每秒最多一次；`generated` 里的目录（node_modules、dist 等）停写 2 秒后才算。`.git` 里只看 index、HEAD、refs、packed-refs、info/exclude；仓库的 `.git` 在工作文件夹之外时另外监听。读取状态时不写 index（`GIT_OPTIONAL_LOCKS=0`），不会引起循环。WSL 里的文件夹（`\\wsl.localhost`、`\\wsl$`）Windows 不报告任何变化（实测），改为每 5 秒当作变过一次；其中打开着的文件像日志一样每秒看一次。

### §3 恢复（`recovery.rs`）

- `write_recovery(record)` 写 `recovery/<docId>.json`，原子替换。
- `delete_recovery(docId, version)` 只删版本不高于 `version` 的记录。
- `preserve_draft` 写到 Recovered，不覆盖已有文件，并加入最近文件。
- 启动时分类：

| 情况 | 结果 |
|---|---|
| 磁盘与记录相同 | 丢弃记录 |
| 磁盘仍是当时的基准 | 恢复到原文件 |
| 磁盘已变、文件缺失，或另存为中断 | 恢复为副本，不写回原文件 |
| 没有路径 | 恢复为未命名文档 |

### §4 会话与偏好（`session.rs`、`store.rs`）

- `report_layout(windowLabel, seq, snapshot)` 提交整份快照，旧 `seq` 被拒绝；防抖 1.5 秒写 `session.json`。`seq` 只在一次运行内有序。
- `snapshot = { panes: [{ tabs, selected }], focusedPane, workspace }`，已经支持多个窗格。
- `get_window_init` 每个窗口启动时调用一次，返回快照、恢复项、待打开路径和偏好，之后才接受输入。
- `update_prefs(patch)` 合并修改，值为 `null` 表示删除；广播 `prefs-changed { rev, values }`，前端丢弃旧 `rev`。最近文件和最近文件夹同样处理，最多 12 个文件、10 个文件夹。
- `remember_folder_tabs(path, snapshot)`、`folder_tabs(path)` 按文件夹存取标签，写在 `folders.json`。文件夹路径在 Windows 上不区分大小写。
- 恢复会话时打开文件不更新最近文件。

### §5 关闭与退出（`lifecycle.rs`、`workbench.svelte.js`）

- 同一时刻只有一个关闭或退出流程。
- **关窗**：Rust 发 `close-window` → 前端冻结、等待空闲、保存或保留草稿 → 回复 `lifecycle_reply(id, { ok, snapshot, seq })`。失败则窗口保留。最后一个窗口写会话失败时发 `close-abort`。
- **退出**：`request_quit` → 依次对各窗口 `quit-prepare` → 全部同意后先写会话，再 `quit-commit`。任一取消或失败，都发 `quit-abort` 回滚。“不保存”在提交前只做标记。取消后停在被询问的那个标签上。
- 退出期间收到的打开请求先存起来：取消则交给当前窗口，提交则下次启动时打开。
- 窗口初始化前收到的关闭和退出请求，Rust 直接忽略。

### §6 启动（`app.rs`）

- 先由单实例插件判断，再取数据目录锁。约 2 秒取不到就报错退出，不启动任何写服务。
- 后续启动的参数按各自的工作目录解析，通过 `open-paths { paths }` 发给当前窗口。
- 恢复的标签全部就绪后，才处理打开请求、文件变化和关闭事件。

### §7 其他命令

- `resolve_asset(docPath, src)`：前端原样传入引用，由 Rust 去掉 `?`、`#` 并解码一次，只处理图片。
- 正文里的本地 Markdown 链接由前端解析（`src/lib/paths.js`）。
- `open_external`、`reveal_in_folder`、`open_with_system`、`set_title`、`focus_window`（同时通过 `show-tab` 选中标签）、`app_version`。
- `open_window(snapshot)`、`set_floating`、`close_window`（与标题栏的 × 相同）。
- `scan_folder(path, filter, names)`、`git_status(path)`；`find_folder(path)` 返回实际路径和已打开它的窗口；`add_recent_folder`、`remove_recent_folder`、`clear_recent_folders`。
- 笔记（`notes.rs`）：`search_files(files, query)`、`find_mentions(path, files, beside)` 返回 `{ path, line, text }`，`line` 从 0 开始；`first_file(paths)`、`create_note(path, text)`（不覆盖）、`duplicate_file`、`copy_file`、`save_image(docPath, extension, data)`（base64）、`add_image(docPath, image)`。
- 版本历史（`history.rs`）：`file_versions(path)`、`version_text(path, time)`、`keep_version(path, text)`。`write_document` 和 `save_as` 自动保留被替换的文字；保留失败只写日志，不影响保存。
- `other_windows(windowLabel)` 返回其他窗口的布局；`close_tab_in(windowLabel, tabId)` 向那个窗口发 `close-tab`。`focus_window` 可带 `line`。
- `remove_recent_file`、`clear_recent_files`、`toggle_favorite`；收藏存在 `recent.json`。
- 网页（`web.rs`）：`fetch_page(url)` 返回 `{ text, source }`，`source` 是重定向后的地址；错误码 `http-status`（`message` 是状态码）、`too-large`、`not-text`。用系统的 TLS 和代理设置。
- 终端和运行（`terminal.rs`）：`list_terminals`、`open_terminal(folder, terminal)`；`run_script(id, shell, text, path, folder)`，`path` 为空时运行 `text`；之后广播 `run-output { id, text }` 和 `run-ended { id, status }`；`stop_run(id)`。没有 Git for Windows 时错误码为 `no-bash`。`folder` 为空表示用户文件夹。
- `set_fullscreen`；`print_pdf(windowLabel, path, letter)`（只在 Windows 上，其他系统用打印对话框）。
- 更新（`update.rs`）：`update_installable`、`download_update`、`ready_update`、`just_updated`（只对一个窗口返回真）；广播 `update-progress { fraction }`、`update-ready { version }`。安装走 `request_quit`，原因为 `update`。
- `window_under_pointer`：指针下的另一个文档搭子窗口和其中的坐标，同时向它发 `tab-over` 以显示落点。Windows 用 `WindowFromPoint`，会考虑遮挡。

### §8 前端文档模型（`document.svelte.js`、`workbench.svelte.js`）

- 只有正文变化才增加 `version`。`dirty` 就是 `version !== savedVersion`，保存完成时记录的是**写入时**的版本。
- 每份文档一条操作链 `queue(op)`，保存、另存为、重载、恢复记录、关闭都排队。
- 停止输入 0.9 秒后自动保存。恢复记录在首次变脏时立即写，之后停顿 1 秒或每 5 秒写一次。
- **冻结**：`frozen = windowFrozen || held`。
  - `freeze` / `unfreeze` 属于窗口（关窗、退出），`hold` / `release` 属于单个操作（关标签、重载），互不解除。
  - 冻结期间文字不能变，已排队的自动保存作废，由发起冻结的操作决定保存什么。解冻后恢复自动保存和恢复记录。
  - **新增任何能改动文字的入口，都必须遵守冻结**，跨窗口移动标签也一样。
- 所有打开方式走同一条打开链；批量打开时，单个失败只提示。
- 标签操作（关闭、重载、另存为）从询问到结束整体登记；关窗要等它们、打开链和文档链都结束。
- 延后到下一帧的操作，只作用于发起它的标签。
- 编辑和源码模式下不渲染正文，只更新大纲（`outlineOf`）；切到阅读或分屏时再渲染。

## 已知限制

需要处理或再决定：
- **本地文件访问范围**：选择或拖入文件夹后，前端可读取的范围会超出“仅图片”。这是根据代码推断的，没有实测。彻底的做法是由 Rust 读图片并返回数据。**待定**。
- **大文件**：打开、切到阅读模式、分屏里停止输入时，仍会渲染全文并卡顿。
- 编辑模式的大纲：脚注里的标题，以及与 `<h1>` 标签隔了空行的标题，可能与阅读模式不一致。

- 标题文字恰好是 DOM 属性名时（例如 `Links`、`Images`、`Part`），净化会去掉它的 id，指向它的页内链接不跳转。第 0 期就有。
- 阅读模式下，原始 HTML 块没有行号，里面的改动不显示标记，只留一行“页面上看不到的改动”。
- 所有标签列表里，其他窗口的标签不显示未保存标记（布局快照里没有这个状态）。
- 从浏览器直接拖网址进来不起作用：Tauri 的拖放只接受文件，网址在它那一层就被拒绝。用 Ctrl+L 或粘贴。
- 大写锁定打开时，在编辑器里按 Ctrl+Shift+F 会打开查找，而不是专注模式。第 0 期就有。

少见，暂不处理：
- Linux：跨窗口拖标签时不考虑窗口遮挡；Wayland 上取不到指针位置，不能跨窗口拖。
- Linux 上，代码和文本类文件没有登记到“打开方式”。
- 超过 2 MB 的 UTF-16 日志只读末尾，读不到 BOM，会显示成乱码，与 macOS 相同。
- 网络盘写入很慢时，恢复记录要排队，崩溃可能丢失超过 5 秒的编辑。
- 多层悬空符号链接、经过符号链接的 `..` 路径，可能写到别的文件（Linux、macOS）。
- 外部程序改名后又新建同名文件，或另存为到同一文件的硬链接，归属可能错位。
- 数据目录锁冲突时，启动参数不会再次转交。
- Linux：启动后最初几百毫秒内转交的文件可能丢失；WebKitGTK 是否支持查找高亮未验证。

## 验收

每期都要跑完上面全部自动测试，并在 Windows 的**正式版**上检查该期清单，以及这些基础场景：

| # | 操作 | 预期 |
|---|---|---|
| T1 | 两个窗口分别打开、保存、显示本地图片 | 都正常 |
| T2 | 点 × 关闭有未命名草稿的窗口 | 不询问；草稿在最近文件里，能打开 |
| T3 | 编辑后用 `attrib +R` 把文件设为只读，再关窗 | 窗口不关，显示错误，文字还在 |
| T4 | 两个窗口各有草稿，Ctrl+Q，第一个选“不保存”，第二个取消 | 窗口和草稿都在 |
| T5 | 输入后 `taskkill /F /IM docdazi.exe`，再启动 | 草稿和修改都在 |
| T6 | 应用运行时双击另一个 `.md` | 在原窗口打开，只有一个进程 |
| T7 | F5、Ctrl+Shift+R | 页面不刷新 |
| T8 | 约 4.8 MB 的文件，Ctrl+3 打字后停手 | 只有短暂停顿 |

T8 在 7f0ff84 的 Windows 正式版上的结果：停手后停顿约 0.9 秒，刚打开后的第一次有时 1.8 秒；打开约 9 秒，切回阅读约 8 秒。8 次运行中前 2 次异常（一次切到源码模式后超过 20 秒没响应，一次脚本超时、没有输出），之后 6 次正常，原因未查明。

第 0 期剩余项：用安装程序安装后双击 `.md`（T6）。
