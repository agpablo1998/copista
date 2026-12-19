#!/usr/bin/env python3
"""Ground-truth validation for copista OCR.

Renders HTML fixtures with known content to PNG using headless Chrome (an
independent rendering path), runs `copista ocr` on each, and scores the output
against the known truth: table shape, cell-exact rate, and character accuracy.

Usage: validate.py <copista-binary> <work-dir> [--holdout | --languages | --styles | --styles-holdout | --symbols | --symbols-holdout | --symbols-holdout-b]
"""
import html, json, os, pathlib, re, subprocess, sys, unicodedata

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

BASE_CSS = """
body{margin:0;padding:24px;font:14px -apple-system,Helvetica,Arial,sans-serif;background:#fff;color:#111;width:fit-content}
table{border-collapse:collapse} td,th{padding:6px 14px;text-align:left} .num{text-align:right}
"""
STYLES = {
    "bordered": "td,th{border:1px solid #888}",
    "borderless": "th{border-bottom:2px solid #333;font-weight:600}",
    "zebra": "tr:nth-child(even){background:#f1f3f5} th{background:#dfe3e8}",
    "sheet": "td,th{border:1px solid #d0d0d0;font:12px Arial;padding:3px 8px} th{background:#f3f3f3;font-weight:400;text-align:center}",
    "dark": "body{background:#1e1e1e;color:#e6e6e6} td,th{border-bottom:1px solid #444}",
    "small": "td,th{border:1px solid #999;font-size:11px;padding:2px 6px}",
}

SALES = [
    ["Region", "Q1", "Q2", "Q3", "Total"],
    ["North", "1,250", "1,480", "1,615", "4,345"],
    ["South", "980", "1,020", "1,105", "3,105"],
    ["East", "2,310", "2,275", "2,490", "7,075"],
    ["West", "745", "810", "905", "2,460"],
]
INVENTARIO = [
    ["Código", "Descripción", "Cantidad", "Precio"],
    ["A-1042", "Tornillo hexagonal 8 mm", "350", "$0.45"],
    ["B-2210", "Arandela de presión", "1,200", "$0.08"],
    ["C-3307", "Válvula de compresión", "48", "$12.90"],
    ["D-4415", "Manguera hidráulica 2 m", "75", "$23.50"],
    ["E-5001", "Filtro de aceite", "160", "$7.25"],
]
PEOPLE = [
    ["Name", "Role", "City", "Start date"],
    ["Ana Morales", "Finance Manager", "San José", "2019-03-11"],
    ["Luis Herrera", "Warehouse Lead", "Cartago", "2021-07-01"],
    ["Marta Quesada", "Sales Analyst", "Heredia", "2023-01-16"],
]
WIDE = [["Month", "Revenue", "Cost", "Margin", "Units", "Returns", "Growth"]] + [
    [m, f"{12000 + i * 1375:,}", f"{7400 + i * 810:,}", f"{38 + i % 4}.{i}%", str(410 + i * 37), str(3 + i % 5), f"{2 + i % 3}.{(i * 7) % 10}%"]
    for i, m in enumerate(["January", "February", "March", "April", "May", "June", "July", "August"])
]
PROSE_EN = ("The quarterly review found that delivery times improved by 14 percent after the new "
            "routing schedule was introduced in March. Warehouse errors fell from 212 to 97, and "
            "customer complaints dropped for the third month in a row. The team recommends keeping "
            "the schedule through December and reviewing it again in January.")
PROSE_ES = ("El informe trimestral muestra que la facturación creció un 12 por ciento respecto al "
            "año anterior. Los gastos de operación bajaron después de la reorganización del almacén, "
            "y la señora Núñez pidió revisar los números de cada sucursal antes de la próxima reunión.")
LINES = ["Order #48213", "Ship to: 450 Maple Avenue, Suite 12", "Contact: ops@example.com", "Phone: +1 (555) 010-7788", "Total due: $1,284.50"]
BULLETS = ["Confirm the supplier quote", "Update the price list", "Send the summary to finance", "Schedule the follow-up call"]


def table_html(rows):
    def is_num(s):
        return bool(re.fullmatch(r"[$]?[\d,.]+%?", s))
    out = ["<table>"]
    for i, r in enumerate(rows):
        tag = "th" if i == 0 else "td"
        cells = "".join(f'<{tag} class="{"num" if is_num(c) and i else ""}">{html.escape(c)}</{tag}>' for c in r)
        out.append(f"<tr>{cells}</tr>")
    out.append("</table>")
    return "".join(out)


