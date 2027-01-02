const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const { test } = require("node:test");

// The editor's own Markdown engine, so what the normal view writes here is what it writes in the app. `bridge.js` guards
// a few of its conversions, which `EditingKeepsTheRestTests` covers.
const web = path.join(__dirname, "../Sources/OuroMD/web");
global.window = global;
for (const file of ["vditor/dist/js/lute/lute.min.js", "change-marks.js", "keep-lines.js"]) {
  vm.runInThisContext(fs.readFileSync(path.join(web, file), "utf8"));
}
const lute = Lute.New();
lute.SetFootnotes(true);
lute.SetGFMAutoLink(true);
lute.SetVditorIR(true);
const written = (text) => lute.VditorIRDOM2Md(lute.Md2VditorIRDOM(text));
const { tidy, create } = window.OuroKeepLines;
const squash = (text) => tidy(text).replace(/(^[ \t>]*\n)+/gm, "\n").trimEnd();

let checks = 0;
const write = (text) => { checks += 1; return written(text); };
// What's saved when `from` becomes `to` in the normal view.
function edit(file, from, to) {
  const base = written(file);
  assert.ok(tidy(base).includes(from), `${JSON.stringify(from)} isn't in ${JSON.stringify(tidy(base))}`);
  return create(file, base, write)(written(tidy(base).replace(from, to)));
}
function only(file, from, to) {
  const base = written(file);
  assert.ok(base.includes(from), `${JSON.stringify(from)} isn't in ${JSON.stringify(base)}`);
  assert.equal(create(file, base, write)(base.replace(from, to)), file.replace(from, to));
}

const one = "First line.\n\n| a \\| b | c |\n| --- | --- |\n| d | e |\n";
const files = {
  one,
  two: one + "\nMiddle words\n\n| f | g |\n| :-- | --: |\n| long cell | k |\n\nLast words\n",
  quote: "First line.\n\n> Quoted words.\n>\n> | a | b |\n> | --- | --- |\n> | dd | e |\n\nLast words\n",
  "quote without spaces": "First line.\n\n>| a | b |\n>|---|---|\n>| dd | e |\n",
  list: "First line.\n\n- item\n\n  | a | b |\n  | --- | --- |\n  | dd | e |\n\nLast words\n",
  aligned: "First line.\n\n| Boat  | Colour |\n| :---- | ------ |\n| Swift | Green  |\n",
  "uneven spacing": "First line.\n\n|  a|b  |\n|-|:-:|\n| dd   | e|\n",
  "no outer bars": "First line.\n\na | b\n--- | ---\ndd | e\n",
  "short and long rows": "First line.\n\n| a | b |\n|---|---|\n| c |\n| d | e | f |\n",
  "no line end": "First line.\n\n| a | b |\n| --- | --- |\n| dd | e |",
  "front matter": "---\ntitle: x\n---\n\nFirst line.\n\n| a | b |\n| --- | --- |\n| dd | e |\n",
  "everything else": "First line.\n\n\n\n* one\n    * deeper\n\n1. a\n1. b\n\nTitle\n===\n***\nhard  \nbreak\n\n[1]: https://e.com \"Title\"\n\nLast words\n",
};

for (const [name, file] of Object.entries(files)) {
  test(`${name}: nothing edited, or a paragraph edited, leaves every other line`, () => {
    assert.equal(create(file, written(file), write)(written(file)), file);
    only(file, "First line.", "First line.X");
    if (file.includes("Last words")) { only(file, "Last words", "Last words, more"); }
  });
}

test("a paragraph is saved without reading the document again", () => {
  checks = 0;
  only(files.two, "Middle words", "Middle wordsX");
  assert.equal(checks, 0);
});

test("words beside a table in the same quote or list", () => {
  only(files.quote, "Quoted words.", "Quoted words, more.");
  only(files.list, "- item", "- itemX");
});

test("a cell edited changes its own row, with the table's own spacing", () => {
  assert.equal(edit(files.two, "| e |", "| eX |"), files.two.replace("| e |", "| eX |"));
  const bars = "| a | b |\n| --- | --- |\n| c | long |\n| d | e |\n";
  assert.equal(edit(bars, "| d | e    |", "| dX | e |"), bars.replace("| d |", "| dX |"));
  assert.equal(edit(files.two, "| k |", "| a longer one |").replace("| a longer one |", "| k |"), files.two);
  assert.equal(edit(files.aligned, "Green ", "Greens"), files.aligned.replace("Green ", "Greens"));
  only(files["uneven spacing"], "First line.", "First.");
});

