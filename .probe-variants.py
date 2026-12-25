import sys, pathlib
variant, src, web = sys.argv[1:]
s = (pathlib.Path(src)/"index.html").read_text()
if variant == "before":
    for line in ["    .vditor-preview { --ouro-indicator-shows: 0; }\n", "    html.ouro-scrolling .vditor-preview { --ouro-indicator-shows: 1; }\n"]:
        assert s.count(line) == 1
        s = s.replace(line, "")
(pathlib.Path(web)/"index.html").write_text(s)
