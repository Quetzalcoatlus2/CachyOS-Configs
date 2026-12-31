#!/usr/bin/env python3
# Waybar calendar/clock module.
#
# Waybar treats a custom script without an interval as a continuous script and
# reads one JSON update per line.  The seconds label changes every second, but
# the calendar grid and world clock only change once a minute, so keep the
# process alive and rebuild the expensive markup only when the minute rolls
# over.  This replaces a full Python start-up (and calendar build) every second.
import calendar
import datetime
import json
import os
import re
import sys
import time
from zoneinfo import ZoneInfo

MONTH_NAMES = [
    "", "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
]

WORLD_CLOCK_HUBS = [
    ("Honolulu", "Pacific/Honolulu"), ("Los Angeles", "America/Los_Angeles"),
    ("Chicago", "America/Chicago"), ("New York", "America/New_York"),
    ("Buenos Aires", "America/Argentina/Buenos_Aires"), ("São Paulo", "America/Sao_Paulo"),
    ("Lisbon", "Europe/Lisbon"), ("London", "Europe/London"),
    ("Brussels", "Europe/Brussels"), ("Bucharest", "Europe/Bucharest"),
    ("Cairo", "Africa/Cairo"), ("Istanbul", "Europe/Istanbul"),
    ("Dubai", "Asia/Dubai"), ("Karachi", "Asia/Karachi"),
    ("Bangkok", "Asia/Bangkok"), ("Jakarta", "Asia/Jakarta"),
    ("Beijing", "Asia/Shanghai"), ("Hong Kong", "Asia/Hong_Kong"),
    ("Perth", "Australia/Perth"), ("Singapore", "Asia/Singapore"),
    ("Taipei", "Asia/Taipei"), ("Seoul", "Asia/Seoul"),
    ("Tokyo", "Asia/Tokyo"), ("Sydney", "Australia/Sydney"),
]


def compact_markup(markup):
    # GTK3 tooltips wrap the label at 70 characters.  The 4x3 calendar grid
    # and the world clock are wider than that, so make visible spaces
    # non-breaking to preserve the monospace alignment.  Blank lines are
    # dropped so the complete tooltip fits on screen.
    parts = re.split(r"(<[^>]+>)", markup)
    markup = "".join(
        part if part.startswith("<") else part.replace(" ", "\u00a0")
        for part in parts
    )
    return "\n".join(line for line in markup.split("\n") if line.strip())


def get_easter(year):
    a = year % 19
    b = year // 100
    c = year % 100
    d = b // 4
    e = b % 4
    f = (b + 8) // 25
    g = (b - f + 1) // 3
    h = (19 * a + b - d - g + 15) % 30
    i = c // 4
    k = c % 4
    l = (32 + 2 * e + 2 * i - h - k) % 7
    m = (a + 11 * h + 22 * l) // 451
    month = (h + l - 7 * m + 114) // 31
    day = ((h + l - 7 * m + 114) % 31) + 1
    return datetime.date(year, month, day)


def get_belgian_holidays(year):
    easter = get_easter(year)
    return {
        datetime.date(year, 1, 1): "New Year's Day (Nieuwjaar)",
        easter + datetime.timedelta(days=1): "Easter Monday (Paasmaandag)",
        datetime.date(year, 5, 1): "Labour Day (Dag van de Arbeid)",
        easter + datetime.timedelta(days=39): "Ascension Day (O.L.V. Hemelvaart)",
        easter + datetime.timedelta(days=50): "Whit Monday (Pinkstermaandag)",
        datetime.date(year, 7, 21): "Belgian National Day (Nationale feestdag)",
        datetime.date(year, 8, 15): "Assumption of Mary (Hemelvaart)",
        datetime.date(year, 11, 1): "All Saints' Day (Allerheiligen)",
        datetime.date(year, 11, 11): "Armistice Day (Wapenstilstand)",
        datetime.date(year, 12, 25): "Christmas Day (Kerstmis)",
    }


def frame(content, is_current):
    edge = "<span color='#00e5ff'>│</span>" if is_current else " "
    return edge + content + edge


def rule(left, right, is_current):
    if not is_current:
        return " " * 26
    return f"<span color='#00e5ff'>{left}{'─' * 24}{right}</span>"


