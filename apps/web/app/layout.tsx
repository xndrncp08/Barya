import type { Metadata, Viewport } from "next";
import "@fontsource-variable/manrope";
import "@fontsource/instrument-serif/400.css";
import "@fontsource/instrument-serif/400-italic.css";
import "./globals.css";

const site = process.env.BARYA_SITE_URL ?? (process.env.VERCEL_PROJECT_PRODUCTION_URL ? `https://${process.env.VERCEL_PROJECT_PRODUCTION_URL}` : undefined);

export const metadata: Metadata = {
  metadataBase: new URL(site ?? "http://127.0.0.1:3000"),
  title: { default: "Barya | Money meets time.", template: "%s | Barya" },
  description: "A personal financial workspace for the money you have, the time you work, and the future you’re building.",
  manifest: "/manifest.webmanifest",
  icons: { icon: "/brand/favicon.svg", apple: "/brand/icons/apple-touch-icon.png" },
  openGraph: { images: [{ url: "/brand/social.png", width: 1200, height: 630 }] },
};
export const viewport: Viewport = { themeColor: "#123628" };

export default function Layout({ children }: Readonly<{ children: React.ReactNode }>) {
  return <html lang="en-CA"><body>{children}</body></html>;
}
