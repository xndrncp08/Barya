import { test } from "node:test";
import assert from "node:assert/strict";
import { readCalendar, shiftIdentity } from "./ics";

const calendar = [
  "BEGIN:VCALENDAR",
  "BEGIN:VEVENT", "UID:shift-1@example.test", "SUMMARY:Cashier\\, front", "DTSTART;TZID=America/Edmonton:20261210T160000",
  "DTEND;TZID=America/Edmonton:20261211T003000", "END:VEVENT",
  "BEGIN:VEVENT", "UID:shift-2@exam", " ple.test", "DTSTART:20261212T150000Z", "DTEND:20261212T230000Z", "END:VEVENT",
  "BEGIN:VEVENT", "UID:holiday", "DTSTART;VALUE=DATE:20261225", "DTEND;VALUE=DATE:20261226", "END:VEVENT",
  "BEGIN:VEVENT", "UID:weekly", "RRULE:FREQ=WEEKLY", "DTSTART:20261213T150000Z", "DTEND:20261213T230000Z", "END:VEVENT",
  "BEGIN:VEVENT", "UID:cancelled", "STATUS:CANCELLED", "DTSTART:20261214T150000Z", "DTEND:20261214T230000Z", "END:VEVENT",
  "BEGIN:VEVENT", "UID:series", "RECURRENCE-ID:20261215T150000Z", "DTSTART:20261215T160000Z", "DTEND:20261215T230000Z",
  "BEGIN:VALARM", "UID:alarm-xyz", "TRIGGER:-PT30M", "END:VALARM", "END:VEVENT",
  "BEGIN:VEVENT", "UID:series", "RECURRENCE-ID:20261216T150000Z", "DTSTART:20261216T150000Z", "DTEND:20261216T230000Z", "END:VEVENT",
  "BEGIN:VEVENT", "UID:quoted", "DTSTART;TZID=\"Mountain Standard Time\":20261217T090000", "DTEND;TZID=\"Mountain Standard Time\":20261217T170000", "END:VEVENT",
  "BEGIN:VEVENT", "UID:mystery", "DTSTART;TZID=Mars/Olympus:20261218T090000", "DTEND;TZID=Mars/Olympus:20261218T170000", "END:VEVENT",
  "BEGIN:VEVENT", "UID:spring", "DTSTART;TZID=America/Edmonton:20260307T220000", "DTEND;TZID=America/Edmonton:20260308T060000", "END:VEVENT",
  "END:VCALENDAR",
].join("\r\n");

test("reads timed shifts in the employment zone and skips all-day, repeating and cancelled events", () => {
  const { shifts, skipped, unreadableZones } = readCalendar(calendar, "America/Edmonton");
  assert.equal(skipped, 3);
  assert.equal(unreadableZones, 1);
  assert.deepEqual(shifts.map(({ uid, date, start, end, minutes }) => ({ uid, date, start, end, minutes })), [
    { uid: "spring", date: "2026-03-07", start: "22:00", end: "06:00", minutes: 420 },
    { uid: "shift-1@example.test", date: "2026-12-10", start: "16:00", end: "00:30", minutes: 510 },
    // 15:00Z is 09:00 in Edmonton, which observes UTC−6 year-round from November 2026 in current zone data.
    { uid: "shift-2@example.test", date: "2026-12-12", start: "09:00", end: "17:00", minutes: 480 },
    { uid: "series#20261215T150000Z", date: "2026-12-15", start: "10:00", end: "17:00", minutes: 420 },
    { uid: "series#20261216T150000Z", date: "2026-12-16", start: "09:00", end: "17:00", minutes: 480 },
    { uid: "quoted", date: "2026-12-17", start: "09:00", end: "17:00", minutes: 480 },
  ]);
  assert.equal(shifts[1].summary, "Cashier, front");
});

test("derives the same shift identity for the same calendar event", async () => {
  const employment = "0b7d2fd4-1c1b-4c55-9a1f-5c3b2d1e0f9a";
  const first = await shiftIdentity(employment, "shift-1@example.test");
  assert.equal(first, await shiftIdentity(employment, "shift-1@example.test"));
  assert.notEqual(first, await shiftIdentity(employment, "shift-2@example.test"));
  assert.match(first, /^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
});
