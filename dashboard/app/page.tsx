import TreasuryDashboard from "./TreasuryDashboard";
import { GET as treasuryData } from "./api/treasury-data/route";

/**
 * The dashboard with its figures already in the HTML: they show with the first paint instead of after the
 * browser has loaded the page's scripts and asked /api/treasury-data. The page is rebuilt at most every ten
 * minutes, like the API's answer at the edge (and the figures behind it every twenty, see CACHE_TTL_MS there).
 * If they cannot be read while the page is built, it ships without them and the browser fetches them as before.
 */
export const revalidate = 600;
// a rebuild may have to refresh the figures from the chain (the API route allows the same)
export const maxDuration = 60;

async function initialData(): Promise<Record<string, unknown> | null> {
  try {
    const res = await treasuryData();
    if (!res.ok) return null;
    const data = (await res.json()) as Record<string, unknown>;
    return data && typeof data === "object" && !("error" in data) ? data : null;
  } catch {
    return null;
  }
}

export default async function Page() {
  return <TreasuryDashboard initialData={await initialData()} />;
}
