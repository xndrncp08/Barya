import type { Metadata, Viewport } from "next";
import { GeistSans } from "geist/font/sans";
import { GeistMono } from "geist/font/mono";
import "./globals.css";
import "./depth.css";
import "./editorial.css";

const site = process.env.BARYA_SITE_URL ?? (process.env.VERCEL_PROJECT_PRODUCTION_URL ? `https://${process.env.VERCEL_PROJECT_PRODUCTION_URL}` : undefined);

export const metadata: Metadata = {
  metadataBase: new URL(site ?? "http://127.0.0.1:3000"),
  title: { default: "Barya | Money meets time.", template: "%s | Barya" },
  description: "A personal financial workspace for the money you have, the time you work, and the future you’re building.",
  manifest: "/manifest.webmanifest",
  icons: { icon: "/brand/favicon.svg", apple: "/brand/icons/apple-touch-icon.png" },
  openGraph: { images: [{ url: "/brand/social.png", width: 1200, height: 630 }] },
};
export const viewport: Viewport = {
  themeColor: [{ media: "(prefers-color-scheme: dark)", color: "#08090A" }, { media: "(prefers-color-scheme: light)", color: "#F5F6F7" }],
  viewportFit: "cover",
};

export default function Layout({ children }: Readonly<{ children: React.ReactNode }>) {
  return <html lang="en-CA" className={`${GeistSans.variable} ${GeistMono.variable}`}><body>{children}</body></html>;
}
