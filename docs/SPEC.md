# DNA Pool — 完整项目文档（含合约代码）

> 部署在 Base 链上的 Uniswap V4 Hook 项目。
> 本文档包含完整的产品规范 + 智能合约代码骨架。
> Claude Code 阅读此文档后可以直接开始执行。

---

# 目录

1. 项目概览
2. 经济模型
3. DNA 机制详解
4. 完整合约代码
5. 测试框架
6. 部署脚本
7. 开发路线
8. 工作指令

---

# 1. 项目概览

## 1.1 一句话定位

DNA Pool 是一种"会记住流转历史"的 ERC-20 代币。每枚代币每次转手都会染上新主人的"基因"，老主人的基因被部分稀释但永不消失。特定基因组合解锁链上奖励。

## 1.2 核心机制

- 每次 token 转账 → 接收者的"DNA"被更新
- 新主人占 30%，老主人保留 70%
- 每地址最多保留 64 段 DNA（超出挤掉最低占比）
- 特定 DNA 组合解锁 NFT 奖励

## 1.3 关键参数

| 项 | 值 |
|---|---|
| 链 | Base 主网 (chain id 8453) |
| 总供应 | 210,000 枚 |
| 团队预留 | 0 |
| 预挖 | 0 |
| 发行方式 | 一次性铸造 + 直接开盘 |
| 初始 LP | 210,000 $DNA + 2 ETH（开发者注入）|
| 买入税 | 1% → 开发者 |
| 卖出税 | 1% → 开发者 |
| V4 LP fee | 0.3% → LP（开发者）|
| 每地址 DNA 段上限 | 64 段 |
| DNA 混合比例 | 新 30% + 老 70% |

---

# 2. 经济模型

## 2.1 钱流图

```
用户买入 1 ETH:
  → 0.01 ETH (1% 开发者税) → 开发者钱包
  → 0.003 ETH (0.3% LP fee) → LP（开发者）
  → 0.987 ETH → swap 进 DNA → 用户

用户卖出 1000 DNA（≈ 1 ETH）:
  → swap 出 ETH
  → 0.01 ETH (1% 开发者税) → 开发者钱包
  → 0.003 ETH (0.3% LP fee) → LP（开发者）
  → 0.987 ETH → 用户

用户互转（非 swap）:
  → 无 fee
  → 但触发 DNA 基因混合
```

## 2.2 开发者收入预测

| 月交易量 | 月开发者收入（USD）|
|---------|------------------|
| 10 ETH | $900 |
| 50 ETH | $4,500 |
| 200 ETH | $18,000 |
| 1000 ETH（爆款）| $90,000 |

---

# 3. DNA 机制详解

## 3.1 数据结构

```solidity
struct DNASegment {
    address ancestor;     // 基因来源地址
    uint16 percentage;    // 占比 in basis points (10000 = 100%)
}

// 每个地址的 DNA 数组
mapping(address => DNASegment[]) public addressDNA;

// 快速查找：某地址在另一地址 DNA 里的占比
mapping(address => mapping(address => uint16)) public dnaPercentage;
```

## 3.2 DNA 更新公式（关键）

当地址 `receiver` 从 `sender` 收到 `amount` 个 token：

```
权重计算：
  receiver 原持仓 = balanceBefore
  receiver 新持仓 = balanceBefore + amount
  
  newGeneInfluence = amount / (balanceBefore + amount)  // 新基因影响力（0 到 1）
  oldGenePreservation = 1 - newGeneInfluence            // 老基因保留比例

DNA 更新：
  for each ancestor in receiver.DNA:
      ancestor.percentage *= oldGenePreservation
      
  for each ancestor in sender.DNA:
      newPercentage = ancestor.percentage * newGeneInfluence
      if receiver.DNA contains ancestor:
          receiver.DNA[ancestor].percentage += newPercentage
      else:
          receiver.DNA.push(ancestor, newPercentage)
  
  // 应用 dust 阈值
  remove all segments with percentage < 10 bps
  
  // 应用 64 段上限
  if receiver.DNA.length > 64:
      remove segment with lowest percentage
  
  // 归一化
  normalize all percentages to sum = 10000
```

## 3.3 实例计算

**例子 1：第一次买入**
```
Alice 第一次买入 1000 DNA（从 LP 池子）
  Alice 原持仓 = 0
  newGeneInfluence = 1000 / 1000 = 1.0 (100%)
  
  LP 池子视为"中性 sender"，DNA 视为 [self 100%]
  → Alice 接收到 [LP_address 100%]
  → 但 LP_address 是池子，没意义
  → 特殊规则：第一次买入时，DNA 设为 [self 100%]
  
Alice DNA: [Alice 10000]
```

**例子 2：Bob 从 Alice 收到代币**
```
Bob 原持仓 = 0
Bob 从 Alice 收到 1000 DNA
  newGeneInfluence = 1000 / 1000 = 1.0
  
Alice DNA: [Alice 10000]
→ Bob 接收 Alice 的全部 DNA × 1.0 = [Alice 10000]

Bob DNA: [Alice 10000]
```

