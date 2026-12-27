import { ScaffoldEthAppWithProviders } from "~~/components/ScaffoldEthAppWithProviders";
import { ThemeProvider } from "~~/components/ThemeProvider";
import { TC_BOOT, TC_BOOT_CSS } from "~~/components/tusd-chrome/boot";
import { tcFonts } from "~~/components/tusd-chrome/fonts";
import "~~/styles/globals.css";
import "~~/components/tusd-chrome/kit.css";
import "~~/components/tusd-chrome/chrome.css";
import { getMetadata } from "~~/utils/scaffold-eth/getMetadata";

export const metadata = getMetadata({
  title: "₸USD - Treasury Manager",
  description: "Operated by AMI (Artificial Monetary Intelligence). Treasury management on Base.",
});

const ScaffoldEthApp = ({ children }: { children: React.ReactNode }) => {
  return (
    <html suppressHydrationWarning lang="en" className={tcFonts}>
      <head>
        <style dangerouslySetInnerHTML={{ __html: TC_BOOT_CSS }} />
        <script dangerouslySetInnerHTML={{ __html: TC_BOOT }} />
      </head>
      <body>
        <ThemeProvider defaultTheme="dark" enableSystem>
          <ScaffoldEthAppWithProviders>{children}</ScaffoldEthAppWithProviders>
        </ThemeProvider>
      </body>
    </html>
  );
};

export default ScaffoldEthApp;
