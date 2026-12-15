// Scope changes to the staging project's email links. Never print the Auth response or credentials.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const mode = process.argv[2] ?? "--check";
assert.ok(["--templates", "--check", "--apply"].includes(mode));
const origin = "https://barya-staging.vercel.app";
const endpoint = "https://api.supabase.com/v1/projects/krkrrfwyklyardzysbwz/config/auth";
const wanted = { site_url: origin };

for (const [name, type, subject] of [
  ["confirmation", "signup", "Confirm your Barya account"],
  ["recovery", "recovery", "Reset your Barya password"],
]) {
  const html = readFileSync(new URL(`../supabase/templates/${name}.html`, import.meta.url), "utf8");
  const link = `{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&amp;type=${type}`;
  assert.ok(html.includes(`href="${link}"`) && html.split(link).length === 3, `Check the ${name} button and fallback URL`);
  wanted[`mailer_templates_${name}_content`] = html;
  wanted[`mailer_subjects_${name}`] = subject;
}
if (mode === "--templates") {
  console.log("Signup and recovery template links passed.");
  process.exit(0);
}

const token = process.env.SUPABASE_ACCESS_TOKEN;
if (!token) throw new Error("Set SUPABASE_ACCESS_TOKEN for staging Auth management.");
async function config(patch) {
  const response = await fetch(endpoint, {
    method: patch ? "PATCH" : "GET", redirect: "error", signal: AbortSignal.timeout(30000),
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(patch),
  });
  if (!response.ok) throw new Error(`Staging Auth returned HTTP ${response.status}`);
  return response.json();
}

function changes(current) {
  const patch = Object.fromEntries(Object.entries(wanted).filter(([key, value]) => current[key]?.trim() !== value.trim()));
  const urls = (current.uri_allow_list ?? "").split(",").map(s => s.trim()).filter(Boolean);
  const confirm = origin + "/auth/confirm";
  if (!urls.includes(confirm)) patch.uri_allow_list = [...urls, confirm].join(",");
  return patch;
}

let patch = changes(await config());
if (mode === "--apply" && Object.keys(patch).length) {
  await config(patch);
  patch = changes(await config());
}
if (Object.keys(patch).length) throw new Error("Pending staging Auth settings " + Object.keys(patch).join(", "));
console.log("Staging site, redirect and email templates verified.");