def fixtures():
    fx = []
    for style in ["bordered", "borderless", "zebra", "sheet", "dark", "small"]:
        for name, data in [("sales", SALES), ("inventario", INVENTARIO), ("people", PEOPLE)]:
            fx.append(dict(name=f"table_{style}_{name}", css=STYLES[style], body=table_html(data), tables=[data], text=None))
    fx.append(dict(name="table_wide_bordered", css=STYLES["bordered"], body=table_html(WIDE), tables=[WIDE], text=None))
    fx.append(dict(name="table_wide_zebra", css=STYLES["zebra"], body=table_html(WIDE), tables=[WIDE], text=None))
    fx.append(dict(name="prose_en", css="p{width:560px;line-height:1.5}", body=f"<p>{PROSE_EN}</p>", tables=[], text=PROSE_EN, single_block=True))
    fx.append(dict(name="prose_es", css="p{width:560px;line-height:1.5}", body=f"<p>{html.escape(PROSE_ES)}</p>", tables=[], text=PROSE_ES, single_block=True))
    fx.append(dict(name="prose_dark", css="body{background:#111;color:#eee} p{width:520px;line-height:1.5}", body=f"<p>{PROSE_EN}</p>", tables=[], text=PROSE_EN, single_block=True))
    fx.append(dict(name="lines", css="div{line-height:1.7}", body="".join(f"<div>{html.escape(l)}</div>" for l in LINES), tables=[], text="\n".join(LINES), keep_lines=True))
    fx.append(dict(name="code", css="pre{font:13px Menlo,monospace}", body="<pre>" + html.escape("def total(items):\n    return sum(i.price * i.qty for i in items)\n\nprint(total(cart))") + "</pre>", tables=[], text="def total(items):\nreturn sum(i.price * i.qty for i in items)\nprint(total(cart))", keep_lines=True))
    fx.append(dict(name="bullets", css="", body="<ul>" + "".join(f"<li>{b}</li>" for b in BULLETS) + "</ul>", tables=[], text="\n".join(BULLETS), keep_lines=True))
    fx.append(dict(name="single_word", css="body{padding:10px}", body="<span>Reconciliation</span>", tables=[], text="Reconciliation"))
    fx.append(dict(name="mixed", css=STYLES["bordered"] + "p{width:520px}",
                   body=f"<h2>Third quarter sales</h2><p>{PROSE_EN[:150]}</p>{table_html(SALES)}<p>Figures are in thousands of dollars.</p>",
                   tables=[SALES], text=None, styled=True, must_contain=["Third quarter sales", "Figures are in thousands of dollars."], order=["Third quarter sales", "| Region", "Figures are in thousands"]))
    return fx


ESTADO = [
    ["Concepto", "2024", "2025", "Variación"],
    ["Ingresos por ventas", "4,812,300", "5,390,150", "12.0%"],
    ["Costo de ventas", "(2,945,100)", "(3,201,480)", "8.7%"],
    ["Utilidad bruta", "1,867,200", "2,188,670", "17.2%"],
    ["Gastos administrativos", "(612,450)", "(655,900)", "7.1%"],
    ["Gastos financieros", "(88,730)", "(71,260)", "-19.7%"],
    ["Utilidad neta", "1,166,020", "1,461,510", "25.3%"],
]
GAPS = [
    ["Task", "Owner", "Due", "Status"],
    ["Close September books", "Diana", "Oct 4", "Done"],
    ["Bank reconciliation", "", "Oct 7", "In progress"],
    ["Vendor statement review", "Rafael", "", "Blocked"],
    ["Inventory count", "Sofia", "Oct 12", ""],
]
LONGCELL = [
    ["Supplier", "Notes", "Lead time"],
    ["Ferretería El Roble", "Delivers on Tuesdays and Fridays, minimum order of twenty boxes per shipment", "3 days"],
    ["Distribuidora Pacific", "Requires a purchase order signed by the area manager before dispatch", "10 days"],
    ["Aceros del Valle", "Prices are reviewed every quarter", "21 days"],
]
KV = [["Field", "Value"], ["Invoice", "FA-00918"], ["Customer", "Hotel Bahía Azul"], ["Date", "14/11/2026"], ["Subtotal", "$3,420.00"], ["Tax (13%)", "$444.60"], ["Total", "$3,864.60"]]
SKU = [["SKU", "Warehouse", "On hand"]] + [[f"FX-{1100 + i * 37}", w, str(q)] for i, (w, q) in enumerate(
    [("Alajuela", 18), ("Cartago", 240), ("Liberia", 7), ("Alajuela", 1320), ("Limón", 56), ("Cartago", 4), ("Liberia", 615), ("Limón", 93), ("Alajuela", 2), ("Cartago", 77)])]
PROSE2 = ("Payment terms were extended from thirty to forty-five days for the two largest accounts. "
          "The credit committee approved the change on 9 October, subject to a review of overdue "
          "balances at the end of each month. Any account above $25,000 needs a second signature.")
PROSE2_ES = ("La bodega de Limón recibió 340 cajas el martes y despachó 295 el jueves. Quedan pendientes "
             "cuarenta y cinco cajas que saldrán la próxima semana, según confirmó el señor Ramírez "
             "por teléfono esta mañana.")
STEPS = ["Export the ledger from the accounting system", "Match each payment against the bank statement", "Flag differences above fifty dollars", "Send the report before Friday"]


