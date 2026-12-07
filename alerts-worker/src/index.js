// Cloudflare Worker: sends new EduPage timetable changes for one group to an ntfy topic.
// iOS gives the sideloaded app no instant push and EduPage blocks GitHub's servers,
// so this runs on Cloudflare every 2 minutes (wrangler.toml). The parsing follows the
// app's Shared/Substitutions.swift.

const BASE = "https://valteh.edupage.org";
const NEXT_DAY_HOUR = 17; // like the app: from 17:00 only the next school day matters
const KEEP_DAYS = 14;

const ENTITIES = { "&nbsp;": " ", "&quot;": '"', "&#039;": "'", "&#39;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&" };

export function clean(html) {
  let s = html.replace(/<[^>]+>/g, "");
  s = s.replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)));
  for (const [from, to] of Object.entries(ENTITIES)) s = s.split(from).join(to);
  return s.replace(/\s+/g, " ").trim();
}

/** [{group, first, last, text}] from EduPage's substitutions HTML. */
export function parse(page) {
  const entries = [];
  const headerRe = /class="header"[^>]*>([\s\S]*?)<\/div>/;
  const rowRe = /class="row([^"]*)"[^>]*>(?:<div class="period"[^>]*>([\s\S]*?)<\/div>)?<div class="info"[^>]*>([\s\S]*?)<\/div>/g;
  for (const section of page.split('class="section').slice(1)) {
    const header = headerRe.exec(section);
    if (!header) continue;
    const group = clean(header[1]);
    for (const row of section.matchAll(rowRe)) {
      const text = clean(row[3]);
      if (!text) continue;
      const numbers = (clean(row[2] ?? "").match(/\d+/g) ?? []).map(Number);
      entries.push({ group, first: numbers[0] ?? null, last: numbers.at(-1) ?? null, text });
    }
  }
  return entries;
}

export function matches(header, name, short) {
  const h = header.trim().toLowerCase();
  name = name.trim().toLowerCase();
  short = short.trim().toLowerCase();
  return h === name || h === short || (short !== "" && h.endsWith(" " + short));
}

/** The first " - " outside brackets: subjects like "(Svešval. I (B2) - angļu val.)" contain one. */
function mainSeparator(text) {
  let depth = 0;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (ch === "(") depth++;
    else if (ch === ")") depth = Math.max(0, depth - 1);
    else if (depth === 0 && text.startsWith(" - ", i)) return i;
  }
  return -1;
}

function unwrap(s) {
  s = s.trim();
  if (s.startsWith("(") && s.endsWith(")")) s = s.slice(1, -1);
  return s.trim();
}

/** The change in plain words, e.g. "Angļu valoda → Programmēšana, kab. 213. → V115.". */
export function summary(text) {
  let head = text, items = [];
  const added = text.indexOf(" - Added");
  const cut = added >= 0 ? added : mainSeparator(text);
  if (cut >= 0) {
    head = text.slice(0, cut);
    items = text.slice(cut + (added >= 0 ? " - Added".length : 3)).split(", ");
  }
  let prefix = "";
  const group = head.match(/^\s*\d+\.\s*grupa:\s*/);
  if (group) {
    prefix = group[0].trim() + " ";
    head = head.slice(group[0].length);
  }
  const pair = (s) => {
    const i = s.indexOf("➔");
    return i < 0 ? [null, unwrap(s)] : [unwrap(s.slice(0, i)), unwrap(s.slice(i + 1))];
  };
  const value = (labels) => {
    for (const item of items) for (const label of labels) if (item.startsWith(label)) return pair(item.slice(label.length));
    return null;
  };
  const subject = pair(head);
  const teacher = value(["Aizvietošana:", "Skolotājs:"]);
  const room = value(["Mainīt kabinetu:", "Kabinets:"]);
  const parts = [];
  let note = items.find((i) => i.includes("nenotiek")) ?? (text.includes("nenotiek") ? "stunda nenotiek" : null);
  if (added >= 0 || text.includes("Pievienot")) {
    parts.push(`pievienota ${subject[1]}`);
    if (teacher) parts.push(teacher[1]);
    if (room) parts.push(`kab. ${room[1]}`);
  } else if (note !== null) {
    note = unwrap(note);
    parts.push(note === "stunda nenotiek" ? `${subject[1]} nenotiek` : `${subject[1]}: ${note}`);
  } else {
    parts.push(subject[0] ? `${subject[0]} → ${subject[1]}` : subject[1]);
    if (teacher?.[0]) parts.push(`${teacher[0]} → ${teacher[1]}`);
    if (room?.[0]) parts.push(`kab. ${room[0]} → ${room[1]}`);
  }
  return prefix + parts.join(", ");
}

export function periodText(first, last) {
  if (first === null) return "Visa diena";
  return last === null || last === first ? `${first}.` : `${first}.–${last}.`;
}

/** Date and hour in Riga, whatever the server's clock zone. */
export function rigaNow(date = new Date()) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat("en-CA", {
    timeZone: "Europe/Riga", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", hourCycle: "h23",
  }).formatToParts(date).map((p) => [p.type, p.value]));
  return { day: `${parts.year}-${parts.month}-${parts.day}`, hour: Number(parts.hour) };
}

