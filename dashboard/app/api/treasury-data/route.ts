import { NextResponse } from "next/server";
import { createPublicClient, formatEther, formatUnits, parseAbiItem } from "viem";
import { base } from "viem/chains";
import { baseTransport } from "~~/utils/rpc";
import { getSupabaseAdmin } from "~~/utils/supabase";

// Allow up to 60s (Vercel) — the chart delta scan may need a few extra seconds
export const maxDuration = 60;
/** the answer is kept at Vercel's edge ten minutes (the figures themselves are rebuilt every twenty, see
 *  CACHE_TTL_MS), so the dashboard's polling and turbousd.com's reads cost no function run and no Supabase query */
const EDGE_CACHE = { "Cache-Control": "public, s-maxage=600, stale-while-revalidate=1200" };

// ── Contract addresses ─────────────────────────────────────────────────────
const TREASURY_V1 = "0x3dbF93D110C677A1c063A600cb42940262f3BBd6";
const TREASURY_V2 = "0xAF8b3FEBA3411430FAc757968Ac1c9FB25b84107";
const TREASURY_V2_OLD = "0x65D240dD9Aa9280DcFb4a5648de8C0668a854E1b";
const TREASURY_V2_OLDEST = "0xefd86aAd40Cb4340d4ace8B5d8bf7692ADdc02f8";
const ACTIVE_TREASURY = TREASURY_V2;

const TUSD = "0x3d5e487B21E0569048c4D1A60E98C36e1B09DB07";
const WETH_ADDR = "0x4200000000000000000000000000000000000006";
const USDC_ADDR = "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913";
const DEAD = "0x000000000000000000000000000000000000dEaD";
const TUSD_POOL = "0xd013725b904e76394A3aB0334Da306C505D778F8";
const USDC_WETH_POOL = "0xd0b53D9277642d899DF5C87A3966A349A798F224";
const STATE_VIEW = "0xA3c0c9b65baD0b08107Aa264b0f3dB444b867A71";
const BURN_ENGINE = "0x022688aDcDc24c648F4efBa76e42CD16BD0863AB";
const LEGACY_FEE_SOURCE = "0x1eaf444ebDf6495C57aD52A04C61521bBf564ace"; // Gnosis Safe holding legacy (Clanker v0) ₸USD fees
const LP_FEE_SOURCE = "0x33e2Eda238edcF470309b8c6D228986A1204c8f9"; // Clanker v3.1 LpLockerv2 — owns the ₸USD/WETH V3 position NFT
const LEGACY_FEE_CLAIMER = "0x2c857A891338fe17D86651B7B78C59c96e274246"; // LegacyFeeBurner — permissionless claimLegacyAndBurn()
// Uniswap V3 NonfungiblePositionManager (Base) + the ₸USD/WETH LP position locked by Clanker.
// LP fees are NOT held by the locker: they accrue inside this position until collect() is called,
// so "pending LP fees" must be read by simulating collect() — balanceOf(locker) is always ~0.
const V3_POSITION_MANAGER = "0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1";
const TUSD_LP_TOKEN_ID = 3480212n;
// LpLockerv2.tokenRewards(tokenId): creatorReward = 80 → BurnEngine receives 80% of collected fees
const BURN_ENGINE_LP_SHARE_BPS = 8000n;
const STAKING_CONTRACT = "0x2a70a42BC0524aBCA9Bff59a51E7aAdB575DC89A";
const LIQUID_STAKING_CONTRACT = "0x2958489b3132f0c9B04d499C21017a8289B021bc";

// ── Strategic tokens ───────────────────────────────────────────────────────
type StratToken = {
  ticker: string;
  ctTicker: string; // CoinTracking ticker
  address: string;
  isV4: boolean;
  v3Pool: string;
  v4PoolId: string;
};

const STRATEGIC_TOKENS: StratToken[] = [
  { ticker: "BNKR", ctTicker: "BNKR2", address: "0x22aF33FE49fD1Fa80c7149773dDe5890D3c76F3b", isV4: false, v3Pool: "0xAEC085E5A5CE8d96A7bDd3eB3A62445d4f6CE703", v4PoolId: "" },
  { ticker: "DRB", ctTicker: "DRB2", address: "0x3ec2156D4c0A9CBdAB4a016633b7BcF6a8d68Ea2", isV4: false, v3Pool: "0x5116773e18A9C7bB03EBB961b38678E45E238923", v4PoolId: "" },
  { ticker: "Clanker", ctTicker: "CLANKER", address: "0x1bc0c42215582d5A085795f4baDbaC3ff36d1Bcb", isV4: false, v3Pool: "0xC1a6FBeDAe68E1472DbB91FE29B51F7a0Bd44F97", v4PoolId: "" },
  { ticker: "KELLY", ctTicker: "KELLYCLA", address: "0x50D2280441372486BeecdD328c1854743EBaCb07", isV4: true, v3Pool: "", v4PoolId: "0x7EAC33D5641697366EAEC3234147FD98BA25F01ACCA66A51A48BD129FC532145" },
  { ticker: "CLAWD", ctTicker: "CLAWD", address: "0x9f86dB9fc6f7c9408e8Fda3Ff8ce4e78ac7a6b07", isV4: true, v3Pool: "", v4PoolId: "0x9FD58E73D8047CB14AC540ACD141D3FC1A41FB6252D674B730FAF62FE24AA8CE" },
  { ticker: "JUNO", ctTicker: "JUNO", address: "0x4E6c9f48f73E54EE5F3AB7e2992B2d733D0d0b07", isV4: true, v3Pool: "", v4PoolId: "0x1635213E2B19E459A4132DF40011638B65AE7510A35D6A88C47EBF94912C7F2E" },
  { ticker: "FELIX", ctTicker: "FELIX", address: "0xf30Bf00edd0C22db54C9274B90D2A4C21FC09b07", isV4: true, v3Pool: "", v4PoolId: "0x6E19027912DB90892200A2B08C514921917BC55D7291EC878AA382C193B50084" },
];

// CoinTracking ticker map
const CT_TICKER: Record<string, string> = {
  "₸USD": "TUSD2",
  TUSD: "TUSD2",
  WETH: "WETH",
  USDC: "USDC",
};
for (const t of STRATEGIC_TOKENS) {
  CT_TICKER[t.ticker] = t.ctTicker;
}

// ── ABIs (minimal for server-side reads) ───────────────────────────────────
const erc20BalanceOf = parseAbiItem("function balanceOf(address) view returns (uint256)");
const erc20TotalSupply = parseAbiItem("function totalSupply() view returns (uint256)");
const slot0Abi = parseAbiItem("function slot0() view returns (uint160 sqrtPriceX96, int24 tick, uint16 observationIndex, uint16 observationCardinality, uint16 observationCardinalityNext, uint8 feeProtocol, bool unlocked)");
const stateViewGetSlot0 = parseAbiItem("function getSlot0(bytes32 poolId) view returns (uint160 sqrtPriceX96, int24 tick, uint24 protocolFee, uint24 lpFee)");
// BurnEngineV2 (0x0226…63AB) — 6 outputs
const burnEngineGetStatus = parseAbiItem("function getStatus() view returns (uint256 totalBurned, uint256 lastCycleTime, uint256 totalCycles, uint256 wethBalance, uint256 tusdBalance, uint256 wethRemaining)");
const npmCollectAbi = [{
  name: "collect" as const,
  type: "function" as const,
  stateMutability: "nonpayable" as const,
  inputs: [{
    name: "params" as const,
    type: "tuple" as const,
    components: [
      { name: "tokenId" as const, type: "uint256" as const },
      { name: "recipient" as const, type: "address" as const },
      { name: "amount0Max" as const, type: "uint128" as const },
      { name: "amount1Max" as const, type: "uint128" as const },
    ],
  }],
  outputs: [
    { name: "amount0" as const, type: "uint256" as const },
    { name: "amount1" as const, type: "uint256" as const },
  ],
}] as const;
const ownerAbi = parseAbiItem("function owner() view returns (address)");
const operatorAbi = parseAbiItem("function authorizedOperator() view returns (address)");