def holdout():
    fx = []
    fonts = {"serif": "body{font-family:Georgia,serif}", "verdana": "body{font-family:Verdana}", "mono": "body{font-family:Courier,monospace}", "sys": ""}
    plan = [("estado", ESTADO, "borderless", "serif"), ("estado", ESTADO, "sheet", "sys"), ("gaps", GAPS, "bordered", "verdana"),
            ("gaps", GAPS, "zebra", "sys"), ("longcell", LONGCELL, "bordered", "sys"), ("kv", KV, "borderless", "verdana"),
            ("kv", KV, "dark", "sys"), ("sku", SKU, "small", "mono"), ("sku", SKU, "zebra", "serif"), ("sku", SKU, "borderless", "sys")]
    for dsf in (2, 1):
        for name, data, style, font in plan:
            css = STYLES[style] + fonts[font] + ("td{max-width:260px}" if name == "longcell" else "")
            fx.append(dict(name=f"h_table_{name}_{style}_{font}_x{dsf}", css=css, body=table_html(data), tables=[data], text=None, dsf=dsf))
        fx.append(dict(name=f"h_prose_serif_x{dsf}", css="body{font:16px Georgia,serif} p{width:600px;line-height:1.6}", body=f"<p>{html.escape(PROSE2)}</p>", tables=[], text=PROSE2, single_block=True, dsf=dsf))
        fx.append(dict(name=f"h_prose_small_x{dsf}", css="body{font:12px Verdana} p{width:480px}", body=f"<p>{html.escape(PROSE2_ES)}</p>", tables=[], text=PROSE2_ES, single_block=True, dsf=dsf))
        fx.append(dict(name=f"h_steps_x{dsf}", css="", body="<ol>" + "".join(f"<li>{b}</li>" for b in STEPS) + "</ol>", tables=[], text="\n".join(STEPS), keep_lines=True, dsf=dsf))
        fx.append(dict(name=f"h_two_tables_x{dsf}", css=STYLES["bordered"] + "table{margin-bottom:28px}",
                       body=f"<h3>Invoice</h3>{table_html(KV)}<h3>Tasks</h3>{table_html(GAPS)}", tables=[KV, GAPS], text=None,
                       styled=True, must_contain=["Invoice", "Tasks"], order=["Invoice", "| Field", "Tasks", "| Task"], dsf=dsf))
    return fx


STYLE_TEXT = [
    "The audit found *three* issues that need attention before **the end of March** closing.",
    "Please note that **payment is due within thirty days** and that *late fees apply* after that.",
    "Our supplier, *Distribuidora Pacific,* confirmed the **new delivery schedule** for every branch.",
    "This is ***very important*** for the finance team and should not be *ignored* by anyone.",
    "El gerente pidió **revisar los inventarios** antes del *cierre mensual* de noviembre.",
]
STYLE_TABLE = [
    ["Account", "Budget", "Actual", "Comment"],
    ["Travel", "12,000", "13,450", "*over budget*"],
    ["Software", "8,500", "8,120", "renewal pending"],
    ["Training", "4,000", "2,300", "*postponed to Q2*"],
    ["**Total**", "**24,500**", "**23,870**", "**within target**"],
]


def md_words(md):
    """Markdown -> [(word, bold, italic)], reading emphasis markers at word edges."""
    out = []
    for raw in md.splitlines():
        cells = [raw]
        if raw.startswith("|"):
            cells = [c.strip() for c in re.split(r"(?<!\\)\|", raw.strip())[1:-1]]
            if all(re.fullmatch(r":?-+:?", c) for c in cells):
                continue
        for cell in cells:
            b = i = False
            for tok in cell.split():
                m = re.match(r"^(\*{1,3})(?=[^\s*])", tok)
                if m:
                    n = len(m.group(1)); tok = tok[n:]
                    b = b or n >= 2; i = i or n in (1, 3)
                m = re.search(r"(?<=[^\s*])(\*{1,3})$", tok)
                end = len(m.group(1)) if m else 0
                if m:
                    tok = tok[:-end]
                if tok and tok not in ("-",) and not re.fullmatch(r"\d+[.)]", tok):
                    out.append((tok, b, i))
                if end >= 2: b = False
                if end in (1, 3): i = False
    return out


def md_to_html(text):
    t = html.escape(text)
    t = re.sub(r"\*\*\*(.+?)\*\*\*", r"<b><i>\1</i></b>", t)
    t = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", t)
    return re.sub(r"\*(.+?)\*", r"<i>\1</i>", t)


STYLE_TEXT_H = [
    "Before signing, **check the delivery address** and the *estimated arrival date* on the order form.",
    "The warehouse in *Puntarenas* reported **two damaged pallets** during the morning inspection.",
    "Refunds are processed ***within five business days*** once the returned item has been received.",
    "La directora indicó que *el presupuesto aprobado* no incluye **gastos de transporte** ni seguros.",
    "Nothing in this paragraph is emphasised, which checks that plain text stays plain.",
    "**Reminder:** the monthly meeting moves to *Thursday afternoon* starting in February.",
]
STYLE_TABLE_H = [
    ["Item", "Status", "Owner", "Amount"],
    ["Hotel booking", "*pending approval*", "Laura", "1,840"],
    ["Flights", "confirmed", "Daniel", "2,310"],
    ["Car rental", "*cancelled by supplier*", "Laura", "460"],
    ["**Grand total**", "", "", "**4,610**"],
]


