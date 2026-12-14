import { useEffect, useRef } from "react";

// Each square has one arrival time. The curved front and a little jitter
// keep adjacent rows from reading as a straight diagonal wipe.
function waveCells(width: number, height: number, displayWidth: number) {
  const size = Math.max(1, Math.round(width / Math.max(44, displayWidth / 11)));
  const cells = [];
  for (let y = 0; y < height; y += size) {
    for (let x = 0; x < width; x += size) {
      const row = y / height;
      const ripple = .045 * Math.sin(row * Math.PI * 2);
      const noise = Math.random();
      const arrival = .68 * (x / width) + .26 * row + ripple + .06 * noise;
      cells.push({ x, y, arrival, light: .06 + .32 * noise ** 3 });
    }
  }
  return { size, cells: cells.sort((a, b) => a.arrival - b.arrival) };
}

export function usePixelWave() {
  const image = useRef<HTMLImageElement>(null);
  const overlay = useRef<HTMLCanvasElement>(null);
  const frame = useRef(0);

  function stop() {
    cancelAnimationFrame(frame.current);
    if (overlay.current) overlay.current.hidden = true;
  }

  useEffect(() => {
    const motion = matchMedia("(prefers-reduced-motion: reduce)");
    motion.addEventListener("change", stop);
    return () => {
      motion.removeEventListener("change", stop);
      cancelAnimationFrame(frame.current);
    };
  }, []);

  // Freeze the outgoing image before React changes its URL. During a second
  // click, fill only the holes left by the previous, unfinished reveal.
  function capture() {
    const canvas = overlay.current!;
    const photo = image.current!;
    cancelAnimationFrame(frame.current);
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return stop();
    if (!photo.complete || !photo.naturalWidth || !photo.clientWidth) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    if (canvas.hidden) {
      canvas.width = Math.min(photo.naturalWidth, Math.round(photo.clientWidth * devicePixelRatio));
      canvas.height = Math.round(canvas.width * photo.naturalHeight / photo.naturalWidth);
    }
    ctx.globalCompositeOperation = "destination-over";
    ctx.drawImage(photo, 0, 0, canvas.width, canvas.height);
    ctx.globalCompositeOperation = "source-over";
    canvas.hidden = false;
  }

  function reveal() {
    const canvas = overlay.current!;
    if (canvas.hidden) return;
    cancelAnimationFrame(frame.current);
    const ctx = canvas.getContext("2d")!;
    const { size, cells } = waveCells(canvas.width, canvas.height, canvas.clientWidth);
    let next = 0;
    let first = 0;
    const start = performance.now();
    ctx.fillStyle = "#f9f8f4";
    function draw(now: number) {
      const progress = (now - start) / 560;
      while (next < cells.length && cells[next].arrival <= progress) next++;
      // Only repaint the narrow band of lit pixels at the wavefront.
      for (let i = first; i < next; i++) {
        const { x, y, arrival, light } = cells[i];
        const age = (progress - arrival) / .12;
        ctx.clearRect(x, y, size, size);
        if (age >= 1) {
          first++;
        } else {
          ctx.globalAlpha = light * (1 - age);
          ctx.fillRect(x, y, size, size);
        }
      }
      ctx.globalAlpha = 1;
      if (first === cells.length) canvas.hidden = true;
      else frame.current = requestAnimationFrame(draw);
    }
    frame.current = requestAnimationFrame(draw);
  }

  return { image, overlay, capture, reveal, stop };
}