**例子 3：复杂混合**
```
Bob 原持仓 = 1000，DNA = [Alice 10000]
Bob 又从 Charlie 收到 500 DNA
  newGeneInfluence = 500 / (1000 + 500) = 1/3 ≈ 3333 bps
  oldGenePreservation = 2/3 ≈ 6667 bps

Charlie DNA = [Charlie 10000]

更新：
  Bob 原 DNA × 6667/10000:
    [Alice 6667]
  
  Charlie DNA × 3333/10000:
    [Charlie 3333]
  
  合并：
    [Alice 6667, Charlie 3333]
  
  归一化（总和已经 = 10000）

Bob 新 DNA: [Alice 6667, Charlie 3333]
```

## 3.4 反操纵：为什么 1u 刷单无效

```
Bob 原持仓 = 10000，DNA = [Alice 10000]
攻击者用 1 个微小钱包给 Bob 转 1 个 DNA
  newGeneInfluence = 1 / 10001 ≈ 0.01%
  
攻击者 DNA = [Attacker 10000]
→ Attacker 的基因影响力只有 0.01%
→ 即使 100 次刷 1 个，累计影响也很小

且每次 1 wei dust 会被 dust 阈值（10 bps）过滤掉。
```

---

# 4. 完整合约代码

## 4.1 项目文件结构

```
dna-pool/
├── foundry.toml
├── remappings.txt
├── .env.example
├── src/
│   ├── DNAHook.sol             # 主合约
│   ├── RecipeManager.sol       # 配方管理
│   ├── DNANFT.sol              # 奖励 NFT
│   ├── interfaces/
│   │   └── IDNAHook.sol
│   └── libraries/
│       └── DNAMath.sol         # DNA 混合数学
├── script/
│   ├── DeployDNAHook.s.sol
│   ├── MineHookAddress.s.sol
│   └── InitializeAndAddLiquidity.s.sol
└── test/
    ├── DNAHook.t.sol
    ├── DNAMath.t.sol
    └── Attack.t.sol
```

## 4.2 foundry.toml

```toml
[profile.default]
src = "src"
out = "out"
libs = ["lib"]
solc = "0.8.26"
optimizer = true
optimizer_runs = 200
via_ir = true
evm_version = "cancun"

[rpc_endpoints]
base = "${BASE_RPC_URL}"
base_sepolia = "${BASE_SEPOLIA_RPC_URL}"

[etherscan]
base = { key = "${BASESCAN_API_KEY}", url = "https://api.basescan.org/api" }
base_sepolia = { key = "${BASESCAN_API_KEY}", url = "https://api-sepolia.basescan.org/api" }
```

## 4.3 remappings.txt

```
@uniswap/v4-core/=lib/v4-core/
@uniswap/v4-periphery/=lib/v4-periphery/
solady/=lib/solady/src/
forge-std/=lib/forge-std/src/
```