def style_fixtures(holdout=False):
    fx = []
    fonts = {"sys": "-apple-system", "arial": "Arial", "georgia": "Georgia,serif", "verdana": "Verdana", "times": "'Times New Roman',serif"}
    sizes, texts, table, tag, extra = (13, 16), STYLE_TEXT, STYLE_TABLE, "s", {"": ""}
    if holdout:
        fonts = {"helvneue": "'Helvetica Neue'", "trebuchet": "'Trebuchet MS'", "palatino": "Palatino,serif", "courier": "'Courier New',monospace", "tahoma": "Tahoma"}
        sizes, texts, table, tag = (14, 18), STYLE_TEXT_H, STYLE_TABLE_H, "sh"
        extra = {"": "", "_dark": "body{background:#1c1c1e;color:#f2f2f2}"}
    for dsf in (2, 1):
        for fname, fam in fonts.items():
            for size in sizes:
                for ename, ecss in extra.items():
                    if ename and size != sizes[0]:
                        continue
                    body = "".join(f"<p>{md_to_html(t)}</p>" for t in texts)
                    fx.append(dict(name=f"{tag}_prose_{fname}_{size}{ename}_x{dsf}", css=f"body{{font:{size}px {fam}}} p{{width:560px;line-height:1.5}}" + ecss, body=body,
                                   style_truth="\n".join(texts), dsf=dsf))
        for fname in list(fonts)[:1] + list(fonts)[2:3]:
            rows = "".join("<tr>" + "".join(f"<{'th' if r == 0 else 'td'}>{md_to_html(c)}</{'th' if r == 0 else 'td'}>" for c in row) + "</tr>" for r, row in enumerate(table))
            fx.append(dict(name=f"{tag}_table_{fname}_x{dsf}", css=STYLES["bordered"] + f"body{{font-family:{fonts[fname]}}}", body=f"<table>{rows}</table>",
                           style_truth="\n".join("| " + " | ".join(r) + " |" for r in table), dsf=dsf))
    return fx


def score_styles(binary, workdir, holdout=False):
    import difflib
    tot = dict(b_tp=0, b_fp=0, b_fn=0, i_tp=0, i_fp=0, i_fn=0, words=0, matched=0)
    for fx in style_fixtures(holdout):
        fx["body"] += MEASURE_JS
        png = render(fx, workdir)
        md = subprocess.run([binary, "ocr", png], capture_output=True, text=True, timeout=120).stdout
        open(os.path.join(workdir, fx["name"] + ".md"), "w").write(md)
        want, got = md_words(fx["style_truth"]), md_words(md)
        sm = difflib.SequenceMatcher(None, [w[0] for w in want], [g[0] for g in got], autojunk=False)
        loc = dict(b_tp=0, b_fp=0, b_fn=0, i_tp=0, i_fp=0, i_fn=0)
        matched = 0
        errs = []
        for a, b, n in sm.get_matching_blocks():
            for k in range(n):
                w, g = want[a + k], got[b + k]
                matched += 1
                for key, idx in (("b", 1), ("i", 2)):
                    if w[idx] and g[idx]: loc[key + "_tp"] += 1
                    elif g[idx]: loc[key + "_fp"] += 1; errs.append(f"+{key}:{w[0]}")
                    elif w[idx]: loc[key + "_fn"] += 1; errs.append(f"-{key}:{w[0]}")
        for k, v in loc.items(): tot[k] += v
        tot["words"] += len(want); tot["matched"] += matched
        print(("PASS " if not errs and matched == len(want) else "FAIL ") + fx["name"] + (f"  words {matched}/{len(want)}" if matched != len(want) else "") + ("  " + " ".join(errs[:10]) if errs else ""))
    def pr(tp, fp, fn):
        return f"precision {100 * tp / max(1, tp + fp):.1f}%  recall {100 * tp / max(1, tp + fn):.1f}%  (tp {tp}, fp {fp}, fn {fn})"
    print("\n== STYLE SUMMARY ==")
    print(f"words aligned: {tot['matched']}/{tot['words']}")
    print("bold:   " + pr(tot["b_tp"], tot["b_fp"], tot["b_fn"]))
    print("italic: " + pr(tot["i_tp"], tot["i_fp"], tot["i_fn"]))


LANG_TEXT = {
    "de": "Die Lieferung erfolgt innerhalb von fünf Werktagen. Bitte prüfen Sie die Rechnung sorgfältig und überweisen Sie den Betrag bis Freitag.",
    "fr": "La réunion est reportée à jeudi prochain. Veuillez confirmer votre présence auprès de l'équipe financière avant midi.",
    "pt": "O relatório mensal já está disponível. As vendas cresceram doze por cento em relação ao ano anterior.",
    "ru": "Отчёт за третий квартал готов. Продажи выросли на двенадцать процентов по сравнению с прошлым годом.",
    "ja": "第三四半期の報告書が完成しました。売上は前年と比べて十二パーセント増加しました。",
    "zh": "第三季度报告已经完成。销售额比去年同期增长了百分之十二。",
    "ko": "3분기 보고서가 완성되었습니다. 매출은 작년보다 12퍼센트 증가했습니다.",
    "ar": "تم الانتهاء من تقرير الربع الثالث. ارتفعت المبيعات بنسبة اثني عشر بالمئة مقارنة بالعام الماضي.",
}
LANG_TABLES = {
    "ru": [["Товар", "Количество", "Цена"], ["Молоко", "120", "85,50"], ["Хлеб", "340", "42,00"], ["Сыр", "56", "610,00"]],
    "ja": [["商品", "数量", "価格"], ["りんご", "120", "300"], ["みかん", "85", "250"], ["ぶどう", "40", "980"]],
    "de": [["Artikel", "Menge", "Preis"], ["Schrauben", "1.200", "0,45 €"], ["Dübel", "800", "0,12 €"], ["Müllsäcke", "60", "3,90 €"]],
}


