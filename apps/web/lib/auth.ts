/** The same password policy the API enforces, as a checklist the forms show while the person types. */
export function passwordChecks(password: string, email = "") {
  const name = email.toLowerCase().split("@")[0] ?? "";
  return [
    { label: "At least 12 characters", met: password.length >= 12 },
    { label: "Upper- and lower-case letters", met: /[a-z]/.test(password) && /[A-Z]/.test(password) },
    { label: "At least one digit", met: /[0-9]/.test(password) },
    { label: "Does not contain your email name", met: !(name.length >= 4 && password.toLowerCase().includes(name)) },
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
export const passwordRules = "minlength: 12; maxlength: 64; required: lower; required: upper; required: digit;";
