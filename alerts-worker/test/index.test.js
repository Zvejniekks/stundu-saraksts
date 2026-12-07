import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { parse, matches, summary, datesToCheck, newAlerts, rigaNow } from "../src/index.js";

const page = readFileSync(new URL("../../Tests/Fixtures/substitutions-2026-11-05.html", import.meta.url), "utf8");
const entries = parse(page);

test("reads the real page for 31.grupa", () => {
  const own = entries.filter((e) => matches(e.group, "2.k. 31.grupa", "31.grupa"));
  assert.equal(own.length, 1);
  assert.deepEqual([own[0].first, own[0].last], [5, 5]);
});

test("summaries match the app", () => {
  const cases = {
    "(Iniciatīva un uzņēmējdarb. (1.l.)) ➔ Programmas izstrādes process - Aizvietošana: (Kobiaka Ilze) ➔ Uškāns Kaspars, Mainīt kabinetu: (104.) ➔ V115., Priekšmeta maiņa":
      "Iniciatīva un uzņēmējdarb. (1.l.) → Programmas izstrādes process, Kobiaka Ilze → Uškāns Kaspars, kab. 104. → V115.",
    "Noliktavu darbība un kravu uzglabāšana - (Brigmane Rūta), (224.), stunda nenotiek":
      "Noliktavu darbība un kravu uzglabāšana nenotiek",
    "Sociālās zin. un vēsture - Skolotājs: Šamšele Agita, 2.pusgr. stunda notiek; 1.pusgr. stunda nenotiek":
      "Sociālās zin. un vēsture: 2.pusgr. stunda notiek; 1.pusgr. stunda nenotiek",
    "2.grupa: Svešval. I (B2) - angļu val. - Added, Skolotājs: Sorochynska Olha, Kabinets: 310., 2.pusgr. Pievienota mācību stunda":
      "2.grupa: pievienota Svešval. I (B2) - angļu val., Sorochynska Olha, kab. 310.",
    "Lokšņu liekšana un ciršana - Skolotājs: Beriņš Roberts, Mainīt kabinetu: (225.) ➔ Metālapstr. lab., Kabinetas maiņa":
      "Lokšņu liekšana un ciršana, kab. 225. → Metālapstr. lab.",
  };
  for (const [text, expected] of Object.entries(cases)) assert.equal(summary(text), expected);
});

test("dates to check", () => {
  assert.deepEqual(datesToCheck({ day: "2026-12-08", hour: 10 }), ["2026-12-08", "2026-12-09"]);
  assert.deepEqual(datesToCheck({ day: "2026-12-11", hour: 18 }), ["2026-12-14"]);
  assert.deepEqual(datesToCheck({ day: "2026-12-12", hour: 9 }), ["2026-12-14"]);
});

test("Riga time, not UTC", () => {
  assert.deepEqual(rigaNow(new Date("2026-12-07T22:30:00Z")), { day: "2026-12-08", hour: 0 });
  assert.deepEqual(rigaNow(new Date("2026-07-01T14:00:00Z")), { day: "2026-07-01", hour: 17 });
});

test("only new changes are sent, old ones dropped after 14 days", () => {
  const now = { day: "2026-11-05", hour: 9 };
  const first = newAlerts({ "2026-11-05": entries }, new Set(), "2.k. 31.grupa", "31.grupa", now);
  assert.equal(first.messages.length, 1);
  assert.equal(first.messages[0].title, "Stundu izmaiņas · Šodien");
  assert.ok(first.messages[0].message.startsWith("5. st.: Iniciatīva"));
  const again = newAlerts({ "2026-11-05": entries }, new Set(first.kept), "2.k. 31.grupa", "31.grupa", now);
  assert.deepEqual(again.messages, []);
  assert.deepEqual(again.kept, first.kept);
  const later = newAlerts({}, new Set(first.kept), "2.k. 31.grupa", "31.grupa", { day: "2026-11-30", hour: 9 });
  assert.deepEqual(later.kept, []);
});