def build_tooltip(now):
    today = now.date()
    year = now.year
    current_iso_week = today.isocalendar()[1]
    holidays = get_belgian_holidays(year)
    # At the end of December also list next year's public holidays so the
    # upcoming 1 January appears instead of an empty future section.
    display_holidays = holidays
    if today.month == 12:
        next_year_holidays = get_belgian_holidays(year + 1)
        january_first = datetime.date(year + 1, 1, 1)
        if january_first in next_year_holidays:
            display_holidays = dict(holidays)
            # Avoid showing the same title twice: drop this year's already
            # passed 1 January and list next year's upcoming one instead.
            display_holidays.pop(datetime.date(year, 1, 1), None)
            display_holidays[january_first] = next_year_holidays[january_first]

    lines = []
    # Total line width is 78 characters (3 columns of 26: 24-char grid plus a 1-char edge each side)
    lines.append(f"<span color='#ffead3'><b>{'Year ' + str(year):^78}</b></span>")
    lines.append("")

    weekday_header = "<span color='#99ffdd'>Wk</span>  <span color='#ffcc66'>Mo Tu We Th Fr Sa Su</span>"

    for row in range(3):
        m_start = row * 4 + 1
        months = [m_start, m_start + 1, m_start + 2, m_start + 3]
        month_weeks = [calendar.monthcalendar(year, m) for m in months]
        max_weeks = max(len(w) for w in month_weeks)

        # Each month is a column; the current month is boxed
        columns = []
        for m_idx, m in enumerate(months):
            is_current = year == today.year and m == today.month
            column = [
                rule("┌", "┐", is_current),
                frame(f"<span color='#ffead3'><b>{MONTH_NAMES[m]:^24}</b></span>", is_current),
                frame(weekday_header, is_current),
            ]

            weeks = month_weeks[m_idx]
            for w_idx in range(max_weeks):
                if w_idx >= len(weeks):
                    column.append(frame(" " * 24, is_current))
                    continue

                days = weeks[w_idx]
                first_day = next(d for d in days if d != 0)
                w_num = datetime.date(year, m, first_day).isocalendar()[1]

                # Highlight the current active week
                if is_current and w_num == current_iso_week:
                    w_tag = f"<span color='#ff6699'><b>W{w_num:02d}</b></span> "
                else:
                    w_tag = f"<span color='#99ffdd'>W{w_num:02d}</span> "

                formatted_days = []
                for d in days:
                    if d == 0:
                        formatted_days.append("  ")
                    else:
                        d_date = datetime.date(year, m, d)
                        if d_date == today:
                            formatted_days.append(f"<span color='#ff6699'><b><u>{d:02d}</u></b></span>")
                        elif d_date in holidays:
                            formatted_days.append(f"<span color='#99ffdd'><b>{d:02d}</b></span>")
                        else:
                            formatted_days.append(f"<span color='#ecc6d9'>{d:02d}</span>")
                column.append(frame(w_tag + " ".join(formatted_days), is_current))

            column.append(rule("└", "┘", is_current))
            columns.append(column)

        for line_idx in range(len(columns[0])):
            lines.append("".join(column[line_idx] for column in columns))
        lines.append("")

    # Belgian public holidays list
    lines.append("<span color='#99ffdd'><b>Belgian Public Holidays:</b></span>")
    next_holiday_marked = False
    for h_date in sorted(display_holidays.keys()):
        h_title = display_holidays[h_date]
        d_str = h_date.strftime("%d %b")
        if h_date < today:
            lines.append(f"<span color='#6c7086'>• {d_str}: {h_title}</span>")
        elif not next_holiday_marked and h_date >= today:
            diff = (h_date - today).days
            lines.append(f"<span color='#fab387'><b>▶ {d_str}: {h_title} (in {diff}d)</b></span>")
            next_holiday_marked = True
        else:
            lines.append(f"<span color='#cdd6f4'>• {d_str}: {h_title}</span>")

    lines.append("")
    lines.append("<span color='#99ffdd'>■</span> Holiday   <span color='#ff6699'>■</span> Today")

    tooltip_title = f"🕒 {now.strftime('%A %d %B %Y, %H:%M')}"
    tooltip = (
        "<tt><small>"
        + f"<span color='#ffead3'><b>{tooltip_title}</b></span>\n"
        + "\n".join(lines)
        + "</small></tt>"
    )

    # Centre the year heading and put the holiday list into two columns.
    # The upcoming-holiday marker uses ▶, which can occupy two glyph cells in
    # the tooltip font; count it as two cells so the second column stays
    # aligned with the other rows.
    def vis_len(text):
        plain_text = re.sub(r"<[^>]+>", "", text)
        return len(plain_text) + plain_text.count("▶")
    t_lines = tooltip.split("\n")
    cal_w = max((vis_len(l) for l in t_lines if "Mo Tu We" in l or "January" in l), default=104)

    for i, line in enumerate(t_lines[:5]):
        plain = re.sub(r"<[^>]+>", "", line).strip()
        if "202" in plain and len(plain) <= 12:
            prefix = "<tt><small>" if line.startswith("<tt><small>") else ""
            t_lines[i] = f"{prefix}<span color='#ffead3'><b>{plain.center(cal_w)}</b></span>"
            break

    hol_idx = [i for i, line in enumerate(t_lines) if "• " in line or "▶ " in line]
    if len(hol_idx) >= 2:
        h_items = [t_lines[i] for i in hol_idx]
        mid = (len(h_items) + 1) // 2
        left, right = h_items[:mid], h_items[mid:]
        col1_w = max(vis_len(x) for x in left) + 6
        paired = []
        for r in range(mid):
            l_item = left[r]
            pad = " " * max(2, col1_w - vis_len(l_item))
            if r < len(right):
                paired.append(f"{l_item}{pad}{right[r]}")
            else:
                paired.append(l_item)
        t_lines[hol_idx[0]:hol_idx[-1] + 1] = paired

    tooltip = "\n".join(t_lines)

    # World clock, appended inside the <tt><small> block.
    utc = datetime.datetime.now(datetime.timezone.utc)
    resolved = []
    for city, tz in WORLD_CLOCK_HUBS:
        d = utc.astimezone(ZoneInfo(tz))
        off = int(d.utcoffset().total_seconds())
        sgn = "+" if off >= 0 else "-"
        h, rem = divmod(abs(off), 3600)
        m = rem // 60
        ustr = f"UTC{sgn}{h}" + (f":{m:02d}" if m else "")
        resolved.append((off, city, f"{d:%H:%M}", ustr))

    resolved.sort(key=lambda x: (x[0], x[1]))
    n_rows = 6
    cols_data = [resolved[i * n_rows:(i + 1) * n_rows] for i in range(4)]
    col_specs = [
        (max(len(x[1]) for x in col), max(len(x[3]) for x in col))
        for col in cols_data
    ]

    wc = ["\n\n<span color='#ffead3'><b>WORLD CLOCK</b></span>"]
    for r in range(n_rows):
        row_cells = []
        for c in range(4):
            off, city, tstr, ustr = cols_data[c][r]
            cw, uw = col_specs[c]
            c_pad = city.ljust(cw).replace(" ", "\u00a0")
            u_pad = ustr.ljust(uw).replace(" ", "\u00a0")
            row_cells.append(
                f"<span color='#ecc6d9'>{c_pad}</span>\u00a0"
                f"<span color='#99ffdd'><b>{tstr}</b></span>\u00a0"
                f"<span color='#ffcc66'>{u_pad}</span>"
            )
        wc.append("   ".join(row_cells))
    block = "\n".join(wc)
    if tooltip.endswith("</small></tt>"):
        tooltip = tooltip[:-13] + block + "</small></tt>"
    else:
        tooltip += block
    return compact_markup(tooltip)


