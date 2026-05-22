# DNA Pool — 项目状态 / Living Tracker

> 权威规范见 [docs/SPEC.md](docs/SPEC.md)。本文件只跟踪进度、决策和风险。
> 链：Base 主网 (8453) / 测试网 Base Sepolia (84532)。

## 当前阶段：Phase 2 已完成（DNAHook 主合约 + V4 集成 + 1% 税）

| 项 | 状态 |
|---|---|
| Foundry | ✅ 1.7.1 |
| 依赖（现代栈：`@openzeppelin/uniswap-hooks` + `hookmate` + v4-core + solady） | ✅ solc 0.8.26 |
| `DNAMath` 库（核心混合数学，R4 已修） | ✅ `src/libraries/DNAMath.sol` |
| `DNAHook` 主合约（OZ ERC20 + DNA 染色 + BaseHookFee 1% 税） | ✅ `src/DNAHook.sol` |
| 测试（DNAMath + DNAHook + 部署流程 + gas 基准） | ✅ **20/20 通过** |
| 覆盖率 | ✅ **行 98.26% / 函数 100%**（src/DNAHook 100% 行、src/DNAMath 97.33% 行）|
| Slither | ✅ **0 high / 0 medium / 0 low 功能问题**；仅 1 条 cosmetic naming（`DEVELOPER`，刻意）|
| Gas 基准 | ✅ 单笔混合 1 段 58k → 63 段 383k；满 64 段直接转账 ≈430k ≈ **$0.001–0.01 on Base** |
| `src/` forge-lint | ✅ 0 警告（安全 cast 均带豁免说明）|
| **部署脚本（Phase 4）** | ✅ `script/DeployDNAHook.s.sol`（挖地址+CREATE2）+ `CreatePoolAndAddLiquidity.s.sol`（Posm+Permit2 建池注 LP）|
| **部署流程端到端测试** | ✅ `test/DeployFlow.t.sol`：经真实 CREATE2 工厂部署，确证 R1（全供应归 DEVELOPER）+ 抽税池可用 |
| 部署 runbook | ✅ `docs/DEPLOY.md`（Sepolia→主网清单）|
| Base Sepolia 实地部署 + 2 周公测 | ⬜ 待执行（需 DEV 钱包/RPC，私钥不入库）|
| LP NFT → 6 个月 timelock 脚本（SPEC §8.3）| ⬜ 待写 |

> Phase 2 设计：`DNAHook is ERC20, BaseHookFee, IDNAHook`。税收复用 OZ 审计基类
> `BaseHookFee`（afterSwap 抽**输出币种** 1%、ERC-6909 claim），`handleHookFees` 把累积税
> 兑现给不可变 `DEVELOPER`。DNA 染色挂在 OZ ERC20 的 `_update` 钩子，跳过 PoolManager/自身参与
> 的转账（买/卖/加池都不染色）。Slither/gas/覆盖率报告：`docs/slither-report.md`、本文件。

> **V4 版本发现**：v4-periphery `main` 已移除 `BaseHook`（PR #510）。现采用现代栈：BaseHook 来自
> `@openzeppelin/uniswap-hooks/src/base/`，取费基类 `BaseHookFee`，HookMiner 来自 `hookmate`（部署期用）。
> v4-core `PoolManager` 锁 `=0.8.26`，故全项目固定 solc 0.8.26。

## 路线图

- **Phase 0** 环境 + V4 最简 hook 跑通（测试网）
- **Phase 1** DNAMath 库 + 完整单测 + gas 基准
- **Phase 2** DNAHook 主合约 + V4 集成 + 1% 税
- **Phase 3** RecipeManager + DNANFT + 前端
- **Phase 4** 主网部署（Slither 0 high/med、覆盖率>90%、真人 review、Sepolia 公测 2 周后）

---

## ⚠️ 风险清单（审骨架代码发现 → Phase 2 处理状态）

文档 §8.1.5 明确：骨架仅供参考，需按 V4 最新 API 写生产级实现。审出 5 个问题，现状如下：

