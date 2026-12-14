import { ArrowLeft } from "lucide-react";
import { portfolio } from "./links";

export function Policy({ title, children }: { title: string, children: React.ReactNode }) {
  return (
    <main className="policy wrap">
      <aside>
        <a className="home-link" href="/"><ArrowLeft size={16} /> Back to Brok Bot</a>
        <a href="/terms" aria-current={title === "Terms & Conditions" ? "page" : undefined}>Terms &amp; Conditions</a>
        <a href="/privacy" aria-current={title === "Privacy Policy" ? "page" : undefined}>Privacy Policy</a>
      </aside>
      <article>
        <span className="section-tag">[ Legal ]</span>
        <h1>{title}</h1>
        <div className="updated">Last updated <time dateTime="2026-12-14">December 14, 2026</time></div>
        {children}
        <h2>Contact</h2>
        <p>For questions about this page or a privacy request, <a href={`${portfolio}#contact`}>contact Sameer Gupta</a> directly. Please leave API keys, passwords, and private conversations out of your message.</p>
      </article>
    </main>
  );
}
