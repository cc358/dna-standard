# DNA Pool — 部署 Runbook

> **铁律（SPEC §8.1.3 / §8.3）：先 Base Sepolia 公测 ≥ 2 周 + 真人 review，再上主网。**
> 私钥绝不入库 —— 用 `cast wallet`/keystore 或硬件钱包。

链：Base 主网 `8453` / Base Sepolia `84532`。PoolManager / PositionManager / Permit2 地址由
`hookmate/constants/AddressConstants.sol` 按 chainid 自动读取，无需手填。

---

## 0. 准备

```bash
cp .env.example .env       # 填 BASE_SEPOLIA_RPC_URL、BASESCAN_API_KEY、DEV_ADDRESS
# 导入部署私钥到 keystore（不入库）：
cast wallet import deployer --interactive
```

`DEV_ADDRESS` = 接收全部 21 万 DNA 初始供应 + 全部 1% 税的钱包（也是注入 LP 的钱包）。

## 1. 部署 Hook（挖地址 + CREATE2）

```bash
DEV_ADDRESS=0x... forge script script/DeployDNAHook.s.sol \
  --rpc-url base_sepolia --account deployer --broadcast --verify
```

- 脚本用 `HookMiner` 挖出带 `afterSwap | afterSwapReturnDelta` 权限位的地址，CREATE2 部署。
- **R1 已验证**：经 CREATE2 工厂部署时构造函数 `msg.sender = 工厂`，但全供应铸给 `DEV_ADDRESS`（不是工厂），见 `test/DeployFlow.t.sol`。
- 记下输出的 **Mined hook 地址**，写入 `.env` 的 `DNA_HOOK_ADDRESS`。

## 2. 建池 + 注入初始 LP

> ⚠️ **上主网前必须确认开盘价 / LP 区间（决策 Q-E）**。
> `script/CreatePoolAndAddLiquidity.s.sol` 顶部 `START_PRICE` 当前是 **1:1 占位值**，
> 必须按目标"2 ETH : 210,000 DNA"重算 `sqrtPriceX96`（对应排序后的 (DNA,WETH) token0/token1），
> 否则 LP 会单边。`DEV_ADDRESS` 需先持有 2 WETH（把 ETH wrap 成 WETH）+ 21 万 DNA。

```bash
DNA_HOOK_ADDRESS=0x... forge script script/CreatePoolAndAddLiquidity.s.sol \
  --rpc-url base_sepolia --account deployer --broadcast
```

- 通过 Posm + Permit2 `multicall` 原子化「初始化池 + mint LP」。

## 3. 取税（任何人可触发，只发给 DEVELOPER）

累积的 1% 税以 ERC-6909 claim 形式停在 hook 上，调用 `handleHookFees([DNA, WETH])` 兑现给 `DEVELOPER`：

```bash
cast send $DNA_HOOK_ADDRESS "handleHookFees(address[])" "[$DNA_HOOK_ADDRESS,0x4200000000000000000000000000000000000006]" \
  --rpc-url base_sepolia --account deployer
```

---

## 主网上线前检查清单（SPEC §8.3）

- [ ] Base Sepolia 公测 ≥ 2 周，真实 swap/transfer 验证 DNA + 税
- [ ] 至少 1 个真人 review 合约
- [ ] Slither 0 high/medium（当前：0 high/med/low，仅 1 条 cosmetic naming）
- [ ] 覆盖率 > 90%（当前 98.26% 行）
- [ ] **Q-E 开盘价/LP 区间已确认**并写入脚本
- [ ] LP NFT 转 6 个月 timelock（SPEC §8.3）— ⬜ 待写 timelock 脚本
- [ ] 准备 ~2.5 ETH（2 ETH LP + gas）
```
