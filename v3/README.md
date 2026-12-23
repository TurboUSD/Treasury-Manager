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

## v3.1: real supply and the $100M gate (not deployed yet)

- Market caps come from the **circulating supply**: `totalSupply − balance(dead) − balance(0x0)`, for every token
  (`RouteLib.circulatingSupply`). Single-pool tokens no longer use an assumed 100B supply (which, on top, was in the
  wrong decimals, so their market cap rule never fired).
- The **permissionless rebalance** also needs the token's market cap at or above **$100M**, held across readings
  (`McapGateLib`):
  - `pokeMarketCap(token)`: anyone, any time, records a reading. It counts towards the streak only 12h or more after
    the last counted one; a reading under $100M, at any time, resets the streak; more than 36h between counted
    readings restarts it.
  - The sale needs 4 counted readings (at least 36h held above $100M), the last one under 24h old, the market cap
    at the sale still above $100M and at least 90% of the last counted reading, and a later block than the last
    reading (never in the same transaction).
  - A price faked inside one transaction can fake one reading at most; any honest reading in between resets it.
    AMI should poke every few hours. The fallback's own rules (180 days without AMI, 2% per 14 days, 0.5 ETH per
    sale, 2 ETH a day, 3% slippage) all still apply.
- `marketCapGate(token)` returns `abi.encode(McapGateLib.Status)` for the dashboard: market cap now, streak,
  needed, last counted reading, next count time, open until, open, and the last 8 readings (time, market cap,
  counted), newest first.
- One permissionless sale per 14-day window, at most 0.5 ETH quoted: whatever an attacker could squeeze out of one
  sale is bounded by that, while faking a $100M market cap means moving the pool's price at every reading.
- Runtime size: 24,432 bytes (limit 24,576). A new deploy is needed: the live v3 keeps the old rules.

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
# when the public RPC lags ("block not found"), pin the fork a minute back:
# CollabRouter's burn tests run at a fixed block before the TEST collab's own burns (archive RPC needed).
# BASE_FORK_BLOCK=$(( $(cast block-number --rpc-url https://mainnet.base.org) - 30 )) BASE_RPC_URL=https://mainnet.base.org forge test -vv
```

Fork tests against Base. B20 tokens cannot run in a fork (their code is 0xef), so the tests replace them with a
plain ERC20 holding the real balances of every pool that trades them; the smoke test on mainnet is the real check.

Gas measured in the fork: buys 250k to 1.05M (IPOD the highest), rebalances 370k to 730k. AMI should send these with a 1.5M gas limit.