def language_fixtures():
    fx = []
    for code, text in LANG_TEXT.items():
        fx.append(dict(name=f"l_prose_{code}", css="p{width:520px;line-height:1.6;font-size:15px}" + ("body{direction:rtl}" if code == "ar" else ""),
                       body=f"<p>{html.escape(text)}</p>", tables=[], text=text, nospace=code in ("ja", "zh")))
    for code, data in LANG_TABLES.items():
        fx.append(dict(name=f"l_table_{code}", css=STYLES["bordered"], body=table_html(data), tables=[data], text=None))
    return fx


# ---- Symbols and tables without ruling -------------------------------------------------
SYMBOLS = set("⌘⇧⌥⌃⏎↩⌫⌦⎋⇪←↑↓✓✔✗✘★☆≠±")
SHORTCUTS = [
    ["Shortcut", "What it does"],
    ["⇧⌘2", "Select a region, image goes to the clipboard only"],
    ["⌥⇧⌘2", "Select a region, image goes to the clipboard and is saved as a file"],
    ["⌥⇧⌘1", "Whole screen (the one under the pointer) goes to the clipboard"],
    ["⇧⌘1", "Select a region, text goes to the clipboard as Markdown, with tables, bold and italic"],
]
SYM_LINES = [
    "Press ⌘C to copy and ⌘V to paste.",
    "Use ⌃⌥⌘F for full screen, or ⇧⌘4 then Space.",
    "Keys: ⏎ Return, ⌫ Delete, ⎋ Escape, ⇪ Caps.",
    "Arrows: ← left, → right, ↑ up, ↓ down.",
    "Flow: Draft → Review → Done.",
    "Marks: ✓ passed, ✗ failed, ★ starred, • bullet.",
    "Math: 5 × 3 ≤ 20, 10 ÷ 2 ≥ 4, a ≠ b, ±2 °C, 50 €.",
]
MENU = [
    ["Action", "Shortcut"], ["New window", "⌘N"], ["Save as", "⇧⌘S"], ["Show inspector", "⌥⌘I"],
    ["Enter full screen", "⌃⌘F"], ["Delete item", "⌘⌫"], ["Move line up", "⌥↑"], ["Move line down", "⌥↓"],
]
PLANS = [
    ["Feature", "Free", "Pro", "Team"], ["Unlimited projects", "✗", "✓", "✓"], ["Priority support", "✗", "✗", "✓"],
    ["Offline mode", "✓", "✓", "✓"], ["Audit log", "✗", "✓", "✓"],
]
TEAMS = [
    ["Team", "Lead", "Members", "Budget"], ["Platform", "Dana Whitfield", "12", "$480,000"],
    ["Payments", "Omar Castellanos", "7", "$265,500"], ["Growth", "Yuki Tanabe", "9", "$310,250"],
    ["Support", "Priya Raman", "15", "$198,400"], ["Research", "Tomás Villalobos", "4", "$152,000"],
]
WRAP = [
    ["Setting", "Description"],
    ["Auto-save", "Saves the document every few seconds while you are typing in it"],
    ["Dark mode", "Switches the whole interface to a dark colour scheme at night"],
    ["Sync", "Keeps files identical across all of your signed-in devices"],
]
SYM_PROSE_H = ("Hold ⌥ and press ↑ or ↓ to move a line. Press ⌘⏎ to send, or ⎋ to cancel. "
               "Rating: ★★★☆☆. Tolerance is ±5 mm when x ≠ y.")
PLAIN_TRICKY = ["f(x) = x^2 + 3 × t - 1 for all t > 0", "Total: 4 x 250 = 1,000 units (+12% vs. last year)",
                "Tip: the first letter of 'Atlas' is A, not a caret", "Ratio 3:1, about 75% of the total (see table 2)"]
NO_RULES = {"none": "", "lines": "td,th{border-bottom:1px solid var(--rule)}", "grid": "td,th{border:1px solid var(--rule)}",
            "zebra": "tr:nth-child(even){background:var(--stripe)}"}
THEMES = {"light": "body{background:#fff;color:#222;--rule:#ddd;--stripe:#f1f3f5}",
          "dark": "body{background:#262624;color:#eee;--rule:#555;--stripe:#33332f}"}


