"use client";
import { useEffect, useState } from "react";

const MARKS = [
  { id: "sounding", label: "Sounding" },
  { id: "book", label: "The book" },
  { id: "method", label: "Method" },
  { id: "limits", label: "Limits" },
];

/** A lead line down the left edge: it shows how far down the page you are, and its marks are the section links. */
export default function Rail() {
  const [p, setP] = useState(0);
  const [active, setActive] = useState("sounding");
  useEffect(() => {
    const on = () => {
      const h = document.documentElement;
      setP(Math.min(1, h.scrollTop / Math.max(1, h.scrollHeight - h.clientHeight)));
      let cur = MARKS[0]!.id;
      for (const m of MARKS) {
        const el = document.getElementById(m.id);
        if (el && el.getBoundingClientRect().top < window.innerHeight * 0.4) cur = m.id;
      }
      setActive(cur);
    };
    on();
    window.addEventListener("scroll", on, { passive: true });
    window.addEventListener("resize", on);
    return () => {
      window.removeEventListener("scroll", on);
      window.removeEventListener("resize", on);
    };
  }, []);
  return (
    <nav className="rail" aria-label="Sections">
      <div className="rail-line" />
      <div className="rail-lead" style={{ top: `${6 + p * 84}%` }} aria-hidden />
      <ul>
        {MARKS.map((m) => (
          <li key={m.id} className={active === m.id ? "on" : ""}>
            <a href={`#${m.id}`}>{m.label}</a>
          </li>
        ))}
      </ul>
    </nav>
  );
}
