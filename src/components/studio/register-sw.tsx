"use client";

import { useEffect } from "react";

export function RegisterSw() {
  useEffect(() => {
    // Production only: in dev, cache-first static chunks can go stale across edits.
    if (process.env.NODE_ENV !== "production") return;
    if ("serviceWorker" in navigator) {
      navigator.serviceWorker.register("/sw.js").catch(() => {
        // SW registration is best-effort; app works fine without it.
      });
    }
  }, []);

  return null;
}
