/** Seabed contour lines: concentric rings bent by turbulence, like depth lines on a survey chart. Pure decoration. */
export default function Contours() {
  const rings = Array.from({ length: 16 }, (_, i) => 40 + i * 46);
  return (
    <svg className="contours" viewBox="0 0 1600 900" preserveAspectRatio="xMidYMid slice" aria-hidden>
      <defs>
        <filter id="bend" x="-20%" y="-20%" width="140%" height="140%">
          <feTurbulence type="fractalNoise" baseFrequency="0.0042 0.0065" numOctaves="2" seed="11" result="n" />
          <feDisplacementMap in="SourceGraphic" in2="n" scale="150" />
        </filter>
      </defs>
      <g filter="url(#bend)" fill="none" stroke="currentColor" strokeWidth="1.1">
        {rings.map((r, i) => (
          <ellipse key={r} cx="1120" cy="470" rx={r * 1.55} ry={r} opacity={0.12 + (i % 4 === 0 ? 0.16 : 0)} />
        ))}
        {rings.slice(0, 9).map((r, i) => (
          <ellipse key={`b${r}`} cx="260" cy="760" rx={r * 1.2} ry={r * 0.8} opacity={0.08 + (i % 4 === 0 ? 0.1 : 0)} />
        ))}
      </g>
    </svg>
  );
}
