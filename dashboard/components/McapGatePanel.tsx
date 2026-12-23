"use client";

import { useCallback, useEffect, useState } from "react";
import { createPublicClient, decodeAbiParameters, http } from "viem";
import { base } from "viem/chains";
import { useWaitForTransactionReceipt, useWriteContract } from "wagmi";
import { useWallet } from "~~/components/wallet/WalletProvider";

/**
 * The permissionless sale's $100M gate (TreasuryManager v3.1, McapGateLib), one card per strategic token:
 * the market cap now, the readings so far (when, what was read, whether it counted), how many are still needed,
 * when the next one counts, and whether a sale may run. Anyone can record a reading ("Record a reading" calls
 * pokeMarketCap). Reads go straight to Base, so they work before any wallet is connected.
 *
 * Shown only once TREASURY_V31 is set (the v3.1 contract is not deployed yet). Until then ?gate=preview shows
 * the layout with sample figures, clearly labelled.
 */
export const TREASURY_V31 = "0x0000000000000000000000000000000000000000" as `0x${string}`;

const GOLD = "#43e397";
const CARD_BG = "#141414";
const CARD_BORDER = "#0f5a2a";
const TEXT_MUTED = "#a8a8a8";
const TEXT_DIM = "#888888";
const RED = "#ff6b6b";

const treasuryAbi = [
  { name: "getKnownTokens", type: "function", stateMutability: "view", inputs: [], outputs: [{ type: "address[]" }] },
  {
    name: "marketCapGate",
    type: "function",
    stateMutability: "view",
    inputs: [{ name: "token", type: "address" }],
    outputs: [{ type: "bytes" }],
  },
  {
    name: "pokeMarketCap",
    type: "function",
    stateMutability: "nonpayable",
    inputs: [{ name: "token", type: "address" }],
    outputs: [
      { name: "streak", type: "uint256" },
      { name: "counted", type: "bool" },
    ],
  },
] as const;
const symbolAbi = [{ name: "symbol", type: "function", stateMutability: "view", inputs: [], outputs: [{ type: "string" }] }] as const;

const STATUS = [
  {
    type: "tuple",
    components: [
      { name: "marketCapUsd", type: "uint256" },
      { name: "streak", type: "uint256" },
      { name: "needed", type: "uint256" },
      { name: "lastCountedAt", type: "uint256" },
      { name: "nextCountAt", type: "uint256" },
      { name: "openUntil", type: "uint256" },
      { name: "open", type: "bool" },
      {
        name: "readings",
        type: "tuple[]",
        components: [
          { name: "at", type: "uint48" },
          { name: "marketCapUsd", type: "uint200" },
          { name: "counted", type: "bool" },
        ],
      },
    ],
  },
] as const;

const THRESHOLD = 100_000_000;

type Reading = { at: number; mcap: number; counted: boolean };
type Gate = {
  token: `0x${string}`;
  symbol: string;
  mcap: number;
  streak: number;
  needed: number;
  nextCountAt: number;
  openUntil: number;
  open: boolean;
  readings: Reading[];
};

const client = createPublicClient({ chain: base, transport: http("https://mainnet.base.org") });

const usd = (n: number) =>
  n >= 1e9 ? `$${(n / 1e9).toFixed(2)}B` : n >= 1e6 ? `$${(n / 1e6).toFixed(1)}M` : n >= 1e3 ? `$${(n / 1e3).toFixed(0)}K` : `$${n.toFixed(0)}`;