test("a row added, a row deleted and a table deleted", () => {
  assert.equal(edit(one, "| d ", "| new | row |\n| d "), one.replace("| d ", "| new | row |\n| d "));
  const rows = "| a | b |\n| --- | --- |\n| dd | e |\n| ff | g |\n";
  assert.equal(edit(rows, "| dd | e |\n", ""), rows.replace("| dd | e |\n", ""));
  assert.equal(edit(files.two, tidy(written(one)).split("\n\n")[1].trimEnd() + "\n\n", ""), files.two.replace(one.split("\n\n")[1] + "\n", ""));
});

test("a new column or another alignment is kept", () => {
  assert.match(edit("| a | b |\n| --- | --- |\n| c | d |\n", "| a | b |\n| --- | --- |\n| c | d |", "| a | b | n |\n| --- | --- | --- |\n| c | d | m |"),
    /^\| a \| b \| n \|\n\| -+ \| -+ \| -+ \|\n\| c \| d \| m \|\n$/);
  assert.match(edit("| a | b |\n| --- | --- |\n| c | d |\n", "| --- | --- |", "| :-: | --- |"), /\| :-+: \| -+ \|/);
});

test("an edited list whose indents the normal view changes stays one list", () => {
  const list = "Words\n\n1. a\n    - b\n    - c\n\n| a | b |\n| --- | --- |\n| dd | e |\n";
  const saved = edit(list, "- c", "- cX");
  assert.equal(squash(written(saved)), squash(written(list.replace("- c", "- cX"))));
  assert.ok(saved.endsWith("| a | b |\n| --- | --- |\n| dd | e |\n"), saved);
});

test("words added at the end of a file with no line end stay a paragraph of their own", () => {
  const file = files["no line end"].replace("| dd | e |", "| dd | e |\n\nLast");
  assert.equal(create(file, written(file), write)(written(file) + "\nNew\n").trimEnd(), file + "\n\nNew");
});

test("a heading that becomes words doesn't join the paragraph under it", () => {
  assert.match(edit("# Head\nbody\n", "# Head", "Head"), /^Head\n\nbody/);
});

test("deleting everything leaves nothing", () => {
  for (const file of Object.values(files)) { assert.equal(create(file, written(file), write)("").trim(), ""); }
});

test("a link's address and a footnote stay where they are, though the editor moves them to the end", () => {
  const file = "First line.\n\nSee [one][1] and[^n].\n\n[1]: https://e.com \"Title\"\n\nMiddle\n\n[^n]: note\n\n    more of it\n\nLast words\n";
  const base = written(file);
  assert.equal(base, "First line.\n\nSee [one][1] and[^n].\n\n[1]: https://e.com\nMiddle\n\n[^n]: note\n    \n    more of it\n    \nLast words\n");
  // What Vditor has after a letter typed in the first line.
  const moved = "First line.X\n\nSee [one][1] and[^n].\n\nMiddle\n\nLast words\n\n[1]: https://e.com\n[^n]: note\n    \n    more of it\n";
  assert.equal(create(file, base, write)(moved), file.replace("First line.", "First line.X"));
  assert.ok(!create(file, base, write)(base.replace("[1]: https://e.com\n", "")).includes("[1]: "), "deleted");
});

test("an edited address stays in its place, and one in a list isn't written twice", () => {
  const file = "See [one][1].\n\n[1]: https://e.com\n\nLast words\n";
  assert.equal(create(file, written(file), write)("See [one][1].\n\nLast words\n\n[1]: https://e.comX\n"), file.replace("e.com", "e.comX"));
  const list = "- item\n\n  [1]: a\n\nSee [one][1].\n\nLast words\n";
  assert.equal(create(list, written(list), write)("- itemX\n\nSee [one][1].\n\nLast words\n\n[1]: a\n[1]: a\n"), list.replace("item", "itemX"));
});