## 4.4 IDNAHook.sol（接口）

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IDNAHook {
    struct DNASegment {
        address ancestor;
        uint16 percentage; // basis points, 10000 = 100%
    }

    event DNAUpdated(address indexed holder, address indexed newGene, uint16 influence);
    event DevTaxCollected(address indexed payer, uint256 amount, bool isBuy);
    event RewardClaimed(uint256 indexed recipeId, address indexed claimer);

    function getDNA(address holder) external view returns (DNASegment[] memory);
    function getDNAPercentage(address holder, address ancestor) external view returns (uint16);
    function totalDNASegments(address holder) external view returns (uint256);
}
```

## 4.5 DNAMath.sol（数学库）

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IDNAHook} from "../interfaces/IDNAHook.sol";

library DNAMath {
    uint16 public constant MAX_PERCENTAGE = 10000; // 100% in bps
    uint8 public constant MAX_DNA_SEGMENTS = 64;
    uint16 public constant DUST_THRESHOLD = 10; // 0.1% in bps

    /// @notice 计算新基因的影响力 (in bps, 0-10000)
    function calculateInfluence(
        uint256 receiverBalanceBefore,
        uint256 amountReceived
    ) internal pure returns (uint16 influence) {
        if (receiverBalanceBefore == 0) {
            return MAX_PERCENTAGE; // 100% (first receive)
        }
        // influence = amount / (balance + amount) * 10000
        uint256 total = receiverBalanceBefore + amountReceived;
        influence = uint16((amountReceived * MAX_PERCENTAGE) / total);
    }

    /// @notice 合并 receiver 的 DNA 和 sender 的 DNA
    /// @dev 这是 DNA 系统的核心函数
    function mergeDNA(
        IDNAHook.DNASegment[] storage receiverDNA,
        IDNAHook.DNASegment[] memory senderDNA,
        uint16 newInfluence,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address receiver,
        address sender
    ) internal {
        uint16 oldPreservation = MAX_PERCENTAGE - newInfluence;

        // Step 1: 缩小 receiver 现有 DNA 的占比
        for (uint256 i = 0; i < receiverDNA.length; i++) {
            uint16 newPct = uint16((uint256(receiverDNA[i].percentage) * oldPreservation) / MAX_PERCENTAGE);
            receiverDNA[i].percentage = newPct;
            dnaPercentage[receiver][receiverDNA[i].ancestor] = newPct;
        }

        // Step 2: 加入 sender 的 DNA（按 newInfluence 缩放）
        for (uint256 j = 0; j < senderDNA.length; j++) {
            address ancestor = senderDNA[j].ancestor;
            uint16 contribution = uint16((uint256(senderDNA[j].percentage) * newInfluence) / MAX_PERCENTAGE);

            if (contribution == 0) continue;

            uint16 existing = dnaPercentage[receiver][ancestor];
            uint16 combined = existing + contribution;

            if (existing > 0) {
                // 已存在，更新占比
                _updateExistingSegment(receiverDNA, ancestor, combined);
            } else {
                // 新增段
                receiverDNA.push(IDNAHook.DNASegment({
                    ancestor: ancestor,
                    percentage: combined
                }));
            }
            dnaPercentage[receiver][ancestor] = combined;
        }

        // Step 3: 应用 dust 阈值 - 移除占比过低的段
        _removeDustSegments(receiverDNA, dnaPercentage, receiver);

        // Step 4: 应用 64 段上限
        while (receiverDNA.length > MAX_DNA_SEGMENTS) {
            _removeSmallestSegment(receiverDNA, dnaPercentage, receiver);
        }

        // Step 5: 归一化总和到 10000
        _normalize(receiverDNA, dnaPercentage, receiver);
    }

    function _updateExistingSegment(
        IDNAHook.DNASegment[] storage dna,
        address ancestor,
        uint16 newPercentage
    ) private {
        for (uint256 i = 0; i < dna.length; i++) {
            if (dna[i].ancestor == ancestor) {
                dna[i].percentage = newPercentage;
                return;
            }
        }
    }

    function _removeDustSegments(
        IDNAHook.DNASegment[] storage dna,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address holder
    ) private {
        uint256 i = 0;
        while (i < dna.length) {
            if (dna[i].percentage < DUST_THRESHOLD) {
                dnaPercentage[holder][dna[i].ancestor] = 0;
                // swap-and-pop
                dna[i] = dna[dna.length - 1];
                dna.pop();
            } else {
                i++;
            }
        }
    }

    function _removeSmallestSegment(
        IDNAHook.DNASegment[] storage dna,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address holder
    ) private {
        uint256 smallestIdx = 0;
        uint16 smallestPct = dna[0].percentage;
        for (uint256 i = 1; i < dna.length; i++) {
            if (dna[i].percentage < smallestPct) {
                smallestPct = dna[i].percentage;
                smallestIdx = i;
            }
        }
        dnaPercentage[holder][dna[smallestIdx].ancestor] = 0;
        dna[smallestIdx] = dna[dna.length - 1];
        dna.pop();
    }

    function _normalize(
        IDNAHook.DNASegment[] storage dna,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address holder
    ) private {
        uint256 total = 0;
        for (uint256 i = 0; i < dna.length; i++) {
            total += dna[i].percentage;
        }
        if (total == 0 || total == MAX_PERCENTAGE) return;

        for (uint256 i = 0; i < dna.length; i++) {
            uint16 newPct = uint16((uint256(dna[i].percentage) * MAX_PERCENTAGE) / total);
            dna[i].percentage = newPct;
            dnaPercentage[holder][dna[i].ancestor] = newPct;
        }
    }
}
```

## 4.6 DNAHook.sol（主合约）⭐

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "@uniswap/v4-periphery/src/utils/BaseHook.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary, toBeforeSwapDelta} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";

import {IDNAHook} from "./interfaces/IDNAHook.sol";
import {DNAMath} from "./libraries/DNAMath.sol";

/**
 * @title DNAHook
 * @notice ERC-20 token with DNA-tracking on every transfer + V4 hook for swap taxes
 * @dev Deployed on Base mainnet
 */