def display_text(now):
    return (
        f"<span font_features='tnum'>🕒{now.strftime('%H:%M:%S')} "
        f"{now.strftime('%a%d%b')}W{now.isocalendar()[1]}</span>"
    )


def main():
    parent = os.getppid()
    current_minute = None
    tooltip = ""

    while True:
        now = datetime.datetime.now()
        if os.getppid() != parent:
            return

        minute = now.strftime("%Y-%m-%d %H:%M")
        if minute != current_minute:
            current_minute = minute
            try:
                tooltip = build_tooltip(now)
            except Exception as exc:  # keep the clock alive if one build fails
                print(f"calendar-belgium: {exc}", file=sys.stderr, flush=True)

        payload = {
            "text": display_text(now),
            "tooltip": tooltip,
            "class": "custom-calendar",
        }
        try:
            sys.stdout.write(json.dumps(payload) + "\n")
            sys.stdout.flush()
        except (BrokenPipeError, OSError):
            # Waybar closed the pipe (reload or shutdown); skip the interpreter's
            # final flush so it cannot raise a second BrokenPipeError.
            try:
                sys.stdout.close()
            except OSError:
                pass
            os._exit(0)

        # Wake on the next wall-clock second so the seconds label stays in step.
        delay = 1.0 - (time.time() % 1.0)
        time.sleep(delay if delay > 0.05 else 0.05)


if __name__ == "__main__":
    main()
