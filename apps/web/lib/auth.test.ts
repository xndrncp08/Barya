import { test } from "node:test";
import assert from "node:assert/strict";
import { emailProblem, passwordChecks, passwordProblem } from "./auth";

test("password checks match the API policy", () => {
  assert.equal(passwordProblem(""), "Enter a password.");
  assert.equal(passwordProblem("Short1a"), "Your password needs: at least 15 characters.");
  assert.equal(passwordProblem("plain lowercase passphrase"), undefined); // no character-class rules
  assert.equal(passwordProblem("aaaaaaaaaaaaaaaa"), "Your password needs: no repeated or sequential runs.");
  assert.equal(passwordProblem("horse-123456-battery"), "Your password needs: no repeated or sequential runs.");
  assert.equal(passwordProblem("avery-river-lantern-7", "avery@barya.test"), "Your password needs: leaves out your email name and barya.");
  assert.equal(passwordProblem("my barya wallet key"), "Your password needs: leaves out your email name and barya.");
  assert.equal(passwordProblem("Orbit-check-2026", "avery@barya.test"), undefined);
  assert.equal(passwordProblem("lantern river " + "orbit ".repeat(10)), "Use at most 72 bytes.");
  assert.deepEqual(passwordChecks("orbit lantern river 2026").map((check) => check.met), [true, true, true]);
});

test("email check accepts ordinary addresses and rejects malformed ones", () => {
  assert.equal(emailProblem("name@example.com"), undefined);
  assert.equal(emailProblem("first.last+tag@sub.example.ca"), undefined);
  for (const bad of ["", "name", "name@", "name@example", "a b@example.com", "name@example.", "<x>@example.com"]) assert.ok(emailProblem(bad), bad);
});