const poolFeeAbi = parseAbiItem("function fee() view returns (uint24)");

const transferEvent = parseAbiItem("event Transfer(address indexed from, address indexed to, uint256 value)");
// BurnEngineV2 event has 8 fields (wethRemaining added). The topic0 must match the deployed
// contract or the scanner silently finds 0 events.
const burnEngineCycleEvent = parseAbiItem("event CycleExecuted(uint256 wethClaimed, uint256 tusdClaimed, uint256 wethSwapped, uint256 wethRemaining, uint256 tusdFromSwap, uint256 totalTusdBurned, uint256 totalBurnedAllTime, uint256 timestamp)");

// QuoterV2 on Base — marked as view so viem uses eth_call (standard Quoter pattern)
const QUOTER_V2 = "0x3d4e44Eb1374240CE5F1B871ab261CD16335B76a";
const quoterV2Abi = [{
  name: "quoteExactInputSingle" as const,
  type: "function" as const,
  stateMutability: "view" as const,
  inputs: [{
    name: "params" as const,
    type: "tuple" as const,
    components: [
      { name: "tokenIn" as const, type: "address" as const },
      { name: "tokenOut" as const, type: "address" as const },
      { name: "amountIn" as const, type: "uint256" as const },
      { name: "fee" as const, type: "uint24" as const },
      { name: "sqrtPriceLimitX96" as const, type: "uint160" as const },
    ],
  }],
  outputs: [
    { name: "amountOut" as const, type: "uint256" as const },
    { name: "sqrtPriceX96After" as const, type: "uint160" as const },
    { name: "initializedTicksCrossed" as const, type: "uint32" as const },
    { name: "gasEstimate" as const, type: "uint256" as const },
  ],
}];

// ── Price math ─────────────────────────────────────────────────────────────
const Q192 = 2n ** 192n;

function calcWethPriceUsd(sqrtPriceX96: bigint): number {
  if (!sqrtPriceX96 || sqrtPriceX96 === 0n) return 0;
  const scale = 10n ** 18n;
  const priceScaled = (sqrtPriceX96 * sqrtPriceX96 * scale) / Q192;
  return (Number(priceScaled) / 1e18) * 1e12;
}

function calcTusdPerWeth(sqrtPriceX96: bigint): number {
  if (!sqrtPriceX96 || sqrtPriceX96 === 0n) return 0;
  const scale = 10n ** 18n;
  const priceScaled = (Q192 * scale) / (sqrtPriceX96 * sqrtPriceX96);
  return Number(priceScaled) / 1e18;
}

function calcTusdPriceUsd(tusdPoolSqrt: bigint, wethPriceUsd: number): number {
  if (!tusdPoolSqrt || tusdPoolSqrt === 0n || wethPriceUsd === 0) return 0;
  const tusdPerWeth = calcTusdPerWeth(tusdPoolSqrt);
  if (tusdPerWeth === 0) return 0;
  return wethPriceUsd / tusdPerWeth;
}

function calcV4TokenPriceUsd(sqrtPriceX96: bigint, wethPriceUsd: number): number {
  if (!sqrtPriceX96 || sqrtPriceX96 === 0n || wethPriceUsd === 0) return 0;
  const scale = 10n ** 18n;
  const tokenPerWeth = (sqrtPriceX96 * sqrtPriceX96 * scale) / Q192;
  const tokenPerWethNum = Number(tokenPerWeth) / 1e18;
  if (tokenPerWethNum === 0) return 0;
  return wethPriceUsd / tokenPerWethNum;
}

function calcV3TokenPriceUsd(sqrtPriceX96: bigint, wethPriceUsd: number): number {
  if (!sqrtPriceX96 || sqrtPriceX96 === 0n || wethPriceUsd === 0) return 0;
  const scale = 10n ** 18n;
  const priceScaled = (sqrtPriceX96 * sqrtPriceX96 * scale) / Q192;
  return (Number(priceScaled) / 1e18) * wethPriceUsd;
}

// ── Viem client ────────────────────────────────────────────────────────────
// Every configured endpoint, tried in order per request, with dead ones
// benched (utils/rpc.ts). This used to be `BASE_RPC_URL || ANKR_RPC_URL ||
// alchemy`, and `||` only checks that a variable is SET: a disabled Ankr key
// took the whole dashboard down with a working Alchemy key on the same line.
const client = createPublicClient({
  chain: base,
  transport: baseTransport(),
});

// ── Cache TTL (20 minutes) ─────────────────────────────────────────────────
// This MUST move together with how often the caller asks (tusd_web's
// getTreasuryData revalidate). Leaving it at 5 minutes while the caller only
// asks every 20 would be WORSE than before: every single request would find
// the cache expired and trigger the full on-chain rebuild, instead of one
// rebuild in every four requests.
const CACHE_TTL_MS = 20 * 60 * 1000;

// ── Madrid timezone date formatting ────────────────────────────────────────
function toMadridDate(ts: number): string {
  return new Date(ts * 1000).toLocaleDateString("en-CA", { timeZone: "Europe/Madrid" }); // YYYY-MM-DD
}

/** Returns ISO timestamp string for Supabase TIMESTAMPTZ (absolute moment, UTC) */
function toIsoUtc(ts: number): string {
  return new Date(ts * 1000).toISOString();
}

/** Returns CoinTracking-compatible date string: "DD.MM.YYYY HH:MM:SS" in Europe/Madrid timezone */
function toMadridCT(ts: number): string {
  const d = new Date(ts * 1000);
  const fmt = new Intl.DateTimeFormat("en-GB", {
    timeZone: "Europe/Madrid",
    day: "2-digit", month: "2-digit", year: "numeric",
    hour: "2-digit", minute: "2-digit", second: "2-digit",
    hour12: false,
  });
  const parts = fmt.formatToParts(d);
  const p = (type: string) => parts.find(x => x.type === type)?.value || "00";
  return `${p("day")}.${p("month")}.${p("year")} ${p("hour")}:${p("minute")}:${p("second")}`;
}



// ── CORS preflight ────────────────────────────────────────────────────────
export async function OPTIONS() {
  return new Response(null, {
    status: 204,
    headers: {
      "Access-Control-Allow-Origin": "https://turbousd.com",
      "Access-Control-Allow-Methods": "GET, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type",
    },
  });
}

