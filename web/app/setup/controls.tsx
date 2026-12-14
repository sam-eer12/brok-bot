"use client";

import { useEffect, useRef, useState } from "react";
import { ArrowLeft, Check, Copy, SlidersHorizontal, Terminal } from "lucide-react";

export function Contents({ steps }: { steps: readonly (readonly [string, string])[] }) {
  const [current, setCurrent] = useState(0);
  useEffect(() => {
    const sections = steps.map(([id]) => document.getElementById(id)!);
    function track() {
      const index = sections.findIndex(section => section.getBoundingClientRect().top > 110);
      setCurrent(index === -1 ? sections.length - 1 : Math.max(0, index - 1));
    }
    track();
    window.addEventListener("scroll", track, { passive: true });
    window.addEventListener("resize", track);
    return () => {
      window.removeEventListener("scroll", track);
      window.removeEventListener("resize", track);
    };
  }, [steps]);

  return (
    <aside aria-label="Setup steps">
      <a href="/" className="home-link"><ArrowLeft size={16} /> Back to Brok Bot</a>
      <ol>
        {steps.map(([id, title], i) => (
          <li key={id}>
            <a href={`#${id}`} aria-current={current === i ? "location" : undefined}>
              <span>0{i + 1}</span>{title}
            </a>
          </li>
        ))}
      </ol>
    </aside>
  );
}

export function PermissionPreview() {
  const [changes, setChanges] = useState(false);
  return (
    <div className="permissions-example">
      <div className="preview-label"><SlidersHorizontal size={16} /> Manage apps <small>Preview only</small></div>
      <div className="mode-row">
        <strong>What Brok may do</strong>
        <div role="group" aria-label="Compare permission modes. This preview does not change your settings.">
          <button type="button" aria-pressed={!changes} onClick={() => setChanges(false)}>Read</button>
          <button type="button" aria-pressed={changes} onClick={() => setChanges(true)}>Read and change</button>
        </div>
      </div>
      <p aria-live="polite">{changes
        ? "Brok asks you to approve each action before it sends, creates, edits, or deletes anything, even on Autopilot."
        : "Brok can search and read connected apps. It cannot send messages, create items, edit, or delete them."}</p>
    </div>
  );
}

export function TerminalCommand({ command, label = "Terminal" }: { command: string; label?: string }) {
  const [copied, setCopied] = useState(false);
  const timer = useRef<number | null>(null);

  useEffect(() => () => {
    if (timer.current !== null) window.clearTimeout(timer.current);
  }, []);

  async function copy() {
    try {
      await navigator.clipboard.writeText(command);
    } catch {
      const textarea = document.createElement("textarea");
      textarea.value = command;
      textarea.setAttribute("readonly", "");
      textarea.style.position = "fixed";
      textarea.style.opacity = "0";
      document.body.appendChild(textarea);
      textarea.select();
      document.execCommand("copy");
      document.body.removeChild(textarea);
    }
    setCopied(true);
    if (timer.current !== null) window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => setCopied(false), 2000);
  }

  return (
    <div className="terminal-command">
      <div className="terminal-header">
        <span><Terminal size={15} aria-hidden /> {label}</span>
        <button type="button" onClick={copy} aria-label={copied ? "Copied command" : "Copy command"}>
          {copied ? <><Check size={14} aria-hidden /> Copied</> : <><Copy size={14} aria-hidden /> Copy</>}
        </button>
      </div>
      <pre><code>{command}</code></pre>
    </div>
  );
}