const when = (t: number) =>
  new Date(t * 1000).toLocaleString("en-GB", { day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit", timeZone: "UTC" }) + " UTC";
const inTime = (t: number, now: number) => {
  const s = t - now;
  if (s <= 0) return "now";
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return h > 0 ? `in ${h}h ${m}m` : `in ${m}m`;
};

/** sample figures for ?gate=preview, never shown as live */
function sample(): Gate[] {
  const now = Math.floor(Date.now() / 1000);
  return [
    {
      token: "0x0000000000000000000000000000000000000001",
      symbol: "SAMPLE A",
      mcap: 131_400_000,
      streak: 2,
      needed: 4,
      nextCountAt: now + 5 * 3600,
      openUntil: 0,
      open: false,
      readings: [
        { at: now - 7 * 3600, mcap: 128_900_000, counted: true },
        { at: now - 10 * 3600, mcap: 126_000_000, counted: false },
        { at: now - 19 * 3600, mcap: 119_300_000, counted: true },
        { at: now - 30 * 3600, mcap: 96_200_000, counted: false },
      ],
    },
    {
      token: "0x0000000000000000000000000000000000000002",
      symbol: "SAMPLE B",
      mcap: 1_160_000,
      streak: 0,
      needed: 4,
      nextCountAt: 0,
      openUntil: 0,
      open: false,
      readings: [{ at: now - 3 * 3600, mcap: 1_160_000, counted: false }],
    },
  ];
}

async function readGates(): Promise<Gate[]> {
  const tokens = (await client.readContract({ address: TREASURY_V31, abi: treasuryAbi, functionName: "getKnownTokens" })) as `0x${string}`[];
  const out: Gate[] = [];
  for (const token of tokens) {
    try {
      const raw = await client.readContract({ address: TREASURY_V31, abi: treasuryAbi, functionName: "marketCapGate", args: [token] });
      const [s] = decodeAbiParameters(STATUS, raw as `0x${string}`);
      let symbol = token.slice(0, 6);
      try {
        symbol = (await client.readContract({ address: token, abi: symbolAbi, functionName: "symbol" })) as string;
      } catch {}
      out.push({
        token,
        symbol,
        mcap: Number(s.marketCapUsd / 10n ** 12n) / 1e6,
        streak: Number(s.streak),
        needed: Number(s.needed),
        nextCountAt: Number(s.nextCountAt),
        openUntil: Number(s.openUntil),
        open: s.open,
        readings: s.readings.map(r => ({ at: Number(r.at), mcap: Number(r.marketCapUsd / 10n ** 12n) / 1e6, counted: r.counted })),
      });
    } catch {}
  }
  return out;
}

function PokeButton({ token, onDone }: { token: `0x${string}`; onDone: () => void }) {
  const { writeContract, data: hash, isPending, error } = useWriteContract();
  const { isLoading, isSuccess } = useWaitForTransactionReceipt({ hash });
  useEffect(() => {
    if (isSuccess) onDone();
  }, [isSuccess, onDone]);
  return (
    <>
      <button
        onClick={() => writeContract({ address: TREASURY_V31, abi: treasuryAbi, functionName: "pokeMarketCap", args: [token], chainId: base.id })}
        disabled={isPending || isLoading}
        className="btn btn-sm w-full"
        style={{ background: isPending || isLoading ? "#1a1a1a" : GOLD, border: `1px solid ${GOLD}`, color: "#000" }}
      >
        {isPending || isLoading ? "Confirming…" : "Record a reading"}
      </button>
      {hash && isSuccess && (
        <a href={`https://basescan.org/tx/${hash}`} target="_blank" rel="noopener noreferrer" className="text-xs hover:underline block text-center" style={{ color: GOLD }}>
          View tx ↗
        </a>
      )}
      {error && <p className="text-xs text-red-400">{error.message?.slice(0, 100)}</p>}
    </>
  );
}

function GateCard({ g, now, preview, onDone }: { g: Gate; now: number; preview: boolean; onDone: () => void }) {
  const { ready, address, connect } = useWallet();
  const above = g.mcap >= THRESHOLD;
  const state = g.open
    ? { label: "Sale open", color: GOLD }
    : g.streak >= g.needed
      ? { label: "Readings complete", color: GOLD }
      : above
        ? { label: "Counting", color: "#f5c542" }
        : { label: "Below $100M", color: TEXT_MUTED };
  return (
    <div className="rounded-lg p-4 space-y-3" style={{ background: "linear-gradient(135deg, #0d1a12 0%, #0a0f0c 100%)", border: `1px solid ${CARD_BORDER}` }}>
      <div className="flex items-baseline justify-between gap-3">
        <p className="font-semibold text-white">{g.symbol}</p>
        <span className="text-xs font-semibold uppercase tracking-widest" style={{ color: state.color }}>
          {state.label}
        </span>
      </div>
      <div className="flex items-baseline justify-between gap-3">
        <span className="text-xs" style={{ color: TEXT_DIM }}>Market cap now</span>
        <span className="font-mono text-sm" style={{ color: above ? GOLD : "#ffffff" }}>
          {usd(g.mcap)} <span style={{ color: TEXT_DIM }}>/ $100M</span>
        </span>
      </div>
      {/* the streak: one dot per reading needed */}
      <div>
        <div className="flex items-center justify-between text-xs mb-1.5" style={{ color: TEXT_DIM }}>
          <span>Readings in a row above $100M</span>
          <span className="font-mono text-white">
            {Math.min(g.streak, g.needed)} of {g.needed}
          </span>
        </div>
        <div className="flex gap-1.5">
          {Array.from({ length: g.needed }).map((_, i) => (
            <span key={i} className="h-2 flex-1 rounded-full" style={{ background: i < g.streak ? GOLD : "#2a2a2a" }} />
          ))}
        </div>
        <p className="text-xs mt-1.5" style={{ color: TEXT_DIM }}>
          {g.open
            ? `A permissionless sale may run until ${when(g.openUntil)}.`
            : g.streak >= g.needed
              ? "Complete. The sale may run from the next block."
              : g.streak > 0
                ? `The next reading counts ${inTime(g.nextCountAt, now)}.`
                : "The next reading above $100M starts the count."}
        </p>
      </div>
      {g.readings.length > 0 && (
        <div className="space-y-1">
          <p className="text-xs font-semibold uppercase tracking-widest" style={{ color: TEXT_MUTED }}>Last readings</p>
          {g.readings.map((r, i) => (
            <div key={i} className="flex items-center justify-between gap-3 text-xs font-mono">
              <span style={{ color: TEXT_DIM }}>{when(r.at)}</span>
              <span style={{ color: r.mcap >= THRESHOLD ? "#ffffff" : RED }}>{usd(r.mcap)}</span>
              <span className="w-24 text-right" style={{ color: r.counted ? GOLD : r.mcap >= THRESHOLD ? TEXT_DIM : RED }}>
                {r.counted ? "✓ counted" : r.mcap >= THRESHOLD ? "too soon" : "reset"}
              </span>
            </div>
          ))}
        </div>
      )}
      {preview ? null : ready && address ? (
        <PokeButton token={g.token} onDone={onDone} />
      ) : (
        <button onClick={connect} className="btn btn-sm w-full" style={{ background: "transparent", border: `1px solid ${GOLD}`, color: GOLD }}>
          Connect Wallet
        </button>
      )}
    </div>
  );
}

export default function McapGatePanel() {
  const [gates, setGates] = useState<Gate[] | null>(null);
  const [preview, setPreview] = useState(false);
  const [now, setNow] = useState(() => Math.floor(Date.now() / 1000));
  const live = TREASURY_V31 !== "0x0000000000000000000000000000000000000000";

  const load = useCallback(() => {
    if (live) readGates().then(setGates).catch(() => setGates([]));
  }, [live]);

  useEffect(() => {
    if (!live) {
      if (new URLSearchParams(window.location.search).get("gate") === "preview") {
        setPreview(true);
        setGates(sample());
      }
      return;
    }
    load();
    const t = window.setInterval(() => {
      setNow(Math.floor(Date.now() / 1000));
      load();
    }, 60_000);
    return () => window.clearInterval(t);
  }, [live, load]);

  if (!gates || (!live && !preview)) return null;
  return (
    <div className="max-w-4xl w-full px-4 mb-8">
      <h2 className="text-xl font-bold mb-3 text-white">Permissionless Sale: the $100M Gate</h2>
      <div className="rounded-xl p-6 space-y-5" style={{ background: CARD_BG, border: `1px solid ${CARD_BORDER}` }}>
        {preview && (
          <p className="text-xs font-semibold uppercase tracking-widest" style={{ color: "#f5c542" }}>
            Preview: sample figures, not live
          </p>
        )}
        <div className="text-sm space-y-2" style={{ color: "rgba(255,255,255,0.8)" }}>
          <p>
            If AMI ever stops, anyone can sell a small part of a strategic token for ₸USD. Only once its market cap has stayed above
            $100M for about two days.
          </p>
          <p style={{ paddingLeft: "1.2em", textIndent: "-1.2em", margin: 0 }}>↳ Anyone records a reading. One counts every 12 hours or more.</p>
          <p style={{ paddingLeft: "1.2em", textIndent: "-1.2em", margin: 0 }}>↳ {`4 in a row above $100M open the gate for 24 hours.`}</p>
          <p style={{ paddingLeft: "1.2em", textIndent: "-1.2em", margin: 0 }}>↳ One reading under $100M, by anyone, starts the count again.</p>
          <p style={{ paddingLeft: "1.2em", textIndent: "-1.2em", margin: 0 }}>
            ↳ Sales stay small: 0.5 ETH each, 2 ETH a day, and only after 180 days without AMI.
          </p>
        </div>
        <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
          {gates.map(g => (
            <GateCard key={g.token} g={g} now={now} preview={preview} onDone={load} />
          ))}
        </div>
      </div>
    </div>
  );
}
