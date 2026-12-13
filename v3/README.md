# TreasuryManager v3

v2 plus strategic tokens held through **multi-hop routes**, so the treasury can hold tokens that trade against
tokenized stocks (Base's B20 tokens) or against native ETH on Uniswap V4.

Everything AMI calls on v2 works the same: `buybackWETH`, `buybackUSDC`, `burnTUSD`, `stakeTUSD`,
`unstakeTUSD`, `buyStrategicToken`, `rebalanceStrategicToken`, `permissionlessRebalanceStrategicToken`, with the
same caps, cooldown, unlock rules (10x ROI or $100M market cap) and fallback. WETH sent here by anyone, such as
the TurboX collab's 2.5% strategic share, is spent the usual way with `buyStrategicToken`.

## Routes at deploy

| Token | Route (buy direction) |
|---|---|
| DGUY | WETH → USDC (Uniswap V3) → AMZNc (Slipstream) → DGUY (Uniswap V3) |
| DCAT | WETH → USDC → AMZNc → DGUY → DCAT (Slipstream) |
| BLUECHIP | WETH → NVDAc (Slipstream) → BLUECHIP (Uniswap V4) |
| BASECAT | ETH → Basecat (Uniswap V4, native ETH pool) |
| TEMU (TE) | WETH → USDC → MUc (Slipstream) → TEMU (Uniswap V4) |
| IPOD | WETH → USDC → AAPLc (Slipstream) → IPOD (Uniswap V4, dynamic fee) |

Pools and V4 pool keys are in `script/Routes.sol`. More tokens later with `addStrategicRoute`, no redeploy.

## What is new

- `addStrategicRoute(token, hops, buyPriceUsd, buyMarketCapUsd, slippageBps)`: owner only; every pool is checked
  on-chain; entry price 0 = price at registration.
- `getRoute`, `isRouted`, `quoteRoute(token, amount, buy)`, `routedPriceUsd(token)` (USD per token and market
  cap, 18 decimals) for AMI and the dashboard.
- `routeSlippageBps[token]`: minimum tolerance for the operator and the fallback on a route (5% at deploy, max
  10%). The owner swaps without a minimum, as in v2.
- CL hops swap straight against the pool; the pool's `uniswapV3SwapCallback` is only accepted from the pool being
  swapped, during that swap, up to the amount being swapped.
- No new way out: still no sweep, rescue or withdraw. Only the 25% USDC of a rebalance goes to the owner.

## Run

```bash
./treasury-v3.sh deploy     # AMI's hot wallet
./treasury-v3.sh smoke      # AMI's hot wallet: 0.0005 ETH of each token bought and half sold back
./treasury-v3.sh handover   # AMI's hot wallet → proposes turbousd.base.eth
./treasury-v3.sh accept     # turbousd.base.eth's wallet
./treasury-v3.sh status
```

## Tests

```bash
BASE_RPC_URL=https://mainnet.base.org forge test -vv
```

Fork tests against Base. B20 tokens cannot run in a fork (their code is 0xef), so the tests replace them with a
plain ERC20 holding the real balances of every pool that trades them; the smoke test on mainnet is the real check.

Gas measured in the fork: buys 250k to 1.05M (IPOD the highest), rebalances 370k to 730k. AMI should send these with a 1.5M gas limit.
