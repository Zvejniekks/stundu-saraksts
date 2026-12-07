import datetime as dt
import os
import unittest

import notify

FIXTURE = os.path.join(os.path.dirname(__file__), "..", "Tests", "Fixtures", "substitutions-2026-11-05.html")


class NotifyTests(unittest.TestCase):
    def setUp(self):
        with open(FIXTURE, encoding="utf-8") as f:
            self.entries = notify.parse(f.read())

    def test_parses_real_page_for_group_31(self):
        own = [e for e in self.entries if notify.matches(e[0], "2.k. 31.grupa", "31.grupa")]
        self.assertEqual(len(own), 1)
        self.assertEqual(own[0][1:3], (5, 5))

    def test_summaries_match_the_app(self):
        cases = {
            "(Iniciatīva un uzņēmējdarb. (1.l.)) ➔ Programmas izstrādes process - Aizvietošana: (Kobiaka Ilze) ➔ Uškāns Kaspars, Mainīt kabinetu: (104.) ➔ V115., Priekšmeta maiņa":
                "Iniciatīva un uzņēmējdarb. (1.l.) → Programmas izstrādes process, Kobiaka Ilze → Uškāns Kaspars, kab. 104. → V115.",
            "Noliktavu darbība un kravu uzglabāšana - (Brigmane Rūta), (224.), stunda nenotiek":
                "Noliktavu darbība un kravu uzglabāšana nenotiek",
            "2.grupa: Svešval. I (B2) - angļu val. - Added, Skolotājs: Sorochynska Olha, Kabinets: 310., 2.pusgr. Pievienota mācību stunda":
                "2.grupa: pievienota Svešval. I (B2) - angļu val., Sorochynska Olha, kab. 310.",
            "Lokšņu liekšana un ciršana - Skolotājs: Beriņš Roberts, Mainīt kabinetu: (225.) ➔ Metālapstr. lab., Kabinetas maiņa":
                "Lokšņu liekšana un ciršana, kab. 225. → Metālapstr. lab.",
        }
        for text, expected in cases.items():
            self.assertEqual(notify.summary(text), expected)

    def test_dates_to_check(self):
        riga = notify.RIGA
        tuesday_morning = dt.datetime(2026, 12, 8, 10, 0, tzinfo=riga)
        self.assertEqual(notify.dates_to_check(tuesday_morning), [dt.date(2026, 12, 8), dt.date(2026, 12, 9)])
        friday_evening = dt.datetime(2026, 12, 11, 18, 0, tzinfo=riga)
        self.assertEqual(notify.dates_to_check(friday_evening), [dt.date(2026, 12, 14)])

    def test_only_new_changes_are_sent(self):
        now = dt.datetime(2026, 11, 5, 9, 0, tzinfo=notify.RIGA)
        days = {dt.date(2026, 11, 5): self.entries}
        messages, seen = notify.new_alerts(days, set(), "2.k. 31.grupa", "31.grupa", now)
        self.assertEqual(len(messages), 1)
        self.assertEqual(messages[0][0], "Stundu izmaiņas · Šodien")
        self.assertTrue(messages[0][1].startswith("5. st.: Iniciatīva"))
        again, _ = notify.new_alerts(days, seen, "2.k. 31.grupa", "31.grupa", now)
        self.assertEqual(again, [])
        later = dt.datetime(2026, 11, 30, 9, 0, tzinfo=notify.RIGA)
        _, pruned = notify.new_alerts({}, seen, "2.k. 31.grupa", "31.grupa", later)
        self.assertEqual(pruned, set(), "entries older than 14 days are dropped")


if __name__ == "__main__":
    unittest.main()