// ── Operation totals ───────────────────────────────────────────────────────
// The numbers for the top cards and their tooltips, each summed from the WHOLE operations
// table. They used to be recomputed on every request, cache hit or miss:
// two full-table reads through PostgREST, each one its own line in Supabase's
// log ingestion, for figures that only move when a rebuild inserts a row.
// They are computed once per rebuild now and kept in the cache row.

type OperationTotals = {
  treasuryBurnedTotal: number;
  buybackWethTusd: number;
  buybackUsdcTusd: number;
  /** what was paid, at the price of each purchase */
  buybackPaidUsd: number;
  /** the part of it paid in WETH; the rest was USDC */
  buybackWethPaidUsd: number;
  strategicPaidUsd: number;
};

const TOTAL_KEYS: (keyof OperationTotals)[] = [
  "treasuryBurnedTotal",
  "buybackWethTusd",
  "buybackUsdcTusd",
  "buybackPaidUsd",
  "buybackWethPaidUsd",
  "strategicPaidUsd",
];

/** Dollars that left the treasury in a purchase, at that moment's price. Its gas is a row of its own, not a "Trade". */
function paidUsd(op: any): number {
  if (op.type !== "Trade") return 0;
  return (op.sell_amount || 0) * ((op.sell_currency || "").toUpperCase() === "USDC" ? 1 : op.weth_price_usd || 0);
}

/** True when a cache row already carries the totals (rows written before
 *  this change do not, and those callers fall back to reading them). */
function hasStoredTotals(data: any): data is OperationTotals {
  return !!data && TOTAL_KEYS.every((k) => typeof data[k] === "number");
}

/** The totals, straight from the operations table. Two full reads: only ever
 *  called on a rebuild, or once on the first request after this deploy. */
async function readOperationTotals(sb: any): Promise<OperationTotals> {
  const [{ data: burnOps }, { data: buyOps }] = await Promise.all([
    sb.from("operations").select("sell_amount").eq("op_type", "Burn"),
    sb.from("operations").select("op_type, type, buy_amount, sell_amount, sell_currency, weth_price_usd").in("op_type", ["Buyback", "StrategicBuy"]),
  ]);
  const treasuryBurnedTotal = (burnOps || []).reduce(
    (sum: number, op: any) => sum + (op.sell_amount || 0), 0);
  let buybackWethTusd = 0;
  let buybackUsdcTusd = 0;
  let buybackPaidUsd = 0;
  let buybackWethPaidUsd = 0;
  let strategicPaidUsd = 0;
  for (const op of buyOps || []) {
    if (op.op_type === "StrategicBuy") {
      strategicPaidUsd += paidUsd(op);
      continue;
    }
    buybackPaidUsd += paidUsd(op);
    if ((op.sell_currency || "").toUpperCase() !== "USDC") buybackWethPaidUsd += paidUsd(op);
    const amt = op.buy_amount || 0;
    if ((op.sell_currency || "").toUpperCase() === "USDC") buybackUsdcTusd += amt;
    else buybackWethTusd += amt;
  }
  return { treasuryBurnedTotal, buybackWethTusd, buybackUsdcTusd, buybackPaidUsd, buybackWethPaidUsd, strategicPaidUsd };
}