// What Vditor has once `from` became `to`: it moves every address and footnote to the end.
function vditorEdit(file, from, to) {
  const base = written(file), blocks = [];
  const rest = base.replace(/^\[(?:\^\d|\d)\]:.*\n(?: {4}.*\n)*/gm, (block, at) => {
    if (/(?:<pre>|<!--|\$\$|text)\n$/.test(base.slice(0, at))) { return block; }
    blocks.push(block.trimEnd());
    return "";
  });
  const mark = "\n\nnotes below\n\n", [words, notes] = (rest.trimEnd() + mark + blocks.join("\n") + "\n").replace(from, to).split(mark);
  const now = written(words).trimEnd() + "\n\n" + notes;
  return create(file, base, write)(now);
}

test("an address or footnote never lands in the block beside it", () => {
  const blocks = { "first line\nsecond line": ["first line", "second line"], "first": ["first"], "- one\n- two": ["one", "two"],
    "- one\n\n  more\n- two": ["one", "more", "two"], "> one\n> two": ["one", "two"], "# Head\n\nbody": ["Head", "body"],
    "first\n\n\"Hello there\"": ["first", "Hello"], "1. aa\n1. bb": ["aa", "bb"], "```\ncode\n```": ["code"] };
  for (const [block, words] of Object.entries(blocks)) {
    for (const start of ["See [a][1].\n\n[1]: https://e.com \"T\"\n\n", "See[^1].\n\n[^1]: note words\n\n"]) {
      for (const end of ["\n\nThe end\n", "\n"]) {
        const file = start + block + end;
        for (const word of words) { assert.equal(vditorEdit(file, word, word + "Q"), file.replace(word, word + "Q")); }
        // Both neighbours at once, as Replace All does.
        const both = (text) => text.replace("See", "Now").replace(words[0], words[0] + "Q");
        assert.equal(vditorEdit(file, /^[^]*$/, both), both(file));
      }
    }
  }
});

test("several addresses each go back to their own place, and the first of two alike stays first", () => {
  for (const second of ["[2]: https://f.com", "[1]: https://f.com"]) {
    const file = `See [a][1].\n\n[1]: https://e.com\n\nmid\n\n${second}\n\nlast\n`;
    for (const word of ["See", "mid", "last"]) { assert.equal(vditorEdit(file, word, word + "Q"), file.replace(word, word + "Q")); }
  }
});

test("an address or footnote stays in its quote or list, once, with its latest text", () => {
  const cases = [
    // The file, what Vditor writes after the edit, and what's saved.
    ["See [a][l]\n\n> quo\n>\n> [l]: u \"T\"\n", "SeeQ [a][l]\n\n> quo\n\n[l]: u \"T\"\n", ["See", "SeeQ"]],
    ["See [a][l]\n\n> quo\n>\n> [l]: u \"T\"\n", "See [a][l]\n\n> quoQ\n\n[l]: u \"T\"\n[l]: u \"T\"\n", ["quo", "quoQ"]],
    ["- one\n\n  [l]: u\n- two\n\nend [a][l]\n", "- one\n- twoQ\n\nend [a][l]\n\n[l]: u\n[l]: u\n", ["two", "twoQ"]],
    ["W[^n]\n\n> quo\n>\n> [^n]: note\n\nend\n", "W[^n]\n\n> quo\n\nend\n\n[^n]: noteQ\n    \n[^n]: note\n", ["note", "noteQ"]],
    ["W[^n]\n\n> quo\n>\n> [^n]: note\n", "W[^n]\n\n> quo\n\n[^n]: noteQ\n    \n[^n]: note\n", ["note", "noteQ"]],
  ];
  for (const [file, now, [from, to]] of cases) { assert.equal(create(file, written(file), write)(now), file.replace(from, to)); }
});

test("addresses and footnotes keep their order, and one right above a line stays above it", () => {
  const both = "[^n]: note\n\n[l]: u\n";
  assert.equal(create(both, written(both), write)("[l]: u\n[^n]: noteQ\n"), both.replace("note", "noteQ"));
  const above = "[1]: u\nbody\n\nend\n";
  assert.equal(create(above, written(above), write)("bodyQ\n\nend\n\n[1]: u\n"), above.replace("body", "bodyQ"));
  assert.equal(create(above, written(above), write)("body\n\nendQ\n\n[1]: u\n"), above.replace("end", "endQ"));
});

