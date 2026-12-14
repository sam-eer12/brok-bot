"use client";

import { useEffect, useState } from "react";
import { Star } from "lucide-react";
import { api } from "./links";

export function StarCount({ initial }: { initial: number | null }) {
  const [count, setCount] = useState(initial);

  // An offline build or shared server rate limit can leave the first render without a count.
  useEffect(() => {
    if (initial !== null) return;
    const controller = new AbortController();
    fetch(api, { signal: controller.signal })
      .then(response => response.ok ? response.json() : null)
      .then(data => {
        if (Number.isInteger(data?.stargazers_count)) setCount(data.stargazers_count);
      })
      .catch(() => {});
    return () => controller.abort();
  }, [initial]);

  return (
    <span className="stars">
      <Star size={16} aria-hidden />
      {count === null ? "Star" : <>{count.toLocaleString("en-US")}<span className="sr-only"> stars</span></>}
    </span>
  );
}
