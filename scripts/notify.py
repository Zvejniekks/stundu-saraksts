"""Sends new EduPage timetable changes for one group to an ntfy topic.

GitHub Actions runs this every 10 minutes (.github/workflows/notify.yml). iOS gives
the sideloaded app no instant push, so the ntfy app delivers these instead.
Mirrors the app's Shared/Substitutions.swift parsing; same EduPage requests.
Standard library only.
"""
import datetime as dt
import html
import json
import os
import re
import sys
import urllib.request
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

BASE = "https://valteh.edupage.org"
try:
    RIGA = ZoneInfo("Europe/Riga")
except ZoneInfoNotFoundError:  # shortcut: Windows without tzdata gets winter time only; CI runners have tzdata
    RIGA = dt.timezone(dt.timedelta(hours=2))
NEXT_DAY_HOUR = 17  # like the app: from 17:00 only the next school day matters


def clean(text):
    text = html.unescape(re.sub(r"<[^>]+>", "", text))
    return re.sub(r"\s+", " ", text).strip()


def parse(page):
    """[(group, first_period, last_period, text)] from the substitutions HTML."""
    entries = []
    header_re = re.compile(r'class="header"[^>]*>(.*?)</div>', re.S)
    row_re = re.compile(r'class="row([^"]*)"[^>]*>(?:<div class="period"[^>]*>(.*?)</div>)?<div class="info"[^>]*>(.*?)</div>', re.S)
    for section in page.split('class="section')[1:]:
        header = header_re.search(section)
        if not header:
            continue
        group = clean(header.group(1))
        for row in row_re.finditer(section):
            text = clean(row.group(3))
            if not text:
                continue
            numbers = [int(n) for n in re.findall(r"\d+", clean(row.group(2) or ""))]
            entries.append((group, numbers[0] if numbers else None, numbers[-1] if numbers else None, text))
    return entries


def matches(header, name, short):
    h = header.strip().lower()
    name, short = name.strip().lower(), short.strip().lower()
    return h in (name, short) or (short and h.endswith(" " + short))


def main_separator(text):
    """The first " - " outside brackets: subjects like "(Svešval. I (B2) - angļu val.)" contain one."""
    depth = 0
    for i, ch in enumerate(text):
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth = max(0, depth - 1)
        elif depth == 0 and text.startswith(" - ", i):
            return i
    return None


def unwrap(s):
    s = s.strip()
    if s.startswith("(") and s.endswith(")"):
        s = s[1:-1]
    return s.strip()


def summary(text):
    """The change in plain words, same rules as SubstitutionEntry.summary in the app."""
    head, items = text, []
    added = text.find(" - Added")
    cut = added if added >= 0 else main_separator(text)
    if cut is not None:
        head = text[:cut]
        items = text[cut + 3:].split(", ") if added < 0 else text[cut + len(" - Added"):].split(", ")
    prefix = ""
    m = re.match(r"^\s*\d+\.\s*grupa:\s*", head)
    if m:
        prefix = m.group(0).strip() + " "
        head = head[m.end():]

    def pair(s):
        if "➔" not in s:
            return None, unwrap(s)
        old, new = s.split("➔", 1)
        return unwrap(old), unwrap(new)

    def value(labels):
        for item in items:
            for label in labels:
                if item.startswith(label):
                    return pair(item[len(label):])
        return None

    subject = pair(head)
    teacher = value(["Aizvietošana:", "Skolotājs:"])
    room = value(["Mainīt kabinetu:", "Kabinets:"])
    parts = []
    note = next((i for i in items if "nenotiek" in i), "stunda nenotiek" if "nenotiek" in text else None)
    if added >= 0 or "Pievienot" in text:
        parts.append(f"pievienota {subject[1]}")
        if teacher:
            parts.append(teacher[1])
        if room:
            parts.append(f"kab. {room[1]}")
    elif note is not None:
        note = unwrap(note)
        parts.append(f"{subject[1]} nenotiek" if note == "stunda nenotiek" else f"{subject[1]}: {note}")
    else:
        parts.append(f"{subject[0]} → {subject[1]}" if subject[0] else subject[1])
        if teacher and teacher[0]:
            parts.append(f"{teacher[0]} → {teacher[1]}")
        if room and room[0]:
            parts.append(f"kab. {room[0]} → {room[1]}")
    return prefix + ", ".join(parts)


