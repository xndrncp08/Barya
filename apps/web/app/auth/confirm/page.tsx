import type { Metadata } from "next";
import { Suspense } from "react";
import { ConfirmLink } from "./confirm";

// Rendered per request so its scripts carry the nonce the Content-Security-Policy requires.
export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "Confirm · Barya", robots: { index: false } };

export default function Page() {
  return <Suspense><ConfirmLink /></Suspense>;
}