def symbol_fixtures(holdout=False):
    fx = []
    def table(name, data, theme, rules, font, size, dsf, extra=""):
        css = THEMES[theme] + NO_RULES[rules] + f"body{{font:{size}px {font}}} td,th{{padding:8px 14px}}" + extra
        fx.append(dict(name=name, css=css, body=table_html(data), tables=[data], text=None, dsf=dsf, styled=True))
    def lines(name, rows, theme, font, size, dsf):
        css = THEMES[theme] + f"body{{font:{size}px {font}}} p{{margin:0 0 10px}}"
        fx.append(dict(name=name, css=css, body="".join(f"<p>{html.escape(r)}</p>" for r in rows), tables=[],
                       text="\n".join(rows), keep_lines=True, dsf=dsf, styled=True))
    system = "-apple-system,sans-serif"
    if not holdout:
        for theme in THEMES:
            for rules in ("none", "lines", "grid"):
                for dsf in (1, 2):
                    table(f"y_shortcuts_{theme}_{rules}_{dsf}x", SHORTCUTS, theme, rules, system, 15, dsf)
        lines("y_lines_2x", SYM_LINES, "light", system, 16, 2)
        lines("y_lines_1x", SYM_LINES, "light", system, 16, 1)
        return fx
    table("z_menu_helvetica_2x", MENU, "light", "none", "'Helvetica Neue',sans-serif", 14, 2)
    table("z_menu_georgia_dark_1x", MENU, "dark", "lines", "Georgia,serif", 16, 1)
    table("z_menu_menlo_dark_2x", MENU, "dark", "none", "Menlo,monospace", 13, 2)
    table("z_menu_arial_zebra_1x", MENU, "light", "zebra", "Arial,sans-serif", 18, 1)
    table("z_plans_light_2x", PLANS, "light", "none", system, 18, 2)
    table("z_plans_dark_2x", PLANS, "dark", "lines", "'Helvetica Neue',sans-serif", 16, 2)
    table("z_teams_dark_2x", TEAMS, "dark", "none", system, 14, 2)
    table("z_teams_light_1x", TEAMS, "light", "none", "Verdana,sans-serif", 13, 1)
    table("z_teams_zebra_dark_2x", TEAMS, "dark", "zebra", "Georgia,serif", 15, 2)
    table("z_wrap_dark_2x", WRAP, "dark", "none", system, 14, 2, "td:nth-child(2){width:260px}")
    table("z_wrap_light_1x", WRAP, "light", "none", "'Helvetica Neue',sans-serif", 15, 1, "td:nth-child(2){width:280px}")
    lines("z_prose_helvetica_2x", [SYM_PROSE_H], "light", "'Helvetica Neue',sans-serif", 15, 2)
    lines("z_prose_system_dark_1x", [SYM_PROSE_H], "dark", system, 17, 1)
    # Controls: no symbols and no table must come out of these.
    lines("z_plain_tricky_2x", PLAIN_TRICKY, "light", system, 15, 2)
    lines("z_plain_tricky_1x", PLAIN_TRICKY, "dark", "Georgia,serif", 14, 1)
    two = THEMES["light"] + "div{columns:2;column-gap:48px;width:640px;line-height:1.5}"
    fx.append(dict(name="z_two_column_prose", css=two, body=f"<div>{html.escape(PROSE_EN + ' ' + PROSE_ES)}</div>", tables=[],
                   text=None, must_contain=["routing schedule", "customer complaints", "señora Núñez"], dsf=2))
    return fx


# Second unseen set, written after the engine was adjusted against the first one.
GESTURES = [
    ["Gesture", "Keys"], ["Redo", "⇧⌘Z"], ["Delete word", "⌥⌫"], ["Next section", "⌃↓"], ["Send message", "⌘↩"],
    ["Go to start", "⌘←"], ["Paste plain", "⌥⇧⌘V"], ["Zoom to fit", "⌘0"],
]
TASKS = [
    ["Task", "Done", "Owner", "Rating"], ["Migrate database", "✓", "Elena", "★★★★☆"], ["Rotate API keys", "✗", "Marco", "★★☆☆☆"],
    ["Update runbook", "✓", "Sofía", "★★★★★"], ["Archive old logs", "✗", "Elena", "★★★☆☆"],
]
CITIES = [
    ["City", "Country", "Population", "Area km²", "Density"], ["Medellín", "Colombia", "2,569,000", "380", "6,760"],
    ["Guadalajara", "Mexico", "1,385,600", "151", "9,176"], ["Valparaíso", "Chile", "296,655", "402", "738"],
    ["Rosario", "Argentina", "1,193,605", "179", "6,668"], ["Arequipa", "Peru", "1,008,290", "69", "14,613"],
]
POLICY = [
    ["Rule", "What happens"],
    ["Late payment", "A reminder is sent after five days and a fee is added after thirty"],
    ["Refund", "Approved requests are paid back to the original card within a week"],
    ["Chargeback", "The order is frozen until the bank confirms who is liable for it"],
]
SYM_PROSE_B = ("Tap ⇧ twice, then press ⌥⌘V to paste without formatting. Use ← to go back and ↓ to open the list. "
               "The result ≠ the forecast, within ±0.5%.")
PLAIN_B = ["Issue #42 and #57 were closed; see PR #1038 for details.", "ATTENTION: All Items In Aisle A Are Final Sale",
           "It took 4 x 6 = 24 hours; temperature rose 3 °C (up 12%)."]
POEM = ["Short lines here", "do not make a table", "even when they", "sit in a column"]


