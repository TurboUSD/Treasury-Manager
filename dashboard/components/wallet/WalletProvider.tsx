"use client";

import {
  type ComponentType,
  type ReactNode,
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import type { StackProps } from "./WalletStack";

/**
 * The wallet, loaded only when it is needed.
 *
 * Most visitors only read the dashboard, and the wallet stack (wagmi's connectors, RainbowKit, WalletConnect,
 * Coinbase and MetaMask SDKs) was most of the JavaScript every one of them downloaded. Now it is fetched when
 * someone presses Connect Wallet, or straight away for a visitor whose wallet was connected on a past visit
 * (wagmi's own record in localStorage), so the owner still finds it reconnected.
 *
 * Until then useWallet() says not ready and not connected. Components that use wagmi's hooks render only once
 * ready (they sit inside WagmiProvider from then on). Loading the stack wraps the page in its providers, so the
 * page mounts again once, right then.
 */
export type Wallet = {
  /** the wallet stack has loaded: wagmi's hooks can be used */
  ready: boolean;
  address?: `0x${string}`;
  isConnected: boolean;
  /** loads the stack if needed and opens the connect dialog */
  connect: () => void;
};

const WalletContext = createContext<Wallet>({
  ready: false,
  isConnected: false,
  connect: () => {},
});

export const useWallet = () => useContext(WalletContext);

/** wagmi keeps its state in localStorage under "wagmi.store"; a current connection means one to restore */
function hadConnection(): boolean {
  try {
    const raw = window.localStorage.getItem("wagmi.store");
    if (!raw) return false;
    const s = JSON.parse(raw) as { state?: { current?: string | null } };
    return !!s?.state?.current;
  } catch {
    return false;
  }
}

export function WalletProvider({ children }: { children: ReactNode }) {
  const [want, setWant] = useState(false);
  const [Stack, setStack] = useState<ComponentType<StackProps> | null>(null);
  const [account, setAccount] = useState<{
    address?: `0x${string}`;
    isConnected: boolean;
  }>({ isConnected: false });
  const [openOnReady, setOpenOnReady] = useState(false);
  const openModal = useRef<(() => void) | null>(null);

  useEffect(() => {
    if (hadConnection()) setWant(true);
  }, []);

  useEffect(() => {
    if (!want || Stack) return;
    let off = false;
    import("./WalletStack").then(m => {
      if (!off) setStack(() => m.default);
    });
    return () => {
      off = true;
    };
  }, [want, Stack]);

  const connect = useCallback(() => {
    if (openModal.current) openModal.current();
    else {
      setOpenOnReady(true);
      setWant(true);
    }
  }, []);

  const value = useMemo<Wallet>(() => ({ ready: !!Stack, ...account, connect }), [Stack, account, connect]);
  const inner = <WalletContext.Provider value={value}>{children}</WalletContext.Provider>;
  if (!Stack) return inner;
  return (
    <Stack onAccount={setAccount} openModal={openModal} openNow={openOnReady} onOpened={() => setOpenOnReady(false)}>
      {inner}
    </Stack>
  );
}
