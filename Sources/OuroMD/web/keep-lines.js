(function () {
  "use strict";

  // The normal view writes the whole document its own way: a table's columns padded, a list's indents and a file's blank
  // lines changed. So only what somebody edited comes from it, and everything else stays as the file has it.

  var DELIMITER = /^[ \t>]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/;
  // A line whose place depends on the lines around it.
  var NESTS = /^(?:[ \t>]|[-*+](?:[ \t]|$)|\d{1,9}[.)](?:[ \t]|$)|`{3}|~{3}|\$\$|<)/;
  // What a line starts with before its words: spaces, quote and list marks, a task's box.
  var LEAD = /^[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)*/;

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
  // The same for all text that isn't read as Markdown: code, math and HTML.
  function literals(lines) {
    var inCode = codeBlocks(), end = null;
    return lines.map(function (line) {
      if (end) {
        if (end.test(line)) { end = null; }
        return true;
      }
      if (inCode(line)) { return true; }
      var words = line.replace(/^[ \t>]*/, ""), tag;
      if (/^\$\$/.test(words)) {
        if (!/^\$\$.*\$\$[ \t]*$/.test(words)) { end = /\$\$[ \t]*$/; }
        return true;
      }
      if (/^<!--/.test(words)) { end = /-->/; }
      else if ((tag = /^<(pre|script|style|textarea)\b/i.exec(words))) { end = new RegExp("</" + tag[1] + ">", "i"); }
      else if (/^<\/?[a-z][a-z0-9-]*(?:[\s>\/]|$)/i.test(words)) { end = /^[ \t>]*$/; }
      else { return false; }
      if (end.test(words)) { end = null; }
      return true;
    });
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
      if (cellsOf(lines[i - 1]).length !== cellsOf(lines[i]).length) { continue; }
      if (lines[i - 1].indexOf("|") < 0 || /^[ >]*(?: {4}|\t)/.test(lines[i - 1].replace(/^(?: {0,3}> ?)+/, ""))) { continue; }
      for (var row = i - 1; row < lines.length && lines[row].indexOf("|") >= 0; row++) { tables[row] = i - 1; }
    }
    return tables;
  }

  // The line of dashes or equals signs under a heading. The normal view makes it as long as the heading.
  var UNDERLINE = /^([ \t>]*)(?:-+|=+)[ \t]*$/;
  function isUnderline(lines, i) { return i > 0 && UNDERLINE.test(lines[i]) && !isBlank(lines[i - 1]) && !UNDERLINE.test(lines[i - 1]); }

  function partsOf(line) {
    var lead = LEAD.exec(line)[0], rest = line.slice(lead.length), tail = /[ \t]*$|\\$/.exec(rest)[0];
    return { lead: lead, words: rest.slice(0, rest.length - tail.length), tail: tail };
  }

  // Two lines with one key say the same: a table's rows whatever their spacing, a list's items whatever their indent and
  // number. Lines that aren't Markdown match letter for letter.
  function keysOf(lines, tables) {
    var literal = literals(lines);
    return lines.map(function (line, i) {
      if (tables[i] >= 0) {
        var cells = cellsOf(line);
        if (i === tables[i] + 1) { cells = cells.map(function (cell) { return cell.replace(/-+/, "-"); }); }
        return "\ufdd2" + /^[ \t>]*/.exec(line)[0].replace(/[ \t]/g, "") + cells.join("\ufdd2");
      }
      if (literal[i]) { return line; }
      if (isUnderline(lines, i)) { return "\ufdd5" + line.replace(/[ \t]/g, "").replace(/([-=])[-=]*$/, "$1"); }
      var parts = partsOf(line);
      return parts.lead.replace(/[ \t]/g, "").replace(/\d+(?=[.)])/g, "1").toLowerCase() + "\ufdd4" + parts.words;
    });
  }

  // Pairs of matching lines, in order. Lines with words come first, then the blank lines between those: one blank line is
  // like another, so it says little about where a line went. `isAdded` marks the blank lines of `before` that only the
  // editor has, which stay behind when `after` has fewer.
  function align(before, after, isAdded) {
    function placesOf(keys, isWanted) {
      var places = [];
      keys.forEach(function (key, i) { if (/^[\s>\ufdd4]*$/.test(key) !== isWanted) { places.push(i); } });
      return places;
    }
    var oldWords = placesOf(before, true), newWords = placesOf(after, true), out = [];
    var oldBlanks = placesOf(before, false), newBlanks = placesOf(after, false), o = 0, n = 0, last = [-1, -1];
    var pairs = alignWords(oldWords.map(function (i) { return before[i]; }), newWords.map(function (i) { return after[i]; }));
    pairs.map(function (pair) { return [oldWords[pair[0]], newWords[pair[1]]]; }).concat([[before.length, after.length]]).forEach(function (pair) {
      var old = [], now = [];
      for (; oldBlanks[o] < pair[0]; o++) { old.push(oldBlanks[o]); }
      for (; newBlanks[n] < pair[1]; n++) { now.push(newBlanks[n]); }
      for (var i = old.length - 1; isAdded && i >= 0 && old.length > now.length; i--) { if (isAdded[old[i]]) { old.splice(i, 1); } }
      var above = last, most = Math.min(old.length, now.length), top = 0, end = 0, found = [];
      function fits(a, b) { return before[a] === after[b]; }
      // Those right below the line above, those right above the line below, and then the others in turn.
      while (top < most && old[top] === above[0] + top + 1 && now[top] === above[1] + top + 1 && fits(old[top], now[top])) { found.push([old[top], now[top]]); top++; }
      while (end < most - top && old[old.length - 1 - end] === pair[0] - end - 1 && now[now.length - 1 - end] === pair[1] - end - 1 &&
        fits(old[old.length - 1 - end], now[now.length - 1 - end])) { end++; }
      for (var k = top; k < most - end; k++) { if (fits(old[k], now[k])) { found.push([old[k], now[k]]); } }
      for (; end > 0; end--) { found.push([old[old.length - end], now[now.length - end]]); }
      found.forEach(function (one) { out.push(one); });
      if (pair[0] < before.length) { out.push(pair); }
      last = pair;
    });
    return out;
  }
  // The same for lines with words. `matches` pairs only the lines found once when both texts are long, so look again
  // between those.
  function alignWords(before, after) {
    var top = 0, end = 0, most = Math.min(before.length, after.length), out = [];
    while (top < most && before[top] === after[top]) { out.push([top, top]); top++; }
    while (end < most - top && before[before.length - 1 - end] === after[after.length - 1 - end]) { end++; }
    between(before.slice(top, before.length - end), after.slice(top, after.length - end)).forEach(function (pair) {
      out.push([pair[0] + top, pair[1] + top]);
    });
    for (; end > 0; end--) { out.push([before.length - end, after.length - end]); }
    return out;
  }
  function between(before, after) {
    if (!before.length || !after.length) { return []; }
    var pairs = window.OuroChangeMarks.matches(before.map(function (key) { return { signature: key }; }), after);
    if (!pairs.length || before.length * after.length <= 250000) { return pairs; }
    var out = [], a = 0, b = 0;
    pairs.concat([[before.length, after.length]]).forEach(function (pair) {
      if (pair[0] > a && pair[1] > b) {
        alignWords(before.slice(a, pair[0]), after.slice(b, pair[1])).forEach(function (inner) { out.push([inner[0] + a, inner[1] + b]); });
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

  // Where each link address or footnote's text starts and ends, such as `[1]: https://example.com`. One can be in a list
  // or a quote too, behind its spaces or marks.
  //
  // In a file, one can be right below a heading or a list too, or below a paragraph where it can also be just words. Only
  // the engine knows, so `known` counts the ones it found.
  function definitions(lines, known) {
    if (!lines.some(function (line) { return line.indexOf("]:") > 0; })) { return []; }
    if (known) {
      var left = Object.assign({}, known);
      definitions(lines).forEach(function (block) { left["$" + block.label]--; });
      known = left;
    }
    var found = [], literal = literals(lines), last = 0;
    for (var i = 0; i < lines.length; i++) {
      var start = literal[i] ? null : /^([ \t>]*)(\[(?:\\.|[^\]\\])+\]:)[ \t]*(.*)$/.exec(lines[i]);
      if (!start) { continue; }
      var isBelow = i > last && !isBlank(lines[i - 1]);
      if (isBelow && !known) { continue; }
      var isNote = start[2].charAt(1) === "^", end = i + 1;
      if (!isNote && !/^(?:<[^<>]*>|[^\s<]\S*)(?:[ \t]+(?:"[^]*"|'[^]*'|\([^]*\)))?[ \t]*$/.test(start[3])) { continue; }
      for (var next = end; isNote && next < lines.length && (!lines[next].trim() || /^(?: {4}|\t)/.test(lines[next])); next++) {
        if (lines[next].trim()) { end = next + 1; }
      }
      var text = lines.slice(i, end).join("\n").slice(start[1].length);
      if (isBelow && !(known["$" + start[2]]-- > 0)) { continue; }
      found.push({ from: i, end: end, lead: start[1], label: start[2], text: text, isBelow: isBelow });
      last = end;
      i = end - 1;
    }
    return found;
  }

  // Lute puts nothing between one of those and the paragraph below it.
  function withGaps(lines) {
    var gaps = {};
    definitions(lines).forEach(function (block) { if (!block.lead) { gaps[block.end] = true; } });
    var isStart = {};
    definitions(lines).forEach(function (block) { isStart[block.from] = true; });
    var out = [];
    lines.forEach(function (line, i) {
      if (gaps[i] && !isStart[i] && line.trim()) { out.push(""); }
      out.push(gaps[i] && !line.trim() ? "" : line);
    });
    return out;
  }

  function withDefinitionsLast(lines) {
    var blocks = definitions(lines).filter(function (block) { return !block.lead; });
    if (!blocks.length) { return lines; }
    var last = [], rest = [], isOne = {};
    blocks.forEach(function (block) {
      for (var i = block.from; i < block.end; i++) { isOne[i] = true; }
      last = last.concat(lines.slice(block.from, block.end), [""]);
    });
    lines.forEach(function (line, i) {
      if (isOne[i] || (isOne[i - 1] && isBlank(line) && rest.length && isBlank(rest[rest.length - 1]))) { return; }
      rest.push(line);
    });
    while (rest.length && isBlank(rest[rest.length - 1])) { rest.pop(); }
    return rest.concat(rest.length ? [""] : [], last);
  }

  // An item that starts with an address and then has code loses the address to the end of the document, and the code moves up
  // beside the item's mark. Put both back.
  function withCodeBelow(before, after) {
    var literal = literals(before), found = definitions(before);
    before.forEach(function (line, i) {
      var start = literal[i] ? null : /^([ \t>]*(?:[-*+]|\d{1,9}[.)])[ \t]+)(\[(?!\^)(?:\\.|[^\]\\])+\]:[ \t]*\S.*)$/.exec(line), code = start && start[1] + "    ";
      function isCode(line) { return line.indexOf(code) === 0; }
      function isSame(one) { return !one.lead && one.text === start[2]; }
      if (!start || before.some(isCode)) { return; }
      var at = after.findIndex(isCode), copies = definitions(after).filter(isSame).slice(found.filter(isSame).length);
      if (at < 0 || !copies.length || copies[0].from < at) { return; }
      var isGone = {};
      copies.forEach(function (copy) { isGone[copy.from] = true; });
      after = after.filter(function (line, i) { return !isGone[i]; });
      while (after.length > 1 && isBlank(after[after.length - 1]) && isBlank(after[after.length - 2])) { after.pop(); }
      after.splice(at, 1, line, "", start[1].replace(/[^>\t]/g, " ") + after[at].slice(start[1].length));
    });
    return after;
  }

  // Vditor moves those to the end of the document at the first edit. Put each back in the gap between the lines it was
  // between. One with no such gap left stays at the end, where it works too.
  function withDefinitionsBack(before, after, known) {
    var blocks = definitions(before, known);
    after = withCodeBelow(before, after);
    if (!blocks.length) { return after; }
    function endOf(lines, found) {
      var isOther = lines.map(function (line) { return !isBlank(line); });
      found.forEach(function (block) { for (var i = block.from; i < block.end; i++) { isOther[i] = false; } });
      return isOther.lastIndexOf(true) + 1;
    }
    function count(lines, end) {
      var found = {};
      for (var i = 0; i < end; i++) { var key = "$" + lines[i].replace(/^[ \t>]*/, ""); found[key] = (found[key] || 0) + 1; }
      return found;
    }
    var tail = definitions(after), oldEnd = endOf(before, blocks), newEnd = endOf(after, tail);
    // One in the last list or quote isn't at the end of the document yet.
    blocks.forEach(function (block) { if (block.lead) { oldEnd = Math.max(oldEnd, block.end); } });
    var was = count(before, oldEnd), is = count(after, newEnd), byText = {}, byLabel = {};
    tail = tail.filter(function (block) { return block.from >= newEnd; });
    if (!tail.length) { return after; }
    tail.forEach(function (block) {
      (byText["$" + block.text] = byText["$" + block.text] || []).push(block);
      (byLabel["$" + block.label] = byLabel["$" + block.label] || []).push(block);
    });
    function take(from, key) {
      var list = from["$" + key] || [];
      while (list.length && list[0].taken) { list.shift(); }
      if (!list.length) { return null; }
      list[0].taken = true;
      return list.shift();
    }
    var settled = {}, moved = [], stays = [], labels = {};
    blocks.forEach(function (block) { labels["$" + block.label] = (labels["$" + block.label] || 0) + 1; });
    blocks.forEach(function (block) {
      if (block.from >= oldEnd && !block.lead) {
        settled["$" + block.text] = true;
        block.now = take(byText, block.text);
        stays.push(block);
        return;
      }
      // Text that only looks like one is still where it was.
      var key = "$" + block.text.split("\n")[0];
      if ((was[key] || 0) <= (is[key] || 0)) { return; }
      was[key]--;
      moved.push(block);
    });
    // Vditor writes one in a list or quote twice after an edit there, and typing changes only one of the two.
    moved.forEach(function (block) {
      var both = block.lead && labels["$" + block.label] === 1 ? byLabel["$" + block.label] || [] : [];
      block.now = both.length > 1 && both.filter(function (one) { return one.text !== block.text; })[0];
      if (block.now) { block.now.taken = true; }
    });
    moved.forEach(function (block) { block.now = block.now || take(byText, block.text); });
    // The rest were edited.
    moved.concat(stays).forEach(function (block) { block.now = block.now || take(byLabel, block.label); });
    moved = moved.filter(function (block) { return block.now; });
    if (!moved.length) { return inOrder(after); }

    // Vditor also changes the order of those that were at the end already, and the blank lines between them.
    function inOrder(lines) {
      var found = definitions(lines), end = endOf(lines, found);
      found = found.filter(function (block) { return block.from >= end; });
      if (!stays.length || found.length !== stays.length || !stays.every(function (block) { return block.now; })) { return lines; }
      var last = [], at = oldEnd;
      stays.forEach(function (block) {
        last = last.concat(before.slice(at, block.from), block.isBelow ? [""] : [], block.now.text.split("\n"));
        at = block.end;
      });
      return lines.slice(0, end).concat(last, before.slice(at));
    }

    var isGone = {}, texts = {};
    moved.forEach(function (block) {
      if (block.lead) { texts["$" + block.now.text] = texts["$" + block.text] = true; }
    });
    tail.forEach(function (block) {
      var isTwice = !block.taken && texts["$" + block.text] && !settled["$" + block.text];
      if (!isTwice && !moved.some(function (one) { return one.now === block; })) { return; }
      for (var i = block.from; i < block.end; i++) { isGone[i] = true; }
    });
    var left = [];
    after.forEach(function (line, i) {
      if (isGone[i] || (i > newEnd && isBlank(line) && left.length && isBlank(left[left.length - 1]))) { return; }
      left.push(line);
    });

    // Each gap one was in, as the lines above and below it.
    var isMoved = {}, slots = [];
    moved.forEach(function (block) { for (var i = block.from; i < block.end; i++) { isMoved[i] = block; } });
    moved.forEach(function (block) {
      if (slots.length && block.from < slots[slots.length - 1].end) { return; }
      var from = block.from, end = block.end;
      while (from && isBlank(before[from - 1])) { from--; }
      while (end < before.length && (isBlank(before[end]) || isMoved[end])) { end++; }
      slots.push({ from: from, end: end });
    });
    var oldKeys = keysOf(before, tablesIn(before)), literal = literals(left), place = {};
    Object.keys(isMoved).forEach(function (i) { oldKeys[i] = "\ufdd3"; });
    align(oldKeys, keysOf(left, tablesIn(left))).forEach(function (pair) { if (!isBlank(before[pair[0]])) { place[pair[0]] = pair[1]; } });

    function indentOf(line) { return /^[ \t]*/.exec(line)[0]; }
    function gapFrom(at, slot) {
      var end = at;
      while (end < left.length && isBlank(left[end])) { end++; }
      // One in a list can be right above the next item.
      var isInList = isMoved[slot.end - 1] && isMoved[slot.end - 1].lead && /^[ \t>]*(?:[-*+]|\d{1,9}[.)])[ \t]/.test(left[at] || "");
      if ((end === at && at && at < left.length && !isInList) || (at && end > at && literal[at] && literal[at - 1] && literal[end])) { return null; }
      return end === left.length || !/^[ \t]/.test(left[end]) || indentOf(left[end]) === indentOf(before[slot.end] || "") ? { from: at, end: end } : null;
    }
    function gapBefore(at, slot) {
      while (at > 0 && isBlank(left[at - 1])) { at--; }
      return gapFrom(at, slot);
    }
    // Both lines were edited, so count the gaps from the nearest line that wasn't.
    function gapByCount(slot) {
      var up = slot.from - 1, down = slot.end;
      while (up >= 0 && place[up] === undefined) { up--; }
      while (down < before.length && place[down] === undefined) { down++; }
      function starts(lines, from, end) {
        var found = [];
        for (var i = from; i < end; i++) {
          if ((isBlank(lines[i]) || (lines === before && isMoved[i])) && !(i > from && (isBlank(lines[i - 1]) || (lines === before && isMoved[i - 1])))) { found.push(i); }
        }
        return found;
      }
      var old = starts(before, up + 1, down), now = starts(left, up < 0 ? 0 : place[up] + 1, down < before.length ? place[down] : left.length);
      return old.length === now.length && old.indexOf(slot.from) >= 0 ? gapFrom(now[old.indexOf(slot.from)], slot) : null;
    }
    var put = {}, ends = {}, over = [];
    slots.forEach(function (slot) {
      var up = slot.from ? place[slot.from - 1] : -1, down = place[slot.end];
      var gap = (up !== undefined && gapFrom(up + 1, slot)) || (down !== undefined && gapBefore(down, slot)) || gapByCount(slot);
      var lines = [];
      for (var i = slot.from; i < slot.end; i++) {
        var block = isMoved[i];
        if (!block) { lines.push(before[i]); continue; }
        if (block.isBelow) { lines.push(""); }
        lines = lines.concat(block.text === block.now.text ? before.slice(block.from, block.end) : (block.lead + block.now.text).split("\n"));
        i = block.end - 1;
      }
      if (!gap) {
        over = over.concat(lines.filter(function (line) { return !isBlank(line); }).map(function (line) { return line.replace(/^[ \t>]*(?=\[)/, ""); }));
        return;
      }
      if (put[gap.from] && isBlank(put[gap.from][put[gap.from].length - 1]) && isBlank(lines[0])) { lines.shift(); }
      put[gap.from] = (put[gap.from] || []).concat(lines);
      ends[gap.from] = gap.end;
    });
    var out = [];
    for (var i = 0; i <= left.length; i++) {
      if (put[i]) {
        out = out.concat(put[i]);
        if (ends[i] > i) { i = ends[i] - 1; continue; }
      }
      if (i < left.length) { out.push(left[i]); }
    }
    if (over.length) {
      while (out.length && isBlank(out[out.length - 1])) { out.pop(); }
      out = out.concat([""], over, [""]);
    }
    return inOrder(out);
  }

  // `given` is the file's text, and `base` is what the editor writes for it before anybody edits it. Returns a function
  // that puts what the editor writes later into the file's own lines. `write(text)` is what the editor writes for a text.
  // Source mode writes what's typed, so it has no `write`, and its lines match letter for letter.
  function create(given, base, write) {
    var G = given.split("\n"), B = linesOf(base);
    var ending = /\r$/.test(G[0]) ? "\r" : "";
    var bare = G.map(function (line) { return line.replace(/\r$/, ""); });
    // Lute can write an address below the paragraph it's above in the file.
    var known = {};
    if (write) { definitions(B).forEach(function (block) { var key = "$" + block.label; known[key] = (known[key] || 0) + 1; }); }
    var placed = write ? withGaps(tidy(withDefinitionsBack(bare, withDefinitionsLast(B), known).join("\n")).split("\n")) : B;
    var isReordered = placed.join("\n") !== B.join("\n");
    B = placed;
    var tables = write ? tablesIn(B) : B.map(function () { return -1; }), keys = write ? keysOf(B, tables) : B, literal = literals(B);
    function linesOf(text) { return write ? withGaps(tidy(text).split("\n")) : tidy(text, true).split("\n"); }
    // The two texts in pieces: a pair of matching lines, or a run of lines with no match.
    var pieces = [], owner = [], g = 0, b = 0;
    align(write ? keysOf(bare, tablesIn(bare)) : bare, keys).concat([[G.length, B.length]]).forEach(function (pair) {
      if (pair[0] > g || pair[1] > b) { pieces.push({ g: g, gEnd: pair[0], b: b, bEnd: pair[1] }); }
      if (pair[0] < G.length) { pieces.push({ g: pair[0], gEnd: pair[0] + 1, b: pair[1], bEnd: pair[1] + 1, pair: true }); }
      g = pair[0] + 1;
      b = pair[1] + 1;
    });
    pieces.forEach(function (piece, at) { for (var i = piece.b; i < piece.bEnd; i++) { owner[i] = at; } });
    var isAdded = B.map(function (line, i) { return !pieces[owner[i]].pair && !line.trim(); });
    // The tables whose own spacing isn't the normal view's, by the line they start on.
    var respaced = {};
    B.forEach(function (line, i) {
      if (tables[i] >= 0 && i !== tables[i] + 1 && !untouched(i)) { respaced[tables[i]] = true; }
    });

    // Whether the normal view makes one document of both, blank lines aside.
    function same(text, now) {
      // An address or footnote means the same wherever it is.
      function squash(markdown) {
        var lines = withGaps(tidy(markdown).split("\n")), blocks = definitions(lines), isOne = {};
        blocks.forEach(function (block) { for (var i = block.from; i < block.end; i++) { isOne[i] = true; } });
        var texts = blocks.map(function (block, i) { return { label: block.label, text: block.text, i: i }; }).sort(function (a, b) {
          return a.label < b.label ? -1 : a.label > b.label ? 1 : a.i - b.i;
        });
        return lines.map(function (line, i) { return isOne[i] ? "" : line; }).join("\n").replace(/(?:^[ \t>]*\n)+/gm, "\n").replace(/[\s>]+$/, "").trim() +
          "\ufdd6" + texts.map(function (block) { return block.text.replace(/\n[ \t]*/g, "\n"); }).join("\n");
      }
      if (text === now || !write) { return true; }
      var written = squash(write(text));
      return written === squash(now) || written === squash(write(now));
    }

    function untouched(i) { return pieces[owner[i]].pair && bare[pieces[owner[i]].g] === B[i]; }

    // An edited line with the file's own indent, mark and line break around its words.
    function inFileStyle(i, line, isWhole) {
      if (!pieces[owner[i]].pair || literal[i]) { return line; }
      if (keys[i].charAt(0) === "\ufdd5" && UNDERLINE.test(line)) { return bare[pieces[owner[i]].g]; }
      var file = partsOf(bare[pieces[owner[i]].g]), old = partsOf(B[i]), now = partsOf(line), lead = now.lead;
      if (now.lead === old.lead) { lead = file.lead; }
      else if (now.lead.replace(/\[[ xX]\]/, "") === old.lead.replace(/\[[ xX]\]/, "")) {
        lead = file.lead.replace(/\[[ xX]\]/, /\[ \]/.test(now.lead) ? "[ ]" : "[x]");
      } else if (now.lead.replace(/\d+(?=[.)])/, "") === old.lead.replace(/\d+(?=[.)])/, "")) {
        // The items below a new one have new numbers. A list that numbers them all alike keeps doing so.
        var number = /\d+(?=[.)])/;
        lead = number.exec(file.lead)[0] === number.exec(old.lead)[0] ? file.lead.replace(number, number.exec(now.lead)[0]) : file.lead;
      }
      return lead + now.words + (isWhole && now.tail === old.tail ? file.tail : now.tail);
    }

    // Whether these lines open with the file's own properties.
    function startsAlike(lines) {
      var close = /^---\s*$/.test(bare[0]) ? bare.findIndex(function (line, i) { return i && /^---\s*$/.test(line); }) : -1;
      return close > 0 && G.slice(0, close + 1).every(function (line, i) { return lines[i] === line; });
    }

    // The words of these lines, and how often each is there. Emoji and other symbols count too, and so does a line that has
    // only punctuation. The numbers of a list don't, because an edit can change them.
    function wordsOf(lines, by, counts) {
      lines.forEach(function (line) {
        var text = line.replace(/^([ \t>]*(?:[-*+][ \t]+)*)\d{1,9}(?=[.)][ \t])/, "$1"), marks = text.replace(LEAD, "").replace(/^[.)][ \t]+/, "").replace(/[\\ \t]+$/, "");
        var isMarks = marks && !/[\p{L}\p{N}|\u{80}-\u{10ffff}]/u.test(marks) && !/^(?:[-=*_ \t]+|[-*+]|`{3,}|~{3,}|\$\$)$/.test(marks);
        (isMarks ? [marks] : text.match(/[\p{L}\p{N}]+|[^\p{L}\p{N}\s\u200b\x00-\x7f]/gu) || []).forEach(function (word) {
          word = word.toLowerCase();
          counts.set(word, (counts.get(word) || 0) + by);
        });
      });
      return counts;
    }
    var rewritten = null;
    // Whether no word was lost or doubled, apart from what the normal view writes differently in an unedited file.
    function keepsWords(out, now) {
      rewritten = rewritten || wordsOf(B, -1, wordsOf(G, 1, new Map()));
      var isKept = true;
      wordsOf(now, -1, wordsOf(out, 1, new Map())).forEach(function (count, word) {
        var most = rewritten.get(word) || 0;
        if (count && (count > 0 ? count > most : count < most)) { isKept = false; }
      });
      return isKept;
    }

    return function (now) {
      var N = linesOf(now), rows;
      if (write) { N = withDefinitionsBack(B, isReordered ? withDefinitionsLast(N) : N); }
      rows = write ? tablesIn(N) : N.map(function () { return -1; });
      var kept = B.map(function () { return -1; }), from = N.map(function () { return -1; });
      align(keys, write ? keysOf(N, rows) : N, isAdded).forEach(function (pair) { kept[pair[0]] = pair[1]; from[pair[1]] = pair[0]; });

      // Every edit, as the lines that stayed on either side of it. `was` is the line that each edited one came from.
      var edits = [], last = -1, was = {}, isWhole = {};
      for (var i = 0; i <= B.length; i++) {
        if (i < B.length && kept[i] < 0) { continue; }
        var top = last < 0 ? -1 : kept[last], end = i < B.length ? kept[i] : N.length;
        if (i - last > 1 || end - top > 1) {
          edits.push({ b: last, bEnd: i, n: top, nEnd: end });
          for (var k = 1; k < Math.min(i - last, end - top); k++) {
            was[top + k] = last + k;
            isWhole[top + k] = i - last === end - top;
          }
        }
        // The words are the same, but the normal view wrote them another way.
        if (i < B.length && N[kept[i]] !== B[i]) {
          edits.push({ b: i - 1, bEnd: i + 1, n: kept[i] - 1, nEnd: kept[i] + 1, isSpacing: true });
          was[kept[i]] = i;
          isWhole[kept[i]] = true;
        }
        last = i;
      }
      if (!edits.length) { return given; }

      // An edit to a paragraph, a heading or a table's rows, between lines the normal view leaves alone, can't change
      // what the lines around it are.
      function isPlain(edit) {
        var old = B.slice(edit.b + 1, edit.bEnd), next = N.slice(edit.n + 1, edit.nEnd), inTable = true;
        if (edit.isSpacing || !old.length || !next.length) { return false; }
        for (var i = edit.b + 1; i < edit.bEnd; i++) {
          if (!untouched(i) && tables[i] < 0) { return false; }
          if (!pieces[owner[i]].pair || literal[i]) { return false; }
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

      // The lines from `up` to `down`. `way` says how much of them is the file's: 0 its lines and the style of the edited
      // ones, 1 its lines, 2 nothing.
      function put(up, down, way) {
        var out = [], n = up < 0 ? 0 : kept[up], stop = down < B.length ? kept[down] + 1 : N.length;
        function wayOf(n) { return typeof way === "number" ? way : way[n] || 0; }
        function lineAt(n) {
          var line = write && was[n] !== undefined && !wayOf(n) ? inFileStyle(was[n], N[n], isWhole[n]) : N[n];
          // Words behind the last bar aren't a cell.
          return rows[n] >= 0 && plain[rows[n]] && cellsOf(line).length <= cellsOf(N[rows[n]]).length ? plainRow(line) : line;
        }
        function takeUpTo(end) { for (; n < end; n++) { out.push(lineAt(n) + ending); } }
        for (var at = up < 0 ? 0 : owner[up], to = down < B.length ? owner[down] : pieces.length - 1; at <= to; at++) {
          var piece = pieces[at], i = piece.b, own = piece.bEnd > i;
          if (!own) {
            // The normal view left these out. They go with the lines around them.
            var above = i > 0 && kept[i - 1] >= 0, below = i < B.length && kept[i] >= 0;
            if (!(above || below) || (above && wayOf(kept[i - 1]) > 1) || (below && wayOf(kept[i]) > 1)) { continue; }
            if (!above && below) { takeUpTo(kept[i]); }
            out.push.apply(out, G.slice(piece.g, piece.gEnd));
            continue;
          }
          for (var k = i; k < piece.bEnd; k++) {
            if (kept[k] < 0 || wayOf(kept[k]) > 1 || (k > i && kept[k] !== kept[k - 1] + 1) || (N[kept[k]] !== B[k] && tables[k] < 0)) { own = false; }
          }
          if (!own) {
            for (; i < piece.bEnd; i++) { if (kept[i] >= 0) { takeUpTo(kept[i] + 1); } }
            continue;
          }
          takeUpTo(kept[i]);
          out.push.apply(out, G.slice(piece.g, piece.gEnd));
          n = kept[piece.bEnd - 1] + 1;
        }
        takeUpTo(stop);
        return out;
      }

      // Some lines mean something else beside an edit, such as a list's with another indent. So see what the normal view
      // makes of the whole list, quote or paragraph around it, from one untouched paragraph to the next.
      function isEdge(i) {
        return !literal[i] && untouched(i) && kept[i] >= 0 && !B[i].trim() && i + 1 < B.length && B[i + 1].trim() && !literal[i + 1] &&
          untouched(i + 1) && kept[i + 1] === kept[i] + 1 && N[kept[i + 1]] === B[i + 1] && !NESTS.test(B[i + 1]) &&
          !UNDERLINE.test(B[i + 1]);   // a text that starts with a rule can have properties
      }
      var ways = {}, done = -1;
      edits.forEach(function (edit) {
        if (isPlain(edit) || edit.b < done) { return; }
        var up = edit.b, down = edit.bEnd;
        while (up >= 0 && !isEdge(up)) { up--; }
        // An edit further down can be in the same list.
        while (down < B.length && !isEdge(down)) { down++; }
        done = down;
        var first = up < 0 ? 0 : kept[up], stop = down < B.length ? kept[down] + 1 : N.length, theirs = N.slice(first, stop).join("\n");
        var way = 0;
        while (way < 2 && !same(put(up, down, way).join("\n").replace(/\r/g, ""), theirs)) { way++; }
        for (var n = first; way && n < stop; n++) { ways[n] = way; }
      });
      var out = put(-1, B.length, ways);
      // A rule that now opens the file could turn the text above another line of dashes into properties.
      var first = out.findIndex(function (line) { return line.trim(); });
      if (write && first >= 0 && /^---\s*$/.test(out[first]) && !startsAlike(out) && !same(out.join("\n").replace(/\r/g, ""), N.join("\n"))) {
        out = N.map(function (line) { return line + ending; });
      }
      if (!keepsWords(out, N)) { out = N.map(function (line) { return line + ending; }); }
      // The file's last line has no line end to add.
      if (out.length) { out[out.length - 1] = out[out.length - 1].replace(/\r$/, ""); }
      return out.join("\n");
    };
  }

  window.OuroKeepLines = { create: create, tidy: tidy };
})();