def symbol_fixtures_b():
    fx = []
    def table(name, data, theme, rules, font, size, dsf, extra=""):
        css = THEMES[theme] + NO_RULES[rules] + f"body{{font:{size}px {font}}} td,th{{padding:7px 16px}}" + extra
        fx.append(dict(name=name, css=css, body=table_html(data), tables=[data], text=None, dsf=dsf, styled=True))
    def lines(name, rows, theme, font, size, dsf):
        css = THEMES[theme] + f"body{{font:{size}px {font}}} p{{margin:0 0 14px}}"
        fx.append(dict(name=name, css=css, body="".join(f"<p>{html.escape(r)}</p>" for r in rows), tables=[],
                       text="\n".join(rows), dsf=dsf, styled=True))
    system = "-apple-system,sans-serif"
    table("w_gestures_verdana_dark_2x", GESTURES, "dark", "none", "Verdana,sans-serif", 14, 2)
    table("w_gestures_trebuchet_1x", GESTURES, "light", "lines", "'Trebuchet MS',sans-serif", 15, 1)
    table("w_gestures_system_2x", GESTURES, "light", "none", system, 13, 2)
    table("w_gestures_courier_dark_2x", GESTURES, "dark", "zebra", "'Courier New',monospace", 15, 2)
    table("w_gestures_times_1x", GESTURES, "light", "none", "'Times New Roman',serif", 17, 1)
    table("w_tasks_trebuchet_2x", TASKS, "light", "none", "'Trebuchet MS',sans-serif", 20, 2)
    table("w_tasks_verdana_dark_2x", TASKS, "dark", "lines", "Verdana,sans-serif", 17, 2)
    table("w_cities_dark_1x", CITIES, "dark", "none", system, 14, 1)
    table("w_cities_trebuchet_2x", CITIES, "light", "none", "'Trebuchet MS',sans-serif", 13, 2)
    table("w_cities_georgia_dark_2x", CITIES, "dark", "none", "Georgia,serif", 16, 2)
    table("w_policy_top_dark_2x", POLICY, "dark", "none", system, 15, 2, "td{vertical-align:top} td:nth-child(2){width:300px}")
    table("w_policy_middle_light_2x", POLICY, "light", "none", "Verdana,sans-serif", 13, 2, "td:nth-child(2){width:300px}")
    table("w_policy_top_light_1x", POLICY, "light", "none", "Georgia,serif", 15, 1, "td{vertical-align:top} td:nth-child(2){width:290px}")
    lines("w_prose_verdana_2x", [SYM_PROSE_B], "light", "Verdana,sans-serif", 15, 2)
    lines("w_prose_georgia_1x", [SYM_PROSE_B], "light", "Georgia,serif", 18, 1)
    lines("w_prose_system_dark_2x", [SYM_PROSE_B], "dark", system, 14, 2)
    lines("w_plain_2x", PLAIN_B, "light", "'Helvetica Neue',sans-serif", 15, 2)
    lines("w_plain_dark_1x", PLAIN_B, "dark", "Verdana,sans-serif", 13, 1)
    lines("w_poem_2x", POEM, "light", "Georgia,serif", 16, 2)
    three = THEMES["dark"] + "div{columns:3;column-gap:40px;width:900px;line-height:1.45;font-size:13px}"
    fx.append(dict(name="w_three_column_prose", css=three, body=f"<div>{html.escape((PROSE_EN + ' ' + PROSE_ES) * 2)}</div>", tables=[],
                   text=None, must_contain=["routing schedule", "señora Núñez"], dsf=2))
    return fx


def render(fx, workdir):
    page = os.path.join(workdir, fx["name"] + ".html")
    png = os.path.join(workdir, fx["name"] + ".png")
    with open(page, "w") as f:
        f.write(f"<!doctype html><meta charset=utf-8><style>{BASE_CSS}{fx['css']}</style><body>{fx['body']}</body>")
    # Measure the content box so the image is cropped like a real region capture.
    size = subprocess.run(
        [CHROME, "--headless=new", "--disable-gpu", f"--user-data-dir={workdir}/chrome-profile", "--virtual-time-budget=2000",
         # A fixed window: otherwise Chrome reuses the size saved by the previous run and the page reflows.
         "--window-size=1600,1200", "--dump-dom", pathlib.Path(page).as_uri() + "#measure"], capture_output=True, text=True, timeout=90)
    w, h = 900, 700
    m = re.search(r'data-size="(\d+)x(\d+)"', size.stdout)
    if m:
        w, h = int(m.group(1)), int(m.group(2))
    subprocess.run(
        [CHROME, "--headless=new", "--disable-gpu", f"--user-data-dir={workdir}/chrome-profile", "--hide-scrollbars",
         f"--force-device-scale-factor={fx.get('dsf', 2)}", f"--window-size={w},{h}", f"--screenshot={png}", pathlib.Path(page).as_uri()],
        capture_output=True, timeout=90)
    return png


MEASURE_JS = "<script>if(location.hash=='#measure'){const r=document.body.getBoundingClientRect();document.body.setAttribute('data-size',Math.ceil(r.width)+'x'+Math.ceil(r.height))}</script>"


def norm(s):
    s = unicodedata.normalize("NFC", s)
    return re.sub(r"\s+", " ", s).strip()


def parse_tables(md):
    tables, cur = [], []
    for line in md.splitlines() + [""]:
        if line.startswith("|"):
            cells = [c.strip().replace("\\|", "|") for c in re.split(r"(?<!\\)\|", line.strip())[1:-1]]
            if all(re.fullmatch(r":?-+:?", c) for c in cells):
                continue
            cur.append(cells)
        elif cur:
            tables.append(cur)
            cur = []
    return tables


