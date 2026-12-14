import { pageMetadata } from "../seo";
import { ArrowUpRight } from "lucide-react";
import { siGithub } from "simple-icons";
import { Icon } from "../site";
import { Computer } from "../computer";
import { portfolio } from "../links";

export function generateMetadata() {
  return pageMetadata(
    "/developer",
    "Know your developer — Sameer Gupta | Brok Bot",
    "Meet Sameer Gupta, the developer behind Brok Bot, and explore his work in AI, computer vision, and web development.",
  );
}

export default function Developer() {
  return (
    <main className="hero wrap developer">
      <div className="intro">
        <div className="section-tag">[ Know your developer ]</div>
        <h1>Sameer <span>Gupta</span></h1>
        <p>Sameer builds AI tools and web apps while studying Instrumentation and Control Engineering at NSUT Delhi.</p>
        <p>He built Brok Bot to bring multiple AI agents into one native Mac app. His other projects range from training a small language model to building computer vision systems.</p>
        <div className="actions">
          <a className="btn primary" href={portfolio}>Visit portfolio <ArrowUpRight size={19} /></a>
          <a className="btn secondary" href="https://github.com/sam-eer12"><Icon path={siGithub.path} size={19} />GitHub</a>
        </div>
      </div>
      <Computer />
    </main>
  );
}