function addDays(iso, n) {
  const d = new Date(iso + "T12:00:00Z");
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
const weekday = (iso) => (new Date(iso + "T12:00:00Z").getUTCDay() + 6) % 7; // Monday = 0

function schoolDay(iso) {
  while (weekday(iso) >= 5) iso = addDays(iso, 1);
  return iso;
}

/** Today until 17:00, and the next school day. */
export function datesToCheck(now) {
  const dates = weekday(now.day) < 5 && now.hour < NEXT_DAY_HOUR ? [now.day] : [];
  const next = schoolDay(addDays(now.day, 1));
  if (!dates.includes(next)) dates.push(next);
  return dates;
}

function dayLabel(iso, now) {
  if (iso === now.day) return "Šodien";
  if (iso === addDays(now.day, 1)) return "Rīt";
  return ["Pirmdien", "Otrdien", "Trešdien", "Ceturtdien", "Piektdien", "Sestdien", "Svētdien"][weekday(iso)];
}

/** Messages for changes not yet in `seen`, and the updated seen list (kept 14 days). */
export function newAlerts(entriesByDay, seen, name, short, now) {
  const messages = [], current = new Set();
  for (const [day, entries] of Object.entries(entriesByDay)) {
    const fresh = [];
    for (const e of entries) {
      if (!matches(e.group, name, short)) continue;
      const key = `${day}|${e.first}-${e.last}|${e.text}`;
      current.add(key);
      if (!seen.has(key)) fresh.push(e.first === null ? summary(e.text) : `${periodText(e.first, e.last)} st.: ${summary(e.text)}`);
    }
    if (fresh.length) {
      const more = fresh.length > 6 ? `\n+ vēl ${fresh.length - 6}` : "";
      messages.push({ title: `Stundu izmaiņas · ${dayLabel(day, now)}`, message: fresh.slice(0, 6).join("\n") + more });
    }
  }
  const cutoff = addDays(now.day, -KEEP_DAYS);
  const kept = [...new Set([...seen, ...current])].filter((k) => k.slice(0, 10) >= cutoff).sort();
  return { messages, kept };
}

async function edupage() {
  const page = await fetch(BASE + "/timetable/view.php");
  if (!page.ok) throw new Error(`EduPage page: HTTP ${page.status}`);
  const cookie = page.headers.getSetCookie().map((c) => c.split(";")[0]).join("; ");
  const token = (await page.text()).match(/gsechash\s*[:=]\s*["']([^"']+)/)?.[1];
  if (!token) throw new Error("EduPage page has no gsechash");
  return async (day) => {
    const res = await fetch(BASE + "/substitution/server/viewer.js?__func=getSubstViewerDayDataHtml", {
      method: "POST",
      headers: { "Content-Type": "application/json; charset=utf-8", Cookie: cookie },
      body: JSON.stringify({ __args: [null, { date: day, mode: "classes" }], __gsh: token }),
    });
    const result = (await res.json()).r;
    if (typeof result !== "string") throw new Error("EduPage returned no changes page");
    return parse(result);
  };
}

/** ntfy.sh limits by IP, and Workers share IPs, so a 429 is common: retry a few times. A send that
 *  still fails throws, the seen list is not saved, and the next scheduled run sends it again. */
async function send(topic, { title, message }) {
  const body = JSON.stringify({ topic, title, message, tags: ["calendar"], click: BASE + "/substitution/" });
  for (let attempt = 1; ; attempt++) {
    const res = await fetch("https://ntfy.sh/", { method: "POST", headers: { "Content-Type": "application/json" }, body });
    if (res.ok) return;
    if (res.status !== 429 || attempt === 4) throw new Error(`ntfy: HTTP ${res.status}`);
    await new Promise((r) => setTimeout(r, 1500 * attempt));
  }
}

/** One check. `dry` reports what would be sent without sending or saving. */
async function run(env, dry) {
  const now = rigaNow();
  const stored = await env.STATE.get("seen", "json");
  const seen = new Set(stored ?? []);
  const substitutions = await edupage();
  const days = {};
  for (const day of datesToCheck(now)) days[day] = await substitutions(day);
  const { messages, kept } = newAlerts(days, seen, env.GROUP_NAME, env.GROUP_SHORT, now);
  // The first run only records what is there, so old changes are not announced.
  if (!dry && stored !== null) for (const m of messages) await send(env.NTFY_TOPIC, m);
  // KV allows 1000 free writes a day: write only when the list changed.
  if (!dry && JSON.stringify(kept) !== JSON.stringify(stored)) await env.STATE.put("seen", JSON.stringify(kept));
  return { checked: Object.keys(days), entries: Object.fromEntries(Object.entries(days).map(([d, e]) => [d, e.length])),
           firstRun: stored === null, messages };
}

export default {
  async scheduled(_event, env, ctx) {
    ctx.waitUntil(run(env, false));
  },
  // GET /check?key=<ntfy topic>: a dry run that shows what the next check would send.
  // Add &send=1 to run a real check now, without waiting for the schedule.
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname !== "/check" || url.searchParams.get("key") !== env.NTFY_TOPIC) return new Response("Not found", { status: 404 });
    try {
      return Response.json(await run(env, url.searchParams.get("send") !== "1"));
    } catch (error) {
      return Response.json({ error: String(error) }, { status: 502 });
    }
  },
};
