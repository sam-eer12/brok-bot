import { latestRelease } from "../release";
import { pageMetadata } from "../seo";
import { ArrowDownRight, ArrowUpRight, Check, ChevronsUpDown, KeyRound, LockKeyhole } from "lucide-react";
import { siApple } from "simple-icons";
import { Icon } from "../site";
import { release, repo } from "../links";
import { Question } from "../question";
import { Contents, PermissionPreview, TerminalCommand } from "./controls";
import "./setup.css";

export function generateMetadata() {
  return pageMetadata(
    "/setup",
    "Setup guide | Brok Bot",
    "Install Brok Bot on your Mac, connect a model, add a Composio project key, and choose what your assistant can do in connected apps.",
  );
}

const steps = [
  ["install", "Install Brok Bot"],
  ["model", "Connect a model"],
  ["composio", "Get a Composio key"],
  ["connect", "Connect an app"],
  ["permissions", "Set permissions"],
  ["help", "Troubleshooting"],
] as const;

function Step({ number, children }: { number: number; children: React.ReactNode }) {
  const [id, title] = steps[number - 1];
  return (
    <section id={id} aria-labelledby={id + "-title"}>
      <h2 id={id + "-title"}><span aria-hidden>0{number}</span>{title}</h2>
      {children}
    </section>
  );
}

