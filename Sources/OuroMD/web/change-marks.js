(function () {
  "use strict";

  function matches(before, after) {
    var pairs = [], first = 0, oldEnd = before.length, newEnd = after.length;
    while (first < oldEnd && first < newEnd && before[first].signature === after[first]) {
      pairs.push([first, first]); first++;
    }
    while (oldEnd > first && newEnd > first && before[oldEnd - 1].signature === after[newEnd - 1]) {
      oldEnd--; newEnd--;
    }
    var m = oldEnd - first, n = newEnd - first;
    // Bound quadratic work; large rewrites use increasing passage matches.
    if (m * n <= 4000000) {
      var width = n + 1, table = new Uint32Array((m + 1) * width);
      for (var i = m - 1; i >= 0; i--) {
        for (var j = n - 1; j >= 0; j--) {
          table[i * width + j] = before[first + i].signature === after[first + j]
            ? 1 + table[(i + 1) * width + j + 1]
            : Math.max(table[(i + 1) * width + j], table[i * width + j + 1]);
        }
      }
      var a = 0, b = 0;
      while (a < m && b < n) {
        if (before[first + a].signature === after[first + b]) {
          pairs.push([first + a++, first + b++]);
        } else if (table[(a + 1) * width + b] >= table[a * width + b + 1]) { a++; }
        else { b++; }
      }
    } else {
      var positions = new Map();
      for (var p = first; p < newEnd; p++) {
        if (!positions.has(after[p])) { positions.set(after[p], []); }
        positions.get(after[p]).push(p);
      }
      var oldCounts = new Map(), candidatesCount = 0;
      for (var q = first; q < oldEnd; q++) {
        var key = before[q].signature;
        oldCounts.set(key, (oldCounts.get(key) || 0) + 1);
        candidatesCount += (positions.get(key) || []).length;
      }
      var tails = [], links = [];
      for (var q = first; q < oldEnd; q++) {
        var candidates = positions.get(before[q].signature);
        if (!candidates) { continue; }
        // Highly repetitive rewrites use only unique anchors, keeping the
        // candidate budget bounded instead of allocating an unbounded diff.
        if (candidatesCount > 250000 && (candidates.length !== 1 || oldCounts.get(before[q].signature) !== 1)) { continue; }
        for (var c = candidates.length - 1; c >= 0; c--) {
          var nextIndex = candidates[c], lo = 0, hi = tails.length;
          while (lo < hi) {
            var mid = (lo + hi) >>> 1;
            if (links[tails[mid]].next < nextIndex) { lo = mid + 1; } else { hi = mid; }
          }
          links.push({ old: q, next: nextIndex, previous: lo ? tails[lo - 1] : -1 });
          tails[lo] = links.length - 1;
        }
      }
      var chain = [], link = tails.length ? tails[tails.length - 1] : -1;
      while (link >= 0) {
        chain.push([links[link].old, links[link].next]);
        link = links[link].previous;
      }
      pairs = pairs.concat(chain.reverse());
    }
    while (oldEnd < before.length) { pairs.push([oldEnd++, newEnd++]); }
    return pairs;
  }

  function similarity(a, b) {
    var prefix = 0, suffix = 0, max = Math.min(a.length, b.length);
    while (prefix < max && a[prefix] === b[prefix]) { prefix++; }
    while (suffix < max - prefix && a[a.length - 1 - suffix] === b[b.length - 1 - suffix]) { suffix++; }
    return (prefix + suffix) / Math.max(1, a.length, b.length);
  }

  function reconcile(before, after, external) {
    var result = after.map(function (signature) {
      return { signature: signature, marked: false, deletion: false, seen: false, atEnd: false };
    });
    var pairs = matches(before, after), oldStart = 0, newStart = 0, moves = [], lost = (before.lost || []).slice();
    var matched = new Set(pairs.map(function (pair) { return pair[1]; }));
    pairs.concat([[before.length, after.length]]).forEach(function (pair) {
      var oldStop = pair[0], newStop = pair[1];
      if (external) {
        for (var j = newStart; j < newStop; j++) { result[j].marked = true; }
        if (oldStop > oldStart && newStop === newStart) {
          var gap = Math.min(newStop, result.length - 1);
          if (gap < 0) {
            result.push({ signature: "", marked: true, deletion: true, seen: false, atEnd: false });
          } else {
            var kept = result[gap].marked && !result[gap].deletion;
            result[gap].marked = true; result[gap].deletion = !kept;
            result[gap].seen = false; result[gap].atEnd = !kept && newStop === after.length;
          }
        }
      } else {
        for (var k = oldStart; k < oldStop; k++) {
          if (!before[k].marked) { continue; }
          // A passage the person moved takes its cue along.
          var moved = newStart === newStop || after.slice(newStart, newStop).indexOf(before[k].signature) < 0
            ? after.findIndex(function (signature, at) { return signature === before[k].signature && !matched.has(at); }) : -1;
          if (moved >= 0 && !before[k].deletion) { moves.push([moved, before[k]]); continue; }
          // One the person deleted takes it away, and brings it back if it is pasted or undone. A cue for something an
          // agent deleted stays where that was.
          if (newStart === newStop && after.length && !before[k].deletion) { lost.push(before[k]); continue; }
          var target = Math.min(newStart + k - oldStart, newStop - 1), score = -1;
          for (var t = newStart; t < newStop; t++) {
            var s = similarity(before[k].signature, after[t]);
            if (s > score) { score = s; target = t; }
          }
          if (target < newStart) { target = Math.min(newStop, result.length - 1); }
          if (target >= 0) {
            result[target] = Object.assign({}, before[k], { signature: after[target] });
          } else if (!after.length) {
            result.push(Object.assign({}, before[k], { signature: "" }));
          }
        }
      }
      if (oldStop < before.length && newStop < after.length) {
        var gapMark = result[newStop];
        result[newStop] = Object.assign({}, before[oldStop], { signature: after[newStop] });
        if (gapMark.marked) {
          // A passage with a cue of its own keeps it: the short cue for a deletion would hide it.
          if (!before[oldStop].marked || before[oldStop].deletion) {
            result[newStop].deletion = gapMark.deletion; result[newStop].atEnd = gapMark.atEnd;
          }
          result[newStop].marked = true; result[newStop].seen = false;
        }
      }
      oldStart = oldStop + 1; newStart = newStop + 1;
    });
    moves.forEach(function (move) { result[move[0]] = Object.assign({}, move[1]); });
    result.lost = lost.filter(function (row) {
      var back = after.findIndex(function (signature, at) {
        return signature === row.signature && !matched.has(at) && !result[at].marked;
      });
      if (back >= 0) { result[back] = Object.assign({}, row); }
      return back < 0;
    });
    return result;
  }

  function passed(mark, rect, viewport, top) {
    return mark.seen && (rect.bottom <= (top || 0) || rect.top >= viewport - 32);
  }

  function create(options) {
    var rows = [], generation = 0, pending = false, queued = false, scrollPending = false;
    var activeTicket = null, snapshotMarkdown = null, snapshotSignatures = [];
    var observedRoot = null, observedNodes = [], resizeObserver = null;
    var overlay = document.getElementById("ouro-change-marks");
    var nextButton = document.getElementById("ouro-next-change");
    var offscreen = [];

    // A quote, a callout and the footnotes are read paragraph by paragraph, with or without a list in them.
    var HOLDERS = "UL, OL, BLOCKQUOTE, DIV:not(.vditor-ir__node)";
    var BLOCKS = "P, UL, OL, BLOCKQUOTE, DIV, PRE, TABLE, HR, H1, H2, H3, H4, H5, H6";

    // What follows a list item's own first line or paragraph.
    function afterFirstWords(item) {
      if (item.tagName !== "LI") { return null; }
      return Array.from(item.children).find(function (node, index) {
        return node.matches(BLOCKS) && !(index === 0 && node.tagName === "P");
      }) || null;
    }

    // Every list item is a passage, however deep it is, so a cue stands beside the item that changed. Whatever is inside
    // it after its first words is a passage too.
    function passageNodes(root) {
      var nodes = [];
      Array.from(root.children).forEach(function (node) {
        if (node.matches("script, style, .vditor-ir__preview")) { return; }
        if (node.matches(HOLDERS) && node.children.length) { nodes.push.apply(nodes, passageNodes(node)); return; }
        var rest = afterFirstWords(node);
        if (!rest) { nodes.push(node); return; }
        var own = ownContent(node);
        if (own.textContent.trim() || own.querySelector("input, img")) { nodes.push(node); }
        for (; rest; rest = rest.nextElementSibling) { nodes.push.apply(nodes, passageNodes({ children: [rest] })); }
      });
      return nodes;
    }

    function ownContent(node) {
      if (!afterFirstWords(node)) { return node; }
      var own = node.cloneNode(true), rest = afterFirstWords(own);
      while (rest) { var next = rest.nextSibling; rest.remove(); rest = next; }
      return own;
    }

    // The bars stand in one line at the edge of the page, however far in the passage is.
    function passageRect(node, root) {
      var rect = node.getBoundingClientRect(), block = node;
      var inner = afterFirstWords(node);
      while (block !== root && block.parentElement && block.parentElement !== root) { block = block.parentElement; }
      return { left: block.getBoundingClientRect().left, top: rect.top,
        bottom: Math.max(rect.top + 3, inner ? inner.getBoundingClientRect().top : rect.bottom) };
    }

    // The lists and quotes a passage is in, so that one moved in or out a level has changed.
    function place(node) {
      var path = node.tagName;
      for (var outer = node.parentElement; outer; outer = outer.parentElement) {
        if (outer.matches("UL, OL, BLOCKQUOTE")) { path = outer.tagName + ">" + path; }
      }
      return path;
    }

    function signatures(nodes) {
      return nodes.map(function (passage) {
        var node = ownContent(passage);
        var formatting = Array.from(node.querySelectorAll("strong, em, del, a, code, img, input")).map(function (el) {
          var destination = el.tagName === "A" ? el.getAttribute("href")
            : el.tagName === "IMG" ? el.getAttribute("src") + "|" + el.getAttribute("alt")
            : el.tagName === "INPUT" ? (el.hasAttribute("checked") ? "ticked" : "") : "";
          return el.tagName + ":" + destination;
        }).join(",");
        return place(passage) + "|" + options.text(node) + "|" + formatting;
      });
    }

    function markdownSignatures(md) {
      var html = options.renderMarkdown(md);
      if (html === null) { return null; }
      var template = document.createElement("template");
      template.innerHTML = html;
      return md.trim() ? signatures(passageNodes(template.content)) : [];
    }

    // Markdown has no empty nested item, so while the person starts one the page has a passage more than the Markdown.
    function besideMarkdown(nodes) {
      if (nodes.length === snapshotSignatures.length) { return nodes; }
      var beside = [], last = -1;
      var pairs = new Map(matches(snapshotSignatures.map(function (signature) { return { signature: signature }; }), signatures(nodes)));
      snapshotSignatures.forEach(function (_, index) {
        last = pairs.has(index) ? pairs.get(index) : Math.min(last + 1, nodes.length - 1);
        beside.push(nodes[last]);
      });
      return beside;
    }

    function passages() {
      var root = options.root(), nodes = root ? passageNodes(root) : [];
      // Parse only when Markdown changes. The same canonical snapshots in
      // source and rendered modes keep local typing out of external edits.
      if (options.markdown && options.renderMarkdown) {
        var md = options.markdown();
        if (md !== snapshotMarkdown) {
          var next = markdownSignatures(md);
          if (next === null) { return null; }
          snapshotSignatures = next;
          snapshotMarkdown = md;
        }
        return { nodes: besideMarkdown(nodes), signatures: snapshotSignatures };
      }
      return {
        nodes: nodes,
        signatures: signatures(nodes)
      };
    }

    function update(scrolled) {
      if (!overlay || !nextButton || pending) { return; }
      var current = passages();
      if (!current) {
        overlay.replaceChildren(); nextButton.hidden = true; return;
      }
      rows = reconcile(rows, current.signatures, false);
      overlay.replaceChildren();
      offscreen = [];
      if (options.mode() === "sv" || !options.root()) { nextButton.hidden = true; return; }
      var root = options.root();
      var top = options.viewportTop ? options.viewportTop() : 0;
      // A list item can't grow without its list growing.
      var blocks = Array.from(root.children);
      if (resizeObserver && (observedRoot !== root || observedNodes.length !== blocks.length
          || blocks.some(function (node, index) { return node !== observedNodes[index]; }))) {
        resizeObserver.disconnect(); resizeObserver.observe(root); observedRoot = root;
        observedNodes = blocks;
        observedNodes.forEach(function (node) { resizeObserver.observe(node); });
      }
      var bars = [];
      rows.forEach(function (mark, index) {
        if (!mark.marked) { return; }
        var node = current.nodes[index] || options.root();
        if (!node) { return; }
        if (!node.getClientRects().length) { return; }
        var rect = passageRect(node, root);
        var bounds = mark.deletion
          ? { top: mark.atEnd ? rect.bottom - 3 : rect.top, bottom: mark.atEnd ? rect.bottom : rect.top + 3 }
          : rect;
        var visible = bounds.bottom > top && bounds.top < window.innerHeight - 32;
        if (scrolled && passed(mark, bounds, window.innerHeight, top)) { mark.marked = false; return; }
        if (visible) { mark.seen = true; }
        else { offscreen.push({ node: node, rect: bounds }); }
        var bar = document.createElement("span");
        bar.className = "ouro-change-mark" + (mark.deletion ? " ouro-change-deletion" : "");
        bar.style.left = Math.max(3, rect.left - 10) + "px";
        bar.style.top = bounds.top - top + "px";
        bar.style.height = Math.max(3, bounds.bottom - bounds.top) + "px";
        bars.push(bar);
      });
      // Together, after every place has been read: one at a time, each would lay the page out again.
      overlay.replaceChildren.apply(overlay, bars);
      nextButton.hidden = offscreen.length === 0;
    }

    function schedule(scrolled) {
      scrollPending = scrollPending || scrolled;
      if (queued) { return; }
      queued = true;
      setTimeout(function () {
        queued = false;
        var scroll = scrollPending; scrollPending = false;
        update(scroll);
      }, 16);
    }

    nextButton.addEventListener("click", function () {
      update(false);
      var next = offscreen.find(function (item) { return item.rect.top >= window.innerHeight - 32; }) || offscreen[0];
      if (!next) { return; }
      var scroller = options.scroller ? options.scroller() : document.scrollingElement || document.documentElement;
      var top = options.viewportTop ? options.viewportTop() : 0;
      scroller.scrollBy({ top: next.rect.top - top - 80, behavior: "auto" });
      // Source/preview panes can have their own scroll container.
      if (scroller.scrollTop === 0 && next.rect.top > window.innerHeight) {
        next.node.scrollIntoView({ block: "center", behavior: "auto" });
      }
      update(false);
    });
    window.addEventListener("scroll", function () { schedule(true); }, true);
    window.addEventListener("resize", function () { schedule(false); });
    document.getElementById("editor").addEventListener("load", function () { schedule(false); }, true);
    if (window.ResizeObserver) {
      resizeObserver = new ResizeObserver(function () { schedule(false); });
    }
    return {
      update: function () { schedule(false); },
      begin: function (md) {
        if (pending && activeTicket) {
          var current = passages();
          if (current && activeTicket.target !== null) {
            rows = reconcile(activeTicket.rows, activeTicket.target, true);
            rows = reconcile(rows, current.signatures, false);
          }
          pending = false;
        }
        update(false);
        pending = true;
        activeTicket = {
          generation: ++generation,
          rows: Object.assign(rows.map(function (row) { return Object.assign({}, row); }), { lost: rows.lost }),
          target: options.renderMarkdown ? markdownSignatures(md) : null
        };
        return activeTicket;
      },
      finish: function (ticket) {
        if (ticket.generation !== generation) { return; }
        var current = passages();
        if (current && ticket.target !== null) {
          rows = reconcile(ticket.rows, ticket.target, true);
          rows = reconcile(rows, current.signatures, false);
        }
        pending = false;
        scrollPending = false;
        update(false);
      },
      reset: function () {
        generation++; pending = false; rows = []; activeTicket = null; scrollPending = false;
        snapshotMarkdown = null; snapshotSignatures = [];
        overlay.replaceChildren(); nextButton.hidden = true;
      }
    };
  }

  window.OuroChangeMarks = { matches: matches, reconcile: reconcile, passed: passed, create: create };
})();