test("an address or footnote right below another block is never lost or doubled", () => {
  for (const top of ["## Links", "aa", "aa\nbb", "- aa\n- bb", "> aa", "---\nt: x\n---", "Title\n==="]) {
    for (const gap of ["\n", "\n\n"]) {
      for (const block of ["[^1]: one", "[^1]: one\n[^2]: two", "[1]: https://e.com", "[1]: https://e.com\n[2]: https://f.com"]) {
        // Right below a paragraph, a list or a quote, an address is only words.
        if (gap === "\n" && block.startsWith("[1]") && /(?:^|\n)(?:- |> )?(?:aa|bb)$/.test(top)) { continue; }
        const file = `Words [a][1] and[^1].\n\n${top}${gap}${block}\n\n## More\n\nend\n`;
        for (const word of ["Words", "aa", "bb", "Links", "Title", "More", "end", "one"].filter((word) => file.includes(word))) {
          assert.equal(vditorEdit(file, word, word + "Q"), file.replace(word, word + "Q"), JSON.stringify([file, word]));
        }
      }
    }
  }
});

test("a save never loses or doubles words, whatever the editor hands over", () => {
  const file = "See [a][1].\n\n## Links\n[1]: https://e.com\n\n- one\n\n\n- two\n\nend\n", keep = create(file, written(file), write);
  const words = (text) => text.toLowerCase().match(/[a-z]+/g).sort().join(" ");
  for (const now of ["## Links\n\nend\n", "end\n\nSee [a][1].\n", "[1]: https://e.com\n\n- two\n- one\n", "one\n\none\n\ntwo\n", "See\n\n- end\n- end\n\n## More\n"]) {
    assert.equal(words(keep(now)), words(now));
  }
});

test("text that only looks like an address isn't one", () => {
  for (const example of ["<pre>\n[1]: https://e.com\n</pre>", "<!--\n[1]: https://old.com\n-->", "$$\n[1]: a\n$$", "text\n[1]: https://e.com"]) {
    for (const end of ["Last\n\n[1]: https://e.com\n", "[1]: https://e.com\n\nLast\n"]) {
      const file = `See [a][1].\n\n${example}\n\n${end}`;
      for (const word of ["See", "Last"]) { assert.equal(vditorEdit(file, word, word + "Q"), file.replace(word, word + "Q")); }
    }
  }
});

test("an edited list item keeps its own mark, indent and box, and so do the others", () => {
  for (const file of ["- [ ] one\n- [x] two\n", "1. one\n1. two\n1. three\n", "- one\n    - two\n        - three\n- four\n"]) {
    for (const word of file.match(/[a-z]{3,}/g)) { assert.equal(edit(file, word, word + "Q"), file.replace(word, word + "Q")); }
  }
  assert.equal(edit("- [ ] one\n- [x] two\n", "[ ]", "[X]"), "- [x] one\n- [x] two\n");
  assert.equal(edit("1. one\n2. two\n", "1. one\n", "1. one\n2. new\n"), "1. one\n2. new\n3. two\n");
});

test("an edited heading keeps the file's own line under it", () => {
  for (const line of ["---", "===", "--------------------"]) {
    const file = `First\n\nTide\n${line}\n\nHarbour\n${line}\nend\n`;
    for (const word of ["First", "Tide", "Harbour", "end"]) { assert.equal(edit(file, word, word + "Q"), file.replace(word, word + "Q")); }
  }
  assert.equal(edit("Tide\n---\n\nend\n", "Tide\n----", "Tide\n===="), "Tide\n====\n\nend\n");
});

test("a line break written as spaces stays", () => {
  for (const word of ["alpha", "beta"]) { assert.equal(edit("alpha  \nbeta\n\nend\n", word, word + "Q"), "alpha  \nbeta\n\nend\n".replace(word, word + "Q")); }
});

test("a rule moved to the top doesn't turn the text into properties", () => {
  for (const [rule, saved] of [["***", "***\n\nBoat\n\nTitle\n---\n\nend\n"], ["---", "---\n\nBoat\n\nTitle\n-----\n\nend\n"]]) {
    const file = `Boat\n\n${rule}\n\nTitle\n---\n\nend\n`;
    assert.equal(create(file, written(file), write)("---\n\nBoat\n\nTitle\n-----\n\nend\n"), saved);
  }
});

test("Source mode changes only the lines typed on", () => {
  const file = "alpha\r\n\r\n\r\nbeta\r\n\r\n| a|b |\r\n|-|-|\r\n";
  const keep = create(file, "alpha\n\nbeta\n\n| a|b |\n|-|-|\n\n");
  assert.equal(keep("alphaQ\n\nbeta\n\n| a|b |\n|-|-|\n\n"), file.replace("alpha", "alphaQ"));
  assert.equal(keep("alpha\n\n| a|b |\n|-|-|\n\n"), file.replace("beta\r\n\r\n", ""));
  assert.equal(keep("alpha\n\nbeta\n\n| a |b |\n|-|-|\n\n"), file.replace("| a|", "| a |"));
});