export default async function Setup() {
  const { version, download } = await latestRelease();
  return (
    <main className="guide wrap">
      <Contents steps={steps} />
      <article>
        <div className="section-tag">[ macOS · {version} ]</div>
        <h1>Setup <span>guide.</span></h1>
        <p className="lead">Start with a model and a first chat. Add Composio when you want Brok to work with apps like Gmail, GitHub, and Google Drive.</p>
        <a className="jump" href="#composio">Already chatting? Jump to Composio <ArrowDownRight size={17} /></a>

        <Step number={1}>
          <p>The Homebrew cask and standard macOS download are for Apple silicon Macs running macOS 14 Sonoma or later. Check your chip and macOS version in the Apple menu under <strong>About This Mac</strong>.</p>
          <h3 id="homebrew" className="install-heading">Install with Homebrew</h3>
          <p>With Homebrew installed, run these commands in Terminal.</p>
          <TerminalCommand label="Homebrew install" command={'brew tap sam-eer12/brok-bot https://github.com/sam-eer12/brok-bot\nbrew install --cask sam-eer12/brok-bot/brok-bot'} />
          <p>Homebrew verifies the download, moves Brok.app to Applications, and removes its macOS quarantine attribute automatically. To update Brok when a new version is released, run</p>
          <TerminalCommand label="Homebrew update" command={'brew update\nbrew upgrade --cask sam-eer12/brok-bot/brok-bot'} />
          <h3 className="install-heading">Manual download</h3>
          <div className="install-actions">
            <a className="btn primary" href={download}><Icon path={siApple.path} size={20} />Download for macOS</a>
            <a href={`${repo}#building--testing`}>Intel Mac build instructions <ArrowUpRight size={15} /></a>
          </div>
          <ol>
            <li>Open the downloaded <code>.dmg</code> or extract the <code>.zip</code>, then drag <strong>Brok.app</strong> into <strong>Applications</strong>.</li>
          </ol>
          <p>Then run this command in <strong>Terminal</strong> to allow macOS to open Brok and launch it:</p>
          <TerminalCommand
            command={'xattr -dr com.apple.quarantine "/Applications/Brok.app"\nopen "/Applications/Brok.app"'}
          />
          <p>Once installed, launch Brok from Applications and choose <strong>Get started</strong>.</p>
        </Step>

        <Step number={2}>
          <p>On <strong>Connect a model</strong>, select <strong>Use my own API key</strong> to open Brok Native. Choose one of these options.</p>
          <ul>
            <li><strong>Cloud model.</strong> Choose your provider, such as OpenAI or Anthropic. Paste that provider’s key into <strong>API key</strong>, enter a model ID if required, and click <strong>Connect</strong>.</li>
            <li><strong>Local model.</strong> Start a local model server such as Ollama or LM Studio with a model available. Click <strong>Use a local model</strong> so Brok can find it.</li>
          </ul>
          <div id="keychain" className="keychain">
            <LockKeyhole size={20} aria-hidden />
            <div>
              <h3>When macOS asks for your Keychain password</h3>
              <p>Check that the alert names Brok and the saved key you expect. Enter your login Keychain password in the macOS dialog and choose <strong>Always Allow</strong> so Brok can retrieve that item without asking again. Choose <strong>Allow Once</strong> for one-time access. Deny unexpected requests.</p>
              <a href="https://support.apple.com/en-gb/guide/mac-help/kychn002/26/mac/26">Apple’s Keychain guide <ArrowUpRight size={14} /></a>
            </div>
          </div>
          <p>Continue through setup, grant only the Mac permissions you need, and select <strong>Start using Brok Bot</strong>. Try a first message in chat.</p>
          <blockquote>Give me three ideas for a weekend project I can finish in one afternoon.</blockquote>
          <p>If Brok replies, your model is ready. You can change it later in <strong>Settings → Engines &amp; models</strong>.</p>
        </Step>

        <Step number={3}>
          <p>Composio is optional. Its project key connects online apps and is separate from your model provider’s key.</p>
          <ol>
            <li><a href="https://platform.composio.dev/" target="_blank" rel="noreferrer">Create a Composio account <ArrowUpRight size={15} /></a> or sign in.</li>
            <li>Open <strong>Switch</strong> in the top-left corner. Choose <strong>Platform</strong>. The <strong>For You</strong> view is for connecting apps to AI clients and uses a different type of key.</li>
          </ol>
          <div className="switch-example" role="img" aria-label="Composio’s top-left Switch menu with Platform selected. API Keys appears in the sidebar.">
            <div className="example-sidebar">
              <div><b>Platform</b><span>Switch <ChevronsUpDown size={15} /></span></div>
              <div><KeyRound size={16} /> API Keys</div>
            </div>
            <div className="example-menu">
              <div><b>For You</b><small>Connect your apps to AI clients</small></div>
              <div><b>Platform</b><Check size={18} /><small>Build agents with the Composio SDK</small></div>
              <div><b>Bench</b><small>Try models on real tasks with your apps</small></div>
            </div>
          </div>
          <ol start={3}>
            <li>Select your project. Open <strong>API Keys</strong> in the sidebar or go to <strong>Settings → API Keys</strong> inside that project.</li>
            <li>Click <strong>Create API Key</strong> and copy the project key. It usually starts with <code>ak_</code>. Keep it private and paste it only into Brok’s secure Composio field. Never paste it in chat.</li>
          </ol>
          <a className="reference" href="https://docs.composio.dev/reference/authenticating-to-composio/project-api-key-permissions">Composio’s project key guide <ArrowUpRight size={15} /></a>
        </Step>

        <Step number={4}>
          <ol>
            <li>In Brok, click the grid with a plus at the bottom of the sidebar to open <strong>Marketplace</strong>. Select <strong>Apps</strong>.</li>
            <li>Paste the project key into <strong>Composio Project API key</strong> and click <strong>Test &amp; Connect</strong>. If macOS asks for access, follow the <a href="#keychain">Keychain instructions</a> above.</li>
            <li>When the catalog loads, search for an app such as Google Drive. Click <strong>Connect</strong>, sign in to the intended account in your browser, and review the permissions.</li>
            <li>Return to Brok. Open <strong>Manage apps</strong> under <strong>Your apps</strong> and look for <strong>Key works</strong> next to Composio and <strong>Working</strong> next to the app.</li>
          </ol>
          <p>Composio manages connected sign-ins. App data passes through Composio, and the content Brok reads can reach your selected model. Composio may charge for usage.</p>
        </Step>

        <Step number={5}>
          <p>In the Marketplace sidebar, look below <strong>Plugins</strong> for <strong>Your apps → Manage apps</strong>. Under <strong>Online apps → Composio</strong>, scroll to <strong>What Brok may do</strong>.</p>
          <p>Keep <strong>Read</strong> for searches and summaries. To let the main assistant propose edits or send messages, switch to <strong>Read and change</strong>. This setting applies to your Composio connections.</p>
          <PermissionPreview />
          <p>To test a Google Drive connection, ask Brok to find files without changing anything.</p>
          <blockquote>List the names of my three most recently edited Google Drive files. Don’t modify them.</blockquote>
          <p>You can return to <strong>Read</strong> at any time or choose <strong>Disconnect</strong> beside an app. Scheduled tasks have a separate switch and can only read when enabled.</p>
        </Step>

        <Step number={6}>
          <div className="faq">
            <Question title="Why won’t Brok open on my Mac?" answer="Confirm that your Mac meets the requirements above and that you downloaded the official release. If macOS warns that the developer cannot be verified, review Apple’s guidance below. Stop if macOS reports malware or a damaged download." />
            <Question title="Why does Brok reject my Composio key?" answer="A key starting with ck_ is a consumer key for a different connection method. Switch to Platform, select the right project, and create a project API key. Paste the full key into the Composio field in Marketplace → Apps." />
            <Question title="What if I skipped the key setup?" answer="Go to Marketplace → Manage apps → Online apps. Paste your Composio project key in the secure field and click Turn On." />
            <Question title="The key works, but my app is missing." answer="The key unlocks the catalog. Each app still needs its own sign-in. Finish connecting the app in your browser, then choose Refresh from the menu beside Composio in Manage apps." />
            <Question title="Why can Brok read but not make changes?" answer="Choose Read and change in Manage apps and use your main assistant in an interactive chat. Check Blocked tools and the permissions granted during sign-in. Review each proposed change before approving it." />
          </div>
          <div className="guide-resources">
            <a href="https://support.apple.com/en-us/102445">Opening Mac apps safely <ArrowUpRight size={15} /></a>
            <a href={release}>Release notes <ArrowUpRight size={15} /></a>
            <a href={`${repo}/issues`}>Report an issue <ArrowUpRight size={15} /></a>
          </div>
        </Step>
      </article>
    </main>
  );
}