contract DNAHook is BaseHook, IDNAHook {
    using PoolIdLibrary for PoolKey;
    using SafeCast for uint256;
    using SafeCast for int128;

    // =========================================================================
    // Constants
    // =========================================================================

    string public constant name = "DNA";
    string public constant symbol = "DNA";
    uint8 public constant decimals = 18;
    uint256 public constant TOTAL_SUPPLY = 210_000 * 10**18;

    uint16 public constant BUY_TAX_BPS = 100;  // 1%
    uint16 public constant SELL_TAX_BPS = 100; // 1%
    uint16 public constant BPS_DENOMINATOR = 10000;

    address public immutable DEVELOPER;

    // =========================================================================
    // Storage
    // =========================================================================

    // ERC20
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    // DNA
    mapping(address => DNASegment[]) private _addressDNA;
    mapping(address => mapping(address => uint16)) public dnaPercentage;

    // V4 Pool tracking
    PoolId public poolId;
    bool public poolInitialized;

    // =========================================================================
    // Events
    // =========================================================================

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    // =========================================================================
    // Errors
    // =========================================================================

    error InsufficientBalance();
    error InsufficientAllowance();
    error InvalidDeveloper();
    error PoolAlreadyInitialized();
    error WrongPool();
    error TransferToZeroAddress();

    // =========================================================================
    // Constructor
    // =========================================================================

    constructor(
        IPoolManager _poolManager,
        address _developer
    ) BaseHook(_poolManager) {
        if (_developer == address(0)) revert InvalidDeveloper();
        DEVELOPER = _developer;

        // 一次性铸造全部代币给部署者（部署者会立刻注入 LP）
        _mint(msg.sender, TOTAL_SUPPLY);
    }

    // =========================================================================
    // Hook Permissions
    // =========================================================================

    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: true,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // =========================================================================
    // Hook Callbacks
    // =========================================================================

    function _beforeInitialize(
        address,
        PoolKey calldata key,
        uint160
    ) internal override returns (bytes4) {
        if (poolInitialized) revert PoolAlreadyInitialized();
        poolId = key.toId();
        poolInitialized = true;
        return BaseHook.beforeInitialize.selector;
    }

    /**
     * @notice 在 swap 前扣 1% tax
     * @dev 用 BeforeSwapDelta 把 tax 从 swap 金额里挪给开发者
     */
    function _beforeSwap(
        address,
        PoolKey calldata key,
        IPoolManager.SwapParams calldata params,
        bytes calldata
    ) internal override returns (bytes4, BeforeSwapDelta, uint24) {
        if (key.toId() != poolId) revert WrongPool();

        // 判断是买还是卖（取决于哪个 token 是 token0）
        // 假设 token0 = WETH (or address(this) 如果 DNA < WETH)
        bool isBuy = _isBuy(key, params);

        uint256 amountSpecified = uint256(params.amountSpecified > 0 
            ? params.amountSpecified 
            : -params.amountSpecified);

        uint256 taxAmount = (amountSpecified * (isBuy ? BUY_TAX_BPS : SELL_TAX_BPS)) / BPS_DENOMINATOR;

        // 用 BeforeSwapDelta 截留 tax
        // 注意：实际实现需要参考 v4-periphery 的 ProtocolFeeLibrary 用法
        // 此处为伪代码，Claude Code 需要根据 v4-core 最新 API 实现

        emit DevTaxCollected(tx.origin, taxAmount, isBuy);

        BeforeSwapDelta delta = toBeforeSwapDelta(int128(int256(taxAmount)), 0);

        // tax 暂时存在合约里，afterSwap 转给开发者
        // 或者直接通过 PoolManager 转账（实现细节看 V4 API）

        return (BaseHook.beforeSwap.selector, delta, 0);
    }

    /**
     * @notice swap 完成后，触发 DNA 更新（如果是用户接收 DNA）
     */
    function _afterSwap(
        address sender,
        PoolKey calldata key,
        IPoolManager.SwapParams calldata params,
        BalanceDelta delta,
        bytes calldata
    ) internal override returns (bytes4, int128) {
        if (key.toId() != poolId) revert WrongPool();

        bool isBuy = _isBuy(key, params);

        if (isBuy) {
            // 用户买入 DNA：触发 DNA 更新
            uint256 amountReceived = _getReceivedDNAAmount(key, delta);
            if (amountReceived > 0) {
                // sender 收到了 DNA，更新 sender 的 DNA
                // 但 swap 的 "sender" 是 router 不是用户
                // 实际的接收者需要从 calldata 或其他途径获取
                // 这部分在实际实现中需要小心处理
                _onReceive(sender, address(this), amountReceived);
            }
        }
        // 卖出不更新 DNA（用户失去代币，DNA 状态不变）

        // 转 tax 给开发者
        _payDevTax();

        return (BaseHook.afterSwap.selector, 0);
    }

    // =========================================================================
    // ERC20 with DNA tracking
    // =========================================================================

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < amount) revert InsufficientAllowance();
            allowance[from][msg.sender] = allowed - amount;
        }
        _transfer(from, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    /**
     * @notice 内部转账 + DNA 更新
     * @dev 任何转账（包括 swap 触发的）都走这里
     */
    function _transfer(address from, address to, uint256 amount) internal {
        if (to == address(0)) revert TransferToZeroAddress();
        if (balanceOf[from] < amount) revert InsufficientBalance();

        uint256 receiverBalanceBefore = balanceOf[to];

        // 余额变化
        unchecked {
            balanceOf[from] -= amount;
            balanceOf[to] += amount;
        }

        // 触发 DNA 更新（除非是销毁或铸造）
        if (from != address(0) && to != address(0)) {
            _onReceive(to, from, amount);
        }

        emit Transfer(from, to, amount);
    }

    function _onReceive(address receiver, address sender, uint256 amount) internal {
        // 跳过：发送方是 PoolManager / 合约自身（避免污染 DNA）
        if (sender == address(poolManager) || sender == address(this)) {
            return;
        }
        // 跳过：接收方是 PoolManager / 合约自身
        if (receiver == address(poolManager) || receiver == address(this)) {
            return;
        }

        uint256 receiverBalanceBefore = balanceOf[receiver] - amount;

        uint16 influence = DNAMath.calculateInfluence(receiverBalanceBefore, amount);

        DNASegment[] memory senderDNAMemory = _getSenderDNAForMerge(sender);

        DNAMath.mergeDNA(
            _addressDNA[receiver],
            senderDNAMemory,
            influence,
            dnaPercentage,
            receiver,
            sender
        );

        emit DNAUpdated(receiver, sender, influence);
    }

    /**
     * @notice 获取 sender 的 DNA。如果 sender 没有 DNA（第一次出现），返回 [sender 100%]
     */
    function _getSenderDNAForMerge(address sender) internal view returns (DNASegment[] memory) {
        DNASegment[] memory dna = _addressDNA[sender];
        if (dna.length == 0) {
            // 第一次：DNA = [sender 100%]
            dna = new DNASegment[](1);
            dna[0] = DNASegment({
                ancestor: sender,
                percentage: DNAMath.MAX_PERCENTAGE
            });
        }
        return dna;
    }

    // =========================================================================
    // Internal helpers
    // =========================================================================

    function _mint(address to, uint256 amount) internal {
        unchecked {
            totalSupply += amount;
            balanceOf[to] += amount;
        }
        emit Transfer(address(0), to, amount);
    }

    function _isBuy(PoolKey calldata key, IPoolManager.SwapParams calldata params)
        internal
        view
        returns (bool)
    {
        // 如果 DNA token 是 token1, 那么 zeroForOne = true 意味着用 token0 (ETH) 买 token1 (DNA)
        // 如果 DNA token 是 token0, 那么 zeroForOne = true 意味着卖 DNA 换 token1 (ETH)
        bool dnaIsToken0 = Currency.unwrap(key.currency0) == address(this);
        return dnaIsToken0 ? !params.zeroForOne : params.zeroForOne;
    }

    function _getReceivedDNAAmount(PoolKey calldata key, BalanceDelta delta)
        internal
        view
        returns (uint256)
    {
        bool dnaIsToken0 = Currency.unwrap(key.currency0) == address(this);
        int128 dnaDelta = dnaIsToken0 ? delta.amount0() : delta.amount1();
        return dnaDelta > 0 ? uint256(uint128(dnaDelta)) : 0;
    }

    function _payDevTax() internal {
        uint256 balance = address(this).balance;
        if (balance > 0) {
            (bool ok, ) = DEVELOPER.call{value: balance}("");
            require(ok, "Dev tax payment failed");
        }
    }

    // =========================================================================
    // View functions
    // =========================================================================

    function getDNA(address holder) external view returns (DNASegment[] memory) {
        return _addressDNA[holder];
    }

    function getDNAPercentage(address holder, address ancestor) external view returns (uint16) {
        return dnaPercentage[holder][ancestor];
    }

    function totalDNASegments(address holder) external view returns (uint256) {
        return _addressDNA[holder].length;
    }

    receive() external payable {}
}
```

## 4.7 RecipeManager.sol（配方解锁）

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IDNAHook} from "./interfaces/IDNAHook.sol";
import {DNANFT} from "./DNANFT.sol";

contract RecipeManager {
    struct Recipe {
        address[] requiredAncestors;
        uint16[] minPercentages; // bps, matching requiredAncestors
        uint256 rewardTokenId;
        uint256 maxClaims;       // 多少人可以 claim
        uint256 currentClaims;
        uint64 deadline;         // 区块号
        bool active;
    }

    IDNAHook public immutable dnaHook;
    DNANFT public immutable rewardNFT;
    address public immutable owner; // 只能添加 recipe, 不能修改已有的

    uint256 public recipeCount;
    mapping(uint256 => Recipe) public recipes;
    mapping(uint256 => mapping(address => bool)) public hasClaimed;

    event RecipeAdded(uint256 indexed recipeId, uint256 rewardTokenId);
    event RecipeClaimed(uint256 indexed recipeId, address indexed claimer);

    error NotOwner();
    error RecipeNotActive();
    error AlreadyClaimed();
    error DeadlinePassed();
    error MaxClaimsReached();
    error DNAMismatch();
    error InvalidInput();

    constructor(address _dnaHook, address _rewardNFT, address _owner) {
        dnaHook = IDNAHook(_dnaHook);
        rewardNFT = DNANFT(_rewardNFT);
        owner = _owner;
    }

    function addRecipe(
        address[] calldata ancestors,
        uint16[] calldata minPercentages,
        uint256 rewardTokenId,
        uint256 maxClaims,
        uint64 deadline
    ) external returns (uint256 recipeId) {
        if (msg.sender != owner) revert NotOwner();
        if (ancestors.length != minPercentages.length) revert InvalidInput();
        if (ancestors.length == 0) revert InvalidInput();
        if (maxClaims == 0) revert InvalidInput();

        recipeId = ++recipeCount;
        recipes[recipeId] = Recipe({
            requiredAncestors: ancestors,
            minPercentages: minPercentages,
            rewardTokenId: rewardTokenId,
            maxClaims: maxClaims,
            currentClaims: 0,
            deadline: deadline,
            active: true
        });

        emit RecipeAdded(recipeId, rewardTokenId);
    }

    function checkEligibility(uint256 recipeId, address user) public view returns (bool) {
        Recipe storage recipe = recipes[recipeId];
        if (!recipe.active) return false;
        if (block.number > recipe.deadline) return false;
        if (recipe.currentClaims >= recipe.maxClaims) return false;
        if (hasClaimed[recipeId][user]) return false;

        for (uint256 i = 0; i < recipe.requiredAncestors.length; i++) {
            uint16 pct = dnaHook.getDNAPercentage(user, recipe.requiredAncestors[i]);
            if (pct < recipe.minPercentages[i]) return false;
        }
        return true;
    }

    function claim(uint256 recipeId) external {
        Recipe storage recipe = recipes[recipeId];
        if (!recipe.active) revert RecipeNotActive();
        if (block.number > recipe.deadline) revert DeadlinePassed();
        if (recipe.currentClaims >= recipe.maxClaims) revert MaxClaimsReached();
        if (hasClaimed[recipeId][msg.sender]) revert AlreadyClaimed();

        for (uint256 i = 0; i < recipe.requiredAncestors.length; i++) {
            uint16 pct = dnaHook.getDNAPercentage(msg.sender, recipe.requiredAncestors[i]);
            if (pct < recipe.minPercentages[i]) revert DNAMismatch();
        }

        hasClaimed[recipeId][msg.sender] = true;
        recipe.currentClaims++;

        rewardNFT.mint(msg.sender, recipe.rewardTokenId);

        emit RecipeClaimed(recipeId, msg.sender);
    }
}
```

