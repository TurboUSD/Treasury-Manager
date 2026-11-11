"use client";

import { type MutableRefObject, type ReactNode, useEffect } from "react";
import { RainbowKitProvider, darkTheme, useConnectModal } from "@rainbow-me/rainbowkit";
import "@rainbow-me/rainbowkit/styles.css";
import "@scaffold-ui/components/styles.css";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { WagmiProvider, useAccount } from "wagmi";
import { BlockieAvatar } from "~~/components/scaffold-eth";
import { wagmiConfig } from "~~/services/web3/wagmiConfig";

/**
 * The wallet stack itself (see WalletProvider): wagmi, React Query and RainbowKit, with their styles. It is a
 * separate chunk, fetched only when a wallet is wanted.
 */
export type StackProps = {
  children: ReactNode;
  onAccount: (a: { address?: `0x${string}`; isConnected: boolean }) => void;
  openModal: MutableRefObject<(() => void) | null>;
  openNow: boolean;
  onOpened: () => void;
};

const queryClient = new QueryClient({
  defaultOptions: { queries: { refetchOnWindowFocus: false } },
});

/** hands the account and the connect dialog to WalletProvider */
function Bridge({ onAccount, openModal, openNow, onOpened }: Omit<StackProps, "children">) {
  const { address, isConnected } = useAccount();
  const { openConnectModal } = useConnectModal();
  useEffect(() => {
    onAccount({ address: address as `0x${string}` | undefined, isConnected });
  }, [address, isConnected, onAccount]);
  useEffect(() => {
    openModal.current = openConnectModal ?? null;
    if (openNow && openConnectModal) {
      openConnectModal();
      onOpened();
    }
  }, [openConnectModal, openNow, onOpened, openModal]);
  return null;
}

export default function WalletStack({ children, ...bridge }: StackProps) {
  return (
    <WagmiProvider config={wagmiConfig}>
      <QueryClientProvider client={queryClient}>
        <RainbowKitProvider avatar={BlockieAvatar} theme={darkTheme()}>
          <Bridge {...bridge} />
          {children}
        </RainbowKitProvider>
      </QueryClientProvider>
    </WagmiProvider>
  );
}
