(function () {
  "use strict";

  // The normal view writes the whole document its own way: a table's columns padded, a list's indents and a file's blank
  // lines changed. So only the lines somebody edited come from it, and every other line stays as the file has it.

  var DELIMITER = /^[ \t>]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/;
  // A line whose place depends on the lines around it.
  var NESTS = /^(?:[ \t>]|[-*+](?:[ \t]|$)|\d{1,9}[.)](?:[ \t]|$)|`{3}|~{3}|\$\$|<)/;

  // Says of each line in turn whether it's in a code block, its fences included.
  function codeBlocks() {
    var open = null;
    return function (line) {
      var fence = /^[ \t>]*(`{3,}|~{3,})(.*)$/.exec(line);
      if (!open) {
        if (fence && !(fence[1].charAt(0) === "`" && fence[2].indexOf("`") >= 0)) { open = fence[1]; }
        return open !== null;
      }
      if (fence && fence[1].charAt(0) === open.charAt(0) && fence[1].length >= open.length && !fence[2].trim()) { open = null; }
      return true;
    };
  }
  function isBlank(line) { return !/[^\s>]/.test(line); }

  function cellsOf(line) {
    var row = line.replace(/^[ \t>]*/, "").trim(), cells = [""];
    row.replace(/\\[\s\S]|[\s\S]/g, function (part) {
      if (part === "|") { cells.push(""); } else { cells[cells.length - 1] += part; }
    });
    if (row.charAt(0) === "|") { cells.shift(); }
    if (cells.length > 1 && !cells[cells.length - 1].trim()) { cells.pop(); }
    return cells.map(function (cell) { return cell.trim(); });
  }

  function plainRow(line) { return /^[ \t>]*/.exec(line)[0] + "| " + cellsOf(line).join(" | ") + " |"; }

  // Which table each line is in, by the line its table starts on, or -1. Code that looks like a table isn't one.
  function tablesIn(lines) {
    var tables = lines.map(function () { return -1; }), code = lines.map(codeBlocks());
    for (var i = 0; i < lines.length; i++) {
      if (code[i] || !i || tables[i] >= 0 || lines[i].indexOf("|") < 0 || !DELIMITER.test(lines[i])) { continue; }
      if (lines[i - 1].indexOf("|") < 0 || /^[ >]*(?: {4}|\t)/.test(lines[i - 1].replace(/^(?: {0,3}> ?)+/, ""))) { continue; }
      for (var row = i - 1; row < lines.length && lines[row].indexOf("|") >= 0; row++) { tables[row] = i - 1; }
    }
    return tables;
  }

  // Two lines with one key say the same: a table's rows whatever their spacing, any other line letter for letter.
  function keysOf(lines, tables) {
    return lines.map(function (line, i) {
      if (tables[i] < 0) { return line; }
      var cells = cellsOf(line);
      if (i === tables[i] + 1) { cells = cells.map(function (cell) { return cell.replace(/-+/, "-"); }); }
      return "\ufdd2" + /^[ \t>]*/.exec(line)[0].replace(/[ \t]/g, "") + cells.join("\ufdd2");
    });
  }

  // Pairs of matching lines, in order. `matches` pairs only the lines found once when both texts are long, so look again
  // between those.
  function align(before, after) {
    var pairs = window.OuroChangeMarks.matches(before.map(function (key) { return { signature: key }; }), after);
    if (!pairs.length || before.length * after.length <= 250000) { return pairs; }
    var out = [], a = 0, b = 0;
    pairs.concat([[before.length, after.length]]).forEach(function (pair) {
      if (pair[0] > a && pair[1] > b) {
        align(before.slice(a, pair[0]), after.slice(b, pair[1])).forEach(function (inner) { out.push([inner[0] + a, inner[1] + b]); });
      }
      if (pair[0] < before.length) { out.push(pair); }
      a = pair[0] + 1;
      b = pair[1] + 1;
    });
    return out;
  }

  // Vditor's table separators grow to the column's width or shrink to one dash, it adds blank lines beside a table, and
  // it drops the one after front matter. In Source mode only the blank lines aren't the person's own.
  function tidy(markdown, onlyBlankLines) {
    var out = [], inCode = codeBlocks(), blank = false;
    markdown.split("\n").forEach(function (line) {
      if (inCode(line)) { blank = false; out.push(line); return; }
      if (!line.trim()) {
        if (!blank) { out.push(line); }
        blank = true;
        return;
      }
      blank = false;
      if (!onlyBlankLines && /^[ \t>]*\|.*\|[ \t]*$/.test(line) && DELIMITER.test(line)) { line = plainRow(line).replace(/-+/g, "---"); }
      out.push(line);
    });
    var close = !onlyBlankLines && out[0] === "---" ? out.indexOf("---", 1) : -1;
    if (close > 0 && close + 1 < out.length && out[close + 1].trim()) { out.splice(close + 1, 0, ""); }
    return out.join("\n");
  }

  // Where each link address or footnote's text starts and ends, such as `[1]: https://example.com`.
  // One can be in a list or a quote too, behind its spaces or marks.
  function definitions(lines) {
    var found = [], code = lines.map(codeBlocks());
    for (var i = 0; i < lines.length; i++) {
      var start = code[i] ? null : /^([ \t>]*)(\[(?:\\.|[^\]\\])+\]:)/.exec(lines[i]);
      if (!start) { continue; }
      var end = i + 1;
      for (var next = end; next < lines.length && (!lines[next].trim() || /^(?: {4}|\t)/.test(lines[next])); next++) {
        if (lines[next].trim()) { end = next + 1; }
      }
      found.push({ from: i, end: end, lead: start[1], label: start[2], text: lines.slice(i, end).join("\n").slice(start[1].length) });
      i = end - 1;
    }
    return found;
  }

  // Vditor moves those to the end of the document at the first edit. Put them back where they were.
  function withDefinitionsBack(before, after) {
    function atEnd(lines, blocks) {
      var isOther = lines.map(function (line) { return !!line.trim(); });
      blocks.forEach(function (block) { for (var i = block.from; i < block.end; i++) { isOther[i] = false; } });
      return blocks.filter(function (block) { return block.from > isOther.lastIndexOf(true); });
    }
    var blocks = definitions(before), settled = atEnd(before, blocks), ends = atEnd(after, definitions(after));
    var pairs = [];
    var moved = blocks.filter(function (block) { return settled.indexOf(block) < 0; }), extra = [];
    function pairUp(name) {
      moved = moved.filter(function (block) {
        var at = ends.findIndex(function (end) { return end[name] === block[name]; });
        if (at >= 0) { pairs.push({ was: block, now: ends.splice(at, 1)[0] }); }
        return at < 0;
      });
    }
    pairUp("text");
    pairUp("label");   // one that was edited
    if (!pairs.length) { return after; }
    // Vditor writes one in a list twice after an edit to the list.
    ends = ends.filter(function (end) {
      var twice = pairs.some(function (pair) { return pair.now.text === end.text; }) && !settled.some(function (block) { return block.text === end.text; });
      if (twice) { extra.push(end); }
      return !twice;
    });
    // Where the words that came after each one are now.
    var words = before.slice(), left = after.slice();
    blocks.forEach(function (block) { for (var i = block.from; i < block.end; i++) { words[i] = "\ufdd3"; } });
    var place = {}, put = {};
    align(words, after).forEach(function (pair) { place[pair[0]] = pair[1]; });
    pairs.sort(function (one, other) { return one.was.from - other.was.from; }).forEach(function (pair) {
      var next = pair.was.end;
      while (next < before.length && (place[next] === undefined || !before[next].trim())) { next++; }
      if (next === before.length) { return; }
      var at = place[next], end = pair.was.end;
      while (!before[end].trim()) { end++; }
      var gap = before.slice(pair.was.end, end);
      put[at] = (put[at] || []).concat(pair.was.text === pair.now.text ? before.slice(pair.was.from, pair.was.end) : (pair.was.lead + pair.now.text).split("\n"), gap);
      extra.concat(pair.now).forEach(function (block) {
        if (block.text !== pair.now.text) { return; }
        for (var i = block.from; i < block.end; i++) { left[i] = null; }
        if (block.from && !after[block.from - 1].trim()) { left[block.from - 1] = null; }
      });
    });
    var out = [];
    left.forEach(function (line, i) {
      if (put[i]) { out = out.concat(put[i]); }
      if (line !== null) { out.push(line); }
    });
    return out;
  }

  // `given` is the file's text, and `base` is what the normal view writes for it before anybody edits it. Returns a
  // function that puts what the normal view writes later into the file's own lines. `write(text)` is what the normal view
  // writes for a text.
  function create(given, base, write) {
    var G = given.split("\n"), B = tidy(base).split("\n");
    var ending = /\r$/.test(G[0]) ? "\r" : "";
    var bare = G.map(function (line) { return line.replace(/\r$/, ""); });
    var tables = tablesIn(B), keys = keysOf(B, tables);
    // The two texts in pieces: a pair of matching lines, or a run of lines with no match.
    var pieces = [], owner = [], g = 0, b = 0;
    align(keysOf(bare, tablesIn(bare)), keys).concat([[G.length, B.length]]).forEach(function (pair) {
      if (pair[0] > g || pair[1] > b) { pieces.push({ g: g, gEnd: pair[0], b: b, bEnd: pair[1] }); }
      if (pair[0] < G.length) { pieces.push({ g: pair[0], gEnd: pair[0] + 1, b: pair[1], bEnd: pair[1] + 1, pair: true }); }
      g = pair[0] + 1;
      b = pair[1] + 1;
    });
    pieces.forEach(function (piece, at) { for (var i = piece.b; i < piece.bEnd; i++) { owner[i] = at; } });
    var code = B.map(codeBlocks());
    // The tables whose own spacing isn't the normal view's, by the line they start on.
    var respaced = {};
    B.forEach(function (line, i) {
      if (tables[i] >= 0 && i !== tables[i] + 1 && !untouched(i)) { respaced[tables[i]] = true; }
    });

    // Whether the normal view makes one document of both, blank lines aside.
    function same(text, now) {
      function squash(markdown) { return tidy(markdown).replace(/(?:^[ \t>]*\n)+/gm, "\n").trim(); }
      var written = squash(write(text));
      return written === squash(now) || written === squash(write(now));
    }

    function untouched(i) { return pieces[owner[i]].pair && bare[pieces[owner[i]].g] === B[i]; }

    return function (now) {
      var N = withDefinitionsBack(B, tidy(now).split("\n")), rows = tablesIn(N);
      now = N.join("\n");
      var kept = B.map(function () { return -1; }), from = N.map(function () { return -1; });
      align(keys, keysOf(N, rows)).forEach(function (pair) { kept[pair[0]] = pair[1]; from[pair[1]] = pair[0]; });

      // Every edit, as the lines that stayed on either side of it.
      var edits = [], last = -1;
      for (var i = 0; i <= B.length; i++) {
        if (i < B.length && kept[i] < 0) { continue; }
        var top = last < 0 ? -1 : kept[last], end = i < B.length ? kept[i] : N.length;
        if (i - last > 1 || end - top > 1) { edits.push({ b: last, bEnd: i, n: top, nEnd: end }); }
        last = i;
      }
      // The normal view spaced a row again. Look at the whole document before calling that no edit.
      var spaced = B.some(function (line, i) { return kept[i] >= 0 && N[kept[i]] !== line; });
      if (!edits.length && !spaced) { return given; }

      // An edit to a paragraph, a heading or a table's rows, between lines the normal view leaves alone, can't change
      // what the lines around it are.
      function isPlain(edit) {
        var old = B.slice(edit.b + 1, edit.bEnd), next = N.slice(edit.n + 1, edit.nEnd), inTable = true;
        if (!old.length || !next.length) { return false; }
        for (var i = edit.b + 1; i < edit.bEnd; i++) {
          if (!pieces[owner[i]].pair || code[i]) { return false; }
          inTable = inTable && tables[i] >= 0;
        }
        for (var j = edit.n + 1; j < edit.nEnd; j++) { inTable = inTable && rows[j] >= 0; }
        var first = Math.max(0, edit.b), end = Math.min(B.length - 1, edit.bEnd);
        if (!pieces[owner[first]].pair || !pieces[owner[end]].pair || owner[end] - owner[first] !== end - first) { return false; }
        if (!old.concat(next).every(function (line) { return !NESTS.test(line) && !isBlank(line); })) { return false; }
        return [edit.b, edit.bEnd].every(function (i) {
          return i < 0 || i === B.length || (untouched(i) && isBlank(B[i])) || (inTable && tables[i] >= 0);
        });
      }

      // New rows in those tables get one space beside each bar.
      var plain = {};
      N.forEach(function (line, j) { if (rows[j] >= 0 && from[j] >= 0 && respaced[tables[from[j]]]) { plain[rows[j]] = true; } });

      function put(isTheirs) {
        var out = [], n = 0;
        function type(line) { out.push(line + ending); }
        function takeUpTo(end) {
          for (; n < end; n++) { type(rows[n] >= 0 && plain[rows[n]] ? plainRow(N[n]) : N[n]); }
        }
        pieces.forEach(function (piece) {
          var i = piece.b, own = piece.bEnd > i;
          if (!own) {
            // The normal view left these out. They go with the lines around them.
            var above = i > 0 && kept[i - 1] >= 0, below = i < B.length && kept[i] >= 0;
            if ((i > 0 && isTheirs[i - 1]) || isTheirs[i] || !(above || below)) { return; }
            if (!above && below) { takeUpTo(kept[i]); }
            G.slice(piece.g, piece.gEnd).forEach(function (line) { out.push(line); });
            return;
          }
          for (var k = i; k < piece.bEnd; k++) {
            if (kept[k] < 0 || isTheirs[k] || (k > i && kept[k] !== kept[k - 1] + 1)) { own = false; }
          }
          if (!own) {
            for (; i < piece.bEnd; i++) { if (kept[i] >= 0) { takeUpTo(kept[i] + 1); } }
            return;
          }
          takeUpTo(kept[i]);
          G.slice(piece.g, piece.gEnd).forEach(function (line) { out.push(line); });
          n = kept[piece.bEnd - 1] + 1;
        });
        takeUpTo(N.length);
        // The file's last line has no line end to add.
        if (out.length) { out[out.length - 1] = out[out.length - 1].replace(/\r$/, ""); }
        return out.join("\n");
      }

      var text = put([]);
      if ((!spaced && edits.every(isPlain)) || same(text, now)) { return text; }

      // Some of those lines mean something else beside the edit, such as a list's with another indent. Take the whole
      // list, quote or paragraph around it, up to a blank line and words that start a line.
      function isEdge(i) {
        return !code[i] && untouched(i) && kept[i] >= 0 && !B[i].trim() && i + 1 < B.length && B[i + 1].trim() &&
          untouched(i + 1) && kept[i + 1] === kept[i] + 1 && !NESTS.test(B[i + 1]);
      }
      var theirs = [];
      edits.forEach(function (edit) {
        for (var up = edit.b; up >= 0 && !isEdge(up); up--) { theirs[up] = true; }
        for (var down = edit.bEnd; down < B.length && !isEdge(down); down++) { theirs[down] = true; }
      });
      text = put(theirs);
      return same(text, now) ? text : now.split("\n").join(ending + "\n");
    };
  }

  window.OuroKeepLines = { create: create, tidy: tidy };
})();
