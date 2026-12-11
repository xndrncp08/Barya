import { test } from "node:test";
import assert from "node:assert/strict";
import { emailProblem, passwordChecks, passwordProblem } from "./auth";

test("password checks match the API policy", () => {
  assert.equal(passwordProblem(""), "Enter a password.");
  assert.equal(passwordProblem("Short1a"), "Your password needs: at least 12 characters.");
  assert.equal(passwordProblem("alllowercase123"), "Your password needs: upper- and lower-case letters.");
  assert.equal(passwordProblem("NoDigitsHereAtAll"), "Your password needs: at least one digit.");
  assert.equal(passwordProblem("Avery-Orbit-2026", "avery@barya.test"), "Your password needs: does not contain your email name.");
  assert.equal(passwordProblem("Orbit-check-2026", "avery@barya.test"), undefined);
  assert.equal(passwordProblem("Aa1" + "x".repeat(70)), "Use at most 72 bytes.");
  assert.deepEqual(passwordChecks("Orbit-check-2026").map((check) => check.met), [true, true, true, true]);
});

test("email check accepts ordinary addresses and rejects malformed ones", () => {
  assert.equal(emailProblem("name@example.com"), undefined);
  assert.equal(emailProblem("first.last+tag@sub.example.ca"), undefined);
  for (const bad of ["", "name", "name@", "name@example", "a b@example.com", "name@example.", "<x>@example.com"]) assert.ok(emailProblem(bad), bad);
});
