// Generated from turbousd.com's repo (scripts/chrome): do not edit here.
import { Inter, Poppins } from "next/font/google";

const poppins = Poppins({ subsets: ["latin"], weight: ["400", "500", "600", "700"], display: "swap", variable: "--font-poppins" });
const inter = Inter({ subsets: ["latin"], weight: ["400", "500", "600", "700", "800"], display: "swap", variable: "--font-inter" });

/** turbousd.com's fonts: the class names for <html> */
export const tcFonts = `${poppins.variable} ${inter.variable}`;
