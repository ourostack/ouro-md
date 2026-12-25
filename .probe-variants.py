import sys, pathlib
variant, src, web = sys.argv[1:]
src, web = pathlib.Path(src), pathlib.Path(web)
html, js = (src/"index.html").read_text(), (src/"bridge.js").read_text()
def r(s, a, b):
    assert s.count(a) == 1, a
    return s.replace(a, b)
if variant != "now":
    html = r(html, "html.ouro-scrolling .vditor-preview::-webkit-scrollbar-thumb {", ".vditor-preview.ouro-scrolling::-webkit-scrollbar-thumb {")
    js = r(js, '''    document.documentElement.classList.add("ouro-scrolling");
''', '''    document.documentElement.classList.add("ouro-scrolling");
    var pane = document.querySelector(".vditor-preview");
    if (pane) { pane.classList.add("ouro-scrolling"); }
''')
    js = r(js, '''      document.documentElement.classList.remove("ouro-scrolling");
''', '''      document.documentElement.classList.remove("ouro-scrolling");
      if (pane) { pane.classList.remove("ouro-scrolling"); }
''')
end = "  body { min-height: 100vh; }"
extra = {"property": "  .vditor-preview { --s: 0; }\n  .vditor-preview.ouro-scrolling { --s: 1; }\n",
         "outline": "  .vditor-preview { outline: 0 solid transparent; }\n  .vditor-preview.ouro-scrolling { outline: 0 solid rgba(0,0,0,.01); }\n",
         "width": "  .vditor-preview.ouro-scrolling::-webkit-scrollbar { width: 12.5px; }\n"}.get(variant)
if extra: html = r(html, end, extra + end)
(web/"index.html").write_text(html); (web/"bridge.js").write_text(js)
