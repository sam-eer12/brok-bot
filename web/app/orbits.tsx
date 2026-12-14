"use client";

import { useEffect, useRef } from "react";

const phrases = [
  "BROK BOT   /   ",
  "YOUR AI TEAM   +   ON YOUR MAC   /   ",
  "LOCAL MODELS   *   OPEN SOURCE   /   ",
];

// Draw only the visible arcs. Rotating entire SVG text paths creates layers
// many times larger than the footer on high-density Chromium displays.
function paint(canvas: HTMLCanvasElement, seconds: number) {
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const scale = Math.max(canvas.width / 1440, canvas.height / 420);
  if (!scale) return;
  const halfWidth = canvas.width / (2 * scale);
  ctx.resetTransform();
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  ctx.translate(canvas.width / 2, -240 * scale);
  ctx.scale(scale, scale);
  ctx.textAlign = "center";
  ctx.fillStyle = ctx.strokeStyle = "#f9f8f4";
  ctx.setLineDash([1, 17]);
  ctx.lineWidth = 2;
  for (let i = 0; i < 11; i++) {
    const r = 295 + 57 * i;
    const size = 18 + i * 1.3;
    const phrase = phrases[i % phrases.length];
    const step = size * .62 / r;
    const shift = (seconds * (i % 2 ? 9 : -11) / r) % (step * phrase.length);
    const extent = Math.ceil(Math.acos(225 / r) / step) + phrase.length;
    ctx.globalAlpha = .48;
    ctx.beginPath();
    ctx.arc(0, 0, r + 21, 0, Math.PI);
    ctx.stroke();
    ctx.globalAlpha = i % 3 ? 1 : .68;
    ctx.font = `${size}px monospace`;
    for (let k = -extent; k <= extent; k++) {
      const angle = step * k + shift;
      const x = Math.sin(angle) * r;
      const y = Math.cos(angle) * r;
      if (Math.abs(x) > halfWidth + size || y < 225 || y > 566) continue;
      const char = phrase[(k % phrase.length + phrase.length) % phrase.length];
      if (char === " ") continue;
      ctx.save();
      ctx.translate(x, y);
      ctx.rotate(-angle);
      ctx.fillText(char, 0, 0);
      ctx.restore();
    }
  }
}

export function Orbits() {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const canvas = ref.current!;
    const reduce = matchMedia("(prefers-reduced-motion: reduce)");
    let visible = false;
    let frame = 0;
    let last = 0;
    function tick(now: number) {
      if (now - last >= 1000 / 30) {
        paint(canvas, now / 1000);
        last = now;
      }
      frame = requestAnimationFrame(tick);
    }
    function refresh() {
      cancelAnimationFrame(frame);
      if (!visible || document.hidden) return;
      const ratio = Math.min(devicePixelRatio, 2, 3840 / canvas.clientWidth);
      canvas.width = Math.round(canvas.clientWidth * ratio);
      canvas.height = Math.round(canvas.clientHeight * ratio);
      paint(canvas, reduce.matches ? 0 : performance.now() / 1000);
      if (!reduce.matches) frame = requestAnimationFrame(tick);
    }
    const size = new ResizeObserver(refresh);
    const observer = new IntersectionObserver(([entry]) => {
      visible = entry.isIntersecting;
      refresh();
    });
    observer.observe(canvas);
    size.observe(canvas);
    reduce.addEventListener("change", refresh);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      cancelAnimationFrame(frame);
      size.disconnect();
      observer.disconnect();
      reduce.removeEventListener("change", refresh);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, []);
  return <canvas ref={ref} />;
}
