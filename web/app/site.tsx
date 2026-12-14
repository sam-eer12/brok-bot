import { ArrowUp, ArrowUpRight } from "lucide-react";
import { siGithub } from "simple-icons";
import { api, release, repo } from "./links";
import { StarCount } from "./star-count";

async function getStars(): Promise<number | null> {
  try {
    const res = await fetch(api, { next: { revalidate: 600 }, signal: AbortSignal.timeout(4000) });
    if (!res.ok) return null;
    const data = await res.json();
    return Number.isInteger(data.stargazers_count) ? data.stargazers_count : null;
  } catch {
    return null;
  }
}

export function Icon({ path, size = 24 }: { path: string, size?: number }) {
  return <svg aria-hidden width={size} height={size} viewBox="0 0 24 24" fill="currentColor"><path d={path} /></svg>;
}

function Brand() {
  return (
    <a className="brand" href="/#top">
      <svg viewBox="0 0 32 32" width="39" height="39" fill="currentColor" aria-hidden>
        <path d="M10 2H22V4H25V11H7V4H10ZM2 10H5V12H7V13H25V12H27V10H30V14H27V16H5V14H2ZM9 18H12V23H9ZM19 18H22V23H19ZM4 24H6V26H9V25H11V24H15V25H17V24H21V25H23V26H26V24H28V28H26V30H20V29H18V28H14V29H12V30H6V28H4Z"/>
        <circle cx="20.5" cy="20.5" r="4.2" fill="none" stroke="currentColor" strokeWidth="1.2" />
      </svg>
      Brok Bot
    </a>
  );
}

export async function Header() {
  const stars = await getStars();
  return (
      <header id="top" className="wrap">
        <Brand />
        <nav aria-label="Main">
          <a href="/#features">Features</a>
          <a href="/#models">Models</a>
          <a href="/setup">Setup guide</a>
          <a href="/#faq">FAQ</a>
          <a href={`${repo}#readme`}>Docs <ArrowUpRight size={15} /></a>
        </nav>
        <a className="github" href={repo}><Icon path={siGithub.path} size={20} />GitHub <StarCount initial={stars} /></a>
      </header>
  );
}

export function Footer() {
  return (
    <footer className="wrap">
      <div className="footer-links">
        <div>
          <Brand />
          <p>Open-source AI agents for macOS.</p>
          <a className="developer-link" href="/developer">Know your developer <ArrowUpRight size={15} /></a>
        </div>
        <div>
          <h3>Product</h3>
          <a href="/#features">Features</a>
          <a href="/#models">Models</a>
          <a href="/#faq">FAQ</a>
          <a href={release}>Release notes</a>
        </div>
        <div>
          <h3>Resources</h3>
          <a href="/setup">Setup guide</a>
          <a href={repo}>GitHub</a>
          <a href={`${repo}#readme`}>Documentation</a>
          <a href={`${repo}/issues`}>Report an issue</a>
          <a href={`${repo}/blob/main/CONTRIBUTING.md`}>Contribute</a>
        </div>
        <div>
          <h3>Legal</h3>
          <a href="/terms">Terms &amp; Conditions</a>
          <a href="/privacy">Privacy Policy</a>
          <a href={`${repo}/blob/main/LICENSE`}>Apache 2.0</a>
        </div>
      </div>
      <div className="bottom">
        <span>© {new Date().getFullYear()} Brok Bot</span>
        <a href="#top">Back to top <ArrowUp size={15} /></a>
      </div>
    </footer>
  );
}