test("Source mode never doubles an edited line or brings a deleted one back", () => {
  // Vditor puts a blank line of its own between these and the block below, and takes one of two away.
  for (const [top, middle] of [["# Head", "body"], ["Buy:", "- eggs"], ["---\nt: x\n---", "alpha"], ["- one", "body"]]) {
    for (let blanks = 1; blanks < 4; blanks++) {
      for (const end of ["\nend\n", ""]) {
        for (const line of ["\n", "\r\n"]) {
          const text = (body) => top + "\n" + body + "\n".repeat(blanks) + end;
          const base = (body) => top + "\n\n" + body + (end ? "\n\nend\n\n" : "\n\n");
          const file = text(middle).replace(/\n/g, line), keep = create(file, base(middle));
          assert.equal(keep(base(middle)), file);
          assert.equal(keep(base(middle + "Q")), file.replace(middle, middle + "Q"));
          assert.equal(keep(base("new words")), file.replace(middle, "new words"));
          if (!end) { continue; }
          const without = keep(top + "\n\nend\n\n");
          assert.ok(!without.includes(middle) && /\r?\n\r?\nend\r?\n$/.test(without), JSON.stringify(without));
        }
      }
    }
  }
});

test("Windows line ends stay, on the edited line too", () => {
  const file = files.two.replace(/\n/g, "\r\n");
  only(file, "Middle words", "Middle wordsX");
});

test("spaces changed in code that looks like a table are kept", () => {
  for (const [open, close] of [["```", "```"], ["````\n```", "```\n````"], ["<pre>", "</pre>"], ["$$", "$$"]]) {
    const file = `${open}\n| a | b |\n| - | - |\n| c | d |\n${close}\n`;
    assert.ok(edit(file, "| c | d |", "| c    | d |").includes("| c    | d |"), open);
  }
});

test("a long file with many tables keeps them all", () => {
  let file = "";
  for (let i = 0; i < 150; i++) { file += `Paragraph ${i}\n\n| a | b |\n| --- | --- |\n| cell ${i} | d |\n\n`; }
  only(file, "Paragraph 77\n", "Paragraph 77X\n");
});

test("every single word taken out or added to, in every file, still comes to the same document", () => {
  // A link's address means the same wherever it is, and the editor's own copy of it moves.
  const addresses = (text) => (text.match(/^\[1\]: .*$/gm) || []).join("\n") + "\n" + squash(text.replace(/^\[1\]: .*\n?/gm, "\n"));
  const plain = (text) => addresses(written(text));
  for (const [name, file] of Object.entries(files)) {
    const base = written(file), save = create(file, base, write);
    for (const word of tidy(base).matchAll(/[A-Za-z]+/g)) {
      for (const to of ["", word[0] + "X"]) {
        const now = written(tidy(base).slice(0, word.index) + to + tidy(base).slice(word.index + word[0].length));
        assert.ok([addresses(now), plain(now)].includes(plain(save(now))), `${name}: ${word[0]} -> ${to}\n${save(now)}`);
      }
    }
  }
});

test("a list of addresses or footnotes keeps its blank lines, wherever it is in the file", () => {
  const lists = ["[1]: https://e.com\n[2]: https://f.com\n[3]: https://g.com", "[^1]: one\n[^2]: two", "[1]: https://e.com\n[^1]: one\n[2]: https://f.com"];
  for (const list of lists) {
    for (const gap of ["\n", "\n\n"]) {
      for (const end of ["", "\n", "\n\nend\n", "\n\n## More\n\nend\n"]) {
        const file = `See [a][1] and[^1].\n\n## Links${gap}${list}${end}`;
        for (const word of ["See", "Links", ...(list.includes("one") ? ["one"] : [])]) {
          assert.equal(vditorEdit(file, word, word + "Q"), file.replace(word, word + "Q"), JSON.stringify([file, word]));
        }
      }
    }
  }
});