def lev(a, b):
    if a == b:
        return 0
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def main():
    # Chrome needs absolute paths, and file URLs with spaces escaped.
    binary, workdir = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
    if not os.path.exists(CHROME):
        sys.exit(f"Google Chrome is needed to render the test pages; not found at {CHROME}")
    if "--styles" in sys.argv or "--styles-holdout" in sys.argv:
        os.makedirs(workdir, exist_ok=True)
        return score_styles(binary, workdir, "--styles-holdout" in sys.argv)
    if "--symbols" in sys.argv or "--symbols-holdout" in sys.argv:
        chosen = symbol_fixtures("--symbols-holdout" in sys.argv)
    elif "--symbols-holdout-b" in sys.argv:
        chosen = symbol_fixtures_b()
    else:
        chosen = holdout() if "--holdout" in sys.argv else language_fixtures() if "--languages" in sys.argv else fixtures()
    sym_want = sym_got = sym_hit = 0
    os.makedirs(workdir, exist_ok=True)
    global BASE_CSS
    results, fails = [], []
    tot_cells = ok_cells = tot_chars = err_chars = 0
    for fx in chosen:
        fx["body"] += MEASURE_JS
        png = render(fx, workdir)
        if not os.path.exists(png):
            fails.append((fx["name"], "render failed"))
            continue
        run = subprocess.run([binary, "ocr", png], capture_output=True, text=True, timeout=120)
        md_raw = run.stdout.rstrip("\n")
        md = re.sub(r"(?<![\S])\*{1,3}(?=[^\s*])|(?<=[^\s*])\*{1,3}(?![\S])", "", md_raw)
        with open(os.path.join(workdir, fx["name"] + ".md"), "w") as f:
            f.write(md + "\n")
        problems = []
        truth = fx["text"] if fx.get("text") else " ".join(c for t in fx["tables"] for r in t for c in r)
        want_syms = [c for c in truth if c in SYMBOLS]
        got_syms = [c for c in md if c in SYMBOLS]
        hit = sum(min(want_syms.count(c), got_syms.count(c)) for c in set(want_syms))
        sym_want += len(want_syms); sym_got += len(got_syms); sym_hit += hit
        if len(got_syms) > hit:
            problems.append(f"invented symbols: {len(got_syms) - hit}")
        if md != md_raw and not fx.get("styled"):
            problems.append("false emphasis: " + " ".join(re.findall(r"\*{1,3}[^*|]+\*{1,3}", md_raw)[:5]))
        got_tables = parse_tables(md)
        if len(got_tables) != len(fx["tables"]):
            problems.append(f"tables: expected {len(fx['tables'])}, got {len(got_tables)}")
        for want, got in zip(fx["tables"], got_tables):
            shape_w, shape_g = (len(want), len(want[0])), (len(got), max(map(len, got)))
            if shape_w != shape_g:
                problems.append(f"shape: expected {shape_w}, got {shape_g}")
            for r, row in enumerate(want):
                for c, cell in enumerate(row):
                    tot_cells += 1
                    g = got[r][c] if r < len(got) and c < len(got[r]) else None
                    if g is not None and norm(g) == norm(cell):
                        ok_cells += 1
                    else:
                        problems.append(f"cell[{r}][{c}]: expected {cell!r}, got {g!r}")
        if not fx["tables"] and fx.get("text") is not None:
            got_text = re.sub(r"(?m)^(- |\d+[.)] |• )", "", md)
            want_n, got_n = norm(fx["text"]), norm(got_text)
            if fx.get("nospace"):
                want_n, got_n = want_n.replace(" ", ""), got_n.replace(" ", "")
            d = lev(want_n, got_n)
            tot_chars += len(want_n)
            err_chars += d
            if d:
                problems.append(f"text: {d} char edits of {len(want_n)}: got {got_n!r}")
            if fx.get("single_block") and "\n" in md.strip():
                problems.append("wrapped prose was not re-joined into one paragraph")
            if fx.get("keep_lines"):
                want_lines = [norm(l) for l in fx["text"].splitlines()]
                got_lines = [norm(l) for l in got_text.splitlines() if l.strip()]
                if len(want_lines) != len(got_lines):
                    problems.append(f"line breaks: expected {len(want_lines)} lines, got {len(got_lines)}")
        for s in fx.get("must_contain", []):
            if norm(s) not in norm(md):
                problems.append(f"missing text: {s!r}")
        if fx.get("order"):
            pos = [md.find(s) for s in fx["order"]]
            if -1 in pos or pos != sorted(pos):
                problems.append(f"reading order wrong: {pos}")
        results.append((fx["name"], problems))
        print(("PASS " if not problems else "FAIL ") + fx["name"])
        for p in problems[:6]:
            print("     " + p)
    n_pass = sum(1 for _, p in results if not p)
    print("\n== SUMMARY ==")
    print(f"fixtures passed: {n_pass}/{len(results)}")
    if tot_cells:
        print(f"table cells exact: {ok_cells}/{tot_cells} = {100 * ok_cells / tot_cells:.2f}%")
    if tot_chars:
        print(f"prose char accuracy: {100 * (1 - err_chars / tot_chars):.2f}% ({err_chars} edits / {tot_chars} chars)")
    print(f"symbols: {sym_hit}/{sym_want} found, {sym_got - sym_hit} invented")
    for name, why in fails:
        print(f"ERROR {name}: {why}")
    sys.exit(0 if n_pass == len(results) and not fails else 1)


if __name__ == "__main__":
    main()
