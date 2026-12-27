// Generated from turbousd.com's repo (scripts/chrome): do not edit here.
import type { ComponentType, ReactNode } from "react";

export type TcTab = { label: string; href: string; active?: boolean; external?: boolean };
export declare function TusdHeader(p: {
  site: { label: string; href: string };
  tabs?: TcTab[];
  connect?: ReactNode;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  Link?: ComponentType<any>;
  ticker?: boolean;
}): ReactNode;
export declare function TusdFooter(): ReactNode;
/** only in the treasury's copy */
export declare function OpsChart(): ReactNode;
export declare function useLang(): string;
export declare function TcExtArrow(): ReactNode;
export declare function Swipe(p: { children: ReactNode; className?: string; peek?: "85%" | "90%" | "70%" }): ReactNode;
