"use client";

import { useEffect } from "react";

/** Supabase's default email links return to the home page with the session, or its error, in the URL fragment. */
export function AuthForward() {
  useEffect(() => {
    if (/(^#|&)(refresh_token|error_code)=/.test(window.location.hash)) window.location.replace(`/auth/confirm${window.location.hash}`);
  }, []);
  return null;
}
