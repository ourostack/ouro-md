import sys, shutil, pathlib
variant, src, web = sys.argv[1:]
src, web = pathlib.Path(src), pathlib.Path(web)
html, js = (src/"index.html").read_text(), (src/"bridge.js").read_text()
def r(s, a, b):
    assert s.count(a) == 1, a
    return s.replace(a, b)
if variant != "now":
    html = r(html, "html.ouro-scrolling .vditor-preview::-webkit-scrollbar-thumb {", ".vditor-preview.ouro-scrolling::-webkit-scrollbar-thumb {")
    js = r(js, """    document.documentElement.classList.add("ouro-scrolling");
""", """    document.documentElement.classList.add("ouro-scrolling");
    var pane = document.querySelector(".vditor-preview");
    if (pane) { pane.classList.add("ouro-scrolling"); }
""")
    js = r(js, """      document.documentElement.classList.remove("ouro-scrolling");
""", """      document.documentElement.classList.remove("ouro-scrolling");
      if (pane) { pane.classList.remove("ouro-scrolling"); }
""")
if variant == "property":
    html = r(html, "  body { min-height: 100vh; }", "  .vditor-preview { --ouro-scrolling: 0; }\n  .vditor-preview.ouro-scrolling { --ouro-scrolling: 1; }\n  body { min-height: 100vh; }")
(web/"index.html").write_text(html); (web/"bridge.js").write_text(js)
