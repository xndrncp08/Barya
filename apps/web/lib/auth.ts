/** Repeated or consecutive runs of six, or fewer than five distinct characters, as the API checks. */
function predictable(password: string) {
  const chars = [...password.toLowerCase()];
  if (new Set(chars).size < 5) return true;
  let same = 1, up = 1, down = 1;
  for (let i = 1; i < chars.length; i++) {
    const step = chars[i].codePointAt(0)! - chars[i - 1].codePointAt(0)!;
    same = step === 0 ? same + 1 : 1;
    up = step === 1 ? up + 1 : 1;
    down = step === -1 ? down + 1 : 1;
    if (same >= 6 || up >= 6 || down >= 6) return true;
  }
  return false;
}

/**
 * The password policy the API enforces (NIST SP 800-63B rev. 4): length rather than character classes, and no
 * predictable patterns or personal context. The API also rejects the most common long passwords.
 */
export function passwordChecks(password: string, email = "") {
  const name = email.toLowerCase().split("@")[0] ?? "";
  const lower = password.toLowerCase();
  return [
    { label: "At least 15 characters", met: [...password].length >= 15 },
    { label: "No repeated or sequential runs", met: password.length > 0 && !predictable(password) },
    { label: "Leaves out your email name and Barya", met: password.length > 0 && !(name.length >= 4 && lower.includes(name)) && !lower.includes("barya") },
  ];
}

export function passwordProblem(password: string, email = "") {
  if (!password) return "Enter a password.";
  if (new TextEncoder().encode(password).length > 72) return "Use at most 72 bytes.";
  const missing = passwordChecks(password, email).find((check) => !check.met);
  return missing ? `Your password needs: ${missing.label.toLowerCase()}.` : undefined;
}

/** A practical address check; the API validates again and Supabase confirms the address by email. */
export function emailProblem(email: string) {
  if (!email) return "Enter your email address.";
  if (email.length > 254 || !/^[^\s@<>()",;:\\[\]]+@[^\s@<>()",;:\\[\]]+\.[^\s@<>()",;:\\[\].]+$/.test(email)) return "Enter an email address like name@example.com.";
  return undefined;
}

/** Safari and iCloud Keychain generate passwords that satisfy these rules. */
export const passwordRules = "minlength: 15; maxlength: 64;";
