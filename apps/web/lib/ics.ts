// Reads published work calendars (for example a Dayforce schedule exported to ICS) into shift drafts.
// Nothing here contacts the employer: the user chooses the file and reviews each shift before import.

export type CalendarShift = { uid: string; summary: string; date: string; start: string; end: string; minutes: number };
export type CalendarRead = { shifts: CalendarShift[]; skipped: number; unreadableZones: number };

// Exchange and Outlook exports name zones in Windows form.
const windowsZones: Record<string, string> = {
  "Mountain Standard Time": "America/Edmonton", "Pacific Standard Time": "America/Vancouver",
  "Canada Central Standard Time": "America/Regina", "Central Standard Time": "America/Winnipeg",
  "Eastern Standard Time": "America/Toronto", "Atlantic Standard Time": "America/Halifax",
  "Newfoundland Standard Time": "America/St_Johns", "UTC": "UTC",
};

function unfold(text: string) {
  return text.replace(/\r\n/g, "\n").replace(/\n[ \t]/g, "").split("\n");
}

function unescape(value: string) {
  return value.replace(/\\n/gi, " ").replace(/\\([,;\\])/g, "$1").trim();
}

function zoneParts(instant: number, zone: string) {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: zone, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit",
  }).formatToParts(new Date(instant));
  const part = (type: string) => parts.find((item) => item.type === type)!.value;
  return { date: `${part("year")}-${part("month")}-${part("day")}`, time: `${part("hour")}:${part("minute")}` };
}

// Resolves a wall-clock time in a zone to an instant by correcting the zone offset twice (stable across DST).
function zonedInstant(wall: number, zone: string) {
  let instant = wall;
  for (let i = 0; i < 2; i++) {
    const shown = zoneParts(instant, zone);
    const asUTC = Date.parse(`${shown.date}T${shown.time}:00Z`);
    instant += wall - asUTC;
  }
  return instant;
}

function instantOf(property: string, value: string, zone: string): number | "zone" | undefined {
  const match = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})(Z?)$/.exec(value);
  if (!match || /VALUE=DATE(?!-)/.test(property)) return undefined;
  const wall = Date.UTC(+match[1], +match[2] - 1, +match[3], +match[4], +match[5], +match[6]);
  if (match[7]) return wall;
  const named = /TZID=("[^"]*"|[^;:]+)/.exec(property)?.[1].replace(/^"|"$/g, "");
  try { return zonedInstant(wall, named ? windowsZones[named] ?? named : zone); } catch { return "zone"; }
}

export function readCalendar(text: string, zone: string): CalendarRead {
  const shifts: CalendarShift[] = [];
  let skipped = 0;
  let unreadableZones = 0;
  let event: Map<string, [string, string]> | undefined;
  let nested = 0;
  for (const line of unfold(text)) {
    if (line === "BEGIN:VEVENT") { event = new Map(); nested = 0; continue; }
    // Alarms carry their own UID and other properties that must not overwrite the event's.
    if (event && line.startsWith("BEGIN:")) { nested++; continue; }
    if (event && nested > 0) { if (line.startsWith("END:")) nested--; continue; }
    if (line === "END:VEVENT" && event) {
      // A modified occurrence shares its series UID; RECURRENCE-ID distinguishes it.
      const recurrence = event.get("RECURRENCE-ID")?.[1];
      const uid = event.get("UID")?.[1] && `${event.get("UID")![1]}${recurrence ? `#${recurrence}` : ""}`;
      const start = event.get("DTSTART");
      const end = event.get("DTEND");
      const from = start && instantOf(start[0], start[1], zone);
      const to = end && instantOf(end[0], end[1], zone);
      if (from === "zone" || to === "zone") {
        unreadableZones++;
      } else {
        const minutes = from !== undefined && to !== undefined ? Math.round((to - from) / 60000) : 0;
        if (!uid || uid.length > 255 || event.has("RRULE") || event.get("STATUS")?.[1] === "CANCELLED" || from === undefined || minutes <= 0 || minutes >= 24 * 60) {
          skipped++;
        } else {
          const first = zoneParts(from, zone);
          shifts.push({ uid, summary: unescape(event.get("SUMMARY")?.[1] ?? "Shift"), date: first.date, start: first.time, end: zoneParts(to!, zone).time, minutes });
        }
      }
      event = undefined;
      continue;
    }
    if (!event) continue;
    const colon = line.indexOf(":");
    if (colon < 1) continue;
    const property = line.slice(0, colon);
    event.set(property.split(";")[0].toUpperCase(), [property, line.slice(colon + 1)]);
  }
  shifts.sort((a, b) => `${a.date}${a.start}`.localeCompare(`${b.date}${b.start}`));
  return { shifts, skipped, unreadableZones };
}

// A deterministic UUID (RFC 9562 version 5 layout) so re-importing the same event updates one shift.
export async function shiftIdentity(employmentId: string, uid: string) {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-1", new TextEncoder().encode(`${employmentId}\n${uid}`)));
  digest[6] = (digest[6] & 0x0f) | 0x50;
  digest[8] = (digest[8] & 0x3f) | 0x80;
  const hex = [...digest.slice(0, 16)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20, 32)}`;
}