// ── Main GET handler ───────────────────────────────────────────────────────
export async function GET() {
  try {
    const sb = getSupabaseAdmin();

    // 1. Check cache freshness
    const { data: cacheRow } = await sb
      .from("treasury_cache")
      .select("data, updated_at")
      .eq("key", "current")
      .single();

    const cacheAge = cacheRow?.updated_at ? Date.now() - new Date(cacheRow.updated_at).getTime() : Infinity;
    // while Vercel builds the page, the last figures do whatever their age: scanning the chain there only makes the
    // deploy slower, and the first rebuild (ten minutes at most) brings the new ones
    const isFresh = cacheAge < CACHE_TTL_MS || process.env.NEXT_PHASE === "phase-production-build";

    // If cache is fresh, return it immediately (+ operations from DB)
    if (isFresh && cacheRow?.data && Object.keys(cacheRow.data).length > 0) {
      // The three totals were worked out when the cache was built and live in
      // the row. Only the operations list is read here -- one query, not four.
      // The fallback covers the first request after this deploy, when the
      // stored row predates them.
      const stored = hasStoredTotals(cacheRow.data) ? cacheRow.data : null;
      const [{ data: ops }, fallback] = await Promise.all([
        sb.from("operations").select("*").order("date_utc", { ascending: false }).limit(200),
        stored ? Promise.resolve(null) : readOperationTotals(sb),
      ]);
      const { treasuryBurnedTotal, buybackWethTusd, buybackUsdcTusd, buybackPaidUsd, buybackWethPaidUsd, strategicPaidUsd } =
        stored ?? fallback!;

      return NextResponse.json({
        ...cacheRow.data,
        operations: ops || [],
        treasuryBurnedTotal,
        buybackWethTusd,
        buybackUsdcTusd,
        buybackPaidUsd,
        buybackWethPaidUsd,
        strategicPaidUsd,
        totalBuybackTusd: buybackWethTusd + buybackUsdcTusd,
        cached: true,
        cacheAge: Math.round(cacheAge / 1000),
      }, { headers: EDGE_CACHE });
    }

    // 2. Fetch all live data from RPC (multicall for efficiency)
    const currentBlock = await client.getBlockNumber();
    const now = Math.floor(Date.now() / 1000);

    // Multicall: balances, prices, supply, burns, etc.
    // We use individual calls grouped into a single multicall for efficiency.
    // Type assertion needed because viem multicall expects homogeneous ABI types.
    const contracts = [
      // 0: TUSD balance of treasury
      { address: TUSD as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [ACTIVE_TREASURY as `0x${string}`] },
      // 1: WETH balance of treasury
      { address: WETH_ADDR as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [ACTIVE_TREASURY as `0x${string}`] },
      // 2: USDC balance of treasury
      { address: USDC_ADDR as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [ACTIVE_TREASURY as `0x${string}`] },
      // 3: TUSD total supply
      { address: TUSD as `0x${string}`, abi: [erc20TotalSupply], functionName: "totalSupply" },
      // 4: TUSD burned (dead address)
      { address: TUSD as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [DEAD as `0x${string}`] },
      // 5: USDC/WETH pool slot0
      { address: USDC_WETH_POOL as `0x${string}`, abi: [slot0Abi], functionName: "slot0" },
      // 6: TUSD pool slot0
      { address: TUSD_POOL as `0x${string}`, abi: [slot0Abi], functionName: "slot0" },
      // 7: BurnEngine status
      { address: BURN_ENGINE as `0x${string}`, abi: [burnEngineGetStatus], functionName: "getStatus" },
      // 8: Owner
      { address: ACTIVE_TREASURY as `0x${string}`, abi: [ownerAbi], functionName: "owner" },
      // 9: Operator
      { address: ACTIVE_TREASURY as `0x${string}`, abi: [operatorAbi], functionName: "authorizedOperator" },
      // 10: TUSD staked
      { address: TUSD as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [STAKING_CONTRACT as `0x${string}`] },
      // 11: Legacy fee TUSD pending
      { address: TUSD as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [LEGACY_FEE_SOURCE as `0x${string}`] },
      // 12: LP fee TUSD already sitting in BurnEngine (claimed but not yet burned — normally 0)
      { address: TUSD as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [BURN_ENGINE as `0x${string}`] },
      // 13: WETH already sitting in BurnEngine (wethRemaining from chunked swaps — normally 0)
      { address: WETH_ADDR as `0x${string}`, abi: [erc20BalanceOf], functionName: "balanceOf", args: [BURN_ENGINE as `0x${string}`] },
      // 14-20: Strategic token balances
      ...STRATEGIC_TOKENS.map(t => ({
        address: t.address as `0x${string}`,
        abi: [erc20BalanceOf] as const,
        functionName: "balanceOf" as const,
        args: [ACTIVE_TREASURY as `0x${string}`],
      })),
      // 21-23: V3 pool slot0 (BNKR, DRB, Clanker)
      ...STRATEGIC_TOKENS.filter(t => !t.isV4).map(t => ({
        address: t.v3Pool as `0x${string}`,
        abi: [slot0Abi] as const,
        functionName: "slot0" as const,
      })),
      // 24-27: V4 pool slot0 via StateView
      ...STRATEGIC_TOKENS.filter(t => t.isV4).map(t => ({
        address: STATE_VIEW as `0x${string}`,
        abi: [stateViewGetSlot0] as const,
        functionName: "getSlot0" as const,
        args: [t.v4PoolId as `0x${string}`],
      })),
      // 28-34: Strategic token total supplies (for flywheel MC calculation)
      ...STRATEGIC_TOKENS.map(t => ({
        address: t.address as `0x${string}`,
        abi: [erc20TotalSupply] as const,
        functionName: "totalSupply" as const,
      })),
      // 35: TUSD pool fee tier
      { address: TUSD_POOL as `0x${string}`, abi: [poolFeeAbi] as const, functionName: "fee" as const },
      // 36: TUSD balance in Uniswap pool (available liquidity)
      { address: TUSD as `0x${string}`, abi: [erc20BalanceOf] as const, functionName: "balanceOf" as const, args: [TUSD_POOL as `0x${string}`] },
      // 37: WETH balance in Uniswap pool (for price impact calc)
      { address: WETH_ADDR as `0x${string}`, abi: [erc20BalanceOf] as const, functionName: "balanceOf" as const, args: [TUSD_POOL as `0x${string}`] },
      // 38: TUSD balance in Liquid Staking contract
      { address: TUSD as `0x${string}`, abi: [erc20BalanceOf] as const, functionName: "balanceOf" as const, args: [LIQUID_STAKING_CONTRACT as `0x${string}`] },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    ] as any;
    // Simulate collect() on the locked V3 position (from = locker, who owns the NFT) to get the
    // real uncollected LP fees. Cannot go in the multicall because it needs a specific `from`.
    const lpCollectPromise = client
      .simulateContract({
        address: V3_POSITION_MANAGER as `0x${string}`,
        abi: npmCollectAbi,
        functionName: "collect",
        args: [{
          tokenId: TUSD_LP_TOKEN_ID,
          recipient: LP_FEE_SOURCE as `0x${string}`,
          amount0Max: 2n ** 128n - 1n,
          amount1Max: 2n ** 128n - 1n,
        }],
        account: LP_FEE_SOURCE as `0x${string}`,
      })
      .then(r => r.result as readonly [bigint, bigint])
      .catch(e => {
        console.error("[PendingFees] collect() simulation failed:", e);
        return null;
      });

    const [results, lpCollect] = await Promise.all([client.multicall({ contracts }), lpCollectPromise]);

    // Extract results
    const val = (i: number) => (results[i]?.status === "success" ? results[i].result : null);

    const tusdBal = val(0) as bigint | null;
    const wethBal = val(1) as bigint | null;
    const usdcBal = val(2) as bigint | null;
    const tusdSupply = val(3) as bigint | null;
    const tusdBurned = val(4) as bigint | null;
    const usdcWethSlot0 = val(5) as readonly [bigint, number, number, number, number, number, boolean] | null;
    const tusdPoolSlot0 = val(6) as readonly [bigint, number, number, number, number, number, boolean] | null;
    const burnStatus = val(7) as readonly [bigint, bigint, bigint, bigint, bigint, bigint] | null;
    const ownerAddr = val(8) as string | null;
    const operatorAddr = val(9) as string | null;
    const tusdStakedBal = val(10) as bigint | null;
    const legacyTusdPending = val(11) as bigint | null;
    const engineTusdHeld = (val(12) as bigint | null) ?? 0n;
    const engineWethHeld = (val(13) as bigint | null) ?? 0n;
    // Position is token0 = ₸USD, token1 = WETH. BurnEngine gets its creator share (80%).
    const lpTusdUncollected = lpCollect ? lpCollect[0] : 0n;
    const lpWethUncollected = lpCollect ? lpCollect[1] : 0n;
    const lpTusdPending = (lpTusdUncollected * BURN_ENGINE_LP_SHARE_BPS) / 10000n + engineTusdHeld;
    const lpWethPending = (lpWethUncollected * BURN_ENGINE_LP_SHARE_BPS) / 10000n + engineWethHeld;
    const tusdLiquidStakedBal = val(38) as bigint | null;

    // Strategic balances (indices 14-20)
    const stratBalances: Record<string, number> = {};
    STRATEGIC_TOKENS.forEach((t, i) => {
      const b = val(14 + i) as bigint | null;
      stratBalances[t.ticker] = b ? Number(formatEther(b)) : 0;
    });

    // Prices
    const wethPriceUsd = usdcWethSlot0 ? calcWethPriceUsd(usdcWethSlot0[0]) : 0;
    const tusdPriceUsd = tusdPoolSlot0 ? calcTusdPriceUsd(tusdPoolSlot0[0], wethPriceUsd) : 0;

    // V3 prices (indices 21-23)
    const v3Tokens = STRATEGIC_TOKENS.filter(t => !t.isV4);
    const stratPrices: Record<string, number> = {};
    v3Tokens.forEach((t, i) => {
      const s0 = val(21 + i) as readonly [bigint, ...unknown[]] | null;
      stratPrices[t.ticker] = s0 ? calcV3TokenPriceUsd(s0[0], wethPriceUsd) : 0;
    });

    // V4 prices (indices 24-27)
    const v4Tokens = STRATEGIC_TOKENS.filter(t => t.isV4);
    v4Tokens.forEach((t, i) => {
      const s0 = val(24 + i) as readonly [bigint, ...unknown[]] | null;
      stratPrices[t.ticker] = s0 ? calcV4TokenPriceUsd(s0[0], wethPriceUsd) : 0;
    });

    // Strategic total supplies (indices 28-34)
    const stratTotalSupply: Record<string, number> = {};
    STRATEGIC_TOKENS.forEach((t, i) => {
      const s = val(28 + i) as bigint | null;
      stratTotalSupply[t.ticker] = s ? Number(formatEther(s)) : 0;
    });

    // TUSD pool fee tier (index 35)
    const tusdPoolFee = (val(35) as number | null) ?? 10000;

    // TUSD balance in Uniswap pool (index 36) — available liquidity for buyback
    const tusdPoolBalRaw = val(36) as bigint | null;
    const tusdPoolBalNum = tusdPoolBalRaw ? Number(formatEther(tusdPoolBalRaw)) : 0;

    // WETH balance in Uniswap pool (index 37) — for price impact calculation
    const wethPoolBalRaw = val(37) as bigint | null;
    const wethPoolBalNum = wethPoolBalRaw ? Number(formatEther(wethPoolBalRaw)) : 0;

    // Computed values
    const tusdBalNum = tusdBal ? Number(formatEther(tusdBal)) : 0;
    const wethBalNum = wethBal ? Number(formatEther(wethBal)) : 0;
    const usdcBalNum = usdcBal ? Number(formatUnits(usdcBal, 6)) : 0;
    const tusdSupplyNum = tusdSupply ? Number(formatEther(tusdSupply)) : 0;
    const tusdBurnedNum = tusdBurned ? Number(formatEther(tusdBurned)) : 0;
    const tusdStakedNum = tusdStakedBal ? Number(formatEther(tusdStakedBal)) : 0;
    const tusdLiquidStakedNum = tusdLiquidStakedBal ? Number(formatEther(tusdLiquidStakedBal)) : 0;
    const pendingLegacyTusd = legacyTusdPending ? Number(formatEther(legacyTusdPending)) : 0;
    const pendingLpTusd = Number(formatEther(lpTusdPending));
    const pendingTusd = pendingLegacyTusd + pendingLpTusd;
    const pendingWeth = Number(formatEther(lpWethPending));
    // Gross uncollected fees in the LP position (100%, before the 80/20 creator/interfacer split)
    const lpUncollectedTusd = Number(formatEther(lpTusdUncollected));
    const lpUncollectedWeth = Number(formatEther(lpWethUncollected));

    const engineBurned = burnStatus ? Number(formatEther(burnStatus[0])) : 0;
    const engineCycles = burnStatus ? Number(burnStatus[2]) : 0;
    const engineLastCycleTs = burnStatus && burnStatus[1] > 0n ? Number(burnStatus[1]) : null;

    // Strategic computed rows
    const strategicRows = STRATEGIC_TOKENS.map(t => {
      const balance = stratBalances[t.ticker];
      const price = stratPrices[t.ticker] || 0;
      return {
        ticker: t.ticker,
        address: t.address,
        isV4: t.isV4,
        balance,
        currentPrice: price,
        valueUsd: balance * price,
      };
    }).filter(r => r.balance > 0);

    const strategicTotalUsd = strategicRows.reduce((s, r) => s + r.valueUsd, 0);
    const baseManagedUsd = tusdBalNum * tusdPriceUsd + wethBalNum * wethPriceUsd + usdcBalNum;
    const totalManagedUsd = baseManagedUsd + strategicTotalUsd;

    // ── Flywheel: Quoter-simulated WETH→₸USD swaps at 100M MC ──────────
    const FLYWHEEL_TARGET_MC = 100_000_000;
    const flywheelTokens = strategicRows.filter(r => stratTotalSupply[r.ticker] > 0);
    let flywheelData: { ticker: string; balance: number; currentMC: number; progress: number; positionValueUsd: number; tusdQuoted: number; priceImpactPct: number }[] = [];
    try {
      flywheelData = await Promise.all(
        flywheelTokens.map(async r => {
          const totalSup = stratTotalSupply[r.ticker];
          const currentMC = totalSup * r.currentPrice;
          const progress = currentMC > 0 ? Math.min((currentMC / FLYWHEEL_TARGET_MC) * 100, 100) : 0;
          const positionValueUsdFull = totalSup > 0 ? r.balance * (FLYWHEEL_TARGET_MC / totalSup) : 0;
          // Only 75% goes to buyback (25% USDC to owner)
          const positionValueUsd = positionValueUsdFull * 0.75;
          const wethNeeded = wethPriceUsd > 0 ? positionValueUsd / wethPriceUsd : 0;

          let tusdQuoted = 0;
          if (wethNeeded > 0.001) {
            try {
              const wethWei = BigInt(Math.floor(wethNeeded * 1e18));
              const result = await client.readContract({
                address: QUOTER_V2 as `0x${string}`,
                abi: quoterV2Abi,
                functionName: "quoteExactInputSingle",
                args: [{
                  tokenIn: WETH_ADDR as `0x${string}`,
                  tokenOut: TUSD as `0x${string}`,
                  amountIn: wethWei,
                  fee: tusdPoolFee,
                  sqrtPriceLimitX96: 0n,
                }],
              });
              tusdQuoted = Number(formatEther((result as readonly [bigint, ...unknown[]])[0]));
            } catch (quoterErr) {
              console.error(`[Flywheel] Quoter failed for ${r.ticker}:`, quoterErr);
              tusdQuoted = tusdPriceUsd > 0 ? positionValueUsd / tusdPriceUsd : 0;
            }
          }

          // Price impact: constant-product approximation using pool reserves
          let priceImpactPct = 0;
          if (tusdPoolBalNum > 0 && wethPoolBalNum > 0 && tusdQuoted > 0 && wethNeeded > 0) {
            const oldPrice = wethPoolBalNum / tusdPoolBalNum;
            const newPrice = (wethPoolBalNum + wethNeeded) / (tusdPoolBalNum - tusdQuoted);
            priceImpactPct = ((newPrice / oldPrice) - 1) * 100;
          }

          return { ticker: r.ticker, balance: r.balance, currentMC, progress, positionValueUsd, tusdQuoted, priceImpactPct };
        }),
      );
    } catch (e) {
      console.error("[Flywheel] computation failed:", e);
    }

    // Single Quoter call for the TOTAL across all tokens (price impact is non-linear)
    let flywheelTotalTusdQuoted = 0;
    const flywheelTotalUsd = flywheelData.reduce((s, r) => s + r.positionValueUsd, 0);
    const flywheelTotalWeth = wethPriceUsd > 0 ? flywheelTotalUsd / wethPriceUsd : 0;
    if (flywheelTotalWeth > 0.001) {
      try {
        const wethWei = BigInt(Math.floor(flywheelTotalWeth * 1e18));
        const result = await client.readContract({
          address: QUOTER_V2 as `0x${string}`,
          abi: quoterV2Abi,
          functionName: "quoteExactInputSingle",
          args: [{
            tokenIn: WETH_ADDR as `0x${string}`,
            tokenOut: TUSD as `0x${string}`,
            amountIn: wethWei,
            fee: tusdPoolFee,
            sqrtPriceLimitX96: 0n,
          }],
        });
        flywheelTotalTusdQuoted = Number(formatEther((result as readonly [bigint, ...unknown[]])[0]));
      } catch (e) {
        console.error("[Flywheel] Total Quoter failed:", e);
        flywheelTotalTusdQuoted = flywheelData.reduce((s, r) => s + r.tusdQuoted, 0);
      }
    }

    // Total price impact for the combined buyback
    let flywheelTotalPriceImpactPct = 0;
    if (tusdPoolBalNum > 0 && wethPoolBalNum > 0 && flywheelTotalTusdQuoted > 0 && flywheelTotalWeth > 0) {
      const oldPrice = wethPoolBalNum / tusdPoolBalNum;
      const newPrice = (wethPoolBalNum + flywheelTotalWeth) / (tusdPoolBalNum - flywheelTotalTusdQuoted);
      flywheelTotalPriceImpactPct = ((newPrice / oldPrice) - 1) * 100;
    }

    // 3. Incremental scanner — PASSIVE EVENTS ONLY
    //    AMI 9000 is the sole writer for operations it initiates (StrategicBuy,
    //    Buyback, Rebalance, Burn, Stake, Admin). The dashboard scanner only
    //    writes events that happen without AMI (BurnEngine cycles, permissionless
    //    fee claims). These are NOT exported to CoinTracking but are shown in
    //    the dashboard and available for AMI to read if asked.
    const { data: scanRow } = await sb.from("scan_state").select("block_number").eq("key", "last_block").single();
    let lastScannedBlock = BigInt(scanRow?.block_number || 0);

    if (lastScannedBlock === 0n) {
      lastScannedBlock = currentBlock > 4_320_000n ? currentBlock - 4_320_000n : 0n;
    }

    const scanFromBlock = lastScannedBlock + 1n;
    let newOpsInserted = 0;
    const SCAN_CHUNK = 10_000n; // Max blocks per RPC getLogs call

    // Helper: split a block range into chunks and collect all logs
    async function getLogsChunked<T>(params: {
      address: `0x${string}`;
      event: any;
      args?: any;
      fromBlock: bigint;
      toBlock: bigint;
    }): Promise<T[]> {
      const allLogs: T[] = [];
      let from = params.fromBlock;
      while (from <= params.toBlock) {
        const to = from + SCAN_CHUNK - 1n > params.toBlock ? params.toBlock : from + SCAN_CHUNK - 1n;
        const logs = await client.getLogs({ ...params, fromBlock: from, toBlock: to });
        allLogs.push(...(logs as T[]));
        from = to + 1n;
      }
      return allLogs;
    }

    if (scanFromBlock <= currentBlock) {
      // ── BurnEngine CycleExecuted events ───────────────────────────────
      // Exchange: "BurnEngine", Type: "Burn"
      // Separate try/catch so FeeClaim scanner runs even if this fails
      try {
        const cycleLogs = await getLogsChunked<any>({
          address: BURN_ENGINE as `0x${string}`,
          event: burnEngineCycleEvent,
          fromBlock: scanFromBlock,
          toBlock: currentBlock,
        });

        for (const log of cycleLogs) {
          const { data: existing } = await sb
            .from("operations")
            .select("id")
            .eq("tx_hash", log.transactionHash)
            .eq("op_type", "BurnEngine")
            .limit(1);
          if (existing && existing.length > 0) continue;

          const args = log.args as {
            wethClaimed: bigint; tusdClaimed: bigint;
            wethSwapped: bigint; wethRemaining: bigint; tusdFromSwap: bigint;
            totalTusdBurned: bigint; totalBurnedAllTime: bigint;
            timestamp: bigint;
          };
          const tusdBurned = Number(formatEther(args.totalTusdBurned));
          const ts = Number(args.timestamp);
          const basescanLink = `https://basescan.org/tx/${log.transactionHash}`;

          const row = {
            type: "Spend",
            buy_amount: null,
            buy_currency: null,
            sell_amount: tusdBurned,
            sell_currency: "TUSD2",
            exchange: "BurnEngine",
            group_name: "Burn",
            comment: basescanLink,
            op_type: "BurnEngine",
            amount_raw: `${tusdBurned.toLocaleString("en-US", { maximumFractionDigits: 2 })} TUSD burned (cycle)`,
            weth_price_usd: wethPriceUsd,
            token_price_usd: tusdPriceUsd,
            tx_hash: log.transactionHash,
            block_number: Number(log.blockNumber),
            date_utc: toIsoUtc(ts),
            date_madrid: toMadridCT(ts),
            source: "scanner",
          };

          const { error: insertErr } = await sb.from("operations").insert([row]);
          if (!insertErr) newOpsInserted++;
        }
        console.log(`[Scanner] BurnEngine: scanned ${scanFromBlock}→${currentBlock}, found ${cycleLogs.length} events`);
      } catch (e) {
        console.error(`[Scanner] BurnEngine FAILED (${scanFromBlock}→${currentBlock}):`, e);
      }

      // ── Fee claims (FeeClaim) ─────────────────────────────────────────
      // Fee source addresses that send ₸USD and WETH to BurnEngine:
      //   - LP_FEE_SOURCE  (0x33e2…) — Legacy fee contract
      //   - LEGACY_FEE_SOURCE (0x1eaf…) — Clanker LP Locker / creator rewards
      // Strategy:
      //   1) Fetch all TUSD + WETH transfers FROM both sources TO BurnEngine
      //   2) Group by tx_hash — sum all TUSD together, WETH separately
      //   3) Dedup by tx_hash + op_type (if AMI already wrote it, skip)
      //   4) Insert max 2 rows per tx: one TUSD, one WETH
      try {
        const feeSources = [LEGACY_FEE_SOURCE, LP_FEE_SOURCE] as `0x${string}`[];
        const feeTokens = [
          { addr: TUSD as `0x${string}`, currency: "TUSD2", dec: 18 },
          { addr: WETH_ADDR as `0x${string}`, currency: "WETH", dec: 18 },
        ];

        // Accumulate: txHash → { tusd: number, weth: number, buybackTusd: number, buybackWeth: number, block: bigint }
        // tusd/weth = fee rewards from fee sources
        // buybackTusd/buybackWeth = compound buyback (₸USD from pool, WETH spent by BurnEngine)
        const feeTxMap = new Map<string, { tusd: number; weth: number; buybackTusd: number; buybackWeth: number; block: bigint }>();
        const feeSourcesLower = feeSources.map(s => s.toLowerCase());

        // Step 1: Fee rewards — transfers FROM fee sources TO BurnEngine
        for (const src of feeSources) {
          for (const ft of feeTokens) {
            const logs = await getLogsChunked<any>({
              address: ft.addr,
              event: transferEvent,
              args: { from: src, to: BURN_ENGINE as `0x${string}` },
              fromBlock: scanFromBlock,
              toBlock: currentBlock,
            });
            for (const log of logs) {
              const txHash = log.transactionHash;
              const val = Number(formatEther((log.args as { value: bigint }).value));
              const entry = feeTxMap.get(txHash) || { tusd: 0, weth: 0, buybackTusd: 0, buybackWeth: 0, block: log.blockNumber };
              if (ft.currency === "TUSD2") entry.tusd += val;
              else entry.weth += val;
              feeTxMap.set(txHash, entry);
            }
          }
        }

        // Step 2: Compound buyback detection — in fee claim txs, find:
        //   - ₸USD arriving at BurnEngine from NON-fee-sources (= from Uniswap pool swap)
        //   - WETH leaving BurnEngine to NON-fee-sources (= spent on swap)
        // Only check txs that had fee claims (already in feeTxMap)
        if (feeTxMap.size > 0) {
          // ₸USD transfers TO BurnEngine (from any source)
          const tusdToBurnEngine = await getLogsChunked<any>({
            address: TUSD as `0x${string}`,
            event: transferEvent,
            args: { to: BURN_ENGINE as `0x${string}` },
            fromBlock: scanFromBlock,
            toBlock: currentBlock,
          });
          for (const log of tusdToBurnEngine) {
            const txHash = log.transactionHash;
            if (!feeTxMap.has(txHash)) continue; // only in fee claim txs
            const fromAddr = ((log.args as { from: string }).from || "").toLowerCase();
            // Skip if from a fee source (that's a fee reward, not a buyback)
            if (feeSourcesLower.includes(fromAddr)) continue;
            // Skip if from dead address
            if (fromAddr === DEAD.toLowerCase()) continue;
            const val = Number(formatEther((log.args as { value: bigint }).value));
            const entry = feeTxMap.get(txHash)!;
            entry.buybackTusd += val;
          }

          // WETH transfers FROM BurnEngine (spent on swap)
          const wethFromBurnEngine = await getLogsChunked<any>({
            address: WETH_ADDR as `0x${string}`,
            event: transferEvent,
            args: { from: BURN_ENGINE as `0x${string}` },
            fromBlock: scanFromBlock,
            toBlock: currentBlock,
          });
          for (const log of wethFromBurnEngine) {
            const txHash = log.transactionHash;
            if (!feeTxMap.has(txHash)) continue;
            const toAddr = ((log.args as { to: string }).to || "").toLowerCase();
            // Skip if to a fee source (redistribution)
            if (feeSourcesLower.includes(toAddr)) continue;
            const val = Number(formatEther((log.args as { value: bigint }).value));
            const entry = feeTxMap.get(txHash)!;
            entry.buybackWeth += val;
          }
        }

        // Insert aggregated rows per tx
        for (const [txHash, agg] of feeTxMap) {
          // Dedup: if ANY FeeClaim row exists for this tx (from AMI or scanner), skip entirely
          const { data: existing } = await sb
            .from("operations")
            .select("id")
            .eq("tx_hash", txHash)
            .eq("op_type", "FeeClaim")
            .limit(1);
          if (existing && existing.length > 0) continue;

          const blockDiff = Number(currentBlock - agg.block);
          const ts = Math.floor(Date.now() / 1000) - blockDiff * 2;
          const basescanLink = `https://basescan.org/tx/${txHash}`;

          // TUSD row (sum of all sources)
          if (agg.tusd > 0) {
            const row = {
              type: "Reward",
              buy_amount: agg.tusd,
              buy_currency: "TUSD2",
              sell_amount: null,
              sell_currency: null,
              exchange: "Treasury Manager",
              group_name: "AMI 9000",
              comment: basescanLink,
              op_type: "FeeClaim",
              amount_raw: `${Math.round(agg.tusd).toLocaleString("en-US")} \u20B8USD`,
              weth_price_usd: wethPriceUsd,
              token_price_usd: tusdPriceUsd,
              tx_hash: txHash,
              block_number: Number(agg.block),
              date_utc: toIsoUtc(ts),
              date_madrid: toMadridCT(ts),
              source: "scanner",
            };
            const { error: insertErr } = await sb.from("operations").insert([row]);
            if (!insertErr) newOpsInserted++;
          }

          // WETH row (if any WETH was collected as fee reward)
          if (agg.weth > 0) {
            const row = {
              type: "Reward",
              buy_amount: agg.weth,
              buy_currency: "WETH",
              sell_amount: null,
              sell_currency: null,
              exchange: "Treasury Manager",
              group_name: "AMI 9000",
              comment: basescanLink,
              op_type: "FeeClaim",
              amount_raw: `${agg.weth.toFixed(6)} WETH`,
              weth_price_usd: wethPriceUsd,
              token_price_usd: wethPriceUsd,
              tx_hash: txHash,
              block_number: Number(agg.block),
              date_utc: toIsoUtc(ts),
              date_madrid: toMadridCT(ts),
              source: "scanner",
            };
            const { error: insertErr } = await sb.from("operations").insert([row]);
            if (!insertErr) newOpsInserted++;
          }

          // Compound buyback: BurnEngine used WETH to buy ₸USD in the same tx
          if (agg.buybackTusd > 0) {
            // Check if a Buyback row already exists for this tx (AMI may have written it)
            const { data: existingBB } = await sb
              .from("operations")
              .select("id")
              .eq("tx_hash", txHash)
              .eq("op_type", "Buyback")
              .limit(1);
            if (!existingBB || existingBB.length === 0) {
              const bbRow = {
                type: "Trade",
                buy_amount: agg.buybackTusd,
                buy_currency: "TUSD2",
                sell_amount: agg.buybackWeth > 0 ? agg.buybackWeth : null,
                sell_currency: agg.buybackWeth > 0 ? "WETH" : null,
                exchange: "Treasury Manager",
                group_name: "Buyback",
                comment: basescanLink,
                op_type: "Buyback",
                amount_raw: `${Math.round(agg.buybackTusd).toLocaleString("en-US")} \u20B8USD`,
                weth_price_usd: wethPriceUsd,
                token_price_usd: tusdPriceUsd,
                tx_hash: txHash,
                block_number: Number(agg.block),
                date_utc: toIsoUtc(ts),
                date_madrid: toMadridCT(ts),
                source: "scanner",
              };
              const { error: insertErr } = await sb.from("operations").insert([bbRow]);
              if (!insertErr) newOpsInserted++;
            }
          }
        }
        console.log(`[Scanner] FeeClaim: scanned ${scanFromBlock}→${currentBlock}, found ${feeTxMap.size} fee txs`);
      } catch (e) {
        console.error(`[Scanner] FeeClaim FAILED (${scanFromBlock}→${currentBlock}):`, e);
      }

      // Update scan state (always, even if one section failed — the other may have succeeded)
      try {
        await sb.from("scan_state").upsert({
          key: "last_block",
          block_number: Number(currentBlock),
          updated_at: new Date().toISOString(),
        });
      } catch (e) {
        console.error("[Scanner] Failed to update scan_state:", e);
      }
    }

    // 4. Build chart snapshots from PERSISTED daily balances + delta scan.
    // The full-history Transfer scan (from ~2025-07-04) is far too heavy for a
    // serverless function — it silently timed out and the chart collapsed to a
    // single "Today" point. The heavy scan now lives in
    // scripts/backfill-chart.mjs (run once locally), which persists
    // { lastBlock, running, dailyMap } into treasury_cache (key='chart_history').
    // Here we only scan the small block delta since lastBlock and merge it in.
    const tokenInfo: Record<string, { cat: "tusd" | "weth" | "usdc" | "strategic"; dec: number }> = {};
    tokenInfo[TUSD.toLowerCase()] = { cat: "tusd", dec: 18 };
    tokenInfo[WETH_ADDR.toLowerCase()] = { cat: "weth", dec: 18 };
    tokenInfo[USDC_ADDR.toLowerCase()] = { cat: "usdc", dec: 6 };
    for (const t of STRATEGIC_TOKENS) {
      tokenInfo[t.address.toLowerCase()] = { cat: "strategic", dec: 18 };
    }
    const tokenAddrs = Object.keys(tokenInfo) as `0x${string}`[];
    const treasuries = [TREASURY_V1, TREASURY_V2_OLDEST, TREASURY_V2_OLD, ACTIVE_TREASURY] as `0x${string}`[];

    type ChartState = {
      lastBlock: number;
      running: Record<string, number>;
      dailyMap: Record<string, Record<string, number>>;
      updatedAt?: string;
    };
    const CHART_SCAN_INTERVAL_MS = 60 * 60 * 1000; // delta scan at most once per hour
    let chartState: ChartState | null = null;
    try {
      const { data: chartRow } = await sb
        .from("treasury_cache")
        .select("data")
        .eq("key", "chart_history")
        .single();
      if (chartRow?.data?.dailyMap && chartRow?.data?.lastBlock) chartState = chartRow.data as ChartState;
    } catch (e) {
      console.error("[Chart] failed to load chart_history state:", e);
    }

    const running: Record<string, number> = { ...(chartState?.running || {}) };
    const dailyMap: Record<string, Record<string, number>> = { ...(chartState?.dailyMap || {}) };

    if (!chartState) {
      console.error(
        "[Chart] chart_history state missing — run `node scripts/backfill-chart.mjs` once. Chart will only show Today until then.",
      );
    } else if (!chartState.updatedAt || Date.now() - new Date(chartState.updatedAt).getTime() >= CHART_SCAN_INTERVAL_MS) {
      // Hourly: refresh today's entry by reading the REAL balances of every
      // token across the 4 treasuries in ONE multicall (a single RPC request).
      // Exact by construction — no log scanning, nothing to miss or time out.
      try {
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
        const balContracts: any = [];
        for (const tAddr of treasuries) {
          for (const tok of tokenAddrs) {
            balContracts.push({ address: tok, abi: [erc20BalanceOf], functionName: "balanceOf", args: [tAddr] });
          }
        }
        const balResults = await client.multicall({ contracts: balContracts });
        const todayBals: Record<string, number> = {};
        balResults.forEach((r, i) => {
          if (r.status !== "success") return;
          const tokAddr = tokenAddrs[i % tokenAddrs.length].toLowerCase();
          const info = tokenInfo[tokAddr];
          const v = Number(formatUnits(r.result as bigint, info.dec));
          if (v > 0) todayBals[tokAddr] = (todayBals[tokAddr] || 0) + v;
        });

        const todayDate = new Date(now * 1000).toISOString().slice(0, 10);
        for (const k of Object.keys(running)) delete running[k];
        Object.assign(running, todayBals);
        dailyMap[todayDate] = { ...todayBals };

        const { error: chartErr } = await sb.from("treasury_cache").upsert(
          {
            key: "chart_history",
            data: { lastBlock: Number(currentBlock), running, dailyMap, updatedAt: new Date().toISOString() },
            updated_at: new Date().toISOString(),
          },
          { onConflict: "key" },
        );
        if (chartErr) console.error("[Chart] chart_history upsert failed:", chartErr);
      } catch (e) {
        console.error("[Chart] today snapshot failed:", e);
      }
    }

    const tokenToTicker: Record<string, string> = {};
    for (const t of STRATEGIC_TOKENS) tokenToTicker[t.address.toLowerCase()] = t.ticker;

    const dates = Object.keys(dailyMap).sort();
    const chartSnapshots = dates.map(d => {
      const bals = dailyMap[d];
      let tusd = 0, weth = 0, usdc = 0, strategic = 0;
      const perToken: Record<string, number> = {};
      for (const [addr, bal] of Object.entries(bals)) {
        const info = tokenInfo[addr];
        if (!info) continue;
        const b = Math.max(0, bal);
        if (info.cat === "tusd") tusd += b * tusdPriceUsd;
        else if (info.cat === "weth") weth += b * wethPriceUsd;
        else if (info.cat === "usdc") usdc += b;
        else if (info.cat === "strategic") {
          const tick = tokenToTicker[addr] || addr.slice(0, 6);
          const price = stratPrices[tick] || 0;
          const usd = b * price;
          strategic += usd;
          perToken[`strat_${tick}`] = (perToken[`strat_${tick}`] || 0) + usd;
        }
      }
      return { date: d, dateRaw: d, tusd, weth, usdc, strategic, ...perToken };
    });

    // Today snapshot
    const todayPerToken: Record<string, number> = {};
    for (const r of strategicRows) {
      todayPerToken[`strat_${r.ticker}`] = r.valueUsd;
    }
    const todaySnapshot = {
      date: "Today",
      tusd: tusdBalNum * tusdPriceUsd,
      weth: wethBalNum * wethPriceUsd,
      usdc: usdcBalNum,
      strategic: strategicTotalUsd,
      ...todayPerToken,
    };

    const fullChart = [...chartSnapshots, todaySnapshot];

    // 5. Update cache
    const cacheData = {
      wethPriceUsd,
      tusdPriceUsd,
      tusdBalNum,
      wethBalNum,
      usdcBalNum,
      tusdSupplyNum,
      tusdBurnedNum,
      tusdStakedNum,
      tusdLiquidStakedNum,
      pendingTusd,
      pendingWeth,
      pendingLegacyTusd,
      pendingLpTusd,
      lpUncollectedTusd,
      lpUncollectedWeth,
      engineBurned,
      engineCycles,
      engineLastCycleTs,
      ownerAddr,
      operatorAddr,
      strategicRows,
      stratPrices,
      stratBalances,
      strategicTotalUsd,
      totalManagedUsd,
      chartData: fullChart,
      flywheelData,
      flywheelTotalTusdQuoted,
      flywheelTotalPriceImpactPct,
      tusdPoolBalNum,
      wethPoolBalNum,
      currentBlock: Number(currentBlock),
    };

    // 6. Aggregate totals from operations for tooltips.
    //
    // These two queries read the WHOLE operations table to add three numbers
    // up in JavaScript, so they are computed HERE, once per rebuild, and
    // stored in the cache row -- not on every request. They can only change
    // when this rebuild inserts an operation, which is the only thing that
    // ever writes to that table.
    const totals = await readOperationTotals(sb);

    const { error: cacheErr } = await sb.from("treasury_cache").upsert(
      {
        key: "current",
        data: { ...cacheData, ...totals },
        updated_at: new Date().toISOString(),
      },
      { onConflict: "key" },
    );
    if (cacheErr) console.error("Cache upsert failed:", cacheErr);

    // 7. The operations list itself (bounded, and the only per-request read)
    const { data: ops } = await sb
      .from("operations")
      .select("*")
      .order("date_utc", { ascending: false })
      .limit(200);

    const { treasuryBurnedTotal, buybackWethTusd, buybackUsdcTusd, buybackPaidUsd, buybackWethPaidUsd, strategicPaidUsd } = totals;
    const totalBuybackTusd = buybackWethTusd + buybackUsdcTusd;

    return NextResponse.json({
      ...cacheData,
      operations: ops || [],
      treasuryBurnedTotal,
      buybackWethTusd,
      buybackUsdcTusd,
      buybackPaidUsd,
      buybackWethPaidUsd,
      strategicPaidUsd,
      totalBuybackTusd,
      cached: false,
      newOpsInserted: 0, // Operations written exclusively by AMI 9000
    }, { headers: EDGE_CACHE });
  } catch (error) {
    console.error("Treasury data API error:", error);
    return NextResponse.json(
      { error: "Failed to fetch treasury data", details: String(error) },
      { status: 500 },
    );
  }
}