## 4.8 DNANFT.sol（奖励 NFT）

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "solady/tokens/ERC721.sol";

contract DNANFT is ERC721 {
    address public immutable minter; // 只有 RecipeManager 能 mint
    string private constant _NAME = "DNA Pool Rewards";
    string private constant _SYMBOL = "DNANFT";

    mapping(uint256 => string) public tokenURIs;

    error NotMinter();

    constructor(address _minter) {
        minter = _minter;
    }

    function name() public pure override returns (string memory) { return _NAME; }
    function symbol() public pure override returns (string memory) { return _SYMBOL; }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        return tokenURIs[tokenId];
    }

    function setTokenURI(uint256 tokenId, string calldata uri) external {
        if (msg.sender != minter) revert NotMinter();
        tokenURIs[tokenId] = uri;
    }

    function mint(address to, uint256 tokenId) external {
        if (msg.sender != minter) revert NotMinter();
        _mint(to, tokenId);
    }
}
```

---

# 5. 测试框架

## 5.1 DNAHook.t.sol（核心测试）

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {DNAHook} from "../src/DNAHook.sol";
import {DNAMath} from "../src/libraries/DNAMath.sol";
import {IDNAHook} from "../src/interfaces/IDNAHook.sol";

contract DNAHookTest is Test {
    DNAHook hook;
    address dev = address(0xDEAD);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address charlie = address(0xC471E);

    // 注：完整测试需要 deploy V4 PoolManager mock
    // 此处展示 DNA 逻辑测试

    function setUp() public {
        // mock setup
    }

    function test_FirstReceive_DNAIs100PercentSender() public {
        // Alice 第一次转给 Bob 1000 DNA
        // 期望：Bob 的 DNA = [Alice 100%]
    }

    function test_SecondReceive_DNAMixedCorrectly() public {
        // Bob 已有 [Alice 100%]，1000 持仓
        // 收到 Charlie 500 DNA
        // 期望：Bob 的 DNA = [Alice 66.67%, Charlie 33.33%]
    }

    function test_DustThreshold_RemovesTinySegments() public {
        // 模拟 Bob 收到非常微量的 DNA
        // 期望：< 0.1% 的段被移除
    }

    function test_MaxSegments_KeepsTop64() public {
        // 模拟 Bob 收到 100 个不同地址的基因
        // 期望：只保留 64 段，最低占比的被挤出
    }

    function test_1uAttack_NegligibleImpact() public {
        // Bob 持仓 10000 DNA
        // 攻击者 100 次给 Bob 转 1 wei
        // 期望：攻击者基因占比 < 1%
    }

    function test_NormalizationSumsTo10000() public {
        // 任何操作后，所有占比总和 = 10000
    }
}
```

