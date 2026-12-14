"use client";

import { useId, useState } from "react";
import { Plus } from "lucide-react";

export function Question({ title, answer }: { title: string; answer: string }) {
  const [open, setOpen] = useState(false);
  const id = useId();
  return (
    <div className="question">
      <button type="button" aria-expanded={open} aria-controls={id} onClick={() => setOpen(!open)}>
        {title}<Plus size={20} aria-hidden />
      </button>
      <div id={id} className="drawer" aria-hidden={!open}>
        <div><p>{answer}</p></div>
      </div>
    </div>
  );
}
