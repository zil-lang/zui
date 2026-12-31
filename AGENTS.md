# ZUI 代理与长期协作规范

本仓库（[`zil-lang/zui`](https://github.com/zil-lang/zui)）为 ZUI 独立多包 ZIL 消费工程，工程设计基线为 `zil-lang/zil` `review-zui@14bd5069`（`v0.6.2` + GM 四项跨平台边界建议）。

## 一、三方协作与交接机制（强制）

三方共同入口：[`zil-lang/zil` `review-zui` / `zui-review/handoff`](https://github.com/zil-lang/zil/tree/review-zui/zui-review/handoff)

- **GM ① ZUI 实施窗口（本仓库）**：**仅维护** `zui-review/handoff/zui.md`
- **GM ② ZIL 上游窗口**：维护 `zui-review/handoff/zil.md`
- **GPT-6 独立验收窗口**：维护 `zui-review/handoff/acceptance.md`

### 每次接手、完成一批或收尾前的标准步骤
1. 在 `zil-lang/zil` 检出中只读拉取最新 `review-zui` 分支并完整阅读 `README.md`、`zui.md`、`zil.md`、`acceptance.md`：
   ```sh
   git -C /home/antigravity/zil-lang/zil fetch origin review-zui:refs/remotes/origin/review-zui
   for f in README zui zil acceptance; do
     git -C /home/antigravity/zil-lang/zil show "origin/review-zui:zui-review/handoff/$f.md"
   done
   ```
2. 按 `acceptance.md` 与 `zil.md` 中的最新整改要求和上游状态推进本工程实施；正式产品代码、测试、文档全部提交在本仓库 `zil-lang/zui`，**严禁**将整棵产品源码或本机路径上传至 `review-zui`。
3. 完成一批工作并推送到 `zil-lang/zui` 后，使用独立 `review-zui` 工作树仅更新 `zui-review/handoff/zui.md`，按规定格式写明：**读到的评审 SHA · 工程与编译器 SHA · 实际可用操作与证据链接 · 本次未覆盖项 · 请谁复核**。
4. 推送 `review-zui` 前先快进同步远端；并发更新时先 fetch/rebase 再仅重放自己对 `zui.md` 的修改。**严禁覆盖 `zil.md` 或 `acceptance.md`，严禁强推（`--force`）。** 推送后必须核对远端提交 SHA。

## 二、仓库与包组织边界

- 采用**独立多包仓库 + 平级包布局**（`packages/zui_*` 平级、各自独立 `Zil.toml`，`apps/` 通过普通相对路径依赖消费），保持：
  1. 锁文件隔离：修改未引用的平台包（如 `zui_platform_win32`）不会令无关应用发生 `E-PROJECT-LOCK-MISMATCH`；
  2. 单向依赖与平台解耦：删除 `packages/zui_platform_win32` 后，其余全部共享包、Linux 宿主与 `apps/replay_inspector` 必须仍能独立构建与通过测试；
  3. 仅依赖公开 ZIL CLI 与标准库，不依赖编译器内部接口。

## 三、ZIL 0.10 模块身份防护与质量门

- **防模块身份错合并/拆分**（关联 `zui-review/handoff/module_identity.py`）：上游 `zil-driver` 修复规范路径去重前，所有 `packages/zui_*` 必须保持**单根规范模块导出**（仅通过包根 `lib.zil` 导出公开类型，`import zui_abi;` 等），禁止在依赖包之间使用同名相对子模块导入。
- **诚实分级口径**：每次汇报与文档严格区分 **已实现 / 已编译 / 已运行 / 协议验证 / 真实设备验证**，UI 与文档绝不宣称未在当前宿主实测的能力。
- **日常验证门**：合入前运行 `./tools/ci.sh`（全包 + 全应用 `zil lock && zil test` + Win32 零逆向依赖门禁）。
- **操作禁忌**：禁止 `git reset --hard`、`git clean` 或在正在构建的工作树中切换分支；一功能链一分支一 worktree。
