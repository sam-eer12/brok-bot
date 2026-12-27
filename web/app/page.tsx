import { pageMetadata } from "./seo";
import { latestRelease } from "./release";
import { ArrowUpRight, CirclePlay } from "lucide-react";
import { siApple, siClaude, siGooglegemini, siOllama, siDeepseek, siMistralai } from "simple-icons";
import { release } from "./links";
import { Computer } from "./computer";
import { Question } from "./question";
import { Tour } from "./tour";
import { Icon } from "./site";
import { FooterArt } from "./footer-art";

function Download({ href }: { href: string }) {
  return <a className="btn primary" href={href}><Icon path={siApple.path} size={21} />Download for macOS</a>;
}

function Models() {
  return (
    <section className="models wrap" id="models" aria-label="Supported AI models and providers">
      <div className="model-label">Works with</div>
      <div className="logos">
        <span className="openai">
          <svg width="30" height="30" viewBox="-16 -16 32 32" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>
            {[0,60,120,180,240,300].map(angle => <path key={angle} transform={`rotate(${angle})`} d="M-4 2.31V-6.3L2-9.76A7 7 0 0 1 12.1-.8" />)}
          </svg>OpenAI
        </span>
        <span className="claude"><Icon path={siClaude.path} size={29} />Claude</span>
        <span className="gemini"><Icon path={siGooglegemini.path} size={25} />Gemini</span>
        <span className="deepseek"><Icon path={siDeepseek.path} size={33} />deepseek</span>
        <span className="mistral"><Icon path={siMistralai.path} size={30} />Mistral</span>
        <span className="ollama"><Icon path={siOllama.path} size={31} />Ollama</span>
      </div>
    </section>
  );
}

const faq = [
  ["What does Brok Bot cost?", "Brok Bot is free and open source under the Apache 2.0 license. You pay your chosen provider for API usage. You can also run a local model without an API bill."],
  ["Which Macs can run it?", "Brok Bot requires macOS 14 Sonoma or later. The download is built for Apple silicon. On an Intel Mac, follow the build instructions in the GitHub README."],
  ["Can I use my own models?", "Yes. Connect OpenAI, Anthropic, or one of over 40 compatible providers with your own key. For local inference, use Ollama, LM Studio, or the built-in llama.cpp server."],
  ["What stays on my Mac?", "Brok stores memory locally and keeps credentials in macOS Keychain. When you use a cloud model, the prompts and context needed for the task go to that provider. Brok collects no telemetry."],
  ["What can my agents do?", "Agents can browse the web, run commands, and work with Mac apps like Mail, Calendar, and Reminders. Choose which folders and apps they can access and which actions need your approval."],
];

export function generateMetadata() {
  return pageMetadata(
    "/",
    "Brok Bot — Open-Source AI Agents for Mac",
    "Run a team of AI agents in one native macOS app. Use local models or your own API keys, connect your apps, and review actions before they run.",
  );
}

export default async function Home() {
  const { version, download } = await latestRelease();
  return (
    <main>
      <section className="hero wrap">
        <div className="intro">
          <a href={release} className="release"><span className="status" />{version}<span className="sep">/</span>What’s new <ArrowUpRight size={14} /></a>
          <h1>Your AI team,<br/>on your <span>Mac.</span></h1>
          <p>Brok Bot is an open-source workspace for AI agents. Bring your own API keys or run models locally, all in one native Mac app.</p>
          <div className="actions">
            <Download href={download} />
            <a className="btn secondary" href="#features"><CirclePlay size={21} strokeWidth={1.7} />See it in action</a>
          </div>
          <div className="requirement">macOS 14+ <span>·</span> Apple silicon <span>·</span> Free &amp; open source</div>
          <a className="homebrew-link" href="/setup#homebrew">Install with Homebrew <ArrowUpRight size={14} /></a>
        </div>
        <Computer />
      </section>
      <Models />
      <Tour />
      <section className="faq wrap" id="faq">
        <div><span className="section-tag">[ FAQ ]</span><h2>Questions?</h2></div>
        <div>
          {faq.map(([question, answer]) => (
            <Question key={question} title={question} answer={answer} />
          ))}
        </div>
      </section>
      <section className="closing" id="download">
        <h2>Meet your <span>team.</span></h2>
        <Download href={download} />
        <FooterArt />
      </section>
    </main>
  );
}
