# cells.py saved FILE: the last cell of the Swift row, as written. cells.py html FILE: each last cell of an exported page, as words.
import re, sys
from html.parser import HTMLParser
text = open(sys.argv[2], encoding="utf-8").read()
if sys.argv[1] == "saved":
    print((re.findall(r"^\| Swift +\| (.*?) *\|$", text, re.M) or ["NO ROW"])[-1])
else:
    class P(HTMLParser):
        rows, cell, tags = [], None, []
        def handle_starttag(self, t, a):
            if t == "tr": self.rows.append([])
            elif t == "td": self.cell = ""
            elif self.cell is not None and t in ("br", "strong", "em", "b", "i", "code", "sub"): self.cell += f"<{t}>"
        def handle_endtag(self, t):
            if t == "td" and self.cell is not None: self.rows[-1].append(self.cell); self.cell = None
            elif self.cell is not None and t in ("strong", "em", "b", "i", "code", "sub"): self.cell += f"</{t}>"
        def handle_data(self, d):
            if self.cell is not None: self.cell += d
    p = P(); p.feed(text)
    for r in p.rows:
        if r: print(r[-1].replace("\u200b", "").strip("\n"))
