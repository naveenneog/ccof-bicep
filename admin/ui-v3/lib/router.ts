import { useEffect, useState } from "react";

// Hash routing keeps the Functions route model: /api/console-v3 serves one document; #/path selects the page.
export interface Route { path: string; parts: string[]; query: URLSearchParams }
const decode = (part: string) => { try { return decodeURIComponent(part); } catch { return part; } };
// A malformed escape in a pasted or hand-edited link must not crash the console.
export const parseRoute = (hash: string): Route => {
  const raw = hash.replace(/^#/, "") || "/overview";
  const [path, search = ""] = raw.split("?");
  return { path, parts: path.split("/").filter(Boolean).map(decode), query: new URLSearchParams(search) };
};
const read = (): Route => parseRoute(location.hash);

export function useRoute(): Route {
  const [route, setRoute] = useState(read);
  useEffect(() => {
    const on = () => setRoute(read());
    addEventListener("hashchange", on);
    return () => removeEventListener("hashchange", on);
  }, []);
  return route;
}

export const navigate = (path: string) => { location.hash = path; };
export const href = (path: string) => `#${path}`;
