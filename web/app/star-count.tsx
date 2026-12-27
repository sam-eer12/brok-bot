"use client";

import { useEffect, useState } from "react";
import { Star } from "lucide-react";

export function StarCount({ initial }: { initial: number | null }) {
  const [count, setCount] = useState(initial);

  // Keep an open page current using the same cached GitHub data as the server-rendered header.
  useEffect(() => {
    const controller = new AbortController();
    let pending = false;
    async function refresh() {
      if (document.hidden || pending) return;
      pending = true;
      try {
        const response = await fetch("/api/stars", { signal: controller.signal });
        if (response.ok) {
          const { count } = await response.json();
          if (Number.isInteger(count) && count >= 0 && !controller.signal.aborted) setCount(count);
        }
      } catch {
        // Retain the last successful count while GitHub is unavailable.
      } finally {
        pending = false;
      }
    }
    void refresh();
    const timer = window.setInterval(refresh, 60_000);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      controller.abort();
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, []);

  return (
    <span className="stars">
      <Star size={16} aria-hidden />
      {count === null ? "Star" : <>{count.toLocaleString("en-US")}<span className="sr-only"> stars</span></>}
    </span>
  );
}
