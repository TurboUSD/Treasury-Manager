"use client";

import dynamic from "next/dynamic";
import Link from "next/link";
import { TusdHeader } from "~~/components/tusd-chrome";
import { useWallet } from "~~/components/wallet/WalletProvider";

// the wallet's menu belongs to the wallet stack: fetched with it, only once a wallet is connected
const RainbowKitCustomConnectButton = dynamic(
  () => import("~~/components/scaffold-eth/RainbowKitCustomConnectButton").then(m => m.RainbowKitCustomConnectButton),
  { ssr: false },
);

/**
 * turbousd.com's own header (menu, language picker, live ticker, AMI's eye, Get ₸USD), with the
 * connected wallet's menu next to Get ₸USD once a wallet is connected. No section bar: the dashboard is one page.
 */
export const Header = () => {
  // No Connect button in the header: wallets connect where an action needs one (burn, checkout,
  // my orders). Once a wallet is connected, its address menu shows here so it can be switched or
  // disconnected.
  const { ready, isConnected } = useWallet();

  return (
    <TusdHeader
      site={{ label: "₸USD Treasury", href: "/" }}
      Link={Link}
      ticker
      connect={ready && isConnected ? <RainbowKitCustomConnectButton /> : undefined}
    />
  );
};
