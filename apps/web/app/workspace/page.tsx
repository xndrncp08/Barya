import type { Metadata } from "next";
import { connection } from "next/server";
import { Workspace } from "./workspace";

export const metadata: Metadata = { title: "Workspace", robots: { index: false, follow: false } };

export default async function WorkspacePage() {
  await connection();
  const sampleAvailable = process.env.BARYA_ENABLE_DEMO === "1" && !!process.env.BARYA_DEMO_TOKEN && process.env.VERCEL !== "1";
  return <Workspace sampleAvailable={sampleAvailable} />;
}
