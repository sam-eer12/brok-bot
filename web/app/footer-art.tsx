import { Orbits } from "./orbits";

// Stable noise keeps the same coastline across server renders and viewport changes.
function noise(x: number, y: number) {
  const n = Math.sin(x * 37.31 + y * 78.233) * 43758.5453;
  return n - Math.floor(n);
}

const columns = 144;
const heights = Array.from({length: columns}, (_, i) =>
  Math.floor(20 + 2.5 * Math.sin(i / 5.1) + Math.sin(i / 2.4) + noise(i, 1) * 4)
);
const edge = heights.map((height, i) => `V${height * 14}H${(i + 1) * 10}`).join("");
const letters = "BROK BOT + AI / 0123 :..-#><=*%@$";

function Scatter({ onPaper }: { onPaper: boolean }) {
  return (
    <g fontSize="12" fill={onPaper ? "var(--ink)" : "var(--paper)"} xmlSpace="preserve">
      {Array.from({ length: 18 }, (_, i) => {
        const row = i + 12;
        const line = heights.map((h, col) => {
          const distance = onPaper ? row - h : h - 1 - row;
          if (distance < 0 || (!onPaper && distance > 3) || noise(col, row) > .78 / (1 + distance ** 2.15)) return " ";
          return letters[Math.floor(noise(col + 2, row) * letters.length)];
        }).join("");
        if (!line.trim()) return null;
        return <text key={i} x="1" y={row * 14 + 11} textLength="1440" lengthAdjust="spacingAndGlyphs">{line.replaceAll(" ", "\u00a0")}</text>;
      })}
    </g>
  );
}

export function FooterArt() {
  return (
    <div className="footer-art" aria-hidden>
      <Orbits />
      <svg viewBox="0 0 1440 420" preserveAspectRatio="xMidYMid slice">
        <path d={`M0 420${edge}V420Z`} fill="var(--paper)" />
        <Scatter onPaper={false} />
        <Scatter onPaper />
      </svg>
    </div>
  );
}
