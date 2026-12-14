import type { Metadata } from "next";
import { GeistSans } from "geist/font/sans";
import { GeistMono } from "geist/font/mono";
import { GeistPixelSquare } from "geist/font/pixel/square";
import { Header, Footer } from "./site";
import "./globals.css";

export const revalidate = 600;

export const metadata: Metadata = {
  keywords: [
    "Brok Bot", "AI agents for Mac", "open-source AI assistant", "macOS automation",
    "multi-agent workspace", "local language models", "Apple silicon", "Ollama",
  ],
  robots: { index: true, follow: true, googleBot: { "max-image-preview": "large" } },
};

export default function Layout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en" className={`${GeistSans.variable} ${GeistMono.variable} ${GeistPixelSquare.variable}`}>
      <body>
        <Header />
        {children}
        <Footer />
      </body>
    </html>
  );
}