## 5.2 DNAMath.t.sol（库测试）

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {DNAMath} from "../src/libraries/DNAMath.sol";

contract DNAMathTest is Test {
    function test_CalculateInfluence_FirstReceive() public {
        // balance = 0, amount = 1000
        // expected: 10000 (100%)
        uint16 influence = DNAMath.calculateInfluence(0, 1000);
        assertEq(influence, 10000);
    }

    function test_CalculateInfluence_EqualReceive() public {
        // balance = 1000, amount = 1000
        // expected: 5000 (50%)
        uint16 influence = DNAMath.calculateInfluence(1000, 1000);
        assertEq(influence, 5000);
    }

    function test_CalculateInfluence_TinyAmount() public {
        // balance = 10000, amount = 1
        // expected: ~0 (< 1 bp due to integer division)
        uint16 influence = DNAMath.calculateInfluence(10000, 1);
        assertEq(influence, 0); // 完全被忽略 → 抗 1u 攻击
    }
}
```

---

# 6. 部署脚本

## 6.1 MineHookAddress.s.sol

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Script.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {DNAHook} from "../src/DNAHook.sol";

contract MineHookAddress is Script {
    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    function run() external view {
        // Base mainnet PoolManager
        address poolManager = vm.envAddress("BASE_POOL_MANAGER");
        address dev = vm.envAddress("DEV_ADDRESS");

        uint160 flags = uint160(
            Hooks.BEFORE_INITIALIZE_FLAG |
            Hooks.BEFORE_SWAP_FLAG |
            Hooks.AFTER_SWAP_FLAG |
            Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG
        );

        (address hookAddr, bytes32 salt) = HookMiner.find(
            CREATE2_DEPLOYER,
            flags,
            type(DNAHook).creationCode,
            abi.encode(IPoolManager(poolManager), dev)
        );

        console.log("Mined hook address:", hookAddr);
        console.log("Salt:", vm.toString(salt));
    }
}
```

