"use client";

import { useState } from "react";
import { usePixelWave } from "./pixel-wave";
import { ArrowUpRight } from "lucide-react";

const scenes = [
  {
    title: "Ask Brok",
    text: "Check your calendar, set a reminder, and follow up on a code fix in the same conversation.",
    image: "roster",
    alt: "Brok reporting a checkout test fix and scheduling a design review reminder",
  },
  {
    title: "Build a team",
    text: "Give each agent a role. For a weekend trip, let Scout find flights while Planner works out where to stay.",
    image: "group",
    alt: "A team of agents coordinating flights and hotels for a Lisbon trip",
  },
  {
    title: "Manage memory",
    text: "Review what Brok learns from your chats. Keep a preference for one assistant, share it with the team, or forget it.",
    image: "memory",
    alt: "Memory settings with options to keep, edit or forget individual preferences",
  },
  {
    title: "Approve actions",
    text: "Decide when an agent needs permission. Review a proposed action and approve or decline it right in the conversation.",
    image: "review",
    alt: "A message approval request in Brok Bot with send and decline options",
  },
];

export function Tour() {
  const [active, setActive] = useState(0);
  const scene = scenes[active];
  const wave = usePixelWave();

  function select(index: number) {
    if (index === active) return;
    wave.capture();
    setActive(index);
  }

  return (
    <section className="tour wrap" id="features" aria-labelledby="tour-heading">
      <div>
        <span className="section-tag">[ Product tour ]</span>
        <h2 id="tour-heading">Brok in action.</h2>
        <div className="options">
          {scenes.map(({title, text}, i) => (
            <div className="option" key={title}>
              <button type="button" aria-expanded={active === i}
                aria-controls={`scene-${i}`} onClick={() => select(i)}>
                <span className="index">0{i + 1}</span>{title}
              </button>
              <div id={`scene-${i}`} className="drawer" aria-hidden={active !== i}>
                <div><p className="explanation">{text}</p></div>
              </div>
            </div>
          ))}
        </div>
      </div>
      <figure aria-live="polite">
        <a href={`/${scene.image}.png`} target="_blank" rel="noreferrer" title="Open full-size screenshot">
          <div className="shot">
            <img ref={wave.image} src={`/${scene.image}.png`} width="2560" height="1600"
              alt={scene.alt} onLoad={wave.reveal} onError={wave.stop} />
            <canvas ref={wave.overlay} hidden aria-hidden="true" />
          </div>
          <span>Full screen <ArrowUpRight size={15} /></span>
        </a>
      </figure>
    </section>
  );
}