### R1 — 构造函数会把全部代币铸到错误地址（资金永久卡死）🔴 → ✅ 已修
`constructor` 里 `_mint(msg.sender, TOTAL_SUPPLY)`，CREATE2 部署下 `msg.sender` = 工厂，21 万枚永久卡死。
**已修**：`DNAHook` 构造函数 `_mint(_developer, TOTAL_SUPPLY_CAP)`，并校验 `_developer != 0`。
测试 `test_R1_FullSupplyMintedToDeveloper` 验证全供应归 DEVELOPER、hook 自身余额为 0。

### R2 — "swap 买入染色 DNA" 在 V4 里几乎无法可靠实现 🔴 → ✅ 已按 Owner 决策消解
Owner 定：仅钱包↔钱包直接转账染色，swap 只收税。DNA 逻辑只在 ERC20 `_update` 钩子执行，
跳过 PoolManager/自身。无需解析真实买家。测试 `test_PoolAndSwap_DoNotMixDNA`、`test_BoughtTokensHaveEmptyDNA` 验证。

### R3 — 每次转账 O(64) 存储操作，gas 高 🔴 → ✅ 已量化并按 Owner 决策接受（保留 64 段）
**gas 基准**（`test/DNAGas.t.sol`）：单笔混合 1 段 58k / 8 段 96k / 32 段 221k / 63 段 383k。
满 64 段直接转账 ≈ 430k gas，Base 上约 $0.001–0.01，用户无感。Owner 确认接受。

### R4 — uint16 反复截断 → 占比和 ≠ 10000 🟡 → ✅ 已修
**已修**：`_normalize` 用余数补偿，把 `10000 - sum` 补给最大段。测试 256 轮模糊验证 sum 恒 = 10000。

### R5 — 税收伪代码 + 扫余额转账不安全 🟡 → ✅ 已修（改用审计基类）
**已修**：弃用骨架的 `_beforeSwap` 伪代码与 `_payDevTax` 扫余额，改继承 OZ 审计过的 `BaseHookFee`
（afterSwap 抽输出币、ERC-6909 claim），`handleHookFees` 经 `poolManager.unlock` 兑现给不可变
DEVELOPER。无 `tx.origin`、无 raw 扫余额。测试 `test_Swap_/test_Sell_AccruesTaxToDeveloper` 验证。

**结论：5 个骨架硬伤全部处理完毕（4 修复 + 1 按决策消解）。Phase 2 未发现新硬伤。**

---

## ✅ Owner 已决策（2026-05-22）

- **Q-A → 仅钱包↔钱包直接转账染色**：swap 只收 1% 税、不染色；买家从 LP 拿到的视为全新 self 基因。消解 R2。
- **Q-B → 保留 64 段**：Base gas 便宜，保留最大 DNA 多样性。R3 已量化接受。
- **Q-税收 → 输出币种税 + 复用 OZ 审计基类 `BaseHookFee`**：买入→开发者得 DNA，卖出→得 WETH。
  最稳健（§8.1.4 最保守）。与 SPEC 钱流图"始终 ETH"略有出入，但 Owner 优先选审计安全方案。

## 待 Product Owner 决策的问题（Phase 3/4）

- **Q-C** 主网/测试网部署的 DEV 钱包 / 部署者私钥管理方式？（建议 keystore / 硬件钱包，绝不入库）
- **Q-D**（Phase 3）RecipeManager / DNANFT 是否本期实现，配方解锁的具体 DNA 组合规则？
- **Q-E**（Phase 4）初始价格点（SPEC：2 ETH 配 21 万 DNA）与 LP 区间。

## 下一步

部署脚本 + 端到端测试已完成（见上表）。剩余：
1. **确认 Q-E 开盘价/LP 区间** → 把 `CreatePoolAndAddLiquidity.s.sol` 的 `START_PRICE` 占位值换成真实 2ETH:210k 价格。
2. **Base Sepolia 实地部署 + 2 周公测**（需 DEV 钱包 + RPC + 测试网 ETH，私钥用 keystore/硬件钱包，不入库）。
3. 写 **LP NFT → 6 个月 timelock** 脚本（SPEC §8.3）。
4. Phase 3：`RecipeManager` + `DNANFT`（待 Q-D 配方规则）。