test("addresses stay above indented code when its first line is edited", () => {
  const top = "## Links\n\n", list = "[1]: https://e.com\n[2]: https://f.com\n", code = "    code\n    more\n\nend\n";
  // The text as the editor hands it over when it keeps the indent.
  const file = top + list + "\n" + code, same = (text) => text;
  assert.equal(create(file, file, same)(top + code.replace("code", "codeQ") + "\n" + list), file.replace("code", "codeQ"));
});

test("punctuation or emoji added to a line of them changes only that line", () => {
  for (const line of ["???", "🙂", "- ???", "> 🙂", "- 🙂 🎉", "..."]) {
    for (const end of ["\\", "  "]) {
      const file = `${line}${end}\n${/^[->]/.test(line) ? "  " : ""}bb\n\ncc  \ndd\n\n|a|b|\n|-|-|\n|c|d|\n`;
      for (const more of ["!", "🙃", "Q"]) { assert.equal(edit(file, line, line + more), file.replace(line, line + more), JSON.stringify([file, more])); }
    }
  }
});

test("a second copy of an address or footnote is saved", () => {
  for (const line of ["[1]: https://e.com", "[^1]: one"]) {
    for (const copy of [line, line + "x"]) {
      const file = `${line}\n\nSee [a][1] and[^1].\n\nend\n`, saved = vditorEdit(file, /\n$/, "\n" + copy + "\n");
      assert.deepEqual(saved.split("\n").filter((one) => one.startsWith("[")).sort(), [line, copy].sort(), saved);
    }
  }
});

test("a line of emoji or punctuation is saved once", () => {
  // The editor joins the two lists and numbers them on, so these lines look new.
  for (const [one, two] of [["🙂", "🎉"], ["w1", "w2"], ["!!!", "???"], ["![](a.png)", "![](b.png)"], ["→", "…"]]) {
    const file = `3) one\n4) two\n\n3) ${one}\n4) ${two}`, base = `3) one\n4) two\n5) ${one}\n6) ${two}\n`;
    for (const now of [`3) one\n4) ${one}\n5) ${two}\n`, `3) one\n\n3) ${one}\n4) ${two}\n`]) {
      const saved = create(file, base, null)(now);
      for (const words of [one, two]) { assert.equal(saved.split(words).length, 2, JSON.stringify([now, saved])); }
      assert.ok(!saved.includes("two"), saved);
    }
  }
});

test("lines the normal view adds are tidied", () => {
  assert.equal(tidy("| A | B |\n| - | -: |\n| 1 | 2 |"), "| A | B |\n| --- | ---: |\n| 1 | 2 |");
  assert.equal(tidy("| A | B |\n|-|:-:|\n| 1 | 2 |"), "| A | B |\n| --- | :---: |\n| 1 | 2 |");
  assert.equal(tidy("> | A |\n> | - |"), "> | A |\n> | --- |");
  assert.equal(tidy("a\n\n\n\nb"), "a\n\nb");
  assert.equal(tidy("---\nt: x\n---\n# H"), "---\nt: x\n---\n\n# H");
});

test("Source mode's own separators and front matter stay, and its extra blank lines go", () => {
  assert.equal(tidy("---\nt: x\n---\n# H\n\n\n| a |\n| :- |\n| b |\n\n", true), "---\nt: x\n---\n# H\n\n| a |\n| :- |\n| b |\n");
});

test("tidying leaves everything else", () => {
  for (const text of ["para\n\n---\n\nmore", "- |", "- | -", "| : | : |", "| |", "||", "--- |", "| ---", "", "# T\n---\nMore",
    "```\n| - | - |\n\n\nx\n```", "~~~\n| - | - |\nx\n~~~", "````\n```\n| - |\n\n\n````", "a\n\n```\ncode\n```\n\nb",
    "---\nt: x\n---\n\n# H", "---\nt: x\n---", "---\nt: x\n---\n", "---\nt: x\nno end"]) { assert.equal(tidy(text), text); }
});

test("an address that opens a list item with code goes back above the code", () => {
  // What the normal view writes in the app, where `bridge.js` keeps the indented code.
  const end = "See [a].\n\n[a]: http://x\n";
  for (const base of ["- [a]: http://x\n\n      code\n\nSee [a].\n", "-     code\n\n" + end]) {
    assert.equal(create("- [a]: http://x\n\n      code\n\nSee [a].\n", base, write)("-     codeX\n\n" + end + "[a]: http://x\n"),
      "- [a]: http://x\n\n      codeX\n\nSee [a].\n");
  }
});