def period_text(first, last):
    if first is None:
        return "Visa diena"
    return f"{first}." if last in (None, first) else f"{first}.–{last}."


def school_day(day):
    while day.weekday() >= 5:
        day += dt.timedelta(days=1)
    return day


def dates_to_check(now):
    """Today until 17:00, and the next school day."""
    today = now.date()
    dates = [today] if today.weekday() < 5 and now.hour < NEXT_DAY_HOUR else []
    following = school_day(today + dt.timedelta(days=1))
    if following not in dates:
        dates.append(following)
    return dates


def day_label(day, now):
    if day == now.date():
        return "Šodien"
    if day == now.date() + dt.timedelta(days=1):
        return "Rīt"
    return ["Pirmdien", "Otrdien", "Trešdien", "Ceturtdien", "Piektdien", "Sestdien", "Svētdien"][day.weekday()]


class EduPage:
    def __init__(self):
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor())
        page = self.opener.open(BASE + "/timetable/view.php", timeout=20).read().decode("utf-8", "replace")
        token = re.search(r"""gsechash\s*[:=]\s*["']([^"']+)""", page)
        if not token:
            raise RuntimeError("EduPage page has no gsechash")
        self.token = token.group(1)

    def substitutions(self, day):
        body = json.dumps({"__args": [None, {"date": day.isoformat(), "mode": "classes"}], "__gsh": self.token}).encode()
        request = urllib.request.Request(BASE + "/substitution/server/viewer.js?__func=getSubstViewerDayDataHtml",
                                         data=body, headers={"Content-Type": "application/json; charset=utf-8"})
        result = json.load(self.opener.open(request, timeout=20)).get("r")
        if not isinstance(result, str):
            raise RuntimeError("EduPage returned no changes page")
        return parse(result)


def new_alerts(entries_by_day, seen, name, short, now):
    """Messages for changes not in `seen`, and the updated seen set (kept 14 days)."""
    messages, current = [], set()
    for day, entries in entries_by_day.items():
        fresh = []
        for group, first, last, text in entries:
            if not matches(group, name, short):
                continue
            key = f"{day.isoformat()}|{first}-{last}|{text}"
            current.add(key)
            if key not in seen:
                fresh.append(f"{period_text(first, last)} st.: {summary(text)}" if first is not None else summary(text))
        if fresh:
            body = "\n".join(fresh[:6]) + (f"\n+ vēl {len(fresh) - 6}" if len(fresh) > 6 else "")
            messages.append((f"Stundu izmaiņas · {day_label(day, now)}", body))
    cutoff = (now.date() - dt.timedelta(days=14)).isoformat()
    kept = {k for k in seen | current if k[:10] >= cutoff}
    return messages, kept


def send(topic, title, message):
    payload = json.dumps({"topic": topic, "title": title, "message": message, "tags": ["calendar"],
                          "click": "https://valteh.edupage.org/substitution/"}).encode()
    urllib.request.urlopen(urllib.request.Request("https://ntfy.sh/", data=payload,
                                                  headers={"Content-Type": "application/json"}), timeout=20).read()


def main():
    topic = os.environ["NTFY_TOPIC"]
    name, short = os.environ.get("GROUP_NAME", "2.k. 31.grupa"), os.environ.get("GROUP_SHORT", "31.grupa")
    state_file = os.environ.get("STATE_FILE", "ntfy-state/seen.json")
    now = dt.datetime.now(RIGA)
    first_run = not os.path.exists(state_file)
    seen = set() if first_run else set(json.load(open(state_file, encoding="utf-8")))
    client = EduPage()
    days = {day: client.substitutions(day) for day in dates_to_check(now)}
    messages, kept = new_alerts(days, seen, name, short, now)
    if first_run:
        print(f"First run: remembering {len(kept)} current changes without notifying.")
    else:
        for title, body in messages:
            send(topic, title, body)
            print(f"Sent: {title}")
    os.makedirs(os.path.dirname(state_file) or ".", exist_ok=True)
    json.dump(sorted(kept), open(state_file, "w", encoding="utf-8"), ensure_ascii=False)
    print(f"Checked {', '.join(d.isoformat() for d in days)}; {len(messages)} new.")


if __name__ == "__main__":
    sys.exit(main())