## 6.2 DeployDNAHook.s.sol

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {DNAHook} from "../src/DNAHook.sol";
import {DNANFT} from "../src/DNANFT.sol";
import {RecipeManager} from "../src/RecipeManager.sol";

contract DeployDNAHook is Script {
    function run() external {
        address poolManager = vm.envAddress("BASE_POOL_MANAGER");
        address dev = vm.envAddress("DEV_ADDRESS");
        bytes32 salt = vm.envBytes32("HOOK_SALT");

        vm.startBroadcast();

        // 1. 用 CREATE2 部署 DNAHook
        DNAHook hook = new DNAHook{salt: salt}(IPoolManager(poolManager), dev);
        console.log("DNAHook:", address(hook));

        // 2. 部署 NFT（先用 placeholder，后续 setMinter）
        DNANFT nft = new DNANFT(address(0));
        console.log("DNANFT:", address(nft));

        // 3. 部署 RecipeManager
        RecipeManager rm = new RecipeManager(address(hook), address(nft), dev);
        console.log("RecipeManager:", address(rm));

        // 注：DNANFT 的 minter 应该是 RecipeManager，需要重新部署或加 setter

        vm.stopBroadcast();
    }
}
```

## 6.3 InitializeAndAddLiquidity.s.sol

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {DNAHook} from "../src/DNAHook.sol";

contract InitializeAndAddLiquidity is Script {
    address constant WETH_BASE = 0x4200000000000000000000000000000000000006;

    function run() external {
        address poolManager = vm.envAddress("BASE_POOL_MANAGER");
        address hookAddr = vm.envAddress("DNA_HOOK_ADDRESS");
        DNAHook hook = DNAHook(payable(hookAddr));

        vm.startBroadcast();

        // 构造 PoolKey
        (address t0, address t1) = address(hook) < WETH_BASE 
            ? (address(hook), WETH_BASE)
            : (WETH_BASE, address(hook));

        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(t0),
            currency1: Currency.wrap(t1),
            fee: 3000, // 0.3%
            tickSpacing: 60,
            hooks: IHooks(hookAddr)
        });

        // 1. 初始化 pool（计算初始 sqrtPrice）
        // 假设初始价格：2 ETH 配 210000 DNA
        // 即 1 DNA = 2/210000 ETH ≈ 0.00000952 ETH
        // sqrtPriceX96 = sqrt(price) * 2^96
        uint160 initialSqrtPrice = _calculateSqrtPrice();

        IPoolManager(poolManager).initialize(key, initialSqrtPrice);

        // 2. 加流动性（细节看 v4-periphery 的 PositionManager）
        // 此处需要使用 v4-periphery 的 PositionManager.mint(...)
        // 注入 2 ETH 和 210000 DNA

        vm.stopBroadcast();
    }

    function _calculateSqrtPrice() internal pure returns (uint160) {
        // TODO: 用 TickMath 精确计算
        // 占位：返回某个合理值
        return 79228162514264337593543950336; // ≈ 1:1 价格
    }
}
```

