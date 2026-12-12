# Lost authenticator

Two-step verification protects accounts whose email may be compromised, so a working email address alone never removes it. The product has no self-service bypass:
- A password reset still asks for the code.
- Removing an authenticator in Security needs the password and a current code.
- Nothing in the API removes a factor below assurance level 2.

## Prevention (in the product)

- Security on the web and iOS recommends a second authenticator, on another device or in a password manager the person can recover.
- Supabase Auth TOTP has no backup codes. If backup codes or passkeys are added later, this runbook shrinks to the cases they cannot cover.

## Support procedure

Removal is manual, slow and noisy, so that an attacker who controls the mailbox cannot complete it quietly.

1. **Request.** The person writes from the account's email address. Reply only to that address, never to one given in the message.
2. **Identity.** Ask for evidence an attacker with only the mailbox would not have, for example roughly when the account was created and the names of accounts in the wallet. Never ask for the password, a code or full financial details. If the answers are weak, refuse.
3. **Notice and hold.** Email the account address that removal will happen after 7 days unless the person cancels by replying. A reply that disputes the request cancels it.
4. **Removal.** After the hold, a second team member confirms steps 1–3 in the ticket. Then one of them:
   - removes the factor with the Auth admin API (`DELETE /auth/v1/admin/users/{user_id}/factors/{factor_id}`, with the secret key, from a trusted machine);
   - ends every session for the user from the SQL editor as the project owner: `delete from auth.sessions where user_id = '<user id>'`. Without this step, sessions issued before the removal stay valid until they expire.

   Supabase sends the "authenticator removed" notification.
5. **Afterwards.** The person signs in, resets the password, and sets up an authenticator again. Record the ticket, both team members and the time. Never record secrets or codes.

Keep the secret key out of tickets, chat and shared notes. Staging uses its own project, key and test accounts; never practise this on production data.
