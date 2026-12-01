import type { Metadata } from "next";
// Self-hosted variable fonts (no runtime font download): display = Bricolage Grotesque (weight, width, optical size),
// text = Newsreader (roman + italic, optical size), data = Martian Mono.
import "@fontsource-variable/bricolage-grotesque/standard.css";
import "@fontsource-variable/newsreader/opsz.css";
import "@fontsource-variable/newsreader/opsz-italic.css";
import "@fontsource-variable/martian-mono/wght.css";
import "./globals.css";

export const metadata: Metadata = {
  title: "Leadline: sound the pool before you sail in",
  description:
    "Leadline rehearses a deposit and a withdrawal through a Uniswap v4 hook, reports what really comes back, then undoes it. A curated vault only moves money into pools it can leave.",
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