---

# 7. 开发路线

## Phase 0：V4 Hook 学习（2-3 周）

- [ ] 安装 Foundry + 依赖
- [ ] 读完 v4-template 仓库
- [ ] 在 Base Sepolia 部署最简 hook
- [ ] 跑通 swap + hook 触发

## Phase 1：DNA 数学 + 测试（3-4 周）

- [ ] 实现 DNAMath 库（参考本文档代码）
- [ ] 完整单元测试（参考本文档测试代码）
- [ ] Gas 测试

## Phase 2：主合约 + V4 集成（3-4 周）

- [ ] 实现 DNAHook（参考本文档代码）
- [ ] 集成 V4 hook 回调
- [ ] 实现 1% buy/sell tax
- [ ] Base Sepolia 完整测试

## Phase 3：Recipe + NFT + 前端（4-5 周）

- [ ] 实现 RecipeManager + DNANFT
- [ ] 前端（Next.js + wagmi）
- [ ] Farcaster Frames 集成

## Phase 4：主网部署（1 周）

- [ ] 最后 review
- [ ] 准备 2.5 ETH 资金
- [ ] 部署 + verify + 初始化 + 注入 LP
- [ ] LP NFT 转 timelock
- [ ] 公告上线

---

# 8. 给 Claude Code 的工作指令

## 8.1 必须遵守的规则

1. **本文档是唯一权威**。所有数值、机制、参数以本文档为准。
2. **不要自由发挥**：本文档没规定的细节，**停下来询问 product owner**。
3. **必须先做 Phase 0**：即使你认为 V4 hook 简单，也必须先在测试网部署一个最简 hook 跑通。
4. **安全优先**：所有不确定的地方默认选最保守方案。
5. **代码骨架仅供参考**：本文档的合约代码是骨架，可能需要根据 V4 最新 API 调整。**实际写代码时必须参考 v4-core 最新版本**。

## 8.2 已知需要 Claude Code 解决的技术细节

本文档骨架代码留了几个 TODO，Claude Code 必须解决：

1. **V4 BeforeSwapDelta 的正确用法**：在 `_beforeSwap` 里扣 tax 的具体实现，需要查 v4-core 的 BeforeSwapDelta 文档
2. **如何获取 swap 的真实接收者**：`_afterSwap` 里的 sender 是 router，不是用户。需要找到正确的用户地址传给 `_onReceive`
3. **PositionManager 的具体调用**：加流动性需要用 v4-periphery 的 PositionManager
4. **TickMath 的初始 sqrtPrice 计算**：需要精确计算
5. **DNA 数据的 gas 优化**：如果测试发现 gas 过高，需要优化 storage 布局

## 8.3 必须做的安全措施

- ✅ 部署后 LP NFT 转 timelock（6 个月）
- ✅ 所有合约 immutable
- ✅ Slither 0 high/medium 警告
- ✅ Foundry 测试覆盖率 > 90%
- ✅ Base Sepolia 测试至少 2 周
- ✅ 主网部署前找至少 1 个真人 review

## 8.4 绝对不要做的

- ❌ 不写任何 setter
- ❌ 不写 upgradeable 模式
- ❌ 不写 pause 函数
- ❌ 不预 mint 任何代币给开发者
- ❌ 不在 hook 里调用任何不可信合约

---

# 附录：环境配置（.env.example）

```
# RPC
BASE_RPC_URL=https://mainnet.base.org
BASE_SEPOLIA_RPC_URL=https://sepolia.base.org

# Etherscan
BASESCAN_API_KEY=your_key_here

# Deploy
DEPLOYER_PRIVATE_KEY=0xYOUR_PRIVATE_KEY
DEV_ADDRESS=0xYOUR_DEVELOPER_WALLET

# V4 PoolManager (look up latest at docs.uniswap.org/contracts/v4/deployments)
BASE_POOL_MANAGER=0x_LOOKUP_LATEST
BASE_SEPOLIA_POOL_MANAGER=0x_LOOKUP_LATEST

# After mining hook address
HOOK_SALT=0x_FROM_MINER

# After deploying hook
DNA_HOOK_ADDRESS=0x_DEPLOYED
```

---

# 文档结束

**关键提醒**：

1. 本文档的合约代码是 **骨架版本**，包含核心逻辑但**不是直接可部署的最终版**。
2. V4 hook 的具体 API 在不断演进，Claude Code 必须以最新的 v4-core 和 v4-periphery 仓库为准。
3. 部署到主网前必须：完整测试 + Slither 扫描 + 真人 review + Base Sepolia 公测 2 周。
4. **Claude Code 的工作不是照抄本文档代码，而是理解机制后写出生产级实现**。

🧬 Let's build DNA Pool.
