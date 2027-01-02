// Bridge between the native app and the Vditor instant-rendering editor.
// Native -> JS: window.ouro.{setValue,getValue,getHTML,setTheme,setMode,setOutline,exec,markSaved,focus}
// JS -> Native: window.webkit.messageHandlers.ouro.postMessage({type,...})
(function () {
  "use strict";

  var vditor = null;
  var ready = false;
  var dirty = false;
  // True while a Writing Tools session (rewrite, proofread, "Write with Siri")
  // is editing the page. WebKit tracks the text it is rewriting with live DOM
  // ranges, so during a session we leave the DOM alone: no Vditor re-render,
  // no post-render decoration. When the session ends we fold the result back
  // into Vditor in one step (see endWritingToolsSession).
  var writingToolsActive = false;
  var qolInstalled = false;
  var referenceLinkCache = null;
  var referenceLinkError = "";
  var footnoteReservationCache = null;
  var anchorRequestGeneration = 0;
  var resetTableScrollPending = false;
  var resetTablesSeen = (typeof WeakSet === "function") ? new WeakSet() : null;
  var initialTheme = window.__ouroInitialTheme || {};
  var state = { mode: "ir", value: "", given: "", outline: false, editable: true, uiTheme: initialTheme.uiMode || "classic", focus: false, typewriter: false, codeTheme: initialTheme.codeTheme || "github" };
  var changeMarks = window.OuroChangeMarks.create({
    root: function () { return ready ? changeRoot() : null; },
    viewportTop: editorViewportTop,
    scroller: pageScroller,
    text: changeText,
    mode: function () { return state.mode; },
    markdown: function () { return ready && vditor ? vditor.getValue() : state.value; },
    renderMarkdown: function (md) {
      return ready && vditor ? vditor.vditor.lute.Md2VditorIRDOM(md) : null;
    }
  });

  function post(type, extra) {
    try {
      var msg = { type: type };
      if (extra) { for (var k in extra) { msg[k] = extra[k]; } }
      window.webkit.messageHandlers.ouro.postMessage(msg);
    } catch (e) { /* not running inside the app */ }
  }

  function themeBackgroundCSS(background) {
    return "html,body,#editor,.vditor,.vditor-content{background:" + background + " !important;background-color:" + background + " !important;}";
  }

  function setImportantBackground(el, background) {
    if (!el || !el.style || !background) { return; }
    el.style.setProperty("background", background, "important");
    el.style.setProperty("background-color", background, "important");
  }

  function applyThemeBackground(background) {
    if (!background) { return; }
    var target = document.head || document.documentElement;
    var tag = document.getElementById("ouro-initial-background");
    if (!tag && target) {
      tag = document.createElement("style");
      tag.id = "ouro-initial-background";
      target.appendChild(tag);
    }
    if (tag) { tag.textContent = themeBackgroundCSS(background); }
    setImportantBackground(document.documentElement, background);
    setImportantBackground(document.body, background);
    setImportantBackground(document.getElementById("editor"), background);
  }

  applyThemeBackground(initialTheme.background || "");

  function editorViewportTop() {
    return parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--ouro-header-inset")) || 0;
  }

  // Source mode's typing side scrolls by itself; everywhere else the page does.
  function pageScroller() {
    return (state.mode === "sv" && document.querySelector("#editor .vditor-sv")) ||
      document.scrollingElement || document.documentElement;
  }

  // How far the last line of one of Source mode's sides is below what that side shows.
  // Its scroll height can't say: themes and typewriter mode leave blank space under the text.
  function endBelow(side, text) {
    var last = text && text.lastElementChild;
    return last ? last.getBoundingClientRect().bottom - side.getBoundingClientRect().bottom : 0;
  }

  // Typing scrolls only far enough to show the cursor, and a blank line can follow the one it's on.
  function typingSideShowsEnd(side) { return endBelow(side, side) < 40; }

  // Where the preview was last put to show its end, or null when it isn't following the end.
  var previewEndShownAt = null;

  // A picture has no height until it loads, then pushes the end down. A preview scrolled since then stays put.
  function previewIsWhereItsEndWasShown(preview) {
    return previewEndShownAt !== null && Math.abs(preview.scrollTop - previewEndShownAt) < 2;
  }

  // The first code in a window gets its styles after it's drawn, which makes it taller and pushes the end down too.
  var lastCode = null, lastCodeShownAt = 0, lastCodeGrowth = new ResizeObserver(function () {
    var preview = document.querySelector("#editor .vditor-preview");
    if (state.mode === "sv" && preview && lastCode && Math.abs(lastCode.scrollTop - lastCodeShownAt) < 2 &&
        previewIsWhereItsEndWasShown(preview)) { showPreviewEnd(); }
  });

  function followGrowthOf(code) {
    if (code === lastCode) { return; }
    lastCodeGrowth.disconnect();
    lastCode = code;
    if (code) { lastCodeGrowth.observe(code, { box: "border-box" }); }
  }

  function showPreviewEnd() {
    var preview = document.querySelector("#editor .vditor-preview");
    if (!preview) { return; }
    var drawn = preview.querySelector(".vditor-reset"), below = endBelow(preview, drawn);
    if (below > 0) { preview.scrollTop += below + 24; }
    previewEndShownAt = preview.scrollTop;
    // Vditor makes code taller than the window scroll inside its own box, in a quote or a list too.
    var last = drawn && drawn.lastElementChild;
    while (last && last.tagName !== "PRE") { last = last.lastElementChild; }
    var code = last && last.querySelector("code");
    if (code) {
      code.scrollTop = code.scrollHeight;
      lastCodeShownAt = code.scrollTop;
    }
    followGrowthOf(code || null);
  }

  // Vditor places the preview in proportion as the typing side scrolls, which can leave out the end.
  function keepPreviewEndInView() {
    var side = document.querySelector("#editor .vditor-sv"), preview = document.querySelector("#editor .vditor-preview");
    previewEndShownAt = null;
    followGrowthOf(null);
    if (!side) { return; }
    side.addEventListener("scroll", function () {
      if (state.mode === "sv" && typingSideShowsEnd(side)) { showPreviewEnd(); }
    });
    if (preview) {
      preview.addEventListener("load", function () {
        if (state.mode === "sv" && previewIsWhereItsEndWasShown(preview)) { showPreviewEnd(); }
      }, true);
    }
  }

  function cursorIsAtTheEnd(side) {
    var selection = window.getSelection();
    // Replacing the text, as another program's change does, leaves the cursor on the side itself, at a place that may be gone.
    if (!selection.rangeCount || selection.focusNode === side || !side.contains(selection.focusNode)) { return false; }
    var rest = document.createRange();
    rest.selectNodeContents(side);
    rest.setStart(selection.focusNode, selection.focusOffset);
    // A bracket or quote you open gets its pair after the cursor, which can finish a picture's address before you do.
    return !/[^\s\u200b)\]}"]/.test(rest.toString());
  }

  // The headings the outline lists, in its order. Raw HTML in a table makes one on Source mode's typing side too.
  function outlineHeadings() {
    return Array.prototype.filter.call(document.querySelectorAll(".vditor-reset :is(h1, h2, h3, h4, h5, h6)"),
      function (heading) { return !heading.closest(".vditor-sv"); });
  }

  // The `<h1>`s in a piece of raw HTML, leaving out any in its comments.
  function rawHeadings(html) {
    var found = [], tag = /<!--[\s\S]*?(?:-->|$)|<h([1-6])\b[^>]*>/gi, match;
    while ((match = tag.exec(html))) {
      if (match[1]) { found.push({ level: match[1], at: match.index + match[0].length }); }
    }
    return found;
  }

  // The text beside a piece of Source mode's typing side, on the same line.
  function restOfLine(node, side) {
    var text = "";
    for (node = node[side]; node && !/\n/.test(node.textContent); node = node[side]) {
      text = side === "previousSibling" ? node.textContent + text : text + node.textContent;
    }
    return text;
  }

  // The preview draws footnotes last. In the text, one starts with its name, and what else it holds is indented under it.
  // Gives a test for whether a piece of Source mode's typing side is in one, or with `up`, whether the line above it is.
  function footnoteTest(side) {
    var starts = new Map(), length = 0, walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      for (var el = walk.currentNode.parentElement; el !== side && !starts.has(el); el = el.parentElement) { starts.set(el, length); }
      length += walk.currentNode.length;
    }
    var at = 0, inNote = false, ends = [], notes = [];
    side.textContent.split("\n").forEach(function (line) {
      if (/^\[\^[^\]]*\]:/.test(line)) { inNote = true; } else if (/^ {0,3}[^\s\u200b]/.test(line)) { inNote = false; }
      at += line.length + 1;
      ends.push(at);
      notes.push(inNote);
    });
    return function (node, up) {
      var low = 0, high = ends.length - 1, place = starts.get(node);
      while (low < high) {
        var middle = (low + high) >> 1;
        if (ends[middle] > place) { high = middle; } else { low = middle + 1; }
      }
      return !!notes[low - (up ? 1 : 0)];
    };
  }

  // The line break before an underlined heading's marker, which can be indented.
  function lineBreakAbove(marker) {
    var node = marker;
    while (node.previousSibling && !/\n/.test(node.textContent)) { node = node.previousSibling; }
    return node;
  }

  function lettersOf(text) { return text.toLowerCase().replace(/[^\p{L}\p{N}]/gu, ""); }

  // Where Source mode's typing side has the heading the preview draws, or null if the two can't be matched for certain.
  function headingInSource(heading) {
    var note = ".footnotes-defs-div", side = document.querySelector("#editor .vditor-sv"), found = [];
    if (!side || heading.closest(note)) { return null; }
    var drawn = Array.prototype.filter.call(document.querySelectorAll("#editor .vditor-preview .vditor-reset :is(h1,h2,h3,h4,h5,h6)"),
      function (h) { return !h.closest(note); });
    var isInFootnote = footnoteTest(side);
    side.querySelectorAll("[data-type='heading-marker'], .vditor-sv__marker").forEach(function (marker) {
      if (marker.dataset.type === "heading-marker") {
        if (!isInFootnote(marker, !/#/.test(marker.textContent))) { found.push({ level: (/\bh([1-6])\b/.exec(marker.className) || [])[1], node: marker }); }
      } else if (/^</.test(marker.textContent) && !isInFootnote(marker)) {
        rawHeadings(marker.textContent).forEach(function (raw) { found.push({ level: raw.level, node: marker, at: raw.at }); });
      }
    });
    var place = found[Array.prototype.indexOf.call(drawn, heading)];
    if (found.length === drawn.length) { return place && place.level === heading.tagName.charAt(1) ? place : null; }
    // Some heading is on one side only, such as raw HTML in a table, so go by the words if no other heading has them.
    var words = lettersOf(heading.textContent);
    var same = found.filter(function (one) {
      if (one.at !== undefined || !words) { return false; }
      var line = /#/.test(one.node.textContent) ? restOfLine(one.node, "nextSibling") : restOfLine(lineBreakAbove(one.node), "previousSibling");
      return lettersOf(line) === words;
    });
    var alike = drawn.filter(function (h) { return lettersOf(h.textContent) === words; });
    return same.length === 1 && alike.length === 1 ? same[0] : null;
  }

  function isHeadingId(node) {
    var part = node.nodeType === 3 ? node.parentElement : node;
    return part.classList.contains("vditor-sv__marker") && /^\s*\{#[^}]*\}\s*$/.test(node.textContent);
  }

  // The spaces or closing `#` that can end a heading's line.
  function isHeadingTail(node) {
    var part = node.nodeType === 3 && node.parentElement.dataset.type === "text" ? node.parentElement : node;
    return /^\s+#*\s*$/.test(node.textContent) && (!part.nextSibling || part.nextSibling.textContent.charAt(0) === "\n");
  }

  // An underlined heading's marker is the line under its words.
  function lastWordsAbove(marker) {
    if (/#/.test(marker.textContent)) { return marker; }
    var node = lineBreakAbove(marker);
    do { node = node.previousSibling || node.parentElement; } while (node.dataset && (node.dataset.type === "newline" || isHeadingId(node) || isHeadingTail(node)));
    return node;
  }

  function putCursorIn(root, node, offset) {
    // The normal view hides Markdown until the cursor is in it, and a cursor can't be put in hidden text.
    var open = "vditor-ir__node--expand";
    root.querySelectorAll("." + open).forEach(function (el) { el.classList.remove(open); });
    for (var el = node.parentElement; el && el !== root; el = el.parentElement) {
      if (el.classList.contains("vditor-ir__node")) { el.classList.add(open); }
    }
    root.focus({ preventScroll: true });
    window.getSelection().collapse(node, offset);
  }

  // The text `count` characters after the start of `from`.
  function textAt(root, from, count) {
    var walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), node;
    walk.currentNode = from;
    while ((node = walk.nextNode())) {
      if (count <= node.length) { return { node: node, offset: count }; }
      count -= node.length;
    }
    return null;
  }

  // Puts the cursor before the `</h1>` that ends the raw HTML heading opened `at` characters into `html`.
  function putCursorInRawHeading(root, html, at) {
    var rest = document.createRange();
    rest.selectNodeContents(root);
    rest.setStart(html, 0);
    var words = rest.toString().slice(at), end = words.search(/<\/h[1-6]/i);
    var place = textAt(root, html, end < 0 ? at : at + words.slice(0, end).replace(/\s+$/, "").length);
    if (place) { putCursorIn(root, place.node, place.offset); }
  }

  // Puts the cursor at the end of a heading's words, without scrolling. Typing at the start would undo the heading.
  // `start` is the heading, or in Source mode the first part of it to look at.
  function putCursorAfterHeading(start) {
    var source = state.mode === "sv", from = start.nodeType === 3 ? start.parentElement : start;
    var root = from.closest("[contenteditable='true']");
    if (!root || !state.editable) { return; }
    var drawn = from.closest(".vditor-ir__preview");
    if (drawn) {
      // Raw HTML in the normal view: its source comes just before what's drawn, which isn't saved.
      var html = drawn.previousElementSibling && drawn.previousElementSibling.firstElementChild;
      var raw = html && rawHeadings(html.textContent)[Array.prototype.indexOf.call(drawn.querySelectorAll("h1, h2, h3, h4, h5, h6"), start)];
      if (raw) { putCursorInRawHeading(root, html, raw.at); }
      return;
    }
    var walk = document.createTreeWalker(source ? root : start, NodeFilter.SHOW_TEXT), last = null;
    walk.currentNode = start;
    for (var node = start.nodeType === 3 ? start : walk.nextNode(); node; node = walk.nextNode()) {
      if (node.parentElement.closest(".vditor-ir__preview")) { continue; }
      if (source ? node.data.charAt(0) === "\n" || (last && (isHeadingId(node) || isHeadingTail(node)))
                 : last && node.parentElement.closest("[data-type='heading-marker'], [data-type='heading-id']")) { break; }
      last = node;
      if (source && node.data.indexOf("\n") > 0) { break; }
    }
    if (!last) { return; }
    var end = last.data.indexOf("\n");
    putCursorIn(root, last, end < 0 ? last.length : end);
  }

  // Vditor calls this just before it redraws the preview, which can put a new line below what the preview shows.
  // Follows only typing at the end: opening a document, or a preview scrolled away from its end, stays where it is.
  function followPreviewEnd(html) {
    var side = document.querySelector("#editor .vditor-sv"), preview = document.querySelector("#editor .vditor-preview");
    var drawn = preview && preview.querySelector(".vditor-reset");
    var atEnd = drawn && drawn.lastElementChild && (endBelow(preview, drawn) < 2 || previewIsWhereItsEndWasShown(preview));
    previewEndShownAt = null;
    if (state.mode === "sv" && side && atEnd && typingSideShowsEnd(side) && cursorIsAtTheEnd(side)) {
      // postRender changes the height of what was drawn; the timer runs after it.
      setTimeout(function () { showPreviewEnd(); previewEndShownAt = preview.scrollTop; }, 0);
    }
    return html;
  }

  // Preserve each theme's own spacing while letting real content scroll behind native glass.
  function applyHeaderFlowPadding() {
    var roots = document.querySelectorAll("#editor .vditor-reset");
    roots.forEach(function (root) {
      root.removeAttribute("data-ouro-header-padding");
      root.style.setProperty("--ouro-content-padding-top", getComputedStyle(root).paddingTop);
      root.setAttribute("data-ouro-header-padding", "");
    });
  }

  // Typing has marked the document edited, and Vditor hasn't reported the edit yet.
  var typing = false;
  // The editor's own text at the last read, and the file's text for it, which the app got.
  var lastRead = null;
  var lastGiven = null;
  var savedAhead = null;
  // Vditor's timer is set to report an edit. `dueText` is what it would have said, once that text is loaded afresh.
  var reportDue = false;
  var dueText = null;
  var loading = false;
  // What has changed since the text was last read: "typed" if Vditor is still to report it, else "edited".
  var changedSinceRead = "";
  function setDirty(d) {
    if (d === dirty && !typing) { return; }
    typing = false;
    dirty = d;
    post("dirty", { dirty: d });
  }

  // Vditor reports an edit only once the person has paused for 0.8 seconds. Say so at the first keystroke, or a save, a
  // close or another program's write in between would take the document for unchanged and lose the words.
  function noteTyping(e) {
    if (e.target.isContentEditable) { countEdit(); }
  }

  var edits = 0;
  function countEdit() {
    edits += 1;
    changedSinceRead = "typed";
    if (!dirty) { postTyping(); }
  }

  // An edit the page makes all at once, such as a replace or an undo.
  function edited() {
    edits += 1;
    changedSinceRead = "edited";
    setDirty(true);
  }

  // At the first key after a document opens, Vditor notes the caret's place for undo by putting a marker in the text.
  // That splits the text and WebKit drops a selection in it, so Command-C copied nothing. Skip it for a selection.
  function keepSelectionAtFirstKey() {
    var undo = vditor.vditor.undo, record = undo.recordFirstPosition;
    undo.recordFirstPosition = function () {
      if (window.getSelection().isCollapsed) { record.apply(undo, arguments); }
    };
  }

  // After undo or redo, the space in front of the caret may not be the last one typed. So each undo step keeps a note of
  // the spaces typed where it ended, and of where a paste after them began.
  function keepTypedSpacesWithUndo() {
    var undo = vditor.vditor.undo, add = undo.addToUndoStack;
    typedSpaces = pastedAt = null;
    undo.addToUndoStack = function () {
      var before = undoStep();
      add.apply(undo, arguments);
      if (undoStep() !== before) {
        undoStep().typedSpaces = typedSpaces;
        if (before) { before.pastedAt = pastedAt; }
      }
      pastedAt = null;
    };
    ["undo", "redo"].forEach(function (way) {
      var step = undo[way];
      undo[way] = function () {
        step.apply(undo, arguments);
        recallTypedSpaces();
      };
    });
  }

  // A paste, and anything else Vditor puts in the page itself, sends no input event. In the normal view Vditor sets a
  // timer to report every edit, so count the edit when the timer is set. Its setValue sets the timer too, and reports
  // nothing. (Source mode reports at once.)
  function countEditsVditorMakes() {
    var ir = vditor.vditor.ir, timer = ir.processTimeoutId;
    var setValue = vditor.setValue;
    vditor.setValue = function () {
      loading = true;
      reportDue = false;
      savedAhead = null;
      try { return setValue.apply(vditor, arguments); } finally { loading = false; }
    };
    Object.defineProperty(ir, "processTimeoutId", {
      configurable: true,
      enumerable: true,
      get: function () { return timer; },
      set: function (id) {
        timer = id;
        if (loading) { return; }
        reportDue = !!id;
        dueText = null;
        if (reportDue) { countEdit(); }
      }
    });
  }

  // Makes a report that loading the text afresh, in this editor or a new one, would have dropped. Autosave waits for it, and it's what notices that a save wrote the normal view's
  // version of undone edits. The timer goes where Vditor's own would, so typing replaces it.
  function reportWhatWasDue() {
    if (!reportDue) { return; }
    var inner = vditor.vditor;
    var id = setTimeout(function () {
      if (inner.currentMode === "ir") {
        // Loaded afresh, the text can lose an empty line or a space at a line's end. A save since then has that version.
        if (vditor.getValue() === savedAhead) { savedAhead = dueText; }
      } else if (dueText === savedAhead && state.given === lastGiven && vditor.getValue() === sourceBase) {
        savedAhead = sourceBase;   // the save wrote the file's own text, which is what Source mode shows
      }
      inner.options.input(dueText);
    }, inner.options.undoDelay);
    loading = true;
    inner[inner.currentMode].processTimeoutId = id;
    loading = false;
  }

  function postTyping() {
    dirty = true;
    typing = true;
    post("dirty", { dirty: true, typing: true });
  }

  var countTimer = null;
  function postCount(value) {
    if (countTimer) { clearTimeout(countTimer); }
    countTimer = setTimeout(function () {
      var text = (value || "").trim();
      var words = text ? text.split(/\s+/).length : 0;
      post("count", { words: words, chars: (value || "").length });
      postOutline();
    }, 250);
  }

  // A heading as the preview draws it. The normal view keeps its Markdown in the page, hidden.
  function headingWords(heading) {
    var words = heading.cloneNode(true);
    words.querySelectorAll(".vditor-ir__marker").forEach(function (marker) { marker.remove(); });
    return words.textContent.replace(/\u200b/g, "").trim();
  }

  function postOutline() {
    var hs = outlineHeadings();
    var items = [];
    for (var i = 0; i < hs.length; i++) {
      items.push({ index: i, level: parseInt(hs[i].tagName.slice(1), 10), text: headingWords(hs[i]) });
    }
    post("outline", { items: items });
  }

  // --- Editor quality-of-life: wrap-the-selection behaviours --------------
  // Typing a paired character (or pasting a URL) while text is selected should
  // *wrap* the selection rather than replace it, like familiar code editors.

  var WRAP_PAIRS = { '"': '"', "'": "'", "`": "`", "(": ")", "[": "]", "{": "}", "*": "*", "_": "_" };

  // Auto-pair on an empty caret is a narrower, opt-out set: brackets and double
  // quotes only. ' and ` are excluded (apostrophes / inline-code collide), and
  // emphasis markers shouldn't silently self-close.
  var autoPair = true;
  var AUTO_OPEN = { "(": ")", "[": "]", "{": "}", '"': '"' };
  var AUTO_CLOSE = { ")": true, "]": true, "}": true, '"': true };

  // True only when the caret/selection lives inside the Vditor editable area, so
  // we never hijack typing in the find bar, rename popover, or other fields.
  function selectionInEditor() {
    var sel = window.getSelection();
    if (!sel || !sel.anchorNode) { return false; }
    var node = sel.anchorNode;
    var el = node.nodeType === 1 ? node : node.parentElement;
    return !!(el && el.closest && el.closest("#editor"));
  }

  function selectedText() {
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed) { return ""; }
    return sel.toString();
  }

  // A bare, single-token URL (or mailto target) — the thing you'd paste onto a
  // word to linkify it. Multi-word clipboard text pastes normally.
  function looksLikeURL(text) {
    var t = (text || "").trim();
    if (!t || /\s/.test(t)) { return false; }
    return /^(https?|ftp|mailto):/i.test(t) || /^www\.[^\s]+\.[^\s]+$/i.test(t);
  }

  function wrapSelection(open, close, selected) {
    document.execCommand("insertText", false, open + selected + close);
    // Re-select the inner text so the selection survives the wrap (lets you
    // stack wraps, e.g. * then * for bold). Best-effort: only the literal pairs
    // stay in one text node; emphasis markers re-render, so we bail gracefully.
    try {
      var sel = window.getSelection();
      if (!sel || sel.rangeCount === 0) { return; }
      var range = sel.getRangeAt(0);
      var node = range.endContainer;
      if (node.nodeType !== 3) { return; }
      var innerEnd = range.endOffset - close.length;
      var innerStart = innerEnd - selected.length;
      if (innerStart < 0 || innerEnd > node.length) { return; }
      var inner = document.createRange();
      inner.setStart(node, innerStart);
      inner.setEnd(node, innerEnd);
      sel.removeAllRanges();
      sel.addRange(inner);
    } catch (e) { /* leave the caret where the insert left it */ }
  }

  // The page is drawn again after each letter, which can leave the next character in a piece of text of its own.
  var BLOCK_TAGS = /^(?:P|LI|UL|OL|TD|TH|TR|TABLE|DIV|PRE|BLOCKQUOTE|H[1-6]|HR|BR)$/;
  function nextTextInBlock(node, offset) {
    var block = node.nodeType === 1 ? node : node.parentElement;
    while (block && !BLOCK_TAGS.test(block.tagName)) { block = block.parentElement; }
    if (!block) { return null; }
    var walk = document.createTreeWalker(block, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    walk.currentNode = node;
    if (node.nodeType === 1 && offset > 0) {
      walk.currentNode = node.childNodes[offset - 1];
      while (walk.currentNode.lastChild) { walk.currentNode = walk.currentNode.lastChild; }
    }
    while (walk.nextNode()) {
      var next = walk.currentNode;
      if (next.nodeType === 1) {
        if (BLOCK_TAGS.test(next.tagName) || next.classList.contains("vditor-ir__preview")) { return null; }
      } else if (/[^\u200b]/.test(next.data)) { return next; }
    }
    return null;
  }

  // Caret neighbours for auto-pairing. Null unless the caret is a collapsed
  // selection. `after` is at `afterOffset` in `afterNode`. Behind bold, code or
  // a link the caret is between two nodes, where `before` is empty.
  function caretContext() {
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0 || !sel.isCollapsed) { return null; }
    var range = sel.getRangeAt(0);
    var node = range.startContainer, inText = node.nodeType === 3;
    var text = inText ? node.nodeValue || "" : "", afterNode = node, afterOffset = range.startOffset;
    if (!inText || !/[^\u200b]/.test(text.slice(afterOffset))) {
      afterNode = nextTextInBlock(node, afterOffset);
      afterOffset = afterNode ? afterNode.data.search(/[^\u200b]/) : 0;
    }
    return {
      sel: sel, node: node, offset: range.startOffset, inText: inText, afterNode: afterNode, afterOffset: afterOffset,
      before: inText && range.startOffset > 0 ? text.charAt(range.startOffset - 1) : "",
      after: afterNode ? afterNode.data.charAt(afterOffset) : ""
    };
  }

  // Returns true if it handled the key (caller should stop). Implements
  // auto-close, skip-over a just-typed closer, and delete-the-empty-pair.
  function handleAutoPair(e) {
    if (!autoPair) { return false; }
    var ctx = caretContext();
    if (!ctx) { return false; }

    if (e.key === "Backspace") {
      if (ctx.before && AUTO_OPEN[ctx.before] === ctx.after) {
        var del = document.createRange();
        del.setStart(ctx.node, ctx.offset - 1);
        del.setEnd(ctx.afterNode, ctx.afterOffset + 1);
        ctx.sel.removeAllRanges();
        ctx.sel.addRange(del);
        document.execCommand("insertText", false, "");
        return true;
      }
      return false;
    }

    // Skip over a just-typed closer instead of inserting a duplicate. For the
    // double quote we also skip when the char ahead is a *curly* variant (“ ”),
    // because macOS smart-quote substitution can replace the straight closer we
    // inserted — without this tolerance the user gets a doubled quote and has to
    // arrow past it. (We also disable that substitution natively, but this keeps
    // the behaviour correct even if it's re-enabled or already in the document.)
    var aheadIsCloser = AUTO_CLOSE[e.key] && ctx.after === e.key;
    var aheadIsCurlyQuote = e.key === '"' && (ctx.after === "“" || ctx.after === "”");
    if (aheadIsCloser || aheadIsCurlyQuote) {
      ctx.sel.collapse(ctx.afterNode, ctx.afterOffset + 1);
      return true;
    }

    var close = AUTO_OPEN[e.key];
    if (close !== undefined && ctx.inText) {
      // Don't auto-close a quote that's hugging a word (closing quote, not opening).
      if (e.key === '"' && /\w/.test(ctx.before)) { return false; }
      document.execCommand("insertText", false, e.key + close);
      ctx.sel.modify("move", "backward", "character");
      return true;
    }
    return false;
  }

  // Source mode's Return leaves selected words in place, and on an emptied list item or quote it ends the list. So put
  // one letter over the words, press Return behind it, then take the letter out.
  function returnOverSelection() {
    var side = vditor.vditor.sv.element, letter = "\uE000";
    if (!state.editable || side.textContent.indexOf(letter) >= 0) { return; }
    // Words selected with the line break after them already have the break Return would make. WebKit's own typing would
    // take the break before them as well.
    var sel = window.getSelection(), range = sel.getRangeAt(0), hasBreak = /\n$/.test(range.toString());
    var typed = document.createTextNode(letter + (hasBreak ? "\n" : ""));
    vditor.vditor.undo.recordFirstPosition(vditor.vditor, { key: "Enter" });
    range.deleteContents();
    range.insertNode(typed);
    // In front of a closing marker, the caret would stop it closing the block.
    var closes = hasBreak && /\uE000\n[ >]*(?:`{3}|~{3}|\$\$|---)/.test(side.textContent);
    sel.collapse(typed, closes ? 1 : typed.length);
    side.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText" }));
    if (!hasBreak) {
      side.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", code: "Enter", bubbles: true, cancelable: true }));
    }
    var walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      for (var at; (at = walk.currentNode.data.indexOf(letter)) >= 0;) { walk.currentNode.deleteData(at, 1); }
    }
    side.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertParagraph" }));
  }

  function installEditorQOL() {
    if (qolInstalled) { return; }
    qolInstalled = true;

    // Capture phase so we decide before Vditor's own key handling replaces the
    // selection with the typed character.
    document.addEventListener("keydown", function (e) {
      if (e.metaKey || e.ctrlKey || e.altKey || e.isComposing) { return; }
      if (!selectionInEditor()) { return; }
      if (e.key === "Enter" && !e.shiftKey && vditor.vditor.currentMode === "sv" && !window.getSelection().isCollapsed &&
          vditor.vditor.sv.element.contains(window.getSelection().anchorNode) && vditor.vditor.sv.element.contains(window.getSelection().focusNode)) {
        e.preventDefault();
        e.stopImmediatePropagation();
        returnOverSelection();
        return;
      }
      // At the start of a paragraph, Vditor takes selected words for a cursor there and joins the paragraph to the one above.
      if (e.key === "Backspace" && !e.shiftKey && state.mode === "sv" && !window.getSelection().isCollapsed) {
        e.stopImmediatePropagation();
        // Across paragraphs, WebKit would leave a line end too many.
        var side = vditor.vditor.sv.element, lines = window.getSelection().getRangeAt(0);
        if (state.editable && /\n/.test(lines.toString()) && side.contains(lines.commonAncestorContainer)) {
          var from = sourceOffset(lines.startContainer, lines.startOffset), all = side.textContent;
          var rest = all.slice(0, from) + all.slice(from + lines.toString().length);
          if (rest.trim()) {
            e.preventDefault();
            setSourceText(rest, from);
          }
        }
        return;
      }
      var selected = selectedText();
      if (selected) {
        var close = WRAP_PAIRS[e.key];
        if (close === undefined) { return; }
        e.preventDefault();
        e.stopImmediatePropagation();
        wrapSelection(e.key, close, selected);
        return;
      }
      // No selection: auto-pairing on the empty caret.
      if (handleAutoPair(e)) {
        e.preventDefault();
        e.stopImmediatePropagation();
      }
    }, true);

    // Paste a URL onto a selection -> [selection](url).
    document.addEventListener("paste", function (e) {
      if (!selectionInEditor()) { return; }
      var selected = selectedText();
      if (!selected) { return; }
      var clip = e.clipboardData || window.clipboardData;
      if (!clip) { return; }
      var text = clip.getData("text/plain");
      if (!looksLikeURL(text)) { return; }
      e.preventDefault();
      e.stopImmediatePropagation();
      document.execCommand("insertText", false, "[" + selected + "](" + text.trim() + ")");
    }, true);

    // Deterministic diagnostic hook for the shipped headless harnesses. It calls
    // the same QOL helpers as the real key/paste listeners without depending on
    // WebKit synthetic key-event delivery, which can hang under off-screen tests.
    window.__ouroQOLTest = {
      key: function (key) {
        if (!selectionInEditor()) { return false; }
        var selected = selectedText();
        if (selected) {
          var close = WRAP_PAIRS[key];
          if (close === undefined) { return false; }
          wrapSelection(key, close, selected);
          return true;
        }
        return handleAutoPair({
          key: key,
          metaKey: false,
          ctrlKey: false,
          altKey: false,
          isComposing: false
        });
      },
      pastePlainText: function (text) {
        if (!selectionInEditor()) { return false; }
        var selected = selectedText();
        text = (text || "").trim();
        if (!selected || !looksLikeURL(text)) { return false; }
        document.execCommand("insertText", false, "[" + selected + "](" + text + ")");
        return true;
      }
    };

    // ⌘-click a link to open it in the default browser. A contenteditable
    // surface never fires WebKit's .linkActivated navigation, and Vditor's own
    // window.open is dropped because the app installs no WKUIDelegate — so
    // without this, links are dead. We require ⌘ (not a plain click) so plain
    // clicks stay free for editing.
    //
    // We handle the gesture on BOTH `mousedown` and `click`, de-duped to fire
    // once. macOS WKWebView does not reliably synthesize a `click` for a
    // ⌘-click inside contenteditable (the mousedown often just places the caret
    // and no click follows), so a click-only handler silently does nothing on
    // the real app even though it works under synthetic dispatch. `mousedown` is
    // delivered reliably; `click` stays as a belt-and-suspenders fallback.
    function urlTokenAtPoint(x, y) {
      // Bare GFM autolinks (https://… or www.…) render as plain text in IR mode
      // — no <a> or link span to hit — so pull the URL token sitting under the
      // click point out of the text node.
      if (x == null || y == null || !document.caretRangeFromPoint) { return ""; }
      var r;
      try { r = document.caretRangeFromPoint(x, y); } catch (err) { return ""; }
      if (!r || !r.startContainer || r.startContainer.nodeType !== 3) { return ""; }
      var text = r.startContainer.nodeValue || "";
      var start = r.startOffset, end = r.startOffset;
      while (start > 0 && !/\s/.test(text.charAt(start - 1))) { start--; }
      while (end < text.length && !/\s/.test(text.charAt(end))) { end++; }
      var tok = text.slice(start, end).trim();
      // GFM autolinks exclude trailing punctuation and an unbalanced ")".
      tok = tok.replace(/[.,;:!?'"\u201c\u201d]+$/, "");
      if (/\)$/.test(tok) && tok.split("(").length <= tok.split(")").length) {
        tok = tok.replace(/\)+$/, "");
      }
      if (/^https?:\/\/\S+$/i.test(tok)) { return tok; }
      if (/^www\.[^\s]+\.[^\s]+$/i.test(tok)) { return "https://" + tok; }
      return "";
    }

    function resolveEditorLinkURL(target, e) {
      if (!target || !target.closest || !target.closest("#editor")) { return ""; }
      // WYSIWYG mode and the Split/preview pane render a real <a href>.
      var a = target.closest("a[href]");
      // Preserve the authored relative target. `a.href` resolves it against the
      // bundled editor HTML, which would point native code at the app resources
      // instead of beside the open Markdown document.
      if (a) { return a.getAttribute("href") || a.href || ""; }
      var reference = target.closest('span[data-type="link-ref"]');
      if (reference) { return resolveReferenceLinkURL(reference); }
      // IR (live-preview) mode renders a [text](url) / <url> link as a
      // <span data-type="a"> with no href — the URL is the text of its
      // .vditor-ir__marker--link child.
      var node = target.closest('span[data-type="a"]');
      var marker = node && node.querySelector(".vditor-ir__marker--link");
      if (marker) { return (marker.textContent || "").trim(); }
      // Bare autolink fallback: resolve a URL token under the click.
      if (e) { return urlTokenAtPoint(e.clientX, e.clientY); }
      return "";
    }

    function isLocalMarkdownTarget(url) {
      var target = (url || "").trim();
      if (target.charAt(0) === "<" && target.charAt(target.length - 1) === ">") {
        target = target.slice(1, -1).trim();
      }
      if (!target || target.charAt(0) === "#") { return false; }
      if (/^(https?|mailto|javascript|data):/i.test(target)) { return false; }
      var path = target.split("#", 1)[0].split("?", 1)[0];
      return /\.(md|markdown|mdown|mkd|mdtext)$/i.test(path);
    }

    var lastLinkOpenAt = 0;
    function maybeOpenEditorLink(e) {
      if (window.__ouroCaptureAnchorDiagnostics) { post("linkphase", { name: "link: resolving " + e.type }); }
      var url = resolveEditorLinkURL(e.target, e);
      if (window.__ouroCaptureAnchorDiagnostics) { post("linkphase", { name: "link: resolved " + (url || "<empty>") }); }
      if (!url) { return; }
      if (url.charAt(0) === "#") {
        if (e.type !== "click") { return; }
        e.preventDefault();
        e.stopImmediatePropagation();
        var root = e.target.closest(".vditor-reset") || renderedAnchorRoot();
        scrollToAnchorTarget(url.slice(1), root);
        return;
      }
      var localMarkdown = isLocalMarkdownTarget(url);
      // External links keep the established ⌘-click gesture so ordinary clicks
      // remain available for editing. A rendered local Markdown link opens on a
      // normal click: it stays inside Ouro MD, in another document window.
      if (!e.metaKey && !(localMarkdown && e.type === "click")) { return; }
      // Swallow the whole gesture (caret placement, Vditor handlers, the
      // synthesized click) so the link opens instead of editing/navigating.
      e.preventDefault();
      e.stopImmediatePropagation();
      // One open per gesture: mousedown fires first; the click ~ms later is
      // suppressed here without re-opening.
      var now = Date.now();
      if (now - lastLinkOpenAt < 700) { return; }
      lastLinkOpenAt = now;
      if (window.__ouroCaptureAnchorDiagnostics) { post("linkphase", { name: "link: posting " + url }); }
      post("openURL", { url: url });
    }
    document.addEventListener("mousedown", maybeOpenEditorLink, true);
    document.addEventListener("click", maybeOpenEditorLink, true);
  }

  function invalidateReferenceLinkCache() {
    referenceLinkCache = null;
    referenceLinkError = "";
    footnoteReservationCache = null;
  }

  function cancelAnchorRequests() {
    anchorRequestGeneration += 1;
  }

  function semanticNodeText(node) {
    var clone = node.cloneNode(true);
    Array.from(clone.querySelectorAll(".vditor-ir__marker")).forEach(function (child) { child.remove(); });
    Array.from(clone.querySelectorAll("img")).forEach(function (image) {
      image.replaceWith(document.createTextNode(image.getAttribute("alt") || ""));
    });
    Array.from(clone.querySelectorAll("br")).forEach(function (lineBreak) {
      lineBreak.replaceWith(document.createTextNode(" "));
    });
    return (clone.textContent || "").replace(/[ \t\r\n]+/g, " ").trim();
  }

  function normalizeReferenceDefinitionLabel(label) {
    var normalized = (label || "")
      .replace(/\\([\x21-\x2F\x3A-\x40\x5B-\x60\x7B-\x7E])/g, "$1")
      .replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, "")
      .replace(/[ \t\r\n]+/g, " ");
    return window.__ouroUnicodeCaseFold(normalized);
  }

  function parseReferenceDefinitionLine(line) {
    var index = 0;
    while (line.charAt(index) === " " && index < 4) { index += 1; }
    if (index > 3 || line.charAt(index) === "\t" || line.charAt(index) !== "[") { return null; }
    index += 1;
    var rawLabel = "";
    var closed = false;
    while (index < line.length) {
      var ch = line.charAt(index);
      if (ch === "\\" && index + 1 < line.length) {
        rawLabel += ch + line.charAt(index + 1);
        index += 2;
        continue;
      }
      if (ch === "]" && line.charAt(index + 1) === ":") {
        index += 2;
        closed = true;
        break;
      }
      rawLabel += ch;
      index += 1;
    }
    if (!closed) { return null; }
    while (/[ \t\r\n]/.test(line.charAt(index))) { index += 1; }

    var destination = "";
    if (line.charAt(index) === "<") {
      index += 1;
      while (index < line.length) {
        var angle = line.charAt(index);
        if (angle === "\\" && index + 1 < line.length) {
          destination += angle + line.charAt(index + 1);
          index += 2;
          continue;
        }
        if (angle === ">") { break; }
        destination += angle;
        index += 1;
      }
      if (line.charAt(index) !== ">") { return null; }
    } else {
      while (index < line.length && !/[ \t\r\n]/.test(line.charAt(index))) {
        if (line.charAt(index) === "\\" && index + 1 < line.length) {
          destination += line.charAt(index) + line.charAt(index + 1);
          index += 2;
        } else {
          destination += line.charAt(index);
          index += 1;
        }
      }
    }

    var label = normalizeReferenceDefinitionLabel(rawLabel);
    destination = destination.replace(/\\([\x21-\x2F\x3A-\x40\x5B-\x60\x7B-\x7E])/g, "$1");
    return label && destination ? { label: label, destination: destination } : null;
  }

  function referenceLabelFromDOM(node) {
    var marker = Array.from(node.children).find(function (child) {
      return child.classList && child.classList.contains("vditor-ir__marker--link");
    });
    if (marker) {
      return normalizeReferenceDefinitionLabel(
        (marker.textContent || "").replace(/^\[/, "").replace(/\]$/, "")
      );
    }
    return normalizeReferenceDefinitionLabel(semanticNodeText(node));
  }

  function referenceLinkDestinations(root) {
    var markdown = state.value;
    var mode = vditor && vditor.vditor ? vditor.vditor.currentMode : state.mode;
    if (referenceLinkCache &&
        referenceLinkCache.markdown === markdown &&
        referenceLinkCache.mode === mode &&
        referenceLinkCache.root === root) {
      return referenceLinkCache.destinations;
    }

    var destinations = [];
    try {
      var references = Array.from(root.querySelectorAll('span[data-type="link-ref"]'));
      var definitions = Object.create(null);
      Array.from(root.querySelectorAll('[data-type="link-ref-defs-block"]')).forEach(function (block) {
        (block.textContent || "").split(/\r?\n/).forEach(function (line) {
          var definition = parseReferenceDefinitionLine(line);
          if (definition &&
              !Object.prototype.hasOwnProperty.call(definitions, definition.label)) {
            definitions[definition.label] = definition.destination;
          }
        });
      });
      destinations = references.map(function (reference) {
        var label = referenceLabelFromDOM(reference);
        return label && Object.prototype.hasOwnProperty.call(definitions, label)
          ? definitions[label]
          : "";
      });
    } catch (error) {
      referenceLinkError = error
        ? "name=" + (error.name || "") + " message=" + (error.message || "") + " stack=" + (error.stack || "")
        : "unknown reference-link error";
      destinations = [];
    }
    referenceLinkCache = { markdown: markdown, mode: mode, root: root, destinations: destinations };
    return destinations;
  }

  function resolveReferenceLinkURL(node) {
    var root = node.closest(".vditor-reset");
    if (!root) { return ""; }
    var references = Array.from(root.querySelectorAll('span[data-type="link-ref"]'));
    var index = references.indexOf(node);
    return index >= 0 ? (referenceLinkDestinations(root)[index] || "") : "";
  }

  function headingBaseSlug(text) {
    var normalized = (text || "").normalize("NFC").toLowerCase().normalize("NFC");
    var out = "";
    for (var ch of normalized) {
      if (/[\p{L}\p{N}]/u.test(ch)) {
        out += ch;
      } else if (ch === " " || ch === "-" || ch === "_") {
        out += "-";
      }
    }
    while (out.indexOf("--") !== -1) { out = out.replace(/--/g, "-"); }
    out = out.replace(/^-+|-+$/g, "");
    return out || "section";
  }

  function nextUniqueHeadingSlug(base, counts, used) {
    var occurrence = counts[base] || 0;
    var candidate = occurrence === 0 ? base : base + "-" + occurrence;
    while (used[candidate]) {
      occurrence += 1;
      candidate = base + "-" + occurrence;
    }
    counts[base] = occurrence + 1;
    used[candidate] = true;
    return candidate;
  }

  function headingText(heading) {
    var clone = heading.cloneNode(true);
    var markers = clone.querySelectorAll(".vditor-ir__marker");
    for (var i = 0; i < markers.length; i++) { markers[i].remove(); }
    var images = clone.querySelectorAll("img");
    for (var j = 0; j < images.length; j++) {
      images[j].replaceWith(document.createTextNode(images[j].getAttribute("alt") || ""));
    }
    var breaks = clone.querySelectorAll("br");
    for (var k = 0; k < breaks.length; k++) {
      breaks[k].replaceWith(document.createTextNode(" "));
    }
    return (clone.textContent || "").replace(/\r\n?|\n/g, " ").trim();
  }

  function isHTMLHeading(node) {
    return !!node &&
      node.namespaceURI === "http://www.w3.org/1999/xhtml" &&
      /^H[1-6]$/.test(node.tagName || "");
  }

  function reserveNonHeadingIDs(root, used) {
    Array.from(root.querySelectorAll("[id]")).forEach(function (node) {
      if (!isHTMLHeading(node) && node.id) { used[node.id] = true; }
    });
  }

  function legacyFootnoteSlug(label, index) {
    var lower = (label || "").toLowerCase();
    var segments = typeof Intl !== "undefined" && Intl.Segmenter
      ? Array.from(new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(lower), function (item) {
          return item.segment;
        })
      : Array.from(lower);
    var out = "";
    for (var i = 0; i < segments.length; i++) {
      var segment = segments[i];
      if (/[\p{L}\p{N}]/u.test(segment)) {
        out += segment;
      } else if (segment === " " || segment === "-" || segment === "_") {
        out += "-";
      }
    }
    while (out.indexOf("--") !== -1) { out = out.replace(/--/g, "-"); }
    out = out.replace(/^-+|-+$/g, "");
    return out || "footnote-" + index;
  }

  function footnoteIndentWidth(line) {
    var width = 0;
    for (var i = 0; i < line.length; i++) {
      if (line.charAt(i) === " ") {
        width += 1;
      } else if (line.charAt(i) === "\t") {
        width += 4;
      } else {
        break;
      }
    }
    return width;
  }

  function footnoteFence(line) {
    if (footnoteIndentWidth(line) > 3) { return null; }
    var trimmed = line.trim();
    var marker = trimmed.charAt(0);
    if (marker !== "`" && marker !== "~") { return null; }
    var length = 0;
    while (trimmed.charAt(length) === marker) { length += 1; }
    return length >= 3 ? { marker: marker, length: length } : null;
  }

  function footnoteDefinitionLabel(line) {
    if (footnoteIndentWidth(line) > 3) { return ""; }
    var trimmed = line.trim();
    if (trimmed.slice(0, 2) !== "[^") { return ""; }
    var close = trimmed.indexOf("]:", 2);
    if (close < 0) { return ""; }
    return trimmed.slice(2, close);
  }

  function footnoteSource(markdown) {
    var lines = (markdown || "").split("\n");
    var body = [];
    var definitions = [];
    var seen = Object.create(null);
    var activeDefinition = -1;
    var activeFence = null;

    lines.forEach(function (line) {
      var fence = footnoteFence(line);
      if (fence) {
        activeDefinition = -1;
        if (activeFence) {
          if (fence.marker === activeFence.marker && fence.length >= activeFence.length) {
            activeFence = null;
          }
        } else {
          activeFence = fence;
        }
        body.push(line);
        return;
      }
      if (activeFence) {
        body.push(line);
        return;
      }

      var label = footnoteDefinitionLabel(line);
      if (label) {
        if (!Object.prototype.hasOwnProperty.call(seen, label)) {
          seen[label] = true;
          definitions.push(label);
          activeDefinition = definitions.length - 1;
        } else {
          activeDefinition = -1;
        }
        return;
      }
      if (activeDefinition >= 0 && line.trim() === "") { return; }
      if (activeDefinition >= 0 && (line.slice(0, 4) === "    " || line.charAt(0) === "\t")) {
        return;
      }
      activeDefinition = -1;
      body.push(line);
    });

    return { definitions: definitions, body: body.join("\n") };
  }

  function footnoteReferenceCounts(markdown, defined) {
    var counts = Object.create(null);
    var activeFence = null;
    (markdown || "").split("\n").forEach(function (line) {
      var fence = footnoteFence(line);
      if (fence) {
        if (activeFence) {
          if (fence.marker === activeFence.marker && fence.length >= activeFence.length) {
            activeFence = null;
          }
        } else {
          activeFence = fence;
        }
        return;
      }
      if (activeFence || footnoteIndentWidth(line) >= 4) { return; }

      var index = 0;
      var backtickRun = 0;
      while (index < line.length) {
        var ch = line.charAt(index);
        if (ch === "\\") {
          index += 2;
          continue;
        }
        if (ch === "`") {
          var run = 1;
          while (line.charAt(index + run) === "`") { run += 1; }
          backtickRun = backtickRun === run ? 0 : (backtickRun === 0 ? run : backtickRun);
          index += run;
          continue;
        }
        if (backtickRun === 0 && line.slice(index, index + 2) === "[^") {
          var close = line.indexOf("]", index + 2);
          if (close >= 0) {
            var label = line.slice(index + 2, close);
            if (Object.prototype.hasOwnProperty.call(defined, label)) {
              counts[label] = (counts[label] || 0) + 1;
            }
            index = close + 1;
            continue;
          }
        }
        index += 1;
      }
    });
    return counts;
  }

  function footnoteReservationsForMarkdown(markdown) {
    var source = footnoteSource(markdown);
    var idsByLabel = Object.create(null);
    var used = Object.create(null);
    source.definitions.forEach(function (label, offset) {
      var base = legacyFootnoteSlug(label, offset + 1);
      var candidate = base;
      var suffix = 1;
      while (used[candidate]) {
        candidate = base + "-" + suffix;
        suffix += 1;
      }
      used[candidate] = true;
      idsByLabel[label] = candidate;
    });
    var counts = footnoteReferenceCounts(source.body, idsByLabel);
    var reservations = [];
    source.definitions.forEach(function (label, offset) {
      var number = offset + 1;
      var custom = idsByLabel[label];
      var referenceCount = Math.max(1, counts[label] || 0);
      reservations.push("fn-" + custom, "footnotes-def-" + number);
      for (var i = 1; i <= referenceCount; i++) {
        reservations.push(i === 1 ? "fnref-" + custom : "fnref-" + custom + "-" + i);
        reservations.push(i === 1 ? "footnotes-ref-" + number : "footnotes-ref-" + number + ":" + i);
      }
    });
    return reservations;
  }

  function reserveCrossRendererFootnoteIDs(used) {
    try {
      var markdown = state.value;
      var reservations;
      if (footnoteReservationCache && footnoteReservationCache.markdown === markdown) {
        reservations = footnoteReservationCache.ids;
      } else {
        reservations = markdown.indexOf("[^") === -1 ? [] : footnoteReservationsForMarkdown(markdown);
        footnoteReservationCache = { markdown: markdown, ids: reservations };
      }
      reservations.forEach(function (id) { used[id] = true; });
    } catch (error) {
      // Existing rendered IDs are still reserved by reserveNonHeadingIDs.
    }
  }

  function headingAnchorMap(root) {
    var counts = Object.create(null);
    var used = Object.create(null);
    reserveNonHeadingIDs(root, used);
    reserveCrossRendererFootnoteIDs(used);
    var anchors = Object.create(null);
    var headings = Array.from(root.querySelectorAll("h1,h2,h3,h4,h5,h6")).filter(isHTMLHeading);
    for (var i = 0; i < headings.length; i++) {
      var base = headingBaseSlug(headingText(headings[i]));
      var slug = nextUniqueHeadingSlug(base, counts, used);
      anchors[slug] = headings[i];
    }
    return anchors;
  }

  function headingIDsForHTML(html) {
    var parsed = new DOMParser().parseFromString(html || "", "text/html");
    var counts = Object.create(null);
    var used = Object.create(null);
    reserveNonHeadingIDs(parsed, used);
    reserveCrossRendererFootnoteIDs(used);
    return Array.from(parsed.querySelectorAll("h1,h2,h3,h4,h5,h6")).filter(isHTMLHeading).map(function (heading) {
      var base = headingBaseSlug(headingText(heading));
      return nextUniqueHeadingSlug(base, counts, used);
    });
  }

  function headingOpeningTagEnd(html, start) {
    var state = "tag-name";
    var quote = "";
    for (var i = start + 1; i < html.length; i++) {
      var ch = html.charAt(i);
      if (quote) {
        if (ch === quote) { quote = ""; }
      } else if (ch === ">") {
        return i;
      } else if (state === "tag-name") {
        if (/\s/.test(ch)) { state = "before-attribute"; }
      } else if (state === "before-attribute") {
        if (/\s/.test(ch) || ch === "/") { continue; }
        state = "attribute-name";
      } else if (state === "attribute-name") {
        if (ch === "=") {
          state = "before-value";
        } else if (/\s/.test(ch)) {
          state = "after-attribute";
        }
      } else if (state === "after-attribute") {
        if (ch === "=") {
          state = "before-value";
        } else if (!/\s/.test(ch)) {
          state = ch === "/" ? "before-attribute" : "attribute-name";
        }
      } else if (state === "before-value") {
        if (/\s/.test(ch)) { continue; }
        if (ch === '"' || ch === "'") {
          quote = ch;
          state = "before-attribute";
        } else {
          state = "unquoted-value";
        }
      } else if (state === "unquoted-value" && /\s/.test(ch)) {
        state = "before-attribute";
      }
    }
    return -1;
  }

  function openingTagAttributes(tag) {
    var attributes = Object.create(null);
    var nameEnd = 1;
    while (nameEnd < tag.length && /[A-Za-z0-9:-]/.test(tag.charAt(nameEnd))) { nameEnd += 1; }
    var i = nameEnd;
    while (i < tag.length - 1) {
      while (i < tag.length - 1 && /\s/.test(tag.charAt(i))) { i += 1; }
      if (tag.charAt(i) === ">" || tag.charAt(i) === "/") { break; }
      var attributeStart = i;
      while (i < tag.length - 1 && !/[\s=/>]/.test(tag.charAt(i))) { i += 1; }
      var attributeName = tag.slice(attributeStart, i).toLowerCase();
      while (i < tag.length - 1 && /\s/.test(tag.charAt(i))) { i += 1; }
      var value = "";
      if (tag.charAt(i) === "=") {
        i += 1;
        while (i < tag.length - 1 && /\s/.test(tag.charAt(i))) { i += 1; }
        var quote = tag.charAt(i);
        if (quote === '"' || quote === "'") {
          var valueStart = i + 1;
          var valueEnd = tag.indexOf(quote, valueStart);
          if (valueEnd < 0) { valueEnd = tag.length - 1; }
          value = tag.slice(valueStart, valueEnd);
          i = valueEnd + 1;
        } else {
          var unquotedStart = i;
          while (i < tag.length - 1 && !/[\s>]/.test(tag.charAt(i))) { i += 1; }
          value = tag.slice(unquotedStart, i);
        }
      }
      if (attributeName && !Object.prototype.hasOwnProperty.call(attributes, attributeName)) {
        attributes[attributeName] = value;
      }
    }
    return attributes;
  }

  function decodedHTMLAttributeValue(value) {
    var textarea = document.createElement("textarea");
    textarea.innerHTML = value || "";
    return textarea.value;
  }

  function escapeHeadingID(id) {
    return (id || "").replace(/&/g, "&amp;").replace(/"/g, "&quot;");
  }

  function replaceHeadingIDInTag(tag, id) {
    var desired = escapeHeadingID(id);
    var nameEnd = 1;
    while (nameEnd < tag.length && /[A-Za-z0-9:-]/.test(tag.charAt(nameEnd))) { nameEnd += 1; }
    var i = nameEnd;
    while (i < tag.length - 1) {
      while (i < tag.length - 1 && /\s/.test(tag.charAt(i))) { i += 1; }
      if (tag.charAt(i) === ">" || tag.charAt(i) === "/") { break; }
      var attributeStart = i;
      while (i < tag.length - 1 && !/[\s=/>]/.test(tag.charAt(i))) { i += 1; }
      var attributeName = tag.slice(attributeStart, i).toLowerCase();
      while (i < tag.length - 1 && /\s/.test(tag.charAt(i))) { i += 1; }
      if (tag.charAt(i) !== "=") {
        if (attributeName === "id") {
          return tag.slice(0, i) + '="' + desired + '"' + tag.slice(i);
        }
        continue;
      }
      i += 1;
      while (i < tag.length - 1 && /\s/.test(tag.charAt(i))) { i += 1; }
      var quote = tag.charAt(i);
      if (quote === '"' || quote === "'") {
        var valueStart = i + 1;
        var valueEnd = tag.indexOf(quote, valueStart);
        if (valueEnd < 0) { return tag; }
        if (attributeName === "id") {
          return tag.slice(0, valueStart) + desired + tag.slice(valueEnd);
        }
        i = valueEnd + 1;
      } else {
        var unquotedStart = i;
        while (i < tag.length - 1 && !/[\s>]/.test(tag.charAt(i))) { i += 1; }
        if (attributeName === "id") {
          return tag.slice(0, unquotedStart) + desired + tag.slice(i);
        }
      }
    }
    var insertion = tag.length - 1;
    if (tag.charAt(insertion - 1) === "/") { insertion -= 1; }
    return tag.slice(0, insertion) + ' id="' + desired + '"' + tag.slice(insertion);
  }

  function normalizeHeadingIDsInHTML(html) {
    var ids = headingIDsForHTML(html);
    if (ids.length === 0) { return html; }

    var output = "";
    var cursor = 0;
    var search = 0;
    var headingIndex = 0;
    var rawText = "";
    var templateDepth = 0;
    var foreignScopes = [];
    var openHTMLHeading = false;
    function inHTMLNamespace() {
      return foreignScopes.length === 0 ||
        foreignScopes[foreignScopes.length - 1].namespace === "html" ||
        foreignScopes[foreignScopes.length - 1].integratesHTML;
    }
    function foreignNamespace() {
      return foreignScopes.length === 0 ? "" : foreignScopes[foreignScopes.length - 1].namespace;
    }
    function closeForeignScope(tagName) {
      for (var i = foreignScopes.length - 1; i >= 0; i--) {
        if (foreignScopes[i].tagName === tagName) {
          foreignScopes.length = i;
          return;
        }
      }
    }
    var foreignBreakoutTags = {
      b: true, big: true, blockquote: true, body: true, br: true, center: true,
      code: true, dd: true, div: true, dl: true, dt: true, em: true, embed: true,
      h1: true, h2: true, h3: true, h4: true, h5: true, h6: true, head: true,
      hr: true, i: true, img: true, li: true, listing: true, menu: true, meta: true,
      nobr: true, ol: true, p: true, pre: true, ruby: true, s: true, small: true,
      span: true, strong: true, strike: true, sub: true, sup: true, table: true,
      tt: true, u: true, ul: true, var: true
    };
    var svgHTMLIntegrationPoints = { desc: true, foreignobject: true, title: true };
    var mathMLTextIntegrationPoints = { mi: true, mo: true, mn: true, ms: true, mtext: true };
    var mathMLTextExceptions = { malignmark: true, mglyph: true };
    var htmlVoidTags = {
      area: true, base: true, br: true, col: true, embed: true, hr: true, img: true,
      input: true, link: true, meta: true, param: true, source: true, track: true, wbr: true
    };
    while (search < html.length && headingIndex < ids.length) {
      if (rawText) {
        var rawClosing = new RegExp("</" + rawText + "(?=[\\s/>])", "ig");
        rawClosing.lastIndex = search;
        var close = rawClosing.exec(html);
        if (!close) { return html; }
        var rawEnd = headingOpeningTagEnd(html, close.index);
        if (rawEnd < 0) { return html; }
        closeForeignScope(rawText);
        search = rawEnd + 1;
        rawText = "";
        continue;
      }

      var start = html.indexOf("<", search);
      if (start < 0) { break; }
      if (html.slice(start, start + 4) === "<!--") {
        var commentEnd = html.indexOf("-->", start + 4);
        if (commentEnd < 0) { return html; }
        search = commentEnd + 3;
        continue;
      }
      if (html.slice(start, start + 9) === "<![CDATA[") {
        var cdataEnd = html.indexOf("]]>", start + 9);
        if (cdataEnd < 0) { return html; }
        search = cdataEnd + 3;
        continue;
      }
      if (html.charAt(start + 1) === "!" || html.charAt(start + 1) === "?") {
        var declarationEnd = headingOpeningTagEnd(html, start);
        if (declarationEnd < 0) { return html; }
        search = declarationEnd + 1;
        continue;
      }
      if (html.charAt(start + 1) === "/") {
        var closingNameStart = start + 2;
        var closingNameEnd = closingNameStart;
        while (closingNameEnd < html.length && /[A-Za-z0-9:-]/.test(html.charAt(closingNameEnd))) {
          closingNameEnd += 1;
        }
        var closingName = html.slice(closingNameStart, closingNameEnd).toLowerCase();
        var closingEnd = headingOpeningTagEnd(html, start);
        if (closingEnd < 0) { return html; }
        if (/^h[1-6]$/.test(closingName) && openHTMLHeading && !inHTMLNamespace()) {
          while (foreignScopes.length > 0 && !foreignScopes[foreignScopes.length - 1].integratesHTML) {
            foreignScopes.pop();
          }
        }
        if (/^h[1-6]$/.test(closingName) && inHTMLNamespace()) {
          openHTMLHeading = false;
        }
        if (closingName === "template" && inHTMLNamespace() && templateDepth > 0) {
          templateDepth -= 1;
        }
        closeForeignScope(closingName);
        search = closingEnd + 1;
        continue;
      }

      var nameStart = start + 1;
      var nameEnd = nameStart;
      while (nameEnd < html.length && /[A-Za-z0-9:-]/.test(html.charAt(nameEnd))) { nameEnd += 1; }
      if (nameEnd === nameStart) {
        search = start + 1;
        continue;
      }
      var tagName = html.slice(nameStart, nameEnd).toLowerCase();
      var end = headingOpeningTagEnd(html, start);
      if (end < 0) { return html; }
      var tag = html.slice(start, end + 1);
      var parsedAttributes = null;
      var fontBreakout = false;
      if (!inHTMLNamespace() && tagName === "font") {
        parsedAttributes = openingTagAttributes(tag);
        fontBreakout = Object.prototype.hasOwnProperty.call(parsedAttributes, "color") ||
          Object.prototype.hasOwnProperty.call(parsedAttributes, "face") ||
          Object.prototype.hasOwnProperty.call(parsedAttributes, "size");
      }
      if (!inHTMLNamespace() && (foreignBreakoutTags[tagName] || fontBreakout)) {
        while (foreignScopes.length > 0 && !foreignScopes[foreignScopes.length - 1].integratesHTML) {
          foreignScopes.pop();
        }
      }
      var integrationParent = foreignScopes.length > 0 ? foreignScopes[foreignScopes.length - 1] : null;
      var mathMLTextException = !!(integrationParent && integrationParent.integratesHTML &&
        integrationParent.namespace === "math" &&
        mathMLTextIntegrationPoints[integrationParent.tagName] && mathMLTextExceptions[tagName]);
      var htmlNamespace = inHTMLNamespace() && !mathMLTextException;
      var activeForeignNamespace = foreignNamespace();
      var selfClosing = /\/\s*>$/.test(tag);
      if (tagName === "template" && htmlNamespace) {
        templateDepth += 1;
      }
      if (htmlNamespace &&
          (tagName === "script" || tagName === "style" || tagName === "textarea" ||
           tagName === "title" || tagName === "xmp" || tagName === "iframe" ||
           tagName === "noembed" || tagName === "noframes")) {
        rawText = tagName;
      } else if (!htmlNamespace && !selfClosing && (tagName === "script" || tagName === "style")) {
        rawText = tagName;
      }
      if (htmlNamespace && templateDepth === 0 && /^h[1-6]$/.test(tagName)) {
        output += html.slice(cursor, start) + replaceHeadingIDInTag(tag, ids[headingIndex]);
        cursor = end + 1;
        headingIndex += 1;
        openHTMLHeading = true;
      }
      if (htmlNamespace && (tagName === "svg" || tagName === "math")) {
        if (!selfClosing) {
          foreignScopes.push({ tagName: tagName, namespace: tagName, integratesHTML: false });
        }
      } else if (!htmlNamespace && activeForeignNamespace === "svg" &&
                 svgHTMLIntegrationPoints[tagName]) {
        if (!selfClosing) {
          foreignScopes.push({ tagName: tagName, namespace: "svg", integratesHTML: true });
        }
      } else if (!htmlNamespace && activeForeignNamespace === "math" &&
                 mathMLTextIntegrationPoints[tagName]) {
        if (!selfClosing) {
          foreignScopes.push({ tagName: tagName, namespace: "math", integratesHTML: true });
        }
      } else if (mathMLTextException) {
        if (!selfClosing) {
          foreignScopes.push({ tagName: tagName, namespace: "math", integratesHTML: false });
        }
      } else if (!htmlNamespace && activeForeignNamespace === "math" &&
                 tagName === "annotation-xml") {
        parsedAttributes = parsedAttributes || openingTagAttributes(tag);
        var encoding = decodedHTMLAttributeValue(parsedAttributes.encoding || "").toLowerCase();
        if (!selfClosing && (encoding === "text/html" || encoding === "application/xhtml+xml")) {
            foreignScopes.push({ tagName: tagName, namespace: "math", integratesHTML: true });
        }
      } else if (htmlNamespace && foreignScopes.length > 0 && !htmlVoidTags[tagName]) {
        // HTML self-closing syntax is ignored for non-void elements.
        foreignScopes.push({ tagName: tagName, namespace: "html", integratesHTML: false });
      }
      search = end + 1;
    }
    if (headingIndex !== ids.length) { return html; }
    return output + html.slice(cursor);
  }

  function decodedFragment(fragment) {
    try { return decodeURIComponent(fragment || ""); } catch (error) { return fragment || ""; }
  }

  function scrollElementWithinRoot(target, root) {
    var container = target.parentElement;
    while (container && container !== document.body && container !== document.documentElement) {
      var style = getComputedStyle(container);
      var scrollable = (style.overflowY === "auto" || style.overflowY === "scroll") &&
        container.scrollHeight > container.clientHeight + 1;
      if (scrollable) {
        var offset = Math.max(0, editorViewportTop() - container.getBoundingClientRect().top);
        container.scrollTop += target.getBoundingClientRect().top -
          container.getBoundingClientRect().top - offset;
        return;
      }
      container = container.parentElement;
    }

    target.scrollIntoView({ behavior: "auto", block: "start", inline: "nearest" });
  }

  function scrollToAnchorTarget(fragment, root) {
    if (window.__ouroCaptureAnchorDiagnostics) { post("linkphase", { name: "anchor: lookup start " + fragment }); }
    if (!root) { return false; }
    var targetID = decodedFragment(fragment);
    if (!targetID) { return false; }

    var anchors = headingAnchorMap(root);
    if (window.__ouroCaptureAnchorDiagnostics) { post("linkphase", { name: "anchor: map complete " + fragment }); }
    var heading = anchors[targetID];
    if (heading) {
      scrollElementWithinRoot(heading, root);
      if (window.__ouroCaptureAnchorDiagnostics) { window.__ouroLastAnchor = targetID; }
      if (window.__ouroCaptureAnchorDiagnostics) { post("linkphase", { name: "anchor: heading scrolled " + fragment }); }
      return true;
    }

    var exact = document.getElementById(targetID);
    if (exact && root.contains(exact) && !/^H[1-6]$/.test(exact.tagName || "")) {
      scrollElementWithinRoot(exact, root);
      if (window.__ouroCaptureAnchorDiagnostics) { window.__ouroLastAnchor = targetID; }
      return true;
    }
    return false;
  }

  function renderedAnchorRoot() {
    if (state.mode === "sv") {
      return document.querySelector("#editor .vditor-preview .vditor-reset") ||
        document.querySelector("#editor .vditor-preview.vditor-reset");
    }
    return activeEditorRoot();
  }

  function scrollToAnchorWhenReady(fragment) {
    var requestGeneration = ++anchorRequestGeneration;
    var attempts = 0;
    var finished = false;
    var attempt = function () {
      if (finished || requestGeneration !== anchorRequestGeneration) { return; }
      if (scrollToAnchorTarget(fragment, renderedAnchorRoot())) {
        finished = true;
        return;
      }
      attempts += 1;
      if (attempts >= 24) { return; }
      requestAnimationFrame(function () { setTimeout(attempt, 20); });
    };
    attempt();
  }

  // Lute takes a "---" that opens the text for front matter even when nothing closes it, and so takes in all the text.
  // With a second one, it takes what's between them even when that's only words. One space in front keeps the first a
  // rule. Lute drops the space again.
  function withOpeningRule(text) {
    var rule = openingRule(text);
    if (!rule || (rule.closed && rule.property)) { return text; }
    return rule.before + " " + text.slice(rule.before.length);
  }

  // A line that names a property, such as "title: Boats" or "tags:". A heading, list item or quote with a colon isn't one.
  var PROPERTY = /^\s*(?:\?\s|(?:"[^"]*"|'[^']*'|\{.*?|(?!(?:[-+*]|\d+[.)])\s)[^\s#>|<`*!&"'\[{].*?)[ \t]*:(?:\s|$))/;

  // What a "---" that opens the text is followed by: whether a second one closes it, and whether a property comes before
  // that. Null if no "---" opens the text.
  function openingRule(text) {
    var before = /^(?:[ \t]*(?:\r\n?|\n))*(?=---(?!-))/.exec(text);
    if (!before) { return null; }
    var rule = { before: before[0], closed: false, property: false };
    var lines = text.slice(before[0].length).split(/\r\n?|\n/);
    // A "---" in a code block closes nothing. A property's own lines of text can show a code block, always indented.
    for (var i = 1, inProperty = false; i < lines.length; i++) {
      if (/^---\s*\u2038?\s*$/.test(lines[i])) { rule.closed = true; break; }
      if (PROPERTY.test(lines[i].replace("\u2038", ""))) { rule.property = true; }
      if (/^\S.*:\s+[|>][-+\d]*\s*$/.test(lines[i])) { inProperty = true; }
      var fence = /^( {0,3})(?:`{3,}[^`]*$|~{3,}(?!\S*:(?:\s|$)))/.exec(lines[i]);
      if (fence && !(fence[1] && inProperty)) { break; }
    }
    return rule;
  }

  function keepOpeningRules(engine) {
    ["Md2VditorIRDOM", "SpinVditorSVDOM", "Md2HTML"].forEach(function (name) {
      var read = engine[name];
      engine[name] = function (text) { return read.call(this, withOpeningRule(text)); };
    });
    // Editing a link's address draws the whole page again, by way of its Markdown. There, "***" is only ever a rule.
    var redraw = engine.SpinVditorIRDOM;
    engine.SpinVditorIRDOM = function (html) {
      return redraw.call(this, html.replace(/^((?:\s*<p\b[^>]*>(?:\s|\u200b|<wbr>|<br\s*\/?>)*<\/p>)*\s*)<hr\b[^>]*>/, '$1<p data-block="0">***</p>'));
    };
    var write = engine.VditorIRDOM2Md;
    engine.VditorIRDOM2Md = function (html) { return withFirstRule(write.call(this, html), html); };
  }

  // Lute writes every rule as "---". With a second one further down, a first one that wasn't "---" in the file stays
  // unlike it, and so does one in front of what reads as a property, which would make properties of the two.
  function withFirstRule(text, html) {
    var rule = openingRule(text);
    var unlike = rule && rule.closed && (rule.property || !/^\s*---/.test(state.given));
    return unlike && !/data-type="yaml-front-matter"/.test(html) ? text.replace(/^(\s*)---/, "$1***") : text;
  }

  // Lute takes `$$x$$` with words on the same line for a formula block. Give it `$x$` instead, with a letter in
  // place of each of the other two signs, and in place of every sign or line break that would end the formula early.
  // Each letter takes the place, and the width, of one character. Afterwards every letter is what it was again.
  // Lute writes an address its own way, so a sign there gets a letter that can't be mistaken for part of one.
  var SIGN = "\x11", BREAK = "\x12", ADDRESS_SIGN = "\ufdd4";
  var STARTS_A_LINE = /^(?:[ \t]|>|[-+*][ \t]|\d{1,9}[.)][ \t])*$/;
  var STARTS_A_BLOCK = /^[ \t]*(?:[-+*][ \t]|\d{1,9}[.)][ \t]|#{1,6}[ \t]|\||```|~~~)/;

  // Where the `$$` that ends the formula starting at `from` is, or -1. `\text{if $x$}` may have signs of its own.
  function formulaEnd(text, from, quoted) {
    for (var i = from, depth = 0; i < text.length; i++) {
      var c = text[i];
      if (c === "\\") { i++; }
      else if (c === "{") { depth++; }
      else if (c === "}") { depth--; }
      else if (c === "\n") {
        var next = text.slice(i + 1, i + 40).replace(quoted ? /^[ \t]*(?:>[ \t]*)*/ : "", "");
        if (text[i - 1] === "\r" || STARTS_A_BLOCK.test(next) || (!quoted && /^[ \t]*>/.test(next))) { return -1; }
      } else if (c === "$") {
        var run = /^\$+/.exec(text.slice(i, i + 3))[0].length;
        if (run === 2) { return /\S/.test(text.slice(from, i)) ? i : -1; }
        if (run > 2 || depth < 1) { return -1; }
      }
    }
    return -1;
  }

  // An escaped character, code, a tag, an address in brackets, a link's address, a bare address, signs, a held formula, a new line.
  var PIECES = new RegExp([
    /\\[\s\S]/, /(`+)(?!`)[\s\S]*?[^`]\1(?!`)|`+/, /<!--[\s\S]*?-->/,
    /<\/?[a-z][a-z0-9-]*(?:\s+[a-z_:][\w:.-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*\/?>/, /<[a-z][a-z0-9+.-]+:[^\s<>]*>/,
    /\]\((?:<[^<>\n]*>|\([^\s()]*\)|[^\s()])*/, /\b(?:https?:\/\/|ftp:\/\/|www\.)[^\s<|]*/, /\$+/, /\x11/, /\n/
  ].map(function (piece) { return piece.source; }).join("|"), "gi");

  // `part` is the text of one paragraph or cell. `inSentence`: a formula alone on its line belongs there too, as in a
  // cell or a heading. `oneLine`: leave a formula with a line break in it alone.
  function holdSignsIn(part, inSentence, oneLine) {
    if (!/\$\$|\x11/.test(part)) { return part; }
    var next = new RegExp(PIECES.source, "gi");
    var letters = [], open = -1, found;
    var put = function (from, to, letter) {
      for (var i = from; i < to; i++) { if (part[i] === "$") { letters.push([i, letter]); } }
    };
    while ((found = next.exec(part))) {
      var token = found[0], at = found.index;
      if (token === "\n") { open = -1; continue; }
      if (token === SIGN) { if (open >= 0) { put(open, open + 1, SIGN); } open = -1; continue; }
      if (token[0] !== "$") {
        if (token[0] !== "\\" && token.indexOf("$$") >= 0) { put(at, next.lastIndex, token[0] === "`" ? SIGN : ADDRESS_SIGN); }
        continue;
      }
      if (token.length === 1) { open = open < 0 ? at : -1; continue; }
      if (token.length > 2) { put(at, next.lastIndex, SIGN); open = -1; continue; }
      var before = part.slice(part.lastIndexOf("\n", at) + 1, at);
      var end = formulaEnd(part, at + 2, /^[ \t]*>/.test(before)), close = part.indexOf("$$", at + 2);
      var line = part.indexOf("\n", at), rest = close < 0 ? "" : /^[^\n]*/.exec(part.slice(close + 2))[0];
      if (line < 0) { line = part.length; }
      if (oneLine && end > line) { end = -1; }
      if (!inSentence && STARTS_A_LINE.test(before) && (close < 0 || close > line || !/\S/.test(rest))) {
        if (close < 0) { break; }
        next.lastIndex = close + 2;
      } else if (end >= 0) {
        if (open >= 0) { put(open, open + 1, SIGN); }
        put(at + 1, end + 1, SIGN);
        for (var i = at; i < end; i++) { if (part[i] === "\n") { letters.push([i, BREAK]); } }
        next.lastIndex = end + 2;
        open = -1;
      } else if (open >= 0) {
        open = at + 1;   // `$a$$b$` is two formulas
      } else {
        put(at, at + 2, SIGN);
      }
    }
    letters.sort(function (a, b) { return a[0] - b[0]; });
    var out = "", done = 0;
    letters.forEach(function (letter) { out += part.slice(done, letter[0]) + letter[1]; done = letter[0] + 1; });
    return out + part.slice(done);
  }

  // What a list item, a quote or a footnote starts with. Its other lines are indented as far, but for a quote's.
  var OPENS = /^ {0,3}(?:>( ?)|(?:[-+*]|\d{1,9}[.)])(?: {1,4}(?=[^ ])| (?= {4})|$)|\[\^[^\]\n]+\]: *)/;
  var TABLE_RULE = /^[ \t>]*\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/;
  var HTML_BLOCK = /^<(?:!--|[?!]|\/?(?:address|article|aside|base|blockquote|body|center|dd|details|dialog|div|dl|dt|fieldset|figcaption|figure|footer|form|h[1-6]|head|header|hr|html|iframe|li|link|main|menu|nav|ol|p|pre|script|section|style|summary|table|tbody|td|textarea|tfoot|th|thead|title|tr|track|ul|video)\b)/i;
  var HTML_BLOCK_ENDS = [[/^<!--/, /-->/], [/^<(?:pre|script|style|textarea)\b/i, /<\/(?:pre|script|style|textarea)>/i]];

  // For each of these lines, how many `$$` from there on are left without a partner, when the line is reached in words,
  // in a formula those words `open`, or in a formula block. Infinity: a block never ends, so it takes in all that follows.
  // A `$$` at the start of a line can end a formula in the words above it or open a block, so the better one counts.
  // A `$$` inside a block's formula has no partner either, and a block that starts with an empty line is as unlikely.
  function signsLeft(rows) {
    var count = rows.length, left = { words: [], open: [], block: [] }, html = [];
    left.words[count] = html[count] = 0;
    left.open[count] = 1;
    left.block[count] = Infinity;
    for (var i = count - 1; i >= 0; i--) {
      var row = rows[i], after = i + 1, bare = row.replace(/^[ \t>]+/, ""), text = bare.replace(/^(?:(?:[-+*]|\d{1,9}[.)])[ \t]+)+/, "");
      var fence = /^(?:`{3,}(?=[^`]*$)|~{3,})/.exec(text), tag = !fence && HTML_BLOCK.test(text), signs = signsIn(row), odd = signs % 2 > 0;
      left.block[i] = signs + (/\$\$[ \t]*$/.test(row) ? left.words[after] - 1 : left.block[after]);
      var opened = left.block[after] + (/^\$\$[ \t]*$/.test(text) && !/[^\s>]/.test(rows[after] || "") ? 1 : 0);
      html[i] = bare ? html[after] : left.words[after];
      if (fence) {
        var ends = new RegExp("^[ \\t>]*\\" + fence[0][0] + "{" + fence[0].length + ",}[ \\t]*$");
        while (after < count && !ends.test(rows[after])) { after++; }
        left.words[i] = after < count ? left.words[after + 1] : Infinity;
      } else {
        left.words[i] = tag ? html[after] : !odd ? left.words[after] : /^\$\$/.test(text) ? opened : left.open[after];
      }
      left.open[i] = fence || tag || !bare || STARTS_A_BLOCK.test(bare) ? 1 + left.words[i] :
        odd ? Math.min(left.words[after], /^\$\$/.test(text) ? 1 + opened : Infinity) :
        Math.min(left.open[after], WHOLE_BLOCK.test(text) ? 1 + left.words[after] : Infinity);
    }
    return left;
  }

  function signsIn(text) {
    var signs = 0;
    text.replace(new RegExp(PIECES.source, "gi"), function (piece) { signs += piece === "$$"; });
    return signs;
  }

  var WHOLE_BLOCK = /^\$\$(?!\$\$)(?:(?!\$\$).)+\$\$[ \t]*$/;

  // Whether the `$$` that `rows[at]` starts with opens a block, though a formula in the words above could end there.
  function opensBlock(rows, at, left) {
    var line = rows[at], after = at + 1, whole = WHOLE_BLOCK.test(line);
    var block = 1 + (whole ? left.words : left.block)[after], words = (signsIn(line) % 2 ? left.words : left.open)[after];
    if (!whole && line.indexOf("$$", 2) >= 0) { return false; }
    if (block === Infinity || words === Infinity) { return block < Infinity; }
    if (whole) { return block <= words; }
    var last = after;
    while (!/\$\$[ \t]*$/.test(rows[last])) { last++; }
    if (/^\$\$[ \t]*$/.test(line)) {
      // A block's formula starts right under its sign, so an empty line or a sign there means words.
      if (/^[ \t]*(?:$|\$\$)/.test(rows[after])) { return false; }
    } else if (/^\$\$[\s.,;:!?)]/.test(line)) { return false; }
    if (block !== words) { return block < words; }
    if (/^\$\$[ \t]*$/.test(line) && /^[ \t]*\$\$[ \t]*$/.test(rows[last])) { return true; }
    return !/\$\$.*\$\$/.test(rows[last]) &&
      !rows.slice(after, last + 1).some(function (row) { return !/\S/.test(row) || STARTS_A_BLOCK.test(row); });
  }

  // A Markdown file, a paragraph or a cell at a time. Code, HTML and formula blocks stay as they are.
  function holdSigns(text, oneLine) {
    if (!/\$\$/.test(text)) { return text; }
    var out = [], words = [], inside = null, holders = [];
    var tableRule = function () {
      return words.findIndex(function (row, i) { return i && /\|/.test(words[i - 1]) && /\|/.test(row) && TABLE_RULE.test(row); });
    };
    var flush = function () {
      if (!words.length) { return; }
      var rule = tableRule();
      if (rule > 0) {
        if (rule > 1) { out.push(holdSignsIn(words.slice(0, rule - 1).join("\n"), false, oneLine)); }
        words.slice(rule - 1).forEach(function (row) {
          out.push(row.split(/((?:\\[\s\S]|[^\\|])*\|)/).map(function (cell) { return holdSignsIn(cell, true, oneLine); }).join(""));
        });
      } else {
        out.push(holdSignsIn(words.join("\n"), false, oneLine));
      }
      words = [];
    };
    // How many of the open quotes, items and footnotes a line is still in, and what it has after their marks.
    var within = function (line) {
      var rest = line.replace(/^(?:[ \t>]|[-+*][ \t]|\d{1,9}[.)][ \t]|\[\^[^\]\n]+\]:)*/, function (lead) {
        for (var tab; (tab = lead.indexOf("\t")) >= 0;) { lead = lead.slice(0, tab) + "    ".slice(tab % 4) + lead.slice(tab + 1); }
        return lead;
      });
      for (var held = 0, opens; held < holders.length; held++) {
        if (holders[held]) {
          if (/\S/.test(rest) && /^ */.exec(rest)[0].length < holders[held]) { break; }
          rest = rest.slice(holders[held]);
        } else {
          if (!(opens = /^ {0,3}> ?/.exec(rest))) { break; }
          rest = rest.slice(opens[0].length);
        }
      }
      return { held: held, rest: rest };
    };
    var properties = 0, parts = {};   // the lines of each list item or quote that needed a look ahead
    text.replace(/\r\n/g, "\n").split("\n").forEach(function (line, index, lines) {
      if (!index && /^---[ \t]*$/.test(line)) { properties = lines.findIndex(function (row, i) { return i && /^---[ \t]*$/.test(row); }); }
      if (index <= properties && properties > 1) { out.push(line); return; }
      var place = within(line), rest = place.rest, held = place.held, opens = null;
      var blank = function () { return !/\S/.test(rest); };
      if (inside && held === holders.length) {
        out.push(line);
        if (inside.ends ? inside.ends.test(rest) : blank()) { inside = null; }
        return;
      }
      inside = null;
      // A paragraph's next line may leave its quote's or its item's marks out.
      var goesOn = words.length && !blank() && !OPENS.test(rest) && !STARTS_A_BLOCK.test(rest) && !/^ *\$\$/.test(rest) && !HTML_BLOCK.test(rest.trim());
      if (!goesOn && held < holders.length) { flush(); holders.length = held; }
      while (!goesOn && !/^ {0,3}([-*_])(?: *\1){2,} *$/.test(rest) && !(words.length && /^ {4}/.test(rest)) && (opens = OPENS.exec(rest))) {
        flush();
        holders.push(opens[1] !== undefined ? 0 : /\[/.test(opens[0]) ? 4 : opens[0].length + (/ $/.test(opens[0]) ? 0 : 1));
        rest = rest.slice(opens[0].length);
      }
      if (blank()) { flush(); out.push(line); return; }
      if (!words.length && /^ {4}/.test(rest)) { out.push(line); return; }
      rest = rest.trim();
      var fence = /^(`{3,})[^`]*$|^(~{3,})/.exec(rest), block = null;
      if (fence) {
        fence = fence[1] || fence[2];
        block = { ends: new RegExp("^ {0,3}\\" + fence[0] + "{" + fence.length + ",}[ \\t]*$") };
      } else if (/^\$\$/.test(rest)) {
        // It may be the end of a formula that starts further up.
        var rule = tableRule(), under = words.slice(rule + 1), bar = /^[ \t]*\|/.test(words[rule]) ? /^[ \t]*\|/ : /\|/;
        while (rule >= 0 && under.length && bar.test(under[0])) { under.shift(); }
        var above = under.join("\n") + "\n", close = rest.indexOf("$$", 2);
        var ends = under.length && holdSignsIn(above + line, false, oneLine)[above.length + line.indexOf("$$")] === SIGN;
        if (ends) {
          var key = holders.join(), part = parts[key];
          if (!part || index >= part.start + part.rows.length) {
            part = parts[key] = { start: index, rows: [] };
            for (var i = index, row; i < lines.length && (i === index || (row = within(lines[i])).held === holders.length); i++) {
              part.rows.push(i === index ? rest : row.rest);
            }
            part.left = signsLeft(part.rows);
          }
          ends = !opensBlock(part.rows, index - part.start, part.left);
        }
        if (!ends && (close < 0 || !/\S/.test(rest.slice(close + 2)))) { block = { ends: /\$\$[ \t]*$/, done: close >= 0 }; }
      } else if (HTML_BLOCK.test(rest) || (!words.length && /^<\/?[a-z][a-z0-9-]*(?:\s[^<>]*)?>$/i.test(rest))) {
        block = {};
        HTML_BLOCK_ENDS.forEach(function (kind) { if (kind[0].test(rest)) { block = { ends: kind[1], done: kind[1].test(rest) }; } });
      }
      if (block) { flush(); inside = block.done ? null : block; out.push(line); return; }
      if (/^#{1,6}[ \t]/.test(rest)) { flush(); out.push(holdSignsIn(line, true, oneLine)); return; }
      words.push(line);
    });
    flush();
    return out.join("\n");
  }

  // The same for a page: each paragraph's own text, with the formulas already drawn in it.
  function holdSignsOnPage(html, oneLine) {
    // Two signs can be on either side of a tag: the caret, or a formula with one sign.
    if (!/data-two-signs|\$(?:<[^>]*>)*\$/.test(html)) { return html; }
    var page = document.createElement("template"), groups = new Map();
    page.innerHTML = html;
    page.content.querySelectorAll('[data-type="inline-node"] > code[data-type="math-inline"]').forEach(function (code) {
      var node = code.parentElement;
      if (node.hasAttribute("data-two-signs")) {
        var walk = document.createTreeWalker(code, NodeFilter.SHOW_TEXT);
        while (walk.nextNode()) { walk.currentNode.data = walk.currentNode.data.replace(/\$/g, SIGN).replace(/\n/g, oneLine ? "\n" : BREAK); }
        code.prepend(SIGN);
        code.append(SIGN);
        return;
      }
      // Typing a sign beside a formula with one sign can make it one with two.
      var beside = function (side) { return side && side.nodeName === "WBR" ? null : side; };
      var last = beside(node.previousSibling) || (node.previousSibling && node.previousSibling.previousSibling);
      var following = beside(node.nextSibling) || (node.nextSibling && node.nextSibling.nextSibling);
      if (/\$$/.test(last ? last.textContent : "") || /^\$/.test(following ? following.textContent : "")) {
        node.querySelectorAll(".vditor-ir__preview").forEach(function (preview) { preview.remove(); });
        node.querySelectorAll("span, code").forEach(function (part) { part.replaceWith.apply(part, Array.from(part.childNodes)); });
        node.replaceWith.apply(node, Array.from(node.childNodes));
      }
    });
    var walk = document.createTreeWalker(page.content, NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      var parent = walk.currentNode.parentElement;
      if (!parent || parent.closest('.vditor-ir__preview, pre, [data-type="code-block"], [data-type="math-block"], [data-type="html-block"], [data-type="yaml-front-matter"]')) { continue; }
      var block = parent.closest("p, li, td, th, h1, h2, h3, h4, h5, h6, blockquote, div") || page.content;
      if (!groups.has(block)) { groups.set(block, []); }
      groups.get(block).push(walk.currentNode);
    }
    groups.forEach(function (nodes, block) {
      var held = function (node) { return node.parentElement && node.parentElement.closest("[data-two-signs]"); };
      var text = nodes.map(function (node) { return held(node) ? SIGN.repeat(node.data.length) : node.data; }).join("");
      var within = /^(?:TD|TH|H\d)$/.test(block.nodeName) || nodes.some(held) || (block.querySelector && !!block.querySelector(":scope > input"));
      var out = holdSignsIn(text, within, oneLine), at = 0;
      nodes.forEach(function (node) {
        if (!held(node) && out !== text) { node.data = out.slice(at, at + node.data.length); }
        at += node.data.length;
      });
    });
    page.content.querySelectorAll("[data-two-signs]").forEach(function (node) { node.removeAttribute("data-two-signs"); });
    return page.innerHTML;
  }

  function keepLeadingMath(engine) {
    var read = engine.Md2VditorIRDOM, redraw = engine.SpinVditorIRDOM, write = engine.VditorIRDOM2Md;
    var taken = /[\x11\x12\ufdd4]/;   // text that already has one of the letters is left as it is
    var signs = function (text) { return text.replace(/\x11|\ufdd4|%EF%B7%94/g, "$$").replace(/\x12/g, "\n"); };
    var unquoted = function (math) { return math.replace(/\x12(?:[ \t]|&gt;)*/g, "\n"); };
    var drawn = function (html) {
      return html.replace(/<span( data-type="inline-node"[^>]*><span class="vditor-ir__marker">\$<\/span><code[^>]*>(?:<wbr>)?)\x11((?:[^<]|<wbr>)*)\x11((?:<wbr>)?<\/code><span[^>]*><span class="language-math">)\x11([^<]*)\x11/g,
        function (all, start, source, between, math) { return '<span data-two-signs="1"' + start + unquoted(source) + between + unquoted(math); });
    };
    // A line break held outside a formula would come back changed, so then the text is read again without holding any.
    var safely = function (engine, call, hold, text) {
      var html = drawn(call.call(engine, hold(text)));
      return signs(html.indexOf(BREAK) < 0 ? html : drawn(call.call(engine, hold(text, true))));
    };
    engine.Md2VditorIRDOM = function (text) { return taken.test(text) ? read.call(this, text) : safely(this, read, holdSigns, text); };
    engine.SpinVditorIRDOM = function (html) { return taken.test(html) ? redraw.call(this, html) : safely(this, redraw, holdSignsOnPage, html); };
    engine.VditorIRDOM2Md = function (html) {
      if (taken.test(html)) { return write.call(this, html); }
      return signs(write.call(this, holdSignsOnPage(html)).replace(/^.*\x12.*$/gm, function (line) {
        // A formula's next line stays in the quote or list its first line is in.
        var lead = /^(?:[ \t]|>|[-+*][ \t]|\d{1,9}[.)][ \t]|\[\^[^\]\n]+\]:[ \t]*)*/.exec(line)[0].replace(/\[\^[^\]\n]+\]:[ \t]*/g, "    ").replace(/[^>\s]/g, " ");
        return line.replace(/\x12/g, "\n" + lead);
      }));
    };
    // Print and export read a formula only when it is on one line.
    var print = engine.VditorIRDOM2HTML;
    engine.VditorIRDOM2HTML = function (html) {
      return print.call(this, html.replace(/(<code[^>]* data-type="math-inline"[^>]*>)([^<]*)/g, function (all, tag, math) {
        return tag + math.replace(/(\\[a-z]+)%[^\n]*\n|\\[\s\S]|%[^\n]*\n/gi, function (piece, command) { return command ? command + " " : piece[0] === "%" ? "" : piece; }).replace(/\s*\n\s*/g, " ");
      }));
    };
  }

  // Lute copies the document's own HTML into the page as it is. A browser reads "<iframe />" as an opening tag and takes
  // the rest of the page as its content, and what's no longer on the page is no longer in the file. So HTML that would
  // take in what follows its block is shown as its source instead.
  function keepHTMLInItsBlock(engine) {
    ["Md2VditorIRDOM", "SpinVditorIRDOM", "HTML2VditorIRDOM"].forEach(function (name) {
      var draw = engine[name];
      engine[name] = function (text) {
        var mark = "ouroheld";
        while (text.indexOf(mark) !== -1) { mark += "x"; }
        var held = holdSelfClosedTags(text, "div " + mark);
        return withHTMLInItsBlock(draw.call(this, held).split("div " + mark).join(""));
      };
    });
  }

  // Lute takes all the text after these three for their content too. As a <div>, the tag is a block that ends at a blank
  // line. In the page, where a block's source is, "<", ">" and the quotes are written as entities, and the cursor is a
  // <wbr>, which can be inside the tag.
  function holdSelfClosedTags(text, mark) {
    var caret = text.indexOf("<wbr>"), plain = caret < 0 ? text : text.slice(0, caret) + text.slice(caret + 5);
    var tag = /(<|&lt;)(script|style|textarea)(?=[\s\/])(?:"[^"]*"|'[^']*'|&quot;(?:(?!&quot;)[^<])*&quot;|(?!&[lg]t;|&quot;)[^"'<>])*?\/(?:>|&gt;)/gi;
    var out = "", from = 0, found;
    while ((found = tag.exec(plain))) {
      // Anywhere but at the start of its line, the tag isn't a block.
      var before = plain.slice(Math.max(0, found.index - 200), found.index);
      if (!/(?:^|[\n>])[ \t]*(?:(?:[-+*]|\d{1,9}[.)])[ \t>]+)*$/.test(before) || /\n[ \t]*\r?\n/.test(found[0])) { continue; }
      var next = new RegExp("(?:<|&lt;)(/?)" + found[2] + "(?=[\\s/>&])", "gi");
      next.lastIndex = tag.lastIndex;
      var other = next.exec(plain);
      if (other && other[1]) { continue; }
      var at = found.index + found[1].length + (caret >= 0 && caret < found.index + found[1].length ? 5 : 0);
      out += text.slice(from, at) + mark;
      from = at;
    }
    return out + text.slice(from);
  }

  function withHTMLInItsBlock(html) {
    var block = /<code data-type="html-block">([^<]*(?:<wbr>[^<]*)?)<\/code><\/pre><pre class="vditor-ir__preview" data-render="\d">/g;
    var out = "", from = 0, found;
    while ((found = block.exec(html))) {
      var start = block.lastIndex, source = found[1].replace("<wbr>", ""), plain = document.createElement("div");
      plain.innerHTML = source;
      var end = start + plain.textContent.length;
      if (html.substr(end, 6) !== "</pre>") { end = html.indexOf("</pre></div>", start); }
      if (end < 0) { break; }
      out += withEscapedWords(html.slice(from, start)) + previewInItsBlock(html.slice(start, end), source);
      from = block.lastIndex = end;
    }
    return out + withEscapedWords(html.slice(from));
  }

  // Lute leaves these as they are too: a link's title and label, a code block's language, a heading's id and the
  // definitions of links and footnotes. Each ends at the markup Lute writes after it, as its words can hold any other.
  function withEscapedWords(html) {
    html = withWholeWords(html);   // first, as what it writes has no "<" left to escape twice
    var words = "((?:(?! data-block=\")[\\s\\S])*?)", caret = "(?:<wbr>)?";
    function escaped(all, open, words) { return open + words.replace(/<(?!wbr>)/g, "&lt;"); }
    [
      '(<span class="vditor-ir__marker vditor-ir__marker--title">)' + words + "(?=</span>" + caret + '<span class="vditor-ir__marker vditor-ir__marker--paren">' + caret + "\\))",
      '(<span class="vditor-ir__marker vditor-ir__marker--link">)' + words + "(?=</span>" + caret + ' ?(?:<span class="vditor-ir__marker|</span>|<img ))',
      '(<span data-type="heading-id"[^<>]*>)([^}]*\\})(?=' + caret + "</span>)",
      '(<div [^<>]*data-type="link-ref-defs-block">)' + words + "(?=\\n" + caret + "</div>)",
      '(<div data-type="footnotes-def">)(\\[\\^[^\\]]*\\]: )'
    ].forEach(function (place) { html = html.replace(new RegExp(place, "g"), escaped); });
    // These two are written in an attribute as well.
    html = html.replace(/(<h[1-6] [^<>]*? id="ir-)([^\n]*?)(?=" data-marker="[#=-]">)/g, inAttribute);
    return html.replace(/(<span [^<>]*data-type="code-block-info"[^<>]*>\u200b?)(\S*?)(<\/span>(?:<wbr>)?<pre class="[^"]*"><code class="language-)(\2|\S*?)(">[^<]*(?:<wbr>[^<]*)?<\/code><\/pre><pre class="[^"]*"[^<>]*><code class="language-)\4(?=">)/g, function (all, open, info, pre, language, code) {
      return escaped(all, open, info) + inAttribute(all, pre, language) + inAttribute(all, code, language);
    });
    function inAttribute(all, open, words) {
      return open + (/[<>]/.test(words) ? words.replace(/"/g, "&quot;").replace(/</g, "&lt;") : words);
    }
  }

  function previewInItsBlock(html, source) {
    var page = document.createElement("template");
    // A template runs no scripts, so it would read <noscript> as an ordinary tag. The page reads it as it does <noembed>.
    page.innerHTML = "<pre>" + html.replace(/(<\/?)noscript(?=[\s\/>])/gi, "$1noembed") + "</pre><i></i>";
    var own = page.content.firstChild, next = own.nextSibling;
    if (own.nodeName === "PRE" && next && !next.nextSibling) {
      if (next.nodeName === "I" && !next.firstChild) { return html; }
      // "<small>" or "<a name=x />" styles or links all that follows, and most of these would be written into it.
      var styles = [];
      for (var style = next; style.firstChild; style = style.firstChild) { styles.push(style.nodeName); }
      if (styles.every(function (name) { return /^(?:B|EM|FONT|I|S|STRIKE|STRONG)$/.test(name); })) { return html; }
      if (!/<\/?noscript/i.test(html)) { return own.innerHTML; }
    }
    return "<code>" + source + "</code>";
  }

  // Lute takes every bar in a table cell for the start of the next one, writes the bar of `a \| b` without its backslash,
  // and drops a space in front of one that has it. So it gets a letter in the bar's place, both ways.
  var CELL_BAR = "\ufdd0";

  // Only Lute knows which lines are a table's. So it reads the file once with every such bar numbered, and once more
  // with only the bars that came back in a cell held.
  function readWithTableBars(text, read) {
    var hold = function (which) {
      var count = 0;
      return text.replace(/\\+\|/g, function (bar) { return bar.length % 2 ? bar : bar.slice(0, -2) + (which(count++) || "\\|"); });
    };
    var numbered = hold(function (index) { return CELL_BAR + index + CELL_BAR; });
    if (numbered === text) { return read(text); }
    var inside = {}, cell = false, tables = function (html) { return html.split("<table").length; }, html = read(numbered), drawn = tables(html);
    html.replace(/<!--[\s\S]*?-->|<(?:"[^"]*"|[^">])*>|\ufdd0(\d+)\ufdd0/g, function (part, index) {
      if (index === undefined) { cell = inCell(part, cell); } else if (cell) { inside[index] = CELL_BAR; }
    });
    html = read(hold(function (index) { return inside[index]; }));
    // A bar left as it was can make Lute see a table where there isn't one.
    return tables(html) === drawn ? html : read(hold(function () { return CELL_BAR; }));
  }

  function keepBarsInCells(engine) {
    var read = engine.Md2VditorIRDOM, redraw = engine.SpinVditorIRDOM, write = engine.VditorIRDOM2Md;
    engine.Md2VditorIRDOM = function (text) {
      var lute = this, cell = false;
      return readWithTableBars(text, function (held) { return read.call(lute, held); }).replace(/%EF%B7%90/g, "%7C").replace(/<!--[\s\S]*?-->|<(?:"[^"]*"|[^">])*>|\ufdd0/g, function (part) {
        cell = inCell(part, cell);
        return part.replace(/\ufdd0/g, cell ? "|" : "\\|");
      });
    };
    engine.SpinVditorIRDOM = function (html) { return redraw.call(this, holdBars(html, false, true)).replace(/%EF%B7%90/g, "%7C").replace(/\ufdd0/g, "|"); };
    engine.VditorIRDOM2Md = function (html) { return write.call(this, holdBars(html)).replace(/\ufdd0/g, "\\|"); };
    var print = engine.VditorIRDOM2HTML;
    engine.VditorIRDOM2HTML = function (html) { return print.call(this, holdBars(html)).replace(/%EF%B7%90/g, "%7C").replace(/\ufdd0/g, "|"); };
  }

  // Lute drops the space between a table cell's first words and whatever comes next that isn't plain words, such as bold
  // text, a tag, a link or a backslash. So a mark goes behind each such space, and is taken out of what Lute returns. It
  // ends in a space, which Markdown reads as it would the real one. From the page, Lute drops that space before it reads
  // the text, so in front of a tag it ends in a sign, which leaves the formatting behind it as it is.
  var AFTER_SPACE = "\u2003", BEFORE_TAG = "\u203b";

  // A letter for a mark that the text doesn't have, as it is or by its number, or nothing when it has them all.
  function freeLetter(text) {
    for (var code = 0xfdd5; code !== 0xf8ff; code = code === 0xfddf ? 0xe000 : code + 1) {
      var letter = String.fromCharCode(code);
      if (text.indexOf(letter) < 0 && !new RegExp("#(?:x0*" + code.toString(16) + "|0*" + code + ")", "i").test(text)) { return letter; }
    }
    return "";
  }

  // Markdown doesn't take the letter in a bar's place for a sign, which formatting right beside the bar needs.
  var BAR_SIGN = "\u203b" + CELL_BAR + "\u203b";
  var SPACE_THEN_MARKUP = /[^ \t\n\r|] *(?:[ \u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]|&nbsp;)(?=[*_~`\[<$\\&!:\x11\x12\ufdd4])/g;

  function markSpaces(text, mark) {
    return text.replace(SPACE_THEN_MARKUP, function (words) { return words.replace(/ (?=&nbsp;$)/, "$&" + mark) + mark; });
  }

  function holdCellSpaces(text, mark) {
    return text.replace(/^.*\|.*$/gm, function (line) {
      // What makes a line a list item, a quote or a heading has to stay right in front of its words.
      var lead = /^(?:[ \t>]|(?:[-*+]|\d{1,9}[.)]|#{1,6}|\[[ xX]\]|\[\^[^\]]+\]:)(?=[ \t]))*/.exec(line)[0];
      if (/#/.test(lead)) { return line; }
      return lead + markSpaces(line.slice(lead.length), mark + AFTER_SPACE);
    });
  }

  function holdCellSpacesOnPage(html, mark) {
    if (!/<t[dh][ >]/.test(html)) { return html; }
    var cell = false, words = false, link = false;
    return html.replace(/<!--[\s\S]*?-->|<(?:"[^"]*"|[^">])*>|[^<]+/g, function (part, at) {
      if (part[0] === "<") {
        if (/^<t[dh][ >]/.test(part)) { words = false; }
        cell = inCell(part, cell);
        if (part !== "<wbr>") { link = /vditor-ir__marker--(?:link|title)"/.test(part); }
        return part;
      }
      if (!cell || link) { return part; }
      var behind = /^(?:<wbr>)?<(?!\/|wbr>|span class="vditor-ir__marker vditor-ir__marker--title")/.test(html.slice(at + part.length, at + part.length + 70));
      words = words || /\S/.test(part);
      part = markSpaces(part, mark + AFTER_SPACE);
      return behind && words ? part.replace(/(?:[ \u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]|&nbsp;)$/, "$&" + mark + BEFORE_TAG) : part;
    });
  }

  // Lute pads a table's columns to its widest cell with the marks in it, and counts each of their letters as two. This
  // pads the same way without them. A table Lute wouldn't have written is left alone.
  function padWithoutMarks(text, plain) {
    if (plain(text) === text) { return text; }
    var lines = text.split("\n");
    var rows = lines.map(function (line) {
      var pieces = [""];
      (line.match(/\\[\s\S]|[\s\S]/g) || []).forEach(function (piece) {
        if (piece === "|") { pieces.push(""); } else { pieces[pieces.length - 1] += piece; }
      });
      return pieces;
    });
    var width = function (words) { return Array.from(words).reduce(function (sum, letter) { return sum + (letter > "\u007f" ? 2 : 1); }, 0); };
    var padded = function (table, bare) {
      var cells = table.map(function (row) { return row.slice(1, -1).map(function (cell) { return cell.replace(/^ +| +$/g, ""); }); });
      var widths = cells[0].map(function (_, column) {
        return Math.max.apply(null, cells.map(function (row, index) { return index === 1 ? 0 : width(bare(row[column])); }));
      });
      return table.map(function (row, index) {
        return row[0] + "|" + cells[index].map(function (cell, column) {
          var side = cells[1][column], left = side[0] === ":", right = side.slice(-1) === ":";
          if (index === 1) { return " " + (left ? ":" : "") + "-".repeat(Math.max(1, widths[column] - left - right)) + (right ? ":" : "") + " "; }
          var spare = widths[column] - width(bare(cell)), before = !right ? 0 : left ? Math.floor(spare / 2) : spare;
          return " ".repeat(before + 1) + cell + " ".repeat((left && right ? before : spare - before) + 1);
        }).join("|") + "|" + row[row.length - 1];
      });
    };
    for (var rule = 1; rule < lines.length; rule++) {
      var count = rows[rule].length;
      if (count < 3 || !TABLE_RULE.test(lines[rule]) || rows[rule - 1].length !== count) { continue; }
      var end = rule + 1;
      while (end < lines.length && rows[end].length === count) { end++; }
      var table = rows.slice(rule - 1, end), written = lines.slice(rule - 1, end).join("\n");
      if (plain(written) !== written && padded(table, String).join("\n") === written) {
        lines.splice.apply(lines, [rule - 1, table.length].concat(padded(table, plain)));
      }
      rule = end;
    }
    return lines.join("\n");
  }

  function keepCellWords(engine) {
    var signed = function (text) { return text.replace(/\ufdd0/g, BAR_SIGN); };
    [["Md2VditorIRDOM", holdCellSpaces], ["SpinVditorIRDOM", holdCellSpacesOnPage],
     ["VditorIRDOM2Md", holdCellSpacesOnPage], ["VditorIRDOM2HTML", holdCellSpacesOnPage]].forEach(function (way) {
      var call = engine[way[0]];
      engine[way[0]] = function (text) {
        var mark = freeLetter(text), marks = mark && new RegExp(mark + "[\u2003\u203b]?", "g");
        var plain = function (words) {
          return (mark ? words.replace(marks, "") : words).replace(/\u203b\ufdd0\u203b/g, CELL_BAR).replace(/%E2%80%BB%EF%B7%90%E2%80%BB/g, "%EF%B7%90");
        };
        var said = call.call(this, signed(mark ? way[1](text, mark) : text));
        return plain(way[0] === "VditorIRDOM2Md" ? padWithoutMarks(said, plain) : said);
      };
    });
  }

  // Lute draws code that is only indented, but writes it back without its indent, as ordinary words. So each such block
  // carries the indent it had, goes to Lute as a fenced block with a letter for its language, and is taken out again.
  var INDENTED = "\ufdd2";
  var CODE_TEXT = /(<pre[^>]* class="[^"]*vditor-ir__marker--pre[^>]*>\s*<code[^>]*>)([\s\S]*?)(?=<\/code>)/g;

  // Lute reads a code, math or HTML block's own text as HTML twice, which turns a written `&lt;` or `&nbsp;` into the
  // character itself. So each & is written once more.
  function holdBlocks(html) {
    return html.replace(CODE_TEXT, function (all, open, code) {
      return open + (/yaml-front-matter[^>]*>$/.test(open) ? code : code.replace(/&amp;/g, "&amp;amp;"));
    });
  }

  function codeLines(html) {
    return html.replace(/<wbr>/g, "").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;|&#34;/g, '"').replace(/&#39;/g, "'")
      .replace(/&nbsp;/g, "\u00a0").replace(/&amp;/g, "&").replace(/\n$/, "").split("\n");
  }

  // A line without the spaces and tabs around it, or the invisible spaces Lute takes out.
  function bareWords(line) { return line.replace(/\u200b/g, "").replace(/^[ \t]+|[ \t\r]+$/g, ""); }

  var INDENTED_BLOCK = /(<div data-block="0" data-type="code-block")([^>]*>)(<pre[^>]* class="[^"]*vditor-ir__marker--pre[^>]*>\s*<code[^>]*>)([\s\S]*?)(?=<\/code>)/g;

  // The file's lines for each of the indented blocks Lute drew, or null. Lute reads the file again with its indented lines
  // numbered. A number after a fence or a rule would change what the line is, so if it doesn't draw the same blocks, those go without.
  function codeSources(text, blocks, read) {
    var lines = text.split(/\r?\n/), found = [], bare = function (code) { return code.map(bareWords).join("\n"); };
    [/\S/, /[^\s\-=*_`~|:$>+#.)\d]/].some(function (numbered) {
      var html = read(lines.map(function (line, index) {
        var lead = /^(?:[ \t>]|(?:[-*+]|\d+[.)])(?=[ \t]))*/.exec(line)[0];
        return /\t| {4}/.test(lead) && numbered.test(line.slice(lead.length)) ? line + "\ufdd3" + index + "\ufdd3" : line;
      }).join("\n")), same = true;
      found = [];
      html.replace(INDENTED_BLOCK, function (all, start, rest, open, code) {
        var block = blocks[found.length], at = null;
        var plain = codeLines(code).map(function (line, index) {
          return line.replace(/\ufdd3(\d+)\ufdd3/, function (mark, number) { at = number - index; return ""; });
        });
        if (!block || bare(plain) !== bare(block)) { same = false; at = null; }
        found.push(at === null ? null : lines.slice(at, at + plain.length));
      });
      return same && found.length === blocks.length;
    });
    return found;
  }

  function keepBlockText(engine) {
    var read = engine.Md2VditorIRDOM, redraw = engine.SpinVditorIRDOM, write = engine.VditorIRDOM2Md, page = engine.VditorIRDOM2HTML;
    engine.Md2VditorIRDOM = function (text) {
      var lute = this, html = read.apply(this, arguments), blocks = [];
      html.replace(INDENTED_BLOCK, function (all, start, rest, open, code) { blocks.push(codeLines(code)); });
      if (!blocks.length) { return html; }
      var sources = codeSources(text, blocks, function (marked) { return read.call(lute, marked); }), next = 0;
      return html.replace(INDENTED_BLOCK, function (all, start, rest, open, text) {
        var code = blocks[next], source = sources[next++];
        var plain = function (indent) { return code.every(function (line, index) { return source[index] === (line && indent + line); }); };
        var indent = !source || plain("    ") ? "space" : plain("\t") ? "tab" : encodeURIComponent(JSON.stringify([code, source]));
        return start + ' data-indent="' + indent + '"' + rest + open + text;
      });
    };
    engine.SpinVditorIRDOM = function (html) {
      var blocks = [];
      return redraw.call(this, holdBlocks(fenceIndented(html, blocks))).replace(/<div(?: data-block="0")? data-type="code-block"[^>]*><span data-type="code-block-open-marker">`+<\/span><span[^>]*data-type="code-block-info"[^>]*>[^<]*\ufdd2(\d+)[\s\S]*?<span data-type="code-block-close-marker">`+<\/span>/g, function (drawn, index) {
        return drawn.replace(/<span data-type="code-block-(?:open|close)-marker">`+<\/span>|<span[^>]*data-type="code-block-info"[^>]*>[^<]*<\/span>| class="language-\ufdd2[^"]*"/g, "")
          .replace(' data-type="code-block"', ' data-type="code-block" data-indent="' + blocks[index].indent + '"')
          .replace(CODE_TEXT, function (all, open) { return open + blocks[index].code; });
      });
    };
    engine.VditorIRDOM2Md = function (html) {
      var blocks = [];
      return indentAgain(write.call(this, holdBlocks(fenceIndented(html, blocks, true))), blocks);
    };
    engine.VditorIRDOM2HTML = function (html) {
      return page.call(this, holdBlocks(fenceIndented(html, []))).replace(/ class="language-\ufdd2[^"]*"/g, "");
    };
  }

  // `blocks` gets each block's indent and text. `away` leaves the text itself out of what Lute sees.
  function fenceIndented(html, blocks, away) {
    if (html.indexOf("data-indent=") < 0) { return html; }
    return html.replace(/(<div(?=[^>]* data-type="code-block")[^>]* data-indent="([^"]*)"[^>]*>)(\s*(?:<wbr>)?\s*<pre[^>]* class="[^"]*vditor-ir__marker--pre[^>]*><code[^>]*>)([\s\S]*?)(<\/code><\/pre>)/g, function (all, start, indent, open, code, end, at) {
      var longest = (code.match(/`+/g) || []).reduce(function (most, run) { return Math.max(most, run.length); }, 2), fence = "`".repeat(longest + 1);
      // Right behind a list, an indent would make it part of the list.
      var stays = !/<\/[ou]l>\s*$/.test(html.slice(Math.max(0, at - 20), at));
      var name = stays ? INDENTED + (blocks.push({ indent: indent, code: code }) - 1) : "";
      return start + '<span data-type="code-block-open-marker">' + fence + '</span><span class="vditor-ir__marker vditor-ir__marker--info" data-type="code-block-info">\u200b' + name + "</span>" +
        open + (stays && away ? "x\n" : code) + end + '<span data-type="code-block-close-marker">' + fence + "</span>";
    });
  }

  function indentAgain(text, blocks) {
    if (!blocks.length) { return text; }
    return text.replace(/^(.*?)`{3,}\ufdd2(\d+)[ \t]*\n([ \t>]*)x\n[ \t>]*`{3,}[ \t]*$/gm, function (all, start, index, inside, at) {
      var code = indentedLines(blocks[index], start, inside);
      // Lute puts nothing between a link's address and what follows, which would then be the link's title.
      var link = /(?:^|\n)(?:[ \t>]|(?:[-*+]|\d+[.)])[ \t])*\[[^\n]*\]:[^\n]*\n$/.test(text.slice(Math.max(0, at - 2000), at));
      return (link ? inside.trimEnd() + "\n" : "") + (code.length ? code.join("\n") : start.trimEnd());
    });
  }

  // The block's lines for the file: as they were there, unless they were edited or the block has moved.
  function indentedLines(block, start, inside) {
    var code = codeLines(block.code), was = /^(?:space|tab)$/.test(block.indent) ? null : JSON.parse(decodeURIComponent(block.indent));
    var same = 0, end = 0;
    if (was) {
      while (same < code.length && code[same] === was[0][same]) { same++; }
      while (end < code.length - same && end < was[0].length - same && code[code.length - 1 - end] === was[0][was[0].length - 1 - end]) { end++; }
    }
    var width = function (lead) {
      return lead.split("").reduce(function (at, letter) { return letter === "\t" ? at + 4 - at % 4 : at + 1; }, 0);
    };
    var bare = function (lead) { return lead.replace(/[ \t]/g, ""); };
    // Behind a list's or a quote's own spaces, a tab isn't wide enough.
    var tab = !inside && (was ? /^\t/.test(was[1][0]) : block.indent === "tab");
    var blank = code.map(function (line) { return !bareWords(line); }), first = blank.indexOf(false), last = blank.lastIndexOf(false);
    return code.map(function (line, index) {
      var before = index === first ? start : inside, ownIndent = /^[ \t]*/.exec(line)[0];
      var source = !was ? null : index < same ? was[1][index] : index >= code.length - end ? was[1][was[1].length - code.length + index] : null;
      if (source !== null && blank[index]) { if (bare(source) === bare(before)) { return source; } } else if (source !== null) {
        var shown = source.replace(/\u200b/g, "").replace(/[ \t]+$/, ""), lead = shown.slice(0, shown.length - bareWords(line).length);
        if (bare(lead) === bare(before) && width(lead) === width(before + "    " + ownIndent)) { return source; }
      }
      return !line ? before.trimEnd() : before + (tab ? "\t" : "    ") + line;
    }).slice(first, last + 1);
  }

  // Lute draws a link's title, a heading's id and a code block's first line as HTML, not as words, and leaves out a link
  // address's title and its <>. What isn't on the page is gone from the file, so draw them as they're written.
  var HAS_HIDDEN_TEXT = /^[ \t>]*(?:(?:[-*+]|\d+[.)])[ \t]+)*\[[^\]\n]+\]:|\]\([^\n]*[<&\\'(]|\{#[^\n]*[<&]|^.*(?:`{3}|~{3}).*[<&]/m;
  var HELD_CURSOR = "\ufdd3";

  function keepHiddenText(engine) {
    var read = engine.Md2VditorIRDOM, redraw = engine.SpinVditorIRDOM, write = engine.VditorIRDOM2Md;
    // Lute joins the two lines of a line break into one word when a list or quote is in the same document.
    engine.VditorIRDOM2Md = function (html) {
      var isInCell = false;
      return write.call(this, html.replace(/<(\/?)t[dh](?=[\s>])|<br\s*\/?>(?=(?:<wbr>)?(?:[^<\s]|<(?:span|strong|em|a|code|s|del|img)\b))/gi, function (tag, end) {
        if (/^<b/i.test(tag)) { return isInCell ? tag : "\n"; }
        isInCell = !end;
        return tag;
      }));
    };
    engine.Md2VditorIRDOM = function (text) { return withHiddenText(read.apply(this, arguments), function () { return text; }); };
    engine.SpinVditorIRDOM = function (html) {
      var lute = this;
      return withHiddenText(redraw.apply(this, arguments), function () { return write.call(lute, html.replace(/<wbr>/g, HELD_CURSOR)); });
    };
  }

  function asWords(html) {
    return html.replace(/<wbr>/g, HELD_CURSOR).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(HELD_CURSOR, "<wbr>");
  }

  function fromWords(text) { return text.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&"); }

  function withWholeWords(html) {
    return html.replace(/(<span class="vditor-ir__marker vditor-ir__marker--title">")([\s\S]*?)(?="<\/span>(?:<wbr>)?<span class="vditor-ir__marker vditor-ir__marker--paren">(?:<wbr>)?\))|(<span data-type="heading-id" class="vditor-ir__marker">)([\s\S]*?\})(?=(?:<wbr>)?<\/span>)|( data-type="code-block-info">)([\s\S]*?)(?=<\/span><pre)|(<div[^>]* data-type="link-ref-defs-block"[^>]*>)([\s\S]*?)(?=<\/div>)/g, function (all, title, words, id, name, info, first, block, lines) {
      return title ? title + asWords(words) : id ? id + asWords(name) : info ? info + asWords(first) : block + asWords(lines);
    });
  }

  // `source` returns the Markdown that `html` was drawn from.
  function withHiddenText(html, source) {
    html = html.replace(/(<span class="vditor-ir__marker vditor-ir__marker--title">")([\s\S]*?)(?="<\/span><span class="vditor-ir__marker vditor-ir__marker--paren">\))/g, function (all, open, title) {
      return open + title.replace(/\\[\s\S]|"/g, function (part) { return part === '"' ? '\\"' : part; });
    }).replace(/(<span class="vditor-ir__marker vditor-ir__marker--link">)((?:[^<]|<wbr>)*[ \t](?:[^<]|<wbr>)*)(?=<\/span> ?<span class="vditor-ir__marker vditor-ir__marker--(?:title|paren)">)/g, function (all, open, address) {
      return open + "&lt;" + address + "&gt;";   // an address with a space in it is only a link inside <>
    });
    if (html.indexOf('data-type="link-ref-defs-block"') < 0) { return html; }
    var written = null;
    return html.replace(/(<div[^>]* data-type="link-ref-defs-block"[^>]*>)([\s\S]*?)(?=<\/div>)/g, function (all, open, lines) {
      if (!written) {
        written = Object.create(null);
        linkAddresses(source()).forEach(function (one) {
          var key = one.label + "\n" + one.address;
          (written[key] = written[key] || []).push(one.line);
        });
      }
      return open + lines.replace(/[^\n]+/g, function (line) {
        var drawn = linkAddresses(fromWords(line.replace(/<wbr>/g, HELD_CURSOR)))[0];
        var list = drawn && written[drawn.label + "\n" + drawn.address];
        return list && list.length ? asWords(list.shift()) : line;
      });
    });
  }

  function linkAddresses(text) {
    var found = [], line = /^(?:[ \t>]|(?:[-*+]|\d+[.)])[ \t])*(\[((?:\\.|[^\]\\])+)\]:[ \t]*(.*?))[ \t\r]*$/gm, one;
    while ((one = line.exec(text))) {
      var words = one[3].replace(/\ufdd3/g, ""), inside = /^<([^<>]*)>/.exec(words);
      // Lute's own copy of an address with a space has lost its <>, so the whole line is the address there.
      found.push({ line: one[1], label: one[2].replace(/\ufdd3/g, ""), address: plainAddress(inside ? inside[1] : words.replace(/[ \t]+(?:"[\s\S]*"|'[\s\S]*'|\([\s\S]*\))$/, "")) });
    }
    return found;
  }

  function plainAddress(address) { return address.replace(/\\(?=[!-\/:-@[-`{-~])/g, "").replace(/&amp;/g, "&").trim(); }

  // Lute drops the spaces beside a pasted cell's bold, links and code, so they get a letter too.
  var CELL_SPACE = "\ufdd1";

  // A space that isn't an ordinary one gets a letter the text doesn't have, and another that says which space it was.
  var OTHER_SPACES = "\u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u202f\u205f\u3000";

  function holdOtherSpaces(text, letter) {
    return !letter ? text : text.replace(/&nbsp;/g, "\u00a0").replace(/[\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]/g, function (space) {
      return letter + String.fromCharCode(97 + OTHER_SPACES.indexOf(space));
    });
  }

  function otherSpaces(text, letter) {
    return !letter ? text : text.replace(new RegExp(letter + "([a-p])", "g"), function (_, which) { return OTHER_SPACES[which.charCodeAt(0) - 97]; });
  }

  // Lute writes a pasted table's bars as they are when they're in a span.
  function keepPastedBars(engine) {
    var show = engine.HTML2VditorIRDOM, write = engine.HTML2Md;
    engine.HTML2VditorIRDOM = function (html) { return otherSpaces(show.call(this, holdBars(html, true)).replace(/%EF%B7%90/g, "%7C").replace(/\ufdd0/g, "|").replace(/\ufdd1/g, " "), freeLetter(html)); };
    engine.HTML2Md = function (html) {
      // Lute takes such a letter for part of a word, and adds invisible spaces to bold beside it.
      var letter = freeLetter(html), space = letter ? "\ufdd1|" + letter + "[a-p]" : "\ufdd1";
      return otherSpaces(write.call(this, holdBars(html, true)).replace(new RegExp("((?:" + space + "|\\| *)[*~]+)\u200b", "g"), "$1")
        .replace(new RegExp("\u200b(?=[*~]+(?:" + space + "| *\\|))", "g"), "")
        .replace(/%EF%B7%90/g, "%7C").replace(/\ufdd0/g, "\\|").replace(/\ufdd1/g, " "), letter);
    };
  }

  // Whether what comes after this tag is in a table cell. The document's own HTML can open a cell and never close it,
  // so the next block ends it too. A pasted cell can hold blocks.
  function inCell(tag, before, pasted) {
    if (/^<t[dh][ >]/.test(tag)) { return true; }
    return before && !(pasted ? /^<\/t[dh]>/ : /^<(?:\/t[dh]|\/?table|li)[ >]|^<[^!][^>]* data-block=/).test(tag);
  }

  function holdBars(html, pasted, redrawn) {
    if (!/<t[dh][ >]/.test(html)) { return html; }
    var letter = pasted ? freeLetter(html) : "";
    var cell = false, code = false, exact = false, pre = false, slashes = "", tag = "";
    var inline = /^<(?!\/?(?:address|article|aside|blockquote|br|center|d[dlt]|div|figcaption|figure|footer|h[1-6r]|header|li|main|nav|[ou]l|p|pre|section|t[dhr]|table|tbody|tfoot|thead)\b)/;
    return html.replace(/<!--[\s\S]*?-->|<(?:"[^"]*"|[^">])*>|[^<]+/g, function (part, at) {
      if (part[0] === "<") {
        tag = part;
        if (/^<t[dh][ >]/.test(part)) { slashes = ""; }
        cell = inCell(part, cell, pasted);
        if (/^<\/?code[ >]/.test(part)) {
          code = part[1] !== "/";
          // Other code on the page, such as a formula's, is written as it is in the file.
          exact = code && !/ class=/.test(part);
        }
        if (/^<\/?pre[ >]/.test(part)) { pre = part[1] !== "/"; }
        // A pasted link's address and title and a picture's description end up in the row too.
        return cell && pasted ? part.replace(/\|/g, CELL_BAR) : part;
      }
      // Lute keeps a pasted <pre> as it is, and makes a table that is only there for line numbers into a code block.
      if (pasted && pre) { return part; }
      var length = part.length;
      if (cell) {
        part = part.replace(/(\\*)\|/g, function (all, own, at) {
          // Lute takes a bar for the next column when the caret is between it and its backslash.
          if (redrawn && !at && tag === "<wbr>") { return own + CELL_BAR; }
          // A backslash that was pasted, or is in inline code, is one of the words.
          return !pasted && !exact && ((at ? "" : slashes) + own).length % 2 ? all : own + CELL_BAR;
        });
      }
      if (cell && pasted && !code) {
        part = part.replace(/&#(?:x([\da-f]+)|(\d+));/gi, function (all, hex, number) {
          var code = hex ? parseInt(hex, 16) : +number, space = String.fromCharCode(code);
          return code >= 0xa0 && code < 0x10000 && OTHER_SPACES.indexOf(space) >= 0 ? space : all;
        });
        part = part.replace(/(?:[ \n\t\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]|&nbsp;)+(?=\\)/g, function (spaces) {
          return holdOtherSpaces(spaces.replace(/[ \t]*\n[ \t\n]*|[ \t]/g, CELL_SPACE), letter);
        });
        var next = html.slice(at + length, at + length + 12), before = inline.test(tag), after = inline.test(next);
        // Formatting can't start or end with a space, so only those outside it are kept as they are.
        var beside = function (spaces) { return holdOtherSpaces(spaces.replace(/(?:[ \n\t\u00a0]|&nbsp;)+/g, CELL_SPACE), letter); };
        var only = /^(?:[ \n\t\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]|&nbsp;)+$/.test(part);
        var opened = before && tag[1] !== "/", closes = after && next[1] === "/";
        if (before) { part = part.replace(opened || only && closes ? /^(?:[ \n\t\u00a0]|&nbsp;)+/ : /^(?:[ \n\t\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]|&nbsp;)+/, beside); }
        if (after) { part = part.replace(closes || only && opened ? /(?:[ \n\t\u00a0]|&nbsp;)+$/ : /(?:[ \n\t\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]|&nbsp;)+$/, beside); }
      }
      var end = /\\*$/.exec(part)[0];
      slashes = end.length === part.length ? slashes + end : end;
      return part;
    });
  }

  // Lute colours Source mode's text, and leaves some of it out: HTML in a table, a line break's two spaces, most of a
  // code block's first line. What it returns becomes the file, so put each line back as it was given.
  function keepSourceText(engine) {
    var colour = engine.SpinVditorSVDOM;
    engine.SpinVditorSVDOM = function (text) {
      if (drawWithoutCursor) { text = text.replace(SOURCE_CURSOR, ""); }
      // Lute would take a cursor at the far left as text that ends the list, and close the code there.
      var indent = codeIndentAtCursor(text), shown = indent ? text.replace(/^[ \t]*\u2038[ \t]*$/m, indent + SOURCE_CURSOR) : text;
      return withSourceText(text, colour.call(this, shown));
    };
  }

  // Typing or pasting at the far left of an empty line in a list's code goes in at the code's indent, or it would end the
  // list. `typed` is what the caret already follows.
  function indentListCode(typed) {
    var side = state.mode === "sv" && document.querySelector("#editor .vditor-sv"), selection = window.getSelection();
    if (!side || !selection.isCollapsed || !side.contains(selection.anchorNode)) { return; }
    var node = selection.anchorNode, at = selection.anchorOffset, range = document.createRange();
    range.setStart(side, 0);
    range.setEnd(node, at);
    var before = range.toString(), line = before.slice(before.lastIndexOf("\n") + 1);
    if (line.trim() !== typed.trim() || line.slice(line.length - typed.length) !== typed) { return; }
    var after = side.textContent.slice(before.length);
    if (after.split("\n")[0].trim()) { return; }
    before = before.slice(0, before.length - typed.length);
    var indent = codeIndentAtCursor(before + SOURCE_CURSOR + after);
    if (!indent || !isListCode(before.slice(0, before.lastIndexOf("\n") + 1) + indent, after)) { return; }
    indent = indent.slice(line.length - typed.length);
    if (node.nodeType === 3 && at >= typed.length) {
      node.insertData(at - typed.length, indent);
      selection.collapse(node, at + indent.length);
    } else if (!typed) {
      var space = document.createTextNode(indent);
      range.collapse(false);
      range.insertNode(space);
      selection.collapse(space, indent.length);
    }
  }

  // Whether words typed between these two would be in a list's code. A list or a fence can also be an HTML block's text,
  // so ask Lute.
  function isListCode(before, after) {
    var word = "OuroTypedHere";
    while ((before + after).indexOf(word) >= 0) { word += "x"; }
    var html = vditor.vditor.lute.Md2HTML(before + word + after);
    return Array.from(new DOMParser().parseFromString(html, "text/html").querySelectorAll("li pre > code, li .language-math"))
      .some(function (code) { return code.textContent.indexOf(word) >= 0; });
  }

  // The indent of a list's code or math when the cursor is on an empty line in it, further left than the list's text.
  function codeIndentAtCursor(text) {
    var lines = text.split("\n"), at = lines.findIndex(function (line) { return line.indexOf(SOURCE_CURSOR) >= 0; });
    if (at < 1 || !/^[ \t]*\u2038[ \t]*$/.test(lines[at])) { return ""; }
    function columns(space) {
      var wide = 0;
      for (var c = 0; c < space.length; c++) { wide += space[c] === "\t" ? 4 - wide % 4 : 1; }
      return wide;
    }
    var list = 0, fence = null, indent = "";
    for (var i = 0; i < at; i++) {
      var line = lines[i], words = line.trim(), space = /^[ \t]*/.exec(line)[0], start = columns(space);
      if (!words) { continue; }
      if (fence && start < list) { fence = null; list = 0; }
      if (fence) {
        if (words.indexOf(fence) === 0 && !words.split(fence[0]).join("")) { fence = null; }
        continue;
      }
      var marker = /^(?:[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+)+/.exec(line);
      if (marker) { list = columns(marker[0]); } else if (start < list && !(lines[i - 1] || "").trim()) { list = start; }
      var open = /^(`{3,}(?=[^`]*$)|~{3,}|\$\$$)/.exec(marker ? line.slice(marker[0].length).trim() : words);
      if (open) {
        fence = open[1];
        indent = marker ? marker[0].replace(/[^ \t]/g, " ") : space;
        list = Math.min(list, columns(indent));
      }
    }
    return fence && columns(/^[ \t]*/.exec(lines[at])[0]) < list ? indent : "";
  }

  // In front of a list, quote or code block, the cursor's mark would stop Lute seeing what the line is.
  var drawWithoutCursor = false;

  var SOURCE_CURSOR = "\u2038";   // Lute's mark for the cursor, which it returns as <wbr>
  var SOURCE_NEWLINE = '<span data-type="newline"><br /><span style="display: none">\n</span></span>';
  // The same line end, but not one Vditor would split the text at.
  var SOURCE_NEWLINE_KEPT = SOURCE_NEWLINE.replace('"newline"', '"newline" data-kept=""');

  function escapeSource(text) {
    return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(SOURCE_CURSOR, "<wbr>");
  }

  // The text a line of Lute's HTML shows, or null if Lute left some of the document's own HTML in it.
  function colouredText(html) {
    if (/&(?!(?:amp|lt|gt|quot|#34|#39);)/.test(html) || /<(?!\/span>|wbr>|span(?: (?:class|data-type)="[^"<>]*")*>)/.test(html)) { return null; }
    return html.replace(/<wbr>/g, SOURCE_CURSOR).replace(/<[^>]*>/g, "")
      .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;|&#34;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, "&");
  }

  // Lute's HTML for one line, with whatever it left off either end put back. Null if it isn't the same line.
  function withLineText(line, html, shown) {
    if (shown === null) { return null; }
    if (shown === line) { return html; }
    var bare = shown.replace(SOURCE_CURSOR, ""), words = line.replace(SOURCE_CURSOR, "");
    if (!bare.trim()) { return null; }
    var at = words.indexOf(bare);
    if (at < 0 || words.slice(0, at).trim()) { at = words.length - bare.length; }
    if (at < 0 || words.slice(at, at + bare.length) !== bare) { return null; }
    var cursor = line.indexOf(SOURCE_CURSOR), drawnCursor = shown.indexOf(SOURCE_CURSOR), end = at + bare.length;
    if (cursor < 0 || drawnCursor < 0 || drawnCursor !== cursor - at) {
      // Lute's cursor is elsewhere, so it has to go beside Lute's HTML instead of in it.
      if (cursor > at && cursor < end) { return null; }
      html = html.replace("<wbr>", "");
    } else { cursor = -1; }
    var start = line.slice(0, at), rest = words.slice(end);
    if (cursor >= 0 && cursor <= at) { start = line.slice(0, at + 1); } else if (cursor >= 0) { rest = line.slice(end); }
    if (cursor < 0) { start = words.slice(0, at); }
    return plainLine(start) + html + plainLine(rest);
  }

  // Lute redraws these three in its own way: a heading's underline as long as its words, any rule as "---", and a
  // heading's # with one space after it. Null if the line isn't what Lute drew.
  function withRedrawnMarker(line, html, shown) {
    if (shown === null) { return null; }
    var words = line.replace(SOURCE_CURSOR, ""), bare = shown.replace(SOURCE_CURSOR, "");
    var marker = /<span[^>]*data-type="heading-marker"[^>]*>/.exec(html);
    if (!marker) {
      return /^(?:> )*---$/.test(bare) && /^[\s>]*(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$/.test(words) ? plainLine(line) : null;
    }
    var from = 0, to;
    if (/^(?:=+|-+)$/.test(bare)) {
      if (!/^\s*(?:=+|-+)\s*$/.test(words) || words.trim().charAt(0) !== bare.charAt(0)) { return null; }
      from = line.search(/[=-]/);
      to = Math.max(line.lastIndexOf("="), line.lastIndexOf("-")) + 1;
    } else {
      var hashes = /^([\s>]*)(#{1,6})(?=[\s\u2038]|$)[ \t]?/.exec(line);
      if (!hashes || hashes[2] !== (/#+/.exec(bare) || [""])[0]) { return null; }
      from = hashes[1].length;
      to = hashes[0].length;
    }
    return plainLine(line.slice(0, from)) + marker[0] + escapeSource(line.slice(from, to)) + "</span>" + plainLine(line.slice(to));
  }

  var SOURCE_LIST = /^(?:<span data-type="(?:padding|blockquote-marker|li-marker|task-marker)"[^>]*>[^<]*<\/span>)+/;

  // Lute writes a list's markers its own way too: one space after each, [x] for [X], and its own numbers. Vditor reads
  // the markers on Return, so keep them around the source's own text, and take the numbers. Null if it isn't the same item.
  function withListMarkers(line, html) {
    var list = SOURCE_LIST.exec(html), out = "", at = 0, wider = null;
    if (!list) { return null; }
    var spans = list[0].match(/<span[^>]*>[^<]*<\/span>/g);
    for (var i = 0; i < spans.length; i++) {
      var kind = /data-type="([^"]*)"/.exec(spans[i])[1], drawn = colouredText(spans[i]), rest = line.slice(at), token;
      if (kind === "padding") { token = /^[ \t]*/.exec(rest); }
      else if (kind === "blockquote-marker") { token = /^[ \t]*>[ \t]?/.exec(rest); }
      else if (kind === "task-marker") {
        token = drawn === "[" ? /^\[/.exec(rest) : drawn.charAt(0) === "]" ? /^\][ \t]?/.exec(rest) : /^[ xX]/.exec(rest);
      } else {
        token = /^([ \t]*)([-*+]|\d{1,9}[.)])(?:[ \t]+|$)/.exec(rest);
        if (!token || token[2].slice(-1) !== drawn.trim().slice(-1)) { return null; }
        out += plainLine(token[1]);
      }
      if (!token) { return null; }
      var shown = token[0];
      at += shown.length;
      if (kind === "li-marker") {
        shown = shown.slice(token[1].length);
        var more = drawn.trim().length - token[2].length;
        if (more <= 0 || line.indexOf(">") < 0 || line.indexOf(">") > at) {
          shown = drawn.trim() + shown.slice(token[2].length);
          if (more > 0) { wider = { from: at, by: more }; }
        }
      }
      if (shown) { out += /^<[^>]*>/.exec(spans[i])[0] + escapeSource(shown) + "</span>"; }
    }
    var tail = html.slice(list[0].length), words = line.slice(at), text = colouredText(tail);
    if (text === null) { return null; }
    var same = text.trim() ? withLineText(words, tail, text) : words.trim() ? null : plainLine(words);
    return same === null ? null : { html: out + same, wider: wider };
  }

  function withSourceText(text, html) {
    // Lute puts a table's rows in as they are.
    html = html.replace(/(<span data-type="table">)([\s\S]*?)(?=<span data-type="newline">)/g, function (all, open, rows) {
      return open + escapeSource(rows.replace("<wbr>", SOURCE_CURSOR));
    });
    // Vditor moves what has the first two names to the end of the file, and its Return repeats the words of the third.
    html = html.replace(/ data-type="(?:link-ref-defs-block|footnotes-link|link-text)"/g, "");
    var lines = text.replace(/\r\n?/g, "\n").split("\n"), drawn = [];
    html.split(/(<span data-type="newline"(?: class="[^"]*")?><br ?\/><span style="display: none">\n<\/span><\/span>|\n)/).forEach(function (part, i, parts) {
      if (i % 2 === 0) { drawn.push({ html: part, before: i ? parts[i - 1] : "" }); }
    });
    var bareText = function (line) { return line.replace(SOURCE_CURSOR, "").trim(); };
    var isBlank = function (line) { return !/\S/.test(line); };
    drawn.forEach(function (piece) {
      piece.text = colouredText(piece.html);
      piece.blank = piece.text !== null && isBlank(piece.text);
      piece.bare = piece.text === null ? null : bareText(piece.text);
      piece.item = /data-type="li-marker"/.test(piece.html) && SOURCE_LIST.test(piece.html)
        ? bareText(colouredText(piece.html.replace(SOURCE_LIST, "")) || "") : null;
      piece.redrawn = /data-type="heading-marker"/.test(piece.html) || /^(?:> )*---$/.test(piece.bare);
    });
    var bareLines = lines.map(bareText);
    var mathClosed = bareLines.filter(function (line) { return line === "$$"; }).length % 2 === 0;
    var out = "", from = 0, next = 0, open = false, started = false;
    function put(html, before) {
      out += (started ? before || SOURCE_NEWLINE : "") + html;
      started = true;
    }
    // Lute closes a table in the piece after its last row, so what's left out may hold the closing.
    function closeSpans(pieces) {
      var left = 0;
      pieces.forEach(function (piece) {
        left += piece.html.split("</span>").length - piece.html.split("<span").length;
      });
      while (left-- > 0) { out += "</span>"; }
    }
    // What's under an item whose number got longer moves along, or it would no longer be in the item.
    function indentBelow(line, wider) {
      for (var i = line + 1; i < lines.length; i++) {
        if (isBlank(lines[i])) { continue; }
        if (/^ */.exec(lines[i])[0].length < wider.from) { return; }
        lines[i] = " ".repeat(wider.by) + lines[i];
      }
    }
    // The first pair of lines after these that match.
    function nextMatch() {
      var end = lines.length - from + drawn.length - next;
      for (var far = 0; far < end && far < 3000; far++) {
        for (var i = Math.max(0, far - (drawn.length - next) + 1); i <= far && from + i < lines.length; i++) {
          var a = from + i, piece = drawn[next + far - i];
          if (piece.blank || piece.bare === null || isBlank(lines[a])) { continue; }
          // A quote's empty line would match any line in a quote.
          if (/^[>\s]+$/.test(piece.bare) && !/^[>\s]+$/.test(bareLines[a])) { continue; }
          var same = bareLines[a].indexOf(piece.bare) >= 0 && !(piece.redrawn && /^-+$/.test(piece.bare))
            ? withLineText(lines[a], piece.html, piece.text) : null;
          if (same === null && piece.redrawn) { same = withRedrawnMarker(lines[a], piece.html, piece.text); }
          if (same !== null) { return { line: a, piece: next + far - i, html: same }; }
          var item = piece.item !== null && bareLines[a].indexOf(piece.item) >= 0 ? withListMarkers(lines[a], piece.html) : null;
          if (item) { return { line: a, piece: next + far - i, html: item.html, wider: item.wider }; }
        }
      }
      return { line: lines.length, piece: drawn.length };
    }
    // Whether these blank lines go in as given, because Lute drew other ones.
    function keepsBlanks(given, extra, closing, last, to) {
      if (!given.length || closing) { return false; }
      // At the end Lute's line ends are the ones Vditor counts on, so only lines of spaces are put right.
      if (last) { return given.concat(extra.map(function (piece) { return piece.text; })).some(function (line) { return line; }); }
      // Return in an open code block leaves an empty line beside the cursor that isn't the document's.
      var isCursor = function (line) { return /^[ \t]*\u2038[ \t]*$/.test(line); };
      if (open && from && (isCursor(lines[from - 1]) || (isCursor(lines[to]) && /^[\s>]*(?:`{3}|~{3}|\$\$)/.test(lines[from - 1])))) { return false; }
      return given.length !== extra.length || given.some(function (line, i) { return line !== extra[i].text; });
    }
    while (next < drawn.length || from < lines.length) {
      var match = nextMatch(), last = match.html === undefined;
      var given = lines.slice(from, match.line), extra = drawn.slice(next, match.piece);
      // Lute closes a code or math block that isn't closed yet.
      var closing = open && extra.filter(function (piece) { return /data-type="(?:code|math)-block-close-marker"/.test(piece.html) && !(mathClosed && piece.bare === "$$"); })[0];
      var other = extra.some(function (piece) { return !piece.blank && piece !== closing; });
      // Vditor redraws one of its blocks at a time, so a list or its code mustn't be split where Lute's lines wouldn't be.
      var splits = extra.some(function (piece, i) {
        var after = drawn[next + i + 1];
        return !piece.html && piece.before === SOURCE_NEWLINE && after && after.before === SOURCE_NEWLINE;
      });
      if (other || given.some(function (line) { return !isBlank(line); })) {
        // Lute left some of these lines out or drew others, so they go in as they were given, blank ones too.
        if (closing && given.some(function (line) { return /^[\s>]*(?:`{3,}|~{3,}|\$\$)\s*$/.test(line.replace(SOURCE_CURSOR, "")); })) { closing = null; }
        if (last) { while (given.length && isBlank(given[given.length - 1])) { given.pop(); } }
        closeSpans(extra.filter(function (piece) { return piece !== closing; }));
        // Only a list's lines: code outside one that loses its opening line would be closed again if it stayed whole.
        var whole = !splits && !last && /^[ \t]/.test(lines[match.line]);
        given.forEach(function (line) { put(plainLine(line), whole ? SOURCE_NEWLINE_KEPT : ""); });
        if (whole) { drawn[match.piece].before = SOURCE_NEWLINE_KEPT; }
        if (closing) { put(closing.html); }
        if (last) {
          for (var end = extra.length; end && extra[end - 1].blank; end--) { put(""); }
        }
      } else if (keepsBlanks(given, extra, closing, last, match.line)) {
        given.forEach(function (line, i) { put(plainLine(line), splits ? extra[i] && extra[i].before : SOURCE_NEWLINE_KEPT); });
        if (!splits && !last) { drawn[match.piece].before = SOURCE_NEWLINE_KEPT; }
      } else {
        extra.forEach(function (piece) {
          // A list's spaces on a line of their own that the document doesn't have: the next redraw would take them for its own.
          // So is the empty line it draws under a rule.
          if (from && !given.length && piece.blank && (piece.text || /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/.test(lines[from - 1]))) { return; }
          if (piece.blank || piece === closing) { put(piece.html, piece.before); }
        });
      }
      if (last) { break; }
      put(match.html, drawn[match.piece].before);
      if (match.wider) { indentBelow(match.line, match.wider); }
      if (/data-type="(?:code|math)-block-open-marker"/.test(match.html)) { open = true; }
      if (closing || /data-type="(?:code|math)-block-close-marker"/.test(match.html)) { open = false; }
      from = match.line + 1;
      next = match.piece + 1;
    }
    return out;
  }

  function plainLine(line) { return line ? '<span data-type="text">' + escapeSource(line) + "</span>" : ""; }

  // A browser has no self-closed "<iframe />": it takes what follows for the tag's content and doesn't show it. Lute also
  // takes the text below "<textarea />", "<script />" and "<style />" for theirs, so those are a <div> while it reads.
  // MarkdownRenderer.swift's SelfClosedTags does the same for `--render`.
  function keepTextBelowClosedTags(engine) {
    var print = engine.Md2HTML;
    engine.Md2HTML = function (text) {
      var mark = "ouroheld";
      while (text.indexOf(mark) !== -1) { mark += "x"; }
      mark = "div " + mark;
      return closeTags(print.call(this, holdTags(text, mark)).split(mark).join(""));
    };
    // Lute's own VditorIRDOM2HTML is these two, without what this file adds to Md2HTML.
    var write = engine.VditorIRDOM2Md;
    engine.VditorIRDOM2HTML = function (html) { return this.Md2HTML(withFirstRule(write.call(this, html), html)); };
  }

  function holdTags(text, mark) {
    if (!/<(?:script|style|textarea)[\s\/]/i.test(text)) { return text; }
    var at = 0;
    // A <div> ends at a blank line, so each part between blank lines is on its own.
    return text.split(/(\n[ \t>]*\r?\n)/).map(function (part) {
      var starts = /^[ \t>]*(?:(?:[-+*]|\d{1,9}[.)])[ \t>]+)*<(script|style|textarea)(?=[\s\/])/gim;
      var out = "", from = 0, open = lastLeftOpen(part), found;
      while ((found = starts.exec(part))) {
        var end = tagEnd(part, starts.lastIndex), tag = starts.lastIndex - found[1].length;
        if (end < 0) { break; }
        starts.lastIndex = end;
        if (part[end - 2] !== "/" || open >= end || closesLater(found[1], text, at + end)) { continue; }
        out += part.slice(from, tag) + mark;
        from = tag;
      }
      at += part.length;
      return out + part.slice(from);
    }).join("");
  }

  // Where a tag starts whose content goes on past this part, blank lines and all, or -1. It can't be inside a <div>.
  function lastLeftOpen(part) {
    var tags = /<(\/?)(?:script|style|textarea|pre)(?=[\s\/>])(?![^<>]*\/>)/gi, open = -1, found;
    while ((found = tags.exec(part))) { open = found[1] ? -1 : found.index; }
    return open;
  }

  // Where the tag ends whose name ends at `at`, or -1. A ">" in a quoted value doesn't end it.
  function tagEnd(html, at) {
    var stops = />|=\s*(["'])/g, found;
    stops.lastIndex = at;
    while ((found = stops.exec(html))) {
      if (!found[1]) { return stops.lastIndex; }
      var quote = html.indexOf(found[1], stops.lastIndex);
      if (quote < 0) { return -1; }
      stops.lastIndex = quote + 1;
    }
    return -1;
  }

  // Whether the next tag with this name is a closing one.
  function closesLater(name, html, from) {
    var next = new RegExp("<(/?)" + name + "(?=[\\s/>])", "gi");
    next.lastIndex = from;
    return (next.exec(html) || [])[1] === "/";
  }

  function closeTags(html) {
    if (html.indexOf("/>") < 0) { return html; }
    var hides = /^(?:iframe|textarea|title|script|style|xmp|noembed|noframes|noscript|template|select|datalist|details|dialog|object|video|audio|canvas)$/i;
    var words = /^(?:iframe|textarea|title|script|style|xmp|noembed|noframes)$/i;   // nothing in these is a tag
    var tags = /<!--(?:-?>|[\s\S]*?(?:-->|$))|<(\/?)([a-z][^\s\/>]*)/gi;
    var out = "", from = 0, found;
    while ((found = tags.exec(html))) {
      var name = found[2];
      if (!name) { continue; }
      var end = tagEnd(html, tags.lastIndex);
      if (end < 0) { break; }
      tags.lastIndex = end;
      if (found[1] || !hides.test(name)) { continue; }
      if (html[end - 2] === "/" && !closesLater(name, html, end)) {
        out += html.slice(from, end) + "</" + name + ">";
        from = end;
      } else if (words.test(name)) {
        var close = new RegExp("</" + name + "(?=[\\s/>])", "gi");
        close.lastIndex = end;
        var closing = close.exec(html);
        if (!closing) { break; }
        tags.lastIndex = closing.index;
      }
    }
    return out + html.slice(from);
  }

  // Lute reads every byte it converts, about 1 s per MB, on each paste, edit and
  // save. It never needs an embedded picture's base64, so it gets a short token
  // in its place and the picture goes back into what it returns.
  function keepPicturesOutOf(engine) {
    Object.keys(engine).forEach(function (name) {
      var convert = engine[name];
      if (typeof convert !== "function" || convert.ouroWrapped) { return; }
      engine[name] = function (text) {
        var pictures = [], args = Array.from(arguments);
        if (typeof text === "string") {
          args[0] = text.replace(/(;base64,)([A-Za-z0-9+\/=]{1024,})/g, function (all, head, data) {
            return head + "ouroPicture" + (pictures.push(data) - 1) + "x";
          });
        }
        var out = convert.apply(this, args);
        if (!pictures.length || typeof out !== "string") { return out; }
        return out.replace(/(;base64,)ouroPicture(\d+)x/g, function (token, head, i) { return pictures[i] ? head + pictures[i] : token; });
      };
      engine[name].ouroWrapped = true;
    });
  }

  function create() {
    ready = false;
    var mayHoldHTML = state.mode !== "sv" && /<[a-z!?\/]|&(?:lt|#)/i.test(state.value);
    document.body.classList.toggle("ouro-source-mode", state.mode === "sv");
    vditor = new Vditor("editor", {
      cdn: "vditor",
      lang: "en_US",
      mode: state.mode,
      value: mayHoldHTML ? "" : withOpeningRule(state.value),   // Vditor reads this before the guards are in place
      placeholder: "Start writing — Markdown renders as you type.",
      theme: state.uiTheme,
      cache: { enable: false },
      toolbar: [],
      counter: { enable: false },
      outline: { enable: state.outline, position: "left" },
      typewriterMode: state.typewriter,
      preview: {
        delay: 80,
        // Vditor's own buttons (phone widths, copy for WeChat) would stay over the text as it scrolls.
        actions: [],
        transform: followPreviewEnd,
        hljs: { enable: true, lineNumber: false, style: state.codeTheme },
        math: { engine: "KaTeX", inlineDigit: true },
        markdown: {
          footnotes: true,
          gfmAutoLink: true,
          toc: false,
          autoSpace: false,
          fixTermTypo: false,
          listStyle: false,
          sanitize: false
        }
      },
      input: function (value) {
        reportDue = false;
        if (state.mode === "sv" && ready) { value = vditor.getValue(); }
        state.value = value;
        if (changedSinceRead) { changedSinceRead = "edited"; }
        invalidateReferenceLinkCache();
        cancelAnchorRequests();
        // The same words as the last save's are no edit, though Vditor set its timer again after that save.
        if (value !== savedAhead || (dirty && !typing)) { setDirty(true); } else { setDirty(false); }
        savedAhead = null;
        postCount(value);
        schedulePostRender();
      },
      after: function () {
        ready = true;
        keepPicturesOutOf(window.Lute);
        if (state.mode !== "sv") { keepHTMLInItsBlock(vditor.vditor.lute); }   // first, so it sees just what Lute writes
        keepTextBelowClosedTags(vditor.vditor.lute);
        keepPastedBars(vditor.vditor.lute);
        if (state.mode === "sv") {
          vditor.getValue = function () { return (this.vditor.sv.element.textContent + "\n").replace(/\n\n$/, "\n"); };
          keepOpeningRules(vditor.vditor.lute);
          keepSourceText(vditor.vditor.lute);
        } else {
          keepCellWords(vditor.vditor.lute);   // first, so it sees what the others give Lute
          keepLeadingMath(vditor.vditor.lute);
          keepBarsInCells(vditor.vditor.lute);
          keepBlockText(vditor.vditor.lute);
          keepHiddenText(vditor.vditor.lute);
          keepOpeningRules(vditor.vditor.lute);   // last, so it reads the text as it will be saved
        }
        keepPicturesOutOf(vditor.vditor.lute);
        if (mayHoldHTML || state.mode === "sv" || /\\\||\$\$/.test(state.value) || HAS_HIDDEN_TEXT.test(state.value) || holdCellSpaces(state.value) !== state.value ||
            document.querySelector('#editor .vditor-ir [data-type="code-block"] > .vditor-ir__marker--pre:first-child')) {
          show(state.value, true);   // Vditor read the text before these guards were in place
        }
        applyHeaderFlowPadding();
        keepPreviewEndInView();
        attachImageHandlers();
        installPasteCaretReveal();
        installEditorQOL();
        installWritingToolsGuard();
        countEditsVditorMakes();
        reportWhatWasDue();
        keepSelectionAtFirstKey();
        keepTypedSpacesWithUndo();
        installPasteHighlight();
        changeMarks.update();
        postCount(state.value);
        window.__ouroEditor = vditor;   // exposed for headless undo/redo verification
        try { returnToPlace(); } catch (e) { /* the document is there, at its top */ }
        post("ready", {});
      }
    });
  }

  // What the normal view writes for a text nobody has edited.
  function normalViewText(text) {
    var lute = vditor.vditor.lute;
    // A parsed page loads no pictures.
    var html = drawn && drawn.text === text ? drawn.html : lute.Md2VditorIRDOM(text), page = new DOMParser().parseFromString(html, "text/html").body;
    drawn = null;
    return lute.VditorIRDOM2Md(page.innerHTML);
  }

  // The normal view writes the document its own way: tables padded, and without the spaces in front of a line, a
  // reference's title and more. So take only the edited lines from it, and the others from the text it was given.
  // `state.value` won't do: typing puts the normal view's own version there.
  var keeper = null, sourceBase = null, drawn = null, versions = [], version = -1;
  function show(text, clearStack) {
    // Drawing a long document can take seconds, so the first save uses what's drawn here.
    var lute = vditor.vditor.lute, own = Object.prototype.hasOwnProperty.call(lute, "Md2VditorIRDOM"), draw = lute.Md2VditorIRDOM;
    drawn = null;
    versions = [];
    version = -1;
    lute.Md2VditorIRDOM = function (markdown) {
      var html = draw.apply(this, arguments);
      if (markdown === text) { drawn = { text: text, html: html }; }
      return html;
    };
    try { vditor.setValue(text, clearStack); } finally {
      if (own) { lute.Md2VditorIRDOM = draw; } else { delete lute.Md2VditorIRDOM; }
    }
    noteSource();
  }
  // Source mode's own copy of the text, before anybody edits it.
  function noteSource() { sourceBase = vditor.vditor.currentMode === "sv" ? vditor.getValue() : null; }
  // Each version is the text the editor held, with the file's text for it. `version` is the one it holds now.
  function isVersion(i, now) { return !!versions[i] && versions[i].now === now && versions[i].text === state.given; }
  // The versions up to now, before an assistant's edit adds one.
  function versionsSoFar() {
    try {
      var opening = versions.length ? null : { now: vditor.vditor.currentMode === "ir" ? normalViewText(state.given) : sourceBase, text: state.given };
      var now = vditor.getValue(), text = fileText(now);
      if (isVersion(version, now)) {
        versions[version].page = shortFor(pageNow());
        return versions.slice(0, version + 1);
      }
      return (opening && opening.now !== null && opening.now !== now ? [opening] : versions).concat([{ now: now, text: text, page: shortFor(pageNow()) }]);
    } catch (e) { return versions; }
  }
  // Vditor keeps 50 steps or so to undo. A long file's versions take a lot of memory, so there are fewer of those.
  function setVersions(list) {
    var size = 0, first = list.length;
    while (first > 0 && list.length - first < 60 && (size < 2e7 || list.length - first < 10)) { first--; size += list[first].now.length + list[first].text.length; }
    versions = list.slice(first);
    version = versions.length - 1;
  }
  // Once somebody edits the text again, what was undone can't be redone.
  function dropUndoneVersions() { versions = versions.slice(0, version + 1); }
  // What's drawn, apart from the cursor and what it opens.
  function pageNow() { return editingSurface().innerHTML.replace(/<wbr>| ?vditor-ir__node--expand/g, ""); }
  function shortFor(text) {
    for (var i = 0, sum = 0; i < text.length; i++) { sum = (sum * 31 + text.charCodeAt(i)) | 0; }
    return text.length + ":" + sum;
  }
  // An assistant's edit to the spacing alone can leave the editor's text as it was, and then this takes the step.
  function stepVersion(way) {
    if (!versions.length) { return false; }
    var now = vditor.getValue(), isUndo = way < 0;
    fileText(now, way);
    var next = versions[version + way];
    if (!isVersion(version, now) || !next || next.now !== now) { return false; }
    state.given = next.text;
    version += way;
    // The page can still look different, such as with a line break.
    var stacks = vditor.vditor.undo[vditor.vditor.currentMode];
    if (next.page !== shortFor(pageNow()) && (isUndo ? stacks.undoStack.length > 1 : stacks.redoStack.length > 0)) {
      takeStep(isUndo ? "undo" : "redo");
      if (vditor.getValue() !== now) { vditor.vditor.undo[isUndo ? "redo" : "undo"](vditor.vditor); }
    }
    edited();
    return true;
  }
  // Vditor also records a step when only the cursor moved, which would look like a key press that did nothing.
  function takeStep(way) {
    var was = pageNow(), stacks = vditor.vditor.undo[vditor.vditor.currentMode], isUndo = way === "undo";
    do { vditor.vditor.undo[way](vditor.vditor); } while ((isUndo ? stacks.undoStack.length > 1 : stacks.redoStack.length > 0) && pageNow() === was);
  }
  // `way` is -1 after an undo and 1 after a redo, which only go through the versions on that side.
  function fileText(now, way) {
    var isSource = vditor.vditor.currentMode !== "ir";
    if (now === state.given) { return now; }
    // Undo and redo of an assistant's edit bring back the exact text there was.
    if (isVersion(version, now)) { return state.given; }
    var nearest = -1;
    versions.forEach(function (one, i) {
      if (one.now === now && !((i - version) * way < 0) && (nearest < 0 || Math.abs(i - version) <= Math.abs(nearest - version))) { nearest = i; }
    });
    if (nearest >= 0) {
      version = nearest;
      state.given = versions[nearest].text;
      if (isSource) { sourceBase = now; }
      return state.given;
    }
    try {
      if (!keeper || keeper.given !== state.given || keeper.isSource !== isSource) {
        var base = isSource ? sourceBase : normalViewText(state.given);
        if (base === null) { return window.OuroKeepLines.tidy(now, true); }
        keeper = { isSource: isSource, given: state.given, base: base, keep: null, now: base, text: state.given };
      }
      if (now !== keeper.now) {
        keeper.keep = keeper.keep || window.OuroKeepLines.create(keeper.given, keeper.base, isSource ? null : normalViewText);
        keeper.text = keeper.keep(now);
        keeper.now = now;
      }
      return keeper.text;
    } catch (e) { return window.OuroKeepLines.tidy(now, isSource); }
  }

  // --- Keeping your place when the editor is rebuilt ----------------------
  // The two views hold the same words in a different page, so a place is found again by the words around it.

  var placeToKeep = null;

  // The editor's text, with a line end between blocks, and where each piece of it is in the page.
  function textPieces(root) {
    var walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), pieces = [], text = "", words = "", block = null;
    var source = root.classList.contains("vditor-sv");
    while (walk.nextNode()) {
      var node = walk.currentNode, parent = node.parentElement;
      if (!source) {
        if (parent.closest(".vditor-ir__preview, .vditor-ir__marker--hide")) { continue; }
        var now = parent.closest("p, h1, h2, h3, h4, h5, h6, li, td, th, pre, [data-block]");
        if (block && now !== block) { text += "\n"; words += "\n"; }
        block = now;
      }
      pieces.push({ node: node, start: text.length });
      text += node.data;
      // The normal view has an emoji's name and the emoji itself, and Source mode only the name.
      words += !source && parent.closest("[data-type='emoji'] > [data-render]") ? " ".repeat(node.length) : node.data;
    }
    // The normal view draws a list's markers and boxes, so they aren't in its text.
    if (source) { words = text.replace(/^([ \t>]*)((?:[-*+]|\d{1,9}[.)])(?:[ \t]+\[[ xX]\])?)(?=[ \t])/gm, function (all, indent, marker) {
      return indent + " ".repeat(marker.length);
    }); }
    return { pieces: pieces, text: text, words: words };
  }

  // The normal view keeps a code block's text hidden beside the coloured copy it shows. Given a spot in one, this is it in the other.
  function spotInOtherCopy(node, offset) {
    var el = node.nodeType === 1 ? node : node.parentElement, here = el.closest("pre > code"), pre = here && here.parentElement;
    var other = pre && (pre.classList.contains("vditor-ir__preview") ? pre.previousElementSibling : pre.nextElementSibling);
    other = other && other.querySelector("code");
    if (!other || other.textContent !== here.textContent) { return null; }
    var before = document.createRange(), walk = document.createTreeWalker(other, NodeFilter.SHOW_TEXT);
    before.selectNodeContents(here);
    before.setEnd(node, offset);
    for (var left = before.toString().length; walk.nextNode(); left -= walk.currentNode.length) {
      if (left < walk.currentNode.length) { return { node: walk.currentNode, offset: left }; }
    }
    return null;
  }

  // Where a place is drawn. A closed code block's own text can still have a size, so its height doesn't say it's hidden.
  function drawnSpot(node, offset) {
    var el = node.nodeType === 1 ? node : node.parentElement, own = el.closest(".vditor-ir__marker--pre");
    return (own && !own.closest(".vditor-ir__node--expand") && spotInOtherCopy(node, offset)) || { node: node, offset: offset };
  }

  function offsetInPieces(all, node, offset) {
    var el = node.nodeType === 1 ? node : node.parentElement, spot = el.closest(".vditor-ir__preview") && spotInOtherCopy(node, offset);
    if (spot) { node = spot.node; offset = spot.offset; }
    var same = all.pieces.find(function (piece) { return piece.node === node; });
    if (same) { return same.start + offset; }
    // WebKit takes long to compare two places in a long document, so ask it as few times as possible.
    var caret = document.createRange(), low = 0, high = all.pieces.length;
    caret.setStart(node, offset);
    while (low < high) {
      var middle = (low + high) >> 1;
      if (caret.comparePoint(all.pieces[middle].node, 0) > 0) { high = middle; } else { low = middle + 1; }
    }
    return low ? all.pieces[low - 1].start + all.pieces[low - 1].node.length : 0;
  }

  function placeInPieces(all, at, beforeWord) {
    var found = null;
    for (var i = 0; i < all.pieces.length; i++) {
      var piece = all.pieces[i], length = piece.node.length;
      if (beforeWord && at < piece.start + length) {
        // Typing between an emoji and its hidden name is lost, so go before both.
        var emoji = at <= piece.start && i && piece.node.parentElement.closest("[data-type='emoji']");
        if (emoji && emoji.contains(all.pieces[i - 1].node)) { return { node: all.pieces[i - 1].node, offset: 0 }; }
        return { node: piece.node, offset: Math.max(0, at - piece.start) };
      }
      if (piece.start >= at && found) { break; }
      if (length) { found = { node: piece.node, offset: Math.min(length, Math.max(0, at - piece.start)) }; }
    }
    return found;
  }

  function lettersIn(text) {
    var found = { letters: [], at: [] };
    // A picture kept in the text is millions of letters that say nothing about the place.
    text = text.replace(/;base64,[A-Za-z0-9+\/=]+/g, function (picture) { return " ".repeat(picture.length); });
    text.replace(/[\p{L}\p{N}\p{Extended_Pictographic}]/gu, function (letter, at) { found.letters.push(letter); found.at.push(at); });
    return found;
  }

  // The place in `to` that has the same words around it as `at` has in `from`.
  function samePlace(from, at, to) {
    var a = from.found || (from.found = lettersIn(from.words)), b = to.found || (to.found = lettersIn(to.words)), before = 0, reach = 24;
    while (before < a.at.length && a.at[before] < at) { before += 1; }
    var alike = function (there) {
      var count = 0, i;
      for (i = 1; i <= reach && i <= before && i <= there && a.letters[before - i] === b.letters[there - i]; i++) { count += 1; }
      for (i = 0; i < reach && before + i < a.at.length && a.letters[before + i] === b.letters[there + i]; i++) { count += 1; }
      return count;
    };
    // A box, an emoji's name or a footnote is in one view only or somewhere else, so the count of letters can be out.
    var most = Math.min(reach, before) + Math.min(reach, a.at.length - before);
    var best = Math.min(before, b.at.length);
    // Of lines that say the same, it's the first, second or later one here and there alike.
    var allLike = function (letters) {
      var found = [], i;
      for (var there = 0; there <= letters.length; there++) {
        for (i = -reach; i < reach && a.letters[before + i] === letters[there + i]; i++) { /* the same so far */ }
        if (i === reach) { found.push(there); }
      }
      return found;
    };
    var here = allLike(a.letters), same = allLike(b.letters);
    if (here.length === same.length) { best = same[here.indexOf(before)]; }
    var score = alike(best);
    for (var away = 1; score < most && away <= Math.max(before, b.at.length); away++) {
      [before + away, before - away].forEach(function (there) {
        if (there < 0 || there > b.at.length) { return; }
        var now = alike(there);
        if (now > score) { score = now; best = there; }
      });
    }
    var end = before ? a.at[before - 1] + a.letters[before - 1].length : 0;
    var next = best < b.at.length ? b.at[best] : to.text.length;
    var between = from.text.slice(end, at), restOfLine = from.text.slice(at).split("\n")[0];
    if (best < b.at.length && (a.at[before] === at || ((!before || /\n/.test(between)) && /[\p{L}\p{N}\p{Extended_Pictographic}]/u.test(restOfLine)))) {
      // A quote mark or an emoji's name can start the line. Marks that format it stay before the cursor.
      for (var first = a.at[before]; first > at && from.text.charAt(first - 1) === to.text.charAt(next - 1) && !/[\s*_~`>|=[\]\\$^]/.test(to.text.charAt(next - 1)); first--) { next -= 1; }
      return { at: next, beforeWord: true };
    }
    var place = best ? b.at[best - 1] + b.letters[best - 1].length : 0;
    Array.from(between.split("\n")[0]).forEach(function (mark) {
      if (place < next && to.text.startsWith(mark, place)) { place += mark.length; }
    });
    // The normal view ends a footnote's number and the like with an empty character, and typing goes after it.
    if (to.text.charAt(place) === "\u200b") { place += 1; }
    return { at: place, beforeWord: false };
  }

  // Where the letter beside a place is drawn. WebKit gives a cursor on an empty line no size.
  function lineRect(root, node, offset) {
    var drawnAt = drawnSpot(node, offset);
    node = drawnAt.node;
    offset = drawnAt.offset;
    var letter = document.createRange();
    if (node.nodeType === 3) {
      // Vditor splits the text at the cursor a moment after the page is drawn, so the place can be in a later piece.
      var next = node.nextSibling;
      while (offset > node.length && next && next.nodeType === 3) { offset -= node.length; node = next; next = node.nextSibling; }
      while (next && next.nodeType === 3 && !next.length) { next = next.nextSibling; }
      var sides = [[node, offset - 1], [node, offset]];
      if (offset === node.length && next && next.nodeType === 3) { sides.push([next, 0]); }
      for (var i = 0; i < sides.length; i++) {
        var text = sides[i][0], at = sides[i][1];
        if (at < 0 || at >= text.length || text.data.charAt(at) === "\n") { continue; }
        letter.setStart(text, at);
        letter.setEnd(text, at + 1);
        // For a line's first letter, WebKit on a Mac also lists the end of the line above, so its own box comes last.
        var boxes = letter.getClientRects(), drawn = boxes[boxes.length - 1];
        if (drawn && drawn.height) { return drawn; }
      }
    }
    for (var el = node.nodeType === 1 ? node : node.parentElement; el && el !== root; el = el.parentElement) {
      var rect = el.getBoundingClientRect();
      if (rect.height) { return rect; }
    }
    return null;
  }

  // The code block that scrolls by itself and has this line scrolled out of its view.
  function codeHiding(node, offset, rect) {
    var drawn = drawnSpot(node, offset).node, code = (drawn.nodeType === 1 ? drawn : drawn.parentElement).closest("pre > code");
    if (!rect || !code || code.scrollHeight <= code.clientHeight + 1) { return null; }
    var box = code.getBoundingClientRect();
    return rect.top >= box.top && rect.bottom <= box.bottom ? null : code;
  }

  // Vditor gives a code block taller than the window its own scrolling, so bring the line into view in there first.
  function scrollCodeTo(root, line, top) {
    var rect = lineRect(root, line.node, line.offset), code = codeHiding(line.node, line.offset, rect);
    if (!code) { return; }
    var box = code.getBoundingClientRect();
    var down = Math.min(top - shownBetween(root).top, code.clientHeight - 2 * rect.height);
    code.scrollTop += rect.top - box.top - Math.max(0, down);
  }

  function shownBetween(root) {
    var side = root.classList.contains("vditor-sv") ? root.getBoundingClientRect() : null;
    return { top: Math.max(editorViewportTop(), side ? side.top : 0), bottom: Math.min(window.innerHeight, side ? side.bottom : window.innerHeight) };
  }

  function isShown(root, rect) {
    var shown = shownBetween(root);
    return !!rect && rect.top >= shown.top - 1 && rect.bottom <= shown.bottom + 1;
  }

  function currentPlace() {
    var root = editingSurface(), selection = window.getSelection();
    if (!root) { return null; }
    var all = textPieces(root), place = { from: all };
    if (selection.rangeCount && root.contains(selection.focusNode)) {
      var rect = lineRect(root, selection.focusNode, selection.focusOffset);
      place.cursor = offsetInPieces(all, selection.focusNode, selection.focusOffset);
      if (isShown(root, rect) && !codeHiding(selection.focusNode, selection.focusOffset, rect)) { place.line = place.cursor; place.top = rect.top; }
    }
    var scroller = root.classList.contains("vditor-sv") ? root : document.scrollingElement;
    place.atTop = scroller.scrollTop < 2;
    // With the cursor out of view, it's the lines being read that stay.
    if (place.line === undefined && !place.atTop) {
      var shown = shownBetween(root), left = root.getBoundingClientRect().left + parseFloat(getComputedStyle(root).paddingLeft) + 4;
      for (var y = shown.top + 10; y < shown.bottom; y += 10) {
        var spot = document.caretRangeFromPoint(left, y);
        if (!spot || !root.contains(spot.startContainer) || spot.startContainer === root) { continue; }
        var line = lineRect(root, spot.startContainer, spot.startOffset);
        if (!line || line.top < shown.top - 1) { continue; }
        place.line = offsetInPieces(all, spot.startContainer, spot.startOffset);
        place.top = line.top;
        break;
      }
    }
    return place;
  }

  function returnToPlace() {
    var place = placeToKeep, root = editingSurface();
    placeToKeep = null;
    if (!place || !root) { return; }
    var all = textPieces(root);
    var find = function (at) {
      if (at === undefined) { return null; }
      var same = samePlace(place.from, at, all);
      return placeInPieces(all, same.at, same.beforeWord);
    };
    var cursor = find(place.cursor), line = place.line === place.cursor ? cursor : find(place.line);
    if (cursor) { putCursorIn(root, cursor.node, cursor.offset); } else { root.focus({ preventScroll: true }); }
    if (!line) { return; }
    keepLineAt(root, line, place);
  }

  // Pictures, diagrams and the preview are drawn a little later and move the lines, so put the line back until then,
  // unless the person or the app has moved since.
  function keepLineAt(root, line, place) {
    var scroller = pageScroller(), preview = document.querySelector("#editor .vditor-preview");
    var put = null, tall = 0, drawn = 0, until = Date.now() + 2000, stopped = false;
    var moves = ["wheel", "keydown", "mousedown", "paste", "beforeinput"];
    var stop = function () {
      stopped = true;
      moves.forEach(function (type) { window.removeEventListener(type, stop, true); });
    };
    moves.forEach(function (type) { window.addEventListener(type, stop, true); });
    var step = function () {
      if (stopped || root !== editingSurface() || !root.contains(line.node)) { stop(); return; }
      var now = scroller.scrollTop;
      if (put !== null && Math.abs(now - put) > 1 &&
          (scroller.scrollHeight === tall || now < scroller.scrollHeight - scroller.clientHeight - 1)) { stop(); return; }
      scrollCodeTo(root, line, place.top);
      var rect = lineRect(root, line.node, line.offset);
      if (rect && !(place.atTop && now < 2 && isShown(root, rect))) { scroller.scrollTop += rect.top - place.top; }
      put = scroller.scrollTop;
      tall = scroller.scrollHeight;
      if (state.mode === "sv" && preview && preview.scrollHeight !== drawn) {
        // Vditor moves the preview along when the typing side scrolls.
        drawn = preview.scrollHeight;
        root.dispatchEvent(new Event("scroll"));
      }
      if (Date.now() < until) { setTimeout(step, 60); } else { stop(); }
    };
    step();
  }

  // Vditor has no live mode switch; recreate while preserving content.
  function rebuild() {
    if (vditor) {
      if (ready) { try { placeToKeep = currentPlace(); } catch (e) { placeToKeep = null; } }
      try {
        // Destroying the editor wouldn't stop its timer. The new one makes the report instead.
        var inner = vditor.vditor;
        clearTimeout(inner[inner.currentMode].processTimeoutId);
        if (reportDue && dueText === null) { dueText = vditor.getValue(); }
        state.value = state.given = fileText(vditor.getValue());
      } catch (e) { /* ignore */ }
      try { vditor.destroy(); } catch (e) { /* ignore */ }
      vditor = null;
    }
    var el = document.getElementById("editor");
    if (el) { el.innerHTML = ""; }
    invalidateReferenceLinkCache();
    cancelAnchorRequests();
    create();
  }

  // Inline pasted / dropped images as base64 data URIs so they display without
  // any web-view file-access permissions or an upload server.
  function attachImageHandlers() {
    var el = document.getElementById("editor");
    if (!el || el.__ouroImg) { return; }
    el.__ouroImg = true;
    el.addEventListener("paste", onTransfer, true);
    el.addEventListener("drop", onTransfer, true);
    el.addEventListener("dragstart", dragFromSource, true);
    el.addEventListener("input", plainSpaceBeforeWord, true);
    el.addEventListener("input", dropUndoneVersions, true);
    el.addEventListener("mousedown", caretMoved, true);
    el.addEventListener("keydown", caretMoved, true);
    // Mute the text selection when focus leaves the editor for the sidebar /
    // app chrome (the window-inactive case is handled in CSS via :window-inactive).
    // relatedTarget inside #editor means focus only moved between blocks — ignore.
    el.addEventListener("focusout", function (e) {
      if (e.relatedTarget && el.contains(e.relatedTarget)) { return; }
      document.body.classList.add("ouro-editor-blurred");
    });
    el.addEventListener("focusin", function () {
      document.body.classList.remove("ouro-editor-blurred");
    });
    // The first time the text loses focus, Vditor looks for a place to remember, finds none and focuses the text again,
    // which scrolls to the cursor. Give it the place it would settle on.
    el.addEventListener("blur", function (e) {
      var side = vditor && vditor.vditor && vditor.vditor[vditor.vditor.currentMode];
      if (!side || side.element !== e.target || side.range) { return; }
      side.range = document.createRange();
      side.range.setStart(side.element, 0);
    }, true);
    ["load", "error"].forEach(function (type) {
      el.addEventListener(type, function (e) {
        if (e.target.tagName === "IMG") { e.target.classList.toggle("ouro-image-missing", type === "error"); }
      }, true);
    });
    attachCopyEnrichment();
    // Resolve relative image paths against the open document's folder so
    // images an agent referenced relatively actually display; style alerts.
    postRender();
    var observer = new MutationObserver(function () { postRender(); });
    observer.observe(el, { childList: true, characterData: true, subtree: true });
    // The body uses Open Sans, a web font loaded with font-display:swap. The
    // first postRender measures table widths against the fallback font; when Open
    // Sans swaps in, prose-cell metrics change and a borderline table can cross
    // its scroll threshold. Font loading doesn't mutate the DOM, so the observer
    // above won't catch it — re-run postRender on each font load so the scroll
    // affordance reflects the final (swapped-in) layout, not the fallback one.
    if (document.fonts && typeof document.fonts.addEventListener === "function") {
      document.fonts.addEventListener("loadingdone", function () { postRender(); });
    }
  }

  // Copy behavior. A single capture-phase handler serves both the default
  // Cmd+C / Edit ▸ Copy and the explicit Edit ▸ Copy as ▸ {Markdown, Plain
  // Text, Rendered HTML} commands (the latter set `pendingCopyMode` then fire a
  // synthetic copy). The paste TARGET picks the flavor it understands — we don't
  // sniff it:
  //   default  -> BOTH text/plain (Markdown) + text/html (rendered). Rich
  //               targets (Teams, Word, mail) paste formatted; plain targets
  //               (code, PRs, other markdown) take the Markdown.
  //   markdown -> text/plain = Markdown only.
  //   plain    -> text/plain = the visible text, Markdown symbols stripped.
  //   html     -> text/html = rendered HTML (formatted paste) + a plain-text
  //               fallback of the visible text.
  // Markdown is produced the way Vditor would (selection -> VditorIRDOM2Md) so
  // text/plain never regresses; the HTML is rendered from that Markdown
  // (Md2HTML) so no IR editor markup leaks in. Explicit modes fall back to the
  // whole document when there is no selection (matching the old menu's intent).
  var pendingCopyMode = null;

  // The markers around formatted words are in the page but hidden, so a selection can hold one, half of one or none
  // and look the same. What is copied follows the words selected, never the markers: a whole phrase keeps its
  // formatting, and part of one is plain.
  var MARKED = '[data-type="strong"],[data-type="em"],[data-type="s"],[data-type="code"]';
  function isMarker(node) { return node.nodeType === 1 && node.classList.contains("vditor-ir__marker"); }
  function markersOf(node) { return Array.from(node.children).filter(isMarker); }
  function wordsOf(node) { return Array.from(node.children).find(function (child) { return child.matches("strong,em,s,code"); }); }
  function textOf(node) {
    var copy = node.cloneNode(true);
    copy.querySelectorAll(".vditor-ir__marker").forEach(function (mark) { mark.remove(); });
    return copy.textContent.replace(/\u200b/g, "");
  }

  // The first or last letter selected that isn't in a hidden marker, as [text, offset]. Looks inward from that end of
  // the selection, so copying a few words doesn't read a long document.
  function edgeLetter(range, last) {
    var node = last ? range.endContainer : range.startContainer, offset = last ? range.endOffset : range.startOffset;
    var walk = document.createTreeWalker(range.commonAncestorContainer, NodeFilter.SHOW_TEXT);
    var next = function () { return last ? walk.previousNode() : walk.nextNode(); };
    if (node.nodeType === 1) {
      var child = node.childNodes[offset];
      if (!child) { for (child = node; child.lastChild; child = child.lastChild) { } }
      node = child;
    }
    walk.currentNode = node;
    if (node.nodeType !== 3) { node = next(); }
    for (; node; node = next()) {
      if (!range.intersectsNode(node)) {
        if (range.comparePoint(node, 0) === (last ? -1 : 1)) { return null; }
        continue;
      }
      if (isMarker(node.parentElement) && node.parentElement.parentElement.matches(MARKED)) { continue; }
      var from = node === range.startContainer ? range.startOffset : 0;
      var to = node === range.endContainer ? range.endOffset : node.length;
      if (from < to) { return [node, last ? to : from]; }
    }
    return null;
  }

  // Moves the ends of a selection off hidden markers, onto the first and last letters selected. An end stays if it's in
  // another block or beside something like a checkbox, because the list, quote or box is selected too.
  function rangeOfWords(range) {
    var first = range.commonAncestorContainer.nodeType === 1 && edgeLetter(range, false), last = first && edgeLetter(range, true);
    if (!last) { return range; }
    var words = range.cloneRange(), before = range.cloneRange(), after = range.cloneRange();
    before.setEnd(first[0], first[1]);
    after.setStart(last[0], last[1]);
    var onlyMarkers = function (letter, container, between) {
      return letter[0].parentElement.closest("p,li,td,th,h1,h2,h3,h4,h5,h6,[data-block]").contains(container) &&
        !between.cloneContents().querySelector("input,img,br,hr");
    };
    if (onlyMarkers(first, range.startContainer, before)) { words.setStart(first[0], first[1]); }
    if (onlyMarkers(last, range.endContainer, after)) { words.setEnd(last[0], last[1]); }
    return words;
  }

  function copiedWords(selected) {
    var range = rangeOfWords(selected), around = range.commonAncestorContainer;
    var root = around.nodeType === 1 ? around : around.parentElement, copied = document.createElement("div");
    copied.appendChild(range.cloneContents());
    // The formatted phrases the selection's ends cut through, outermost first, beside their originals in the page.
    ["firstChild", "lastChild"].forEach(function (side, i) {
      var chain = function (node, top) {
        var phrases = [];
        for (; node && node !== top; node = node.parentNode) { if (node.nodeType === 1 && node.matches(MARKED)) { phrases.unshift(node); } }
        return phrases;
      };
      var originals = chain(i ? range.endContainer : range.startContainer, around), end = copied;
      while (end[side]) { end = end[side]; }
      var cut = chain(end, copied).slice(0, originals.length);
      cut.reverse().forEach(function (node, j) { wholeMarkers(node, originals[cut.length - 1 - j]); });
    });
    var text = textOf(copied), code = root.closest('[data-type="code"]'), whole = !code;
    if (text && !isMarker(root)) {   // with only markers selected, there are no words to format
      for (var node = root.closest(MARKED); node; node = node.parentElement.closest(MARKED)) {
        if (text !== textOf(wordsOf(node))) { continue; }
        if (node === code) { whole = true; }
        var shell = node.cloneNode(true), words = wordsOf(shell);
        words.replaceChildren.apply(words, Array.from(copied.childNodes));
        copied.appendChild(shell);
      }
    }
    // Characters in code mean themselves, so they're copied as they are and not as Markdown.
    return { html: copied.innerHTML, code: code && !isMarker(root) ? text : null, whole: whole };
  }

  function wholeMarkers(node, original) {
    var code = node.getAttribute("data-type") === "code", words = wordsOf(node), marks = markersOf(node);
    var full = markersOf(original).map(function (mark) { return mark.textContent; });
    if (marks.length === 2 && marks[0].textContent === full[0] && marks[1].textContent === full[1]) { return; }
    if (!words || !words.textContent.trim()) { node.replaceWith(words ? words.textContent : ""); return; }
    if (code) {
      // Part of a run of backticks can be as long as the marker, and would end the code early.
      var fence = full[0].trim(), runs = words.textContent.match(/`+/g) || [];
      while (runs.indexOf(fence) >= 0) { fence += "`"; }
      // A backtick or a space at the edge of the copied code needs a space between it and the marker.
      var pad = /^`|`$|^ .* $/.test(words.textContent) ? " " : "";
      full = [fence + pad, pad + fence];
    }
    marks.forEach(function (mark) { mark.remove(); });
    words.normalize();
    ["before", "after"].forEach(function (side, i) {
      if (!code) {
        // Markdown doesn't read a star next to a space as bold.
        var walk = document.createTreeWalker(words, NodeFilter.SHOW_TEXT), edge = walk.nextNode();
        while (side === "after" && walk.nextNode()) { edge = walk.currentNode; }
        var space = (side === "before" ? /^\s*/ : /\s*$/).exec(edge.data)[0];
        edge.data = side === "before" ? edge.data.slice(space.length) : edge.data.slice(0, edge.data.length - space.length);
        node[side](space);
      }
      var mark = document.createElement("span");
      mark.className = "vditor-ir__marker vditor-ir__marker--bi";
      mark.textContent = full[i];
      words[side](mark);
    });
  }

  function attachCopyEnrichment() {
    if (document.__ouroCopy) { return; }
    document.__ouroCopy = true;
    var copy = function (e) {
      var mode = pendingCopyMode;
      pendingCopyMode = null;
      try {
        if (!vditor || !vditor.vditor || vditor.vditor.currentMode !== "ir") { return; }
        var lute = vditor.vditor.lute;
        if (!lute || !lute.VditorIRDOM2Md || !lute.Md2HTML) { return; }
        var sel = window.getSelection();
        var editorEl = document.getElementById("editor");
        var hasSelection = sel && sel.rangeCount > 0 && !sel.isCollapsed &&
          sel.toString() !== "" && editorEl && editorEl.contains(sel.anchorNode);
        var md, plain, edges = ["", ""];
        if (hasSelection) {
          var words = copiedWords(sel.getRangeAt(0));
          var indented = /^[^<]*<[^>]* data-indent=/.test(words.html);
          var inside = sel.getRangeAt(0).commonAncestorContainer;
          inside = (inside.nodeType === 1 ? inside : inside.parentElement).closest("td,th");
          // The words of one cell come without the cell, and a table's Markdown needs a backslash before each bar.
          md = lute.VditorIRDOM2Md(mode === "markdown" && inside ? holdBars("<td>" + words.html).slice(4) : words.html);
          md = indented ? md.replace(/^\n+|\s+$/g, "") : md.trim();
          plain = sel.toString();
          // The trim takes the spaces at the ends of the selection too, and they keep two words apart.
          edges = [indented ? 0 : /^[ \u00a0]*/.exec(plain)[0].length, plain.trim() ? /[ \u00a0]*$/.exec(plain)[0].length : 0]
            .map(function (length) { return " ".repeat(length); });
        } else if (mode) {
          // Explicit Copy-as with no selection: operate on the whole document.
          md = (typeof vditor.getValue === "function" ? vditor.getValue() : "").trim();
          var content = document.querySelector("#editor .vditor-reset") || editorEl;
          plain = content ? (content.innerText || content.textContent || md) : md;
        } else {
          // Default copy with nothing selected in the editor — let the default run.
          return;
        }
        if (!md && !plain) { return; }
        var html = "";
        try { html = lute.Md2HTML(md); } catch (err) { html = ""; }
        if (words && words.code !== null) {
          if (mode !== "markdown" || !words.whole) { md = words.code.trim(); }
          if (!words.whole) {
            var part = document.createElement("p");
            part.textContent = md;
            html = part.outerHTML;
          }
        }
        if (edges[0] || edges[1]) {
          md = edges[0] + md + edges[1];
          html = html.replace(/^\s*<p>((?:(?!<\/p>)[\s\S])*)<\/p>\s*$/, function (all, words) {
            return "<span style=\"white-space: pre-wrap\">" + edges[0] + words + edges[1] + "</span>";
          });
        }

        if (mode === "markdown") {
          e.clipboardData.setData("text/plain", md);
        } else if (mode === "plain") {
          e.clipboardData.setData("text/plain", plain || md);
        } else if (mode === "html") {
          e.clipboardData.setData("text/plain", plain || md);
          if (html) { e.clipboardData.setData("text/html", html); }
        } else {
          e.clipboardData.setData("text/plain", md);
          if (html) { e.clipboardData.setData("text/html", html); }
        }
        e.preventDefault();
        e.stopImmediatePropagation();
      } catch (err) {
        // Any failure: fall through to the editor's default copy behavior.
      }
    };
    document.addEventListener("copy", copy, true);
    document.addEventListener("cut", function (e) {
      copy(e);
      var selection = selectWholeMarkers();
      if (selection === "cancel") {
        e.preventDefault();
        e.stopImmediatePropagation();
        return;
      }
      if (e.defaultPrevented) {
        if (!window.getSelection().isCollapsed) { document.execCommand("delete"); }
      }
    }, true);
    var replacing = false;
    document.addEventListener("beforeinput", function (e) {
      var typed = e.inputType === "insertText" && e.data;
      if (replacing || !(typed || /^delete(?!By(Drag|Composition)|CompositionText)/.test(e.inputType))) { return; }
      var selection = selectWholeMarkers(typed);
      if (!selection) { return; }
      e.preventDefault();
      e.stopImmediatePropagation();
      if (selection === "cancel") { return; }
      replacing = true;
      try {
        if (typed) { document.execCommand("insertText", false, typed); }
        else if (!window.getSelection().isCollapsed) { document.execCommand("delete"); }
      } finally { replacing = false; }
    }, true);
    // Input methods and dead keys replace the selection without a beforeinput that can be held back.
    document.addEventListener("compositionstart", function () { selectWholeMarkers("composed"); }, true);
  }

  // The rendered editor hides formatting markers, so a selection can remove only one side of them.
  var PAIRED = '[data-type="strong"],[data-type="em"],[data-type="s"],[data-type="code"],[data-type="a"]';

  // WebKit can send input without beforeinput for execCommand. Join only the two runs at the resulting caret.
  function joinFormattingAtCaret(e) {
    if (state.mode !== "ir" || !/^delete(?!ByComposition|CompositionText)/.test(e.inputType)) { return; }
    var sel = window.getSelection(), page = vditor && vditor.vditor.ir.element;
    if (!page || !sel.rangeCount || !sel.isCollapsed || !page.contains(sel.anchorNode)) { return; }
    var element = sel.anchorNode.nodeType === Node.ELEMENT_NODE ? sel.anchorNode : sel.anchorNode.parentElement;
    var block = element.closest("[data-block]");
    if (!block || !page.contains(block)) { return; }
    // Joining two runs can bring together two more inside them.
    while (joinRuns(block, sel)) { }
  }

  function joinRuns(block, sel) {
    var nodes = block.querySelectorAll('[data-type="strong"],[data-type="em"],[data-type="s"]');
    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i], type = node.dataset.type, selector = type === "strong" ? "strong" : type === "em" ? "em" : "s";
      var next = node.nextSibling;
      while (next && next.nodeType === Node.TEXT_NODE && !next.data) { next = next.nextSibling; }
      if (!next || next.nodeType !== Node.ELEMENT_NODE) { continue; }
      // Merging two paragraphs, WebKit drops the element around the second run and leaves its markers loose.
      var loose = next.matches(".vditor-ir__marker");
      if (!loose && next.dataset.type !== type) { continue; }
      var words = Array.from(node.children).find(function (child) { return child.matches(selector); });
      var following = loose ? next.nextElementSibling : Array.from(next.children).find(function (child) { return child.matches(selector); });
      if (!words || !following || !following.matches(selector)) { continue; }
      var close = words.nextElementSibling, open = following.previousElementSibling, last = following.nextElementSibling;
      if (!close || !open || !last || close.textContent !== open.textContent || close.textContent !== last.textContent) { continue; }
      // The caret can be inside the words on either side, as well as between the runs.
      var end = words, start = following, between = document.createRange();
      while (end.lastChild) { end = end.lastChild; }
      while (start.firstChild) { start = start.firstChild; }
      between.setStart(end, end.nodeType === Node.TEXT_NODE ? end.length : 0);
      between.setEnd(start, 0);
      if (between.comparePoint(sel.anchorNode, sel.anchorOffset) !== 0) { continue; }
      var at = words.childNodes.length;
      while (following.firstChild) { words.appendChild(following.firstChild); }
      (loose ? [open, following, last] : [next]).forEach(function (part) { part.remove(); });
      sel.collapse(words, at);
      return true;
    }
    return false;
  }

  // Two places with only a hidden marker's edge between them look like one, so there's nothing to delete.
  function holdsNothing(range) {
    var block = function (node) { return (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement).closest("p,li,td,th,h1,h2,h3,h4,h5,h6,[data-block]"); };
    return !/[^\u200b]/.test(range.toString()) && block(range.startContainer) === block(range.endContainer) &&
      !range.cloneContents().querySelector("br,img,input,hr");
  }

  // An escaped character's hidden backslash goes with the character: left alone, it would escape whatever comes next.
  function settleEscapes(range) {
    var escapeBefore = function (node, offset) {
      var escape = (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement).closest('[data-type="backslash"]');
      if (!escape) { return null; }
      var slash = document.createRange();
      slash.setStart(escape, 0);
      slash.setEnd(node, offset);
      return /^\\?$/.test(slash.toString()) ? escape : null;
    };
    var last = escapeBefore(range.endContainer, range.endOffset), first = escapeBefore(range.startContainer, range.startOffset);
    if (last && !last.closest(".vditor-ir__node--expand")) { range.setEndBefore(last); } else { last = null; }
    if (first) { range.setStartBefore(first); }
    return !!(first || last);
  }

  // A paste deletes the selection first. Words pasted over part of a phrase belong to it, as typed ones do.
  var pasting = false;
  function startPaste() {
    pasting = true;
    setTimeout(function () { pasting = false; }, 0);
  }

  function selectWholeMarkers(typed) {
    var sel = window.getSelection(), changed = false;
    var page = ready && vditor && state.mode === "ir" && vditor.vditor.ir.element;
    if (!page || !sel.rangeCount || sel.isCollapsed || !page.contains(sel.getRangeAt(0).commonAncestorContainer)) { return false; }
    var range = sel.getRangeAt(0).cloneRange();
    if (holdsNothing(range)) { return false; }
    changed = settleEscapes(range);
    var typesWords = typed && !/^\s+$/.test(typed);
    // Text inside other marked text comes later in the page, and has to be settled first.
    Array.from(page.querySelectorAll(PAIRED)).reverse().forEach(function (node) {
      var startsIn = node.contains(range.startContainer), endsIn = node.contains(range.endContainer);
      if ((typesWords && range.collapsed) || (!startsIn && !endsIn)) { return; }
      var pieces = Array.from(node.children).filter(function (child) { return child.matches("strong,em,s,code,.vditor-ir__link"); });
      // A link with formatting in it is in several pieces, between its two brackets.
      var brackets = node.dataset.type === "a" ? Array.from(node.children).filter(function (child) { return child.matches(".vditor-ir__marker--bracket"); }) : [];
      var words = pieces[0];
      if (brackets.length === 2 && (pieces.length !== 1 || words.previousSibling !== brackets[0] || words.nextSibling !== brackets[1])) { words = null; }
      if (!words && brackets.length !== 2) { return; }
      var whole = document.createRange(), picked = document.createRange(), ahead = document.createRange(), behind = document.createRange();
      [whole, picked, ahead, behind].forEach(function (part) {
        if (words) { part.selectNodeContents(words); } else { part.setStartAfter(brackets[0]); part.setEndBefore(brackets[1]); }
      });
      var from = ahead.comparePoint(range.startContainer, range.startOffset), to = behind.comparePoint(range.endContainer, range.endOffset);
      if (from < 0) { ahead.collapse(true); } else if (from === 0) { ahead.setEnd(range.startContainer, range.startOffset); }
      if (to > 0) { behind.collapse(false); } else if (to === 0) { behind.setStart(range.endContainer, range.endOffset); }
      picked.setStart(ahead.endContainer, ahead.endOffset);
      picked.setEnd(behind.startContainer, behind.startOffset);
      var hasText = function (part) { return /[^\s\u200b]/.test(part.toString()); };
      var atStart = !hasText(ahead), atEnd = !hasText(behind);
      if (atStart === atEnd && !atStart) { return; }
      if (!hasText(picked)) {
        // Leave visible markers to the editor's normal deletion handling.
        if (node.closest(".vditor-ir__node--expand")) { return; }
        if (atStart === atEnd) { return; }
        if (startsIn) { if (atStart) { range.setStartBefore(node); } else { range.setStartAfter(node); } }
        if (endsIn) { if (atStart) { range.setEndBefore(node); } else { range.setEndAfter(node); } }
        changed = changed || startsIn || endsIn;
        return;
      }
      var stars = /^(strong|em|s)$/.test(node.dataset.type);
      if (startsIn && endsIn && ((typed && (typesWords || !stars)) || (pasting && !(atStart && atEnd)))) {
        if (atStart) { range.setStart(whole.startContainer, whole.startOffset); }
        if (atEnd) { range.setEnd(whole.endContainer, whole.endOffset); }
        changed = true;
        return;
      }
      if (atStart && atEnd) {
        if (startsIn) { range.setStartBefore(node); }
        if (endsIn) { range.setEndAfter(node); }
        changed = changed || startsIn || endsIn;
        return;
      }
      var out = picked.extractContents(), space = "";
      if (!words) {
        out.querySelectorAll(".vditor-ir__link").forEach(function (piece) { piece.replaceWith.apply(piece, Array.from(piece.childNodes)); });
        pieces.forEach(function (piece) { if (!piece.textContent) { piece.remove(); } });
      }
      var first = out.firstChild, last = out.lastChild;
      if (stars) {
        // Markdown doesn't read a star next to a space as formatting, so keep edge spaces outside the markers.
        words.normalize();
        var walk = document.createTreeWalker(words, NodeFilter.SHOW_TEXT), edge = walk.nextNode();
        while (atEnd && walk.nextNode()) { edge = walk.currentNode; }
        if (edge) {
          space = (atStart ? /^\s*/ : /\s*$/).exec(edge.data)[0];
          edge.data = atStart ? edge.data.slice(space.length) : edge.data.slice(0, edge.data.length - space.length);
        }
      }
      if (atStart) { node.before(out, space); } else { node.after(space, out); }
      if (startsIn || atEnd) { range.setStartBefore(first); }
      if (endsIn || atStart) { range.setEndAfter(last); }
      changed = true;
    });
    if (changed) {
      var nothing = holdsNothing(range);
      if (nothing) { range.collapse(true); }
      sel.removeAllRanges();
      sel.addRange(range);
      if (nothing && !typed) { return "cancel"; }
    }
    return changed;
  }

  var docBase = "";

  // GitHub-style alerts (> [!NOTE] ...). Vditor has no native support, so we
  // decorate the editable DOM while keeping the marker text in place. The span
  // is display-only: Vditor can still round-trip the original Markdown marker.
  var ALERT_TYPES = {
    NOTE: { className: "note", label: "Note" },
    TIP: { className: "tip", label: "Tip" },
    IMPORTANT: { className: "important", label: "Important" },
    WARNING: { className: "warning", label: "Warning" },
    CAUTION: { className: "caution", label: "Caution" }
  };
  var ALERT_RE = /^(\s*)\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](\s*)/i;
  var ALERT_MARKER_LINE_RE = /^\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$/i;
  var editingAlert = null;

  function removeAlertClasses(bq) {
    bq.className = bq.className.replace(/\bouro-alert(-\w+)?\b/g, "").replace(/\s+/g, " ").trim();
    bq.removeAttribute("data-ouro-alert-label");
  }

  function existingAlertMarker(bq) {
    var marker = bq.querySelector(".ouro-alert-marker");
    if (!marker) { return null; }
    var m = (marker.textContent || "").match(ALERT_RE);
    return m ? { type: m[2].toUpperCase(), marker: marker } : null;
  }

  function wrapAlertMarkerText(textNode, match) {
    var value = textNode.nodeValue || "";
    var matched = match[0] || "";
    var leading = match[1] || "";
    var type = match[2].toUpperCase();
    var trailing = match[3] || "";
    var markerText = matched.slice(leading.length, matched.length - trailing.length);
    var parent = textNode.parentNode;
    if (!parent) { return null; }

    var frag = document.createDocumentFragment();
    if (leading) { frag.appendChild(document.createTextNode(leading)); }
    var marker = document.createElement("span");
    marker.className = "ouro-alert-marker";
    marker.setAttribute("data-ouro-alert-type", type);
    marker.setAttribute("spellcheck", "false");
    marker.textContent = markerText;
    frag.appendChild(marker);
    if (trailing) { frag.appendChild(document.createTextNode(trailing)); }
    var suffix = value.slice(matched.length);
    if (suffix) { frag.appendChild(document.createTextNode(suffix)); }
    parent.replaceChild(frag, textNode);
    return marker;
  }

  function currentMarkdown() {
    try { return vditor ? vditor.getValue() : state.value; } catch (e) { return state.value; }
  }

  function alertEntriesFromMarkdown(markdown) {
    var lines = (markdown || "").replace(/\r\n?/g, "\n").split("\n");
    var entries = [];
    var inFence = null;
    function fence(line) {
      var m = line.match(/^ {0,3}(`{3,}|~{3,})/);
      return m ? { ch: m[1].charAt(0), len: m[1].length } : null;
    }
    function closesFence(line, f) {
      if (!f) { return false; }
      var m = line.match(/^ {0,3}(`{3,}|~{3,})/);
      return !!(m && m[1].charAt(0) === f.ch && m[1].length >= f.len);
    }
    var listStack = [];
    function leadingSpaces(line) {
      var m = line.match(/^ */);
      return m ? m[0].length : 0;
    }
    function listMarker(line) {
      var m = line.match(/^( {0,3})(?:[-+*]|\d{1,9}[.)])([ \t]+)/);
      return m ? { contentIndent: m[0].length } : null;
    }
    function updateListContext(line) {
      if (!line.trim()) { return; }
      var indent = leadingSpaces(line);
      while (listStack.length && indent < listStack[listStack.length - 1].contentIndent) {
        listStack.pop();
      }
      var marker = listMarker(line);
      if (marker) {
        while (listStack.length && marker.contentIndent <= listStack[listStack.length - 1].contentIndent) {
          listStack.pop();
        }
        listStack.push(marker);
      }
    }
    function insideList(line) {
      if (!listStack.length) { return false; }
      return leadingSpaces(line) >= listStack[listStack.length - 1].contentIndent;
    }
    // CommonMark allows 0-3 leading spaces before a top-level blockquote.
    // Quote lines indented into an active list item are list content instead,
    // and must not shift pairing against top-level rendered blockquotes.
    function isTopLevelQuote(line) {
      return /^ {0,3}>/.test(line) && !insideList(line);
    }
    function quoteContent(line) {
      return line.replace(/^ {0,3}> ?/, "");
    }
    function markerEntry(content) {
      var m = (content || "").match(ALERT_MARKER_LINE_RE);
      return m ? { type: m[1].toUpperCase() } : null;
    }
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      updateListContext(line);
      if (inFence) {
        if (closesFence(line, inFence)) { inFence = null; }
        continue;
      }
      var f = fence(line);
      if (f) {
        inFence = f;
        continue;
      }
      if (!isTopLevelQuote(line)) { continue; }
      var firstContent = "";
      var foundFirst = false;
      while (i < lines.length) {
        line = lines[i];
        if (isTopLevelQuote(line)) {
          var content = quoteContent(line);
          if (!foundFirst && content.trim()) {
            firstContent = content;
            foundFirst = true;
          }
          i++;
          continue;
        }
        if (!line.trim()) { break; }
        i++;
      }
      entries.push(markerEntry(firstContent));
    }
    return entries;
  }

  function topLevelBlockquotes() {
    var root = document.querySelector(".vditor-reset");
    var bqs = document.querySelectorAll(".vditor-reset blockquote");
    var out = [];
    for (var i = 0; i < bqs.length; i++) {
      var bq = bqs[i];
      var parent = bq.parentElement;
      var nested = false;
      while (parent && parent !== root) {
        if (parent.matches && parent.matches("blockquote, li, td, th")) {
          nested = true;
          break;
        }
        parent = parent.parentElement;
      }
      if (!nested) { out.push(bq); }
    }
    return out;
  }

  function findAlertMarkerText(node) {
    for (var child = node.firstChild; child; child = child.nextSibling) {
      if (child.nodeType === 3) {
        var m = (child.nodeValue || "").match(ALERT_RE);
        if (m) { return { type: m[2].toUpperCase(), marker: wrapAlertMarkerText(child, m) }; }
        continue;
      }
      if (child.nodeType !== 1) { continue; }
      if (child.matches && child.matches(".ouro-alert-marker")) { continue; }
      if (child.matches && child.matches("code, pre, blockquote")) { continue; }
      var found = findAlertMarkerText(child);
      if (found) { return found; }
    }
    return null;
  }

  function styleAlerts() {
    var all = document.querySelectorAll(".vditor-reset blockquote");
    for (var i = 0; i < all.length; i++) { removeAlertClasses(all[i]); }
    var entries = alertEntriesFromMarkdown(currentMarkdown());
    var bqs = topLevelBlockquotes();
    for (var j = 0; j < bqs.length; j++) {
      var entry = entries[j];
      if (!entry || !ALERT_TYPES[entry.type]) { continue; }
      var bq = bqs[j];
      var alert = existingAlertMarker(bq) || findAlertMarkerText(bq);
      if (!alert || alert.type !== entry.type) { continue; }
      var meta = ALERT_TYPES[entry.type];
      bq.classList.add("ouro-alert");
      bq.classList.add("ouro-alert-" + meta.className);
      bq.setAttribute("data-ouro-alert-label", meta.label);
    }
  }

  function updateAlertEditing() {
    if (editingAlert && !editingAlert.isConnected) { editingAlert = null; }
    var sel = window.getSelection();
    var node = sel && sel.anchorNode;
    var el = node && (node.nodeType === 1 ? node : node.parentElement);
    var next = el && el.closest ? el.closest(".vditor-reset blockquote.ouro-alert") : null;
    if (editingAlert && editingAlert !== next) { editingAlert.classList.remove("ouro-callout-editing"); }
    if (next) { next.classList.add("ouro-callout-editing"); }
    editingAlert = next;
  }

  function postRender() {
    if (writingToolsActive) { return; }
    rewriteRelativeImages();
    renderHTMLLineBreaks();
    styleAlerts();
    updateAlertEditing();
    annotateTableCellSizing();
    annotateNoOrphanGlue();
    annotateScrollableTables();
    resetTableScrollIfNeeded();
    resetNewTableScroll(document);
    changeMarks.update();
  }

  // Mark the break as already rendered so Vditor neither re-renders nor serializes it.
  function renderHTMLLineBreaks() {
    var nodes = document.querySelectorAll('.vditor-ir [data-type="html-inline"]');
    for (var i = 0; i < nodes.length; i++) {
      var marker = nodes[i].querySelector(".vditor-ir__marker");
      var preview = nodes[i].querySelector("br.ouro-html-break");
      var isBreak = marker && /^<br(?:\s|\/?>)/i.test(marker.textContent || "");
      if (isBreak && !preview) {
        preview = document.createElement("br");
        preview.className = "vditor-ir__preview ouro-html-break";
        preview.setAttribute("data-render", "1");
        nodes[i].appendChild(preview);
      } else if (!isBreak && preview) {
        preview.remove();
      }
    }
  }

  // Tables are centered and capped at the reading column in pure CSS
  // (margin:auto + max-width:100% in the theme), so JS only needs to flag tables
  // that overflow their own box, to paint the right-edge scroll affordance.
  function annotateScrollableTables() {
    var tables = document.querySelectorAll(".vditor-reset table");
    for (var i = 0; i < tables.length; i++) {
      var t = tables[i];
      t.classList.toggle("ouro-table-scrollable", t.scrollWidth - t.clientWidth > 2);
    }
  }

  // Per-cell sizing, mirroring MarkdownRenderer.cellSizingClass for the live
  // editor (Vditor builds the table DOM itself, so the Swift renderer's classes
  // aren't present here). Short cells get nothing and shrink, so a narrow table
  // stays thin and flush-left. Two kinds of cell keep a readable floor instead
  // of collapsing when a wide table is compressed: a code-only cell sizes to the
  // code's natural width, and a cell with substantial text keeps a minimum width.
  function annotateTableCellSizing() {
    var cells = document.querySelectorAll(".vditor-reset th,.vditor-reset td");
    for (var i = 0; i < cells.length; i++) {
      var cell = cells[i];
      cell.classList.remove("ouro-code-only-cell");
      cell.classList.remove("ouro-long-cell");
      var codes = cell.querySelectorAll("code");
      // A cell that is exactly one inline-code span (ignoring Vditor's backtick
      // markers) sizes to the code's natural width. querySelectorAll + the
      // backtick strip make this robust to Vditor's IR marker spans, which a
      // firstElementChild === <code> check would miss.
      if (codes.length === 1 &&
          (cell.textContent || "").replace(/`/g, "").trim() === (codes[0].textContent || "").trim()) {
        cell.classList.add("ouro-code-only-cell");
        continue;
      }
      // Substantial text, or any inline code (code can't wrap, so a squeezed
      // column would clip it into a ribbon), keeps a readable minimum width.
      if ((cell.textContent || "").trim().length >= 24 || codes.length > 0) {
        cell.classList.add("ouro-long-cell");
      }
    }
  }

  // Keep a line wrap from orphaning a leading list-style enumerator from its
  // word ("3.⏎Instructions") or a bracket from the inline code/link it hugs
  // ("(code⏎)"). We surround the run with a white-space:nowrap span. This is a
  // render-only decoration: it provably does not change getValue (the Markdown
  // round-trips byte-identically — see --wrapgluetest), and Vditor regenerates
  // the DOM on every render, so these spans are transient and re-applied.
  var ENUM_RE = /^(\s*)((?:\d{1,3}|[a-zA-Z]|[ivxlcdm]{1,6}|[IVXLCDM]{1,6})[.)])(\s+)(\S+)/;

  function annotateNoOrphanGlue() {
    var blocks = document.querySelectorAll(
      "#editor p,#editor li,#editor td,#editor th,#editor h1,#editor h2,#editor h3,#editor h4,#editor h5,#editor h6");
    for (var i = 0; i < blocks.length; i++) { glueLeadingEnumerator(blocks[i]); }
    var atoms = document.querySelectorAll('#editor span[data-type="code"],#editor span[data-type="a"]');
    for (var j = 0; j < atoms.length; j++) { glueBracketedAtom(atoms[j]); }
  }

  function glueLeadingEnumerator(block) {
    var walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT, {
      acceptNode: function (n) {
        if (!n.nodeValue || !n.nodeValue.trim()) { return NodeFilter.FILTER_REJECT; }
        if (n.parentNode && n.parentNode.closest(".vditor-ir__marker,.ouro-nowrap")) {
          return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    var node = walker.nextNode();
    if (!node) { return; }
    var m = ENUM_RE.exec(node.nodeValue);
    if (!m) { return; }
    var end = m[1].length + m[2].length + m[3].length + m[4].length;
    if (end > node.nodeValue.length) { return; }
    wrapRange(node, m[1].length, node, end);
  }

  function glueBracketedAtom(atom) {
    if (atom.parentNode && atom.parentNode.closest(".ouro-nowrap")) { return; }
    var prev = atom.previousSibling, next = atom.nextSibling;
    if (!prev || prev.nodeType !== 3 || !next || next.nodeType !== 3) { return; }
    var open = /([(\[{])(\s?)$/.exec(prev.nodeValue);
    var close = /^(\s?)([)\]}])/.exec(next.nodeValue);
    if (!open || !close) { return; }
    wrapRange(prev, prev.nodeValue.length - open[0].length, next, close[0].length);
  }

  var glueWaits = false;
  function wrapRange(startNode, startOff, endNode, endOff) {
    try {
      var r = document.createRange();
      r.setStart(startNode, startOff);
      r.setEnd(endNode, endOff);
      // Moving the text the cursor is in would put the next words you type in front of the run, so it waits until the cursor leaves.
      var typing = window.getSelection();
      if ([[typing.anchorNode, typing.anchorOffset], [typing.focusNode, typing.focusOffset]].some(function (end) {
        return end[0] && r.comparePoint(end[0], end[1]) === 0;
      })) { glueWaits = true; return; }
      var span = document.createElement("span");
      span.className = "ouro-nowrap";
      r.surroundContents(span);
    } catch (e) { /* leave the run as-is if the range can't be surrounded */ }
  }

  // A line end in Source mode is a <br> with a hidden newline, which Vditor reads. Deleting or typing over the very start of a line,
  // WebKit takes the hidden one before it too, and the line would join the one above. A line end that was deleted has no <br>.
  function keepLineEnds(e) {
    if (state.mode !== "sv" || !/^(delete|insertText$)/.test(e.inputType)) { return; }
    document.querySelectorAll(".vditor-sv [data-type='newline'] > br:only-child").forEach(function (line) {
      line.parentElement.outerHTML = SOURCE_NEWLINE;
    });
  }

  // Another window or app would get the words as rich text, and reading that back as Markdown changes them.
  function dragFromSource(e) {
    var words = window.getSelection().toString() && window.getSelection().getRangeAt(0);
    if (state.mode === "sv" && words && e.dataTransfer && vditor.vditor.sv.element.contains(words.commonAncestorContainer)) {
      e.dataTransfer.clearData();
      e.dataTransfer.setData("text/plain", words.toString());
    }
  }

  // Text from another window or app is pasted where it was dropped. Vditor would paste it over the selection, and WebKit's own drop
  // can't be undone. Source mode's plain text needs no reading, so dropInSource takes it.
  function pasteDrop(e, dt) {
    var side = editingSurface(), html = dt.getData("text/html"), text = dt.getData("text/plain"), source = state.mode === "sv";
    var spot = document.caretRangeFromPoint(e.clientX, e.clientY), under = document.elementFromPoint(e.clientX, e.clientY);
    // A block's drawing isn't in the file, so words dropped into it would be lost. Leave them where they came from.
    if ([under, spot && spot.startContainer.parentElement].some(function (place) { return place && place.closest(".vditor-ir__preview"); })) {
      e.preventDefault();
      e.stopImmediatePropagation();
      return;
    }
    if (!state.editable || dt.getData("application/editor") || !(html || (text && !source)) || !spot || !side.contains(spot.startContainer)) { return; }
    e.preventDefault();
    e.stopImmediatePropagation();
    var at = source && sourceOffset(spot.startContainer, spot.startOffset), carried = new DataTransfer();
    if (html) { carried.setData("text/html", html); }
    carried.setData("text/plain", text);
    side.focus({ preventScroll: true });
    if (source) {
      recordSourceEdits();
      putSourceCursor(side, at);
    } else { window.getSelection().collapse(spot.startContainer, spot.startOffset); }
    var near = window.getSelection().focusNode;
    (near.nodeType === 1 ? near : near.parentElement).dispatchEvent(new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: carried }));
  }

  // Words dragged within Source mode's text, or plain text dragged into it. WebKit would drop them as rich text, which splits the line's block and loses a line end.
  function dropInSource(e, dt) {
    // Only the page a drag began in can read this, so the words are the ones selected here.
    var own = !!dt.getData("application/editor");
    var side = vditor.vditor.sv.element, sel = window.getSelection();
    if (state.mode !== "sv" || !state.editable || (own ? !sel.rangeCount : dt.getData("text/html") || !dt.getData("text/plain"))) { return; }
    var words = own ? sel.getRangeAt(0) : null, spot = document.caretRangeFromPoint(e.clientX, e.clientY);
    if (!spot || !side.contains(spot.startContainer) || (own && !side.contains(words.commonAncestorContainer))) { return; }
    e.preventDefault();
    e.stopImmediatePropagation();
    var was = side.textContent, all = was, text = own ? words.toString() : dt.getData("text/plain").replace(/\r\n?/g, "\n");
    var at = sourceOffset(spot.startContainer, spot.startOffset), from = own ? sourceOffset(words.startContainer, words.startOffset) : at;
    var to = own ? from + text.length : at;
    // Option copies. The event's altKey is the last key press the page saw, which may be long over; this is the drag as it is now.
    var copies = !own || dt.effectAllowed === "copy";
    if (!text || (!copies && at >= from && at <= to)) { return; }
    // Whole words bring the space they need, as they do in any Mac app.
    var whole = /^\S(?:.*\S)?$/.test(text) && (!own || (!(WORD_END.test(was.slice(0, from)) && WORD_START.test(text)) &&
      !(WORD_END.test(text) && WORD_START.test(was.slice(to)))));
    if (!copies) {
      var before = all.slice(0, from), after = all.slice(to), later = at >= to;
      if (later) { at -= to; }
      // A word takes the space beside it along, except one that belongs to a marker such as "- ".
      if (whole && /(^|\s)$/.test(before) && /^ \S/.test(after)) {
        after = after.slice(1);
        if (later) { at = Math.max(0, at - 1); }
      } else if (whole && /[^\s>*+\-#.)] $/.test(before) && /^([.,;:!?)\n]|$)/.test(after)) {
        before = before.slice(0, -1);
        if (!later) { at = Math.min(at, before.length); }
      }
      if (later) { at += before.length; }
      all = before + after;
    }
    var left = all.slice(0, at), right = all.slice(at);
    if (whole && /[\p{L}\p{N}.,;:!?)]$/u.test(left) && /^[\p{L}\p{N}(]/u.test(text) && !UNSPACED.test(left.slice(-1) + text.charAt(0))) { left += " "; }
    var end = left.length + text.length;
    if (whole && /[\p{L}\p{N}.,;:!?)]$/u.test(text) && /^[\p{L}\p{N}(]/u.test(right) && !UNSPACED.test(text.slice(-1) + right.charAt(0))) { right = " " + right; }
    if (left + text + right !== was) {
      recordSourceEdits();
      setSourceText(left + text + right, end);
    }
    side.focus({ preventScroll: true });
  }

  var WORD_START = /^[\p{L}\p{N}]/u, WORD_END = /[\p{L}\p{N}]$/u;
  // Scripts written without spaces between words.
  var UNSPACED = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}\p{Script=Lao}\p{Script=Khmer}\p{Script=Myanmar}]/u;

  // Vditor adds an edit to undo 0.8 seconds after it. Add one still waiting now, so it's a step of its own and undoing at once finds it.
  function recordSourceEdits() {
    var inner = vditor.vditor, side = inner.sv.element, undo = inner.undo;
    if (inner.currentMode !== "sv" || inner.sv.composingLock) { return; }
    var known = new DOMParser().parseFromString(undo.sv.lastText, "text/html").body.textContent;
    if (known === side.textContent) { return; }
    clearTimeout(inner.sv.processTimeoutId);
    undo.addToUndoStack(inner);
  }

  // Vditor draws the new text and adds it to undo.
  function setSourceText(text, cursor) {
    var side = vditor.vditor.sv.element, top = side.scrollTop;
    side.textContent = text;
    window.getSelection().collapse(side.firstChild, cursor);
    drawWithoutCursor = true;
    try {
      side.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText" }));
    } finally { drawWithoutCursor = false; }
    side.scrollTop = top;
    putSourceCursor(side, sameSpot(text.slice(0, cursor), side.textContent));
  }

  // Where the text that was in front of the cursor ends once Vditor has drawn it, which may add spaces to a blank line.
  function sameSpot(before, now) {
    var letters = before.replace(/\s/g, "").length, gap = /\s*$/.exec(before)[0].split("\n"), at = 0;
    for (; letters && at < now.length; at++) { if (/\S/.test(now.charAt(at))) { letters--; } }
    for (var breaks = gap.length - 1; breaks && at < now.length; at++) { if (now.charAt(at) === "\n") { breaks--; } }
    return Math.min(now.length, at + gap[gap.length - 1].length);
  }

  function putSourceCursor(side, at) {
    var walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT), range = document.createRange(), shown = null;
    range.selectNodeContents(side.lastElementChild || side);
    range.collapse(false);
    while (walk.nextNode()) {
      var node = walk.currentNode, line = node.parentElement.closest("[data-type='newline']");
      if (at < node.length || (at === node.length && !line)) {
        shown = line || node.parentElement;
        // A line end's own newline is hidden, so the cursor goes in front of it.
        if (line) { range.setStartBefore(line); } else { range.setStart(node, at); }
        range.collapse(true);
        break;
      }
      at -= node.length;
    }
    var sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
    var box = range.getClientRects()[0] || (shown || side.lastElementChild || side).getBoundingClientRect(), view = side.getBoundingClientRect();
    var header = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--ouro-header-inset")) || 0;
    if (box.top < view.top + header || box.bottom > view.bottom) { side.scrollTop += box.top - view.top - view.height / 3; }
  }

  function sourceOffset(node, at) {
    var before = document.createRange();
    before.selectNodeContents(vditor.vditor.sv.element);
    before.setEnd(node, at);
    return before.toString().length;
  }

  // Capture-phase guard on the editor root: while Writing Tools is editing,
  // keep its input events from reaching Vditor, whose handler would re-render
  // the block under WebKit's tracked ranges.
  function installWritingToolsGuard() {
    var el = document.getElementById("editor");
    if (!el || el.__ouroWritingToolsGuard) { return; }
    el.__ouroWritingToolsGuard = true;
    var guard = function (e) { if (writingToolsActive) { e.stopImmediatePropagation(); } };
    el.addEventListener("beforeinput", guard, true);
    el.addEventListener("input", guard, true);
    // After the guard, which stops the events it holds back from reaching these.
    el.addEventListener("input", keepLineEnds, true);
    el.addEventListener("input", function (e) {
      if (!e.isComposing && e.data && /^insert/.test(e.inputType)) { indentListCode(e.data); }
    }, true);
    el.addEventListener("compositionend", function (e) { if (e.data && !writingToolsActive) { indentListCode(e.data); } }, true);
    el.addEventListener("paste", function (e) {
      // Vditor leaves out a paste with no words in it.
      var data = e.clipboardData;
      if (data && !data.files.length && data.getData("text/plain").trim() && !writingToolsActive) { indentListCode(""); }
    }, true);
    el.addEventListener("input", noteTyping, true);
    el.addEventListener("input", joinFormattingAtCaret, true);
  }

  // --- Change highlight -------------------------------------------------
  // Pasted text, and text an assistant or agent changed, glows briefly so the
  // reader can see what changed. The changed span comes from diffing the
  // editor's visible text before and after, so it works however Vditor
  // inserted the text, and it is painted with the CSS Custom Highlight API,
  // which never touches the DOM Vditor re-renders. Rendered previews (math,
  // diagrams) are left out: they redraw asynchronously and would read as edits.
  var CHANGE_HIGHLIGHT = "ouro-change";
  var changeFlashToken = 0;

  function changeRoot() {
    return document.querySelector("#editor .vditor-ir .vditor-reset")
      || document.querySelector("#editor .vditor-reset");
  }

  var CHANGE_SKIP = ".vditor-ir__preview, .vditor-wysiwyg__preview, style, script";

  // Visits text nodes in order, skipping preview subtrees whole (rejecting an
  // element skips its descendants), so large KaTeX or diagram previews cost
  // one check each.
  function changeTextWalker(root) {
    return document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
      acceptNode: function (node) {
        if (node.nodeType === 1) { return node.matches(CHANGE_SKIP) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP; }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
  }

  function changeText(root) {
    if (!root) { return ""; }
    var walker = changeTextWalker(root), out = [];
    while (walker.nextNode()) { out.push(walker.currentNode.data); }
    return out.join("");
  }

  // The changeText offset of a DOM position, without cloning anything.
  function changeOffset(root, container, offset) {
    var point = document.createRange();
    point.setStart(container, offset);
    var walker = changeTextWalker(root), total = 0;
    while (walker.nextNode()) {
      var node = walker.currentNode;
      if (node === container) { return total + offset; }
      if (point.comparePoint(node, 0) >= 0) { return total; }
      total += node.data.length;
    }
    return total;
  }

  // The changed span of `after`; null when the change only removed text. A
  // paste passes where the caret was (`hint.caret`, and `hint.removed`, the
  // length of the selection it replaced), which pins the inserted text down
  // exactly. Otherwise it is found by common prefix and suffix, and an
  // insertion that could sit at several places (pasting "Pa" before "Paris")
  // takes the placement that starts a word, else the latest.
  function changedSpan(before, after, hint) {
    var visible = function (span) { return span && span.end > span.start && /\S/.test(after.slice(span.start, span.end)) ? span : null; };
    if (hint && hint.caret >= 0) {
      var inserted = after.length - before.length + (hint.removed || 0), c = hint.caret;
      if (inserted > 0 && c + inserted <= after.length
          && before.slice(0, c) === after.slice(0, c)
          && before.slice(c + (hint.removed || 0)) === after.slice(c + inserted)) {
        return visible({ start: c, end: c + inserted });
      }
    }
    var max = Math.min(before.length, after.length), p = 0, s = 0;
    while (p < max && before.charCodeAt(p) === after.charCodeAt(p)) { p++; }
    while (s < max - p && before.charCodeAt(before.length - 1 - s) === after.charCodeAt(after.length - 1 - s)) { s++; }
    var end = after.length - s;
    if (p + s === before.length && end > p) {
      // A pure insertion can often slide (pasting "Pa" before "Paris"). Of the
      // places it could sit, prefer one that starts a word, then the latest.
      var isWord = function (i) { return i >= 0 && i < after.length && /[\w\u00C0-\uFFFF]/.test(after.charAt(i)); };
      var startsWord = function (i) { return isWord(i) && !isWord(i - 1); };
      var best = p, shift = p, shiftEnd = end;
      while (shift > 0 && after.charCodeAt(shift - 1) === after.charCodeAt(shiftEnd - 1)) {
        shift--; shiftEnd--;
        if (startsWord(shift) && !startsWord(best)) { best = shift; }
      }
      end += best - p;
      p = best;
    }
    return visible({ start: p, end: end });
  }

  // Where the selection starts, and how much it covers, in changeText terms.
  function caretHint(root) {
    var sel = window.getSelection();
    if (!root || !sel || !sel.rangeCount) { return null; }
    var range = sel.getRangeAt(0);
    if (!root.contains(range.startContainer)) { return null; }
    var caret = changeOffset(root, range.startContainer, range.startOffset);
    var removed = range.collapsed ? 0 : changeOffset(root, range.endContainer, range.endOffset) - caret;
    return { caret: caret, removed: Math.max(0, removed) };
  }

  function rangeForSpan(root, span) {
    var walker = changeTextWalker(root), offset = 0, range = document.createRange(), started = false;
    while (walker.nextNode()) {
      var node = walker.currentNode, len = node.data.length;
      if (!started && span.start < offset + len) {
        range.setStart(node, span.start - offset);
        started = true;
      }
      if (started && span.end <= offset + len) {
        range.setEnd(node, span.end - offset);
        return range;
      }
      offset += len;
    }
    return null;
  }

  function prefersReducedMotion() {
    return !!(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);
  }

  // Scrolls just enough to show the change, clear of the floating status pill.
  // If either end is on screen it leaves
  // the view alone (a long paste keeps the caret where WebKit put it); a change
  // taller than the screen shows its end, where the caret is.
  function revealRange(range, instant) {
    var rects = range.getClientRects();
    if (!rects.length) { return false; }
    var first = rects[0], last = rects[rects.length - 1];
    var top = first.top, bottom = last.bottom, viewport = window.innerHeight;
    if (!(bottom - top > 0)) { return false; }
    var topMargin = editorViewportTop(), bottomMargin = 72, delta = 0;
    var onScreen = function (y) { return y >= topMargin && y <= viewport - bottomMargin; };
    if (onScreen(top) || onScreen(bottom) || (top < topMargin && bottom > viewport - bottomMargin)) { return false; }
    if (bottom - top > viewport - topMargin - bottomMargin) { delta = bottom - (viewport - bottomMargin); }
    else if (top < topMargin) { delta = top - topMargin; }
    else { delta = bottom - (viewport - bottomMargin); }
    if (delta) { pageScroller().scrollBy({ top: delta, behavior: instant || prefersReducedMotion() ? "auto" : "smooth" }); }
    return delta !== 0;
  }

  // Calls back once a scroll has come to rest (or after a short cap).
  function afterScrollSettles(callback) {
    var scroller = pageScroller();
    var last = scroller.scrollTop, still = 0, waited = 0;
    var tick = function () {
      waited += 40;
      if (scroller.scrollTop === last) { still++; } else { still = 0; last = scroller.scrollTop; }
      if (still >= 2 || waited >= 900) { callback(); return; }
      setTimeout(tick, 40);
    };
    setTimeout(tick, 40);
  }

  // A change inside a code or math block's source, which is hidden until the
  // block is edited, has no layout; highlight the block's rendered preview.
  function visibleChangeRange(range) {
    if (!range || range.getClientRects().length) { return range; }
    var el = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
    var node = el && el.closest(".vditor-ir__node, [data-block]");
    var preview = node && node.querySelector(".vditor-ir__preview");
    if (!preview) { return range; }
    var shown = document.createRange();
    shown.selectNodeContents(preview);
    return shown;
  }

  var lastFlashBlock = null;

  function flashRange(range, reveal) {
    range = visibleChangeRange(range);
    if (!range || range.collapsed) { return false; }
    var scrolled = reveal ? revealRange(range) : false;
    var token = ++changeFlashToken, rootStyle = document.documentElement.style, block = null;
    if (window.CSS && CSS.highlights && window.Highlight) {
      CSS.highlights.set(CHANGE_HIGHLIGHT, new Highlight(range));
    } else {
      if (lastFlashBlock) { lastFlashBlock.classList.remove("ouro-change-flash"); }
      var node = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
      block = node && node.closest("#editor .vditor-reset > *");
      if (block) { block.classList.add("ouro-change-flash"); lastFlashBlock = block; }
    }
    // One continuous fade from full strength, easing in and out so it reads
    // as a single glow; when the page scrolled to show the change, it starts
    // once the scroll has settled, so the reader sees it whole. Reduce Motion
    // shows the glow steadily, then crossfades it out over Ouro HX's
    // reduced-motion crossfade (window.__ouroMotion, set by the app).
    var motion = window.__ouroMotion || {}, crossfade = motion.reducedMotionCrossfadeMs || 0;
    var reduce = prefersReducedMotion(), hold = reduce ? 900 : 0, fade = reduce ? crossfade : 1100, start = 0;
    if (window.__ouroLastChangeFlash) { window.__ouroLastChangeFlash.timing = { hold: hold, fade: fade }; }
    var finish = function () {
      if (block) { block.classList.remove("ouro-change-flash"); }
      if (token !== changeFlashToken) { return; }
      rootStyle.setProperty("--ouro-flash", "0");
      if (window.CSS && CSS.highlights) { CSS.highlights.delete(CHANGE_HIGHLIGHT); }
      if (block) { block.classList.remove("ouro-change-flash"); }
    };
    var step = function () {
      if (token !== changeFlashToken) { return; }
      var t = Date.now() - start, level = 1;
      if (t >= hold + fade) { finish(); return; }
      if (t > hold) { level = (1 + Math.cos(Math.PI * (t - hold) / fade)) / 2; }
      rootStyle.setProperty("--ouro-flash", level.toFixed(3));
      setTimeout(step, 16);
    };
    var begin = function () {
      if (token !== changeFlashToken) { return; }
      // A smooth scroll can stall when the page isn't drawing frames; make
      // sure the change really is on screen before the glow starts.
      if (scrolled) { revealRange(range, true); }
      if (window.__ouroLastChangeFlash) { window.__ouroLastChangeFlash.begun = true; }
      start = Date.now();
      setTimeout(step, 16);
      setTimeout(finish, hold + fade + 250);
    };
    rootStyle.setProperty("--ouro-flash", "1");
    if (scrolled) { afterScrollSettles(begin); } else { begin(); }
    return true;
  }

  function flashChange(before, reveal, hint) {
    var root = changeRoot();
    if (!root) { window.__ouroLastChangeFlash = { reason: "no root" }; return false; }
    var after = changeText(root);
    var span = changedSpan(before, after, hint);
    var range = span ? rangeForSpan(root, span) : null;
    window.__ouroLastChangeFlash = { before: before.length, after: after.length, span: span, range: !!range };
    return range ? flashRange(range, reveal) : false;
  }

  // Calls back once the editor's DOM has been quiet briefly, so Vditor has
  // finished inserting and re-rendering.
  function afterEditorSettles(callback, root) {
    root = root || changeRoot();
    var done = false, quiet = null, cap = null, observer = null;
    var finish = function () {
      if (done) { return; }
      done = true;
      if (observer) { observer.disconnect(); }
      clearTimeout(quiet); clearTimeout(cap);
      callback();
    };
    var kick = function () { clearTimeout(quiet); quiet = setTimeout(finish, 90); };
    if (root && window.MutationObserver) {
      observer = new MutationObserver(kick);
      observer.observe(root, { subtree: true, childList: true, characterData: true });
    }
    cap = setTimeout(finish, 1500);
    kick();
  }

  function editingSurface() {
    var inner = vditor && vditor.vditor;
    return inner && inner[inner.currentMode] && inner[inner.currentMode].element;
  }

  // WebKit gives a caret beside an element, or in an empty one, no size. It's drawn where that element begins or the one before it ends.
  function caretRect(selection) {
    var rect = selection.getRangeAt(0).getBoundingClientRect(), node = selection.focusNode, at = selection.focusOffset;
    if (rect.height) { return rect; }
    var next = node.nodeType === 1 && node.childNodes[at], back = !next;
    var beside = next || (node.nodeType === 1 && node.childNodes[at - 1]) || node;
    while (beside && beside !== editingSurface()) {
      var range = document.createRange();
      range.selectNode(beside);
      var rects = Array.from(range.getClientRects()).filter(function (one) { return one.height; });
      if (rects.length) {
        var edge = rects[back ? rects.length - 1 : 0], height = Math.min(edge.height, 24);
        return back ? new DOMRect(edge.left, edge.bottom - height, 0, height) : new DOMRect(edge.left, edge.top, 0, height);
      }
      if (beside.previousSibling) { beside = beside.previousSibling; back = true; } else { beside = beside.parentNode; }
    }
    return null;
  }

  // Vditor inserts and restores text itself, so WebKit does not scroll to the resulting caret as it does for typing.
  function revealCaret(root) {
    var selection = window.getSelection();
    if (!root || root !== editingSurface() || !root.contains(document.activeElement) ||
        !selection || !selection.isCollapsed || !selection.rangeCount || !root.contains(selection.focusNode)) { return; }
    var caret = caretRect(selection);
    if (!caret) { return; }
    var scroller = pageScroller(), bounds = state.mode === "sv" ? scroller.getBoundingClientRect() : null;
    var top = Math.max(editorViewportTop(), bounds ? bounds.top : 0);
    var bottom = Math.min(window.innerHeight, bounds ? bounds.bottom : window.innerHeight);
    var delta = caret.top < top ? caret.top - top - 8 : caret.bottom > bottom - 24 ? caret.bottom - bottom + 24 : 0;
    if (delta) { scroller.scrollBy({ top: delta, behavior: "auto" }); }
  }

  // Vditor marks the caret's place inside the last thing pasted, and a table or a rule can't hold the mark. The caret
  // ends up in front of a table, or stays in the words above a rule.
  function caretAfterPastedBlock(root, before) {
    var selection = window.getSelection(), at = selection.focusNode;
    var block = at === root ? root.childNodes[selection.focusOffset] : at;
    if (!block || block.nodeName !== "TABLE") {
      var rules = Array.from(root.querySelectorAll("hr"));
      if (!at || rules.length <= before.rules) { return; }
      block = rules.filter(function (rule) { return before.blocks.indexOf(rule) < 0; }).pop();
      if (!block || !(at.compareDocumentPosition(block) & Node.DOCUMENT_POSITION_FOLLOWING)) { return; }
    }
    if (block && root.contains(block) && before.blocks.indexOf(block) < 0) { caretOnLineAfter(block); }
  }

  function caretOnLineAfter(block) {
    var line = document.createElement("p");
    line.setAttribute("data-block", "0");
    line.textContent = "\u200b";
    block.after(line);
    window.getSelection().collapse(line.firstChild, 1);
  }

  // Vditor puts the caret where it was after the edit before, or as the document opened. Put it where the text changed.
  function caretAtChange(root, changed) {
    var text = root.textContent, at = 0, same = 0, sel = window.getSelection(), front = document.createRange();
    if (text === changed) { return; }
    while (at < text.length && text[at] === changed[at]) { at += 1; }
    while (same < text.length && text[text.length - 1 - same] === changed[changed.length - 1 - same]) { same += 1; }
    // The caret goes behind words that came back. Text that repeats what's beside it, such as a doubled letter, could
    // have changed at any place from first to last. A line end most likely belongs to what was pasted after it.
    var first = text.length - same, last = Math.max(first, at + Math.max(0, text.length - changed.length));
    front.selectNodeContents(root);
    if (sel.focusNode && root.contains(sel.focusNode)) {
      front.setEnd(sel.focusNode, sel.focusOffset);
      var caret = front.toString().length;
      if (caret >= first && caret <= last) { return; }
    }
    at = last;
    while (at > first && text[at - 1] === "\n") { at -= 1; }
    var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), node = null, next;
    while ((next = walker.nextNode())) {
      node = next;
      if (at <= node.length) { break; }
      at -= node.length;
    }
    if (node) { sel.collapse(node, Math.min(at, node.length)); }
  }

  function installPasteCaretReveal() {
    if (document.__ouroPasteCaretReveal) { return; }
    document.__ouroPasteCaretReveal = true;
    document.addEventListener("paste", function (event) {
      var root = editingSurface();
      if (!root || !root.contains(event.target)) { return; }
      var before = { blocks: Array.from(root.querySelectorAll("table,hr")), rules: root.querySelectorAll("hr").length };
      setTimeout(function () { caretAfterPastedBlock(root, before); }, 0);
      afterEditorSettles(function () { revealCaret(root); }, root);
    }, true);
  }

  function installPasteHighlight() {
    var el = document.getElementById("editor");
    if (!el || el.__ouroPasteHighlight) { return; }
    el.__ouroPasteHighlight = true;
    el.addEventListener("paste", function () {
      var root = changeRoot(), before = changeText(root), hint = caretHint(root);
      afterEditorSettles(function () { flashChange(before, true, hint); });
    }, true);
  }

  // Fold a finished Writing Tools session back into Vditor: serialize the
  // rewritten DOM to Markdown, record it as one undo step, and report the edit
  // so autosave and the word count follow.
  function endWritingToolsSession() {
    if (!vditor || !ready) { return false; }
    var before = state.value;
    var md;
    try { md = vditor.getValue(); } catch (e) { return false; }
    if (md === before) { schedulePostRender(); return false; }
    try {
      var undo = vditor.vditor && vditor.vditor.undo;
      if (undo && typeof undo.addToUndoStack === "function") { undo.addToUndoStack(vditor.vditor); }
    } catch (e) { /* undo bookkeeping must never lose the edit */ }
    state.value = md;
    invalidateReferenceLinkCache();
    edited();
    postCount(md);
    schedulePostRender();
    return true;
  }


  function schedulePostRender() {
    requestAnimationFrame(function () {
      postRender();
      requestAnimationFrame(postRender);
    });
  }

  function queueTableScrollReset() {
    resetTableScrollPending = true;
  }

  function resetTableScrollIfNeeded() {
    if (!resetTableScrollPending) { return; }
    resetTableScrollPending = false;
    resetTablesSeen = (typeof WeakSet === "function") ? new WeakSet() : null;
    resetAllTableScroll();
    requestAnimationFrame(resetAllTableScroll);
  }

  function tableWasReset(table) {
    return resetTablesSeen ? resetTablesSeen.has(table) : !!table.__ouroTableScrollReset;
  }

  function markTableReset(table) {
    if (resetTablesSeen) { resetTablesSeen.add(table); }
    table.__ouroTableScrollReset = true;
  }

  function resetAllTableScroll() {
    var tables = document.querySelectorAll(".vditor-reset table");
    for (var i = 0; i < tables.length; i++) {
      tables[i].scrollLeft = 0;
      markTableReset(tables[i]);
    }
  }

  function resetNewTableScroll(root) {
    var tables = [];
    if (root && root.matches && root.matches(".vditor-reset table")) {
      tables.push(root);
    }
    if (root && root.querySelectorAll) {
      var nested = root.querySelectorAll(".vditor-reset table");
      for (var i = 0; i < nested.length; i++) { tables.push(nested[i]); }
    }
    for (var j = 0; j < tables.length; j++) {
      if (tableWasReset(tables[j])) { continue; }
      tables[j].scrollLeft = 0;
      markTableReset(tables[j]);
    }
  }

  var relativeImageSources = new WeakMap();
  function rewriteRelativeImages() {
    if (!docBase) { return; }
    var imgs = document.querySelectorAll(".vditor-reset img");
    for (var i = 0; i < imgs.length; i++) {
      var src = imgs[i].getAttribute("src") || "";
      var previous = relativeImageSources.get(imgs[i]);
      if (previous && src === previous.resolved) { src = previous.original; }
      if (!src || /^(https?:|data:|file:|blob:)/i.test(src)) { continue; }
      var resolved = new URL(src, "file://" + docBase + "/").href;
      if (imgs[i].src !== resolved) { imgs[i].src = resolved; }
      relativeImageSources.set(imgs[i], { original: src, resolved: imgs[i].getAttribute("src") });
    }
  }

  var PASTED_BLOCKS = "address,article,aside,blockquote,dd,div,dl,dt,figcaption,figure,footer,h1,h2,h3,h4,h5,h6,header,hr,li,main,nav,ol,p,pre,section,table,tbody,td,tfoot,th,thead,tr,ul";

  // Whether an element's own style makes its words bold or italic, or undefined if it doesn't say. Some pages show
  // their bold at 500, so from there to 599 the tags decide.
  function styledAs(element, kind) {
    var value = (element.style && element.style[kind === "b" ? "fontWeight" : "fontStyle"]) || "";
    if (kind === "b" && /^docs-internal-guid/.test(element.id)) { return false; }
    if (/^(bold|bolder|[6-9]\d\d|1000|italic|oblique.*)$/.test(value)) { return true; }
    return /^(normal|lighter|[1-4]?\d?\d)$/.test(value) ? false : undefined;
  }

  // Google Docs, Safari and others put plain text in a <b>, put a <b> around whole paragraphs, and mark real bold and
  // italic by style alone. Then the nearest element that says decides how each word looks, and the marks go around those
  // words inside their own paragraph, cell or link: Markdown's can't go around more.
  function markPastedWords(body) {
    var odd = Array.from(body.querySelectorAll("b,strong,i,em")).some(function (element) {
      var kind = /^[BS]/.test(element.tagName) ? "b" : "i";
      return styledAs(element, kind) === false || element.querySelector(PASTED_BLOCKS) ||
        Array.from(element.querySelectorAll("[style]")).some(function (part) { return styledAs(part, kind) === false; });
    });
    var open = function (element) { element.replaceWith.apply(element, Array.from(element.childNodes)); };
    var anchors = body.querySelectorAll("a:not([href])");   // places to link to, which Lute makes links to nowhere
    if (!odd) { anchors.forEach(open); return anchors.length > 0; }
    var looks = function (node, kind) {
      for (var element = node.parentElement; element && element !== body; element = element.parentElement) {
        var heading = kind === "b" && element.closest("h1,h2,h3,h4,h5,h6"), tag = element.tagName;
        if (heading && heading.closest("a[href]")) { heading = null; }   // its words can't stay a heading
        if (element === heading && heading) { return false; }
        var styled = styledAs(element, kind), marks = kind === "b" ? /^(B|STRONG)$/.test(tag) : /^(I|EM)$/.test(tag);
        if (styled === false || (styled && !heading)) { return styled; }
        if (marks) { return true; }
      }
      return false;
    };
    var words = new Map(), walk = document.createTreeWalker(body, NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      var text = walk.currentNode, holder = text.parentElement;
      if (holder.closest("pre,style,script")) { continue; }
      var leaf = holder.closest("code") || text;
      if (!words.has(leaf)) { words.set(leaf, { b: looks(leaf, "b"), i: looks(leaf, "i"), blank: !/\S/.test(leaf.textContent) }); }
    }
    body.querySelectorAll("b,strong,i,em").forEach(function (element) {
      if (!element.closest("pre")) { open(element); }
    });
    anchors.forEach(open);
    // A link's words are one line, and Lute runs a description list's together.
    body.querySelectorAll("a").forEach(function (link) {
      if (link.querySelector("table,ul,ol,pre")) { return; }
      link.querySelectorAll(PASTED_BLOCKS).forEach(function (block) {
        if (block.previousSibling && !/\s$/.test(block.previousSibling.textContent)) { block.before(" "); }
        if (block.nextSibling) { block.after(" "); }
        open(block);
      });
    });
    body.querySelectorAll("dt,dd").forEach(function (part) {
      var line = document.createElement("p");
      line.append.apply(line, Array.from(part.childNodes));
      part.replaceWith(line);
    });
    body.querySelectorAll("span,font").forEach(function (span) {
      if (!span.closest("pre,code,[class*='math' i],[class*='katex' i],[data-tex]")) { open(span); }
    });
    // Marks between a letter and a punctuation mark show as stars, so that punctuation stays outside them. A sign that
    // could then become a tag, a picture, a list, an emoji or the like keeps its marks, or it would be gone from the page.
    var means = function (signs, text, beside, side) {
      var next = text.nextSibling, far = beside[side];
      return /[<>[\]`\\$~|*_&#]/.test(signs) || (signs === text.data && /!$/.test(signs) && next && next.nodeName === "A") ||
        (side === "previousSibling" && /^[.)]/.test(signs) && /^\s*\d+$/.test(beside.data)) ||
        (/:/.test(signs) && /^[\w+-]+$/.test(beside.data) && far && (side === "nextSibling" ? /^:/ : /:$/).test(far.textContent));
    };
    Array.from(words.keys()).forEach(function (text) {
      if (text.nodeType !== 3) { return; }
      [["previousSibling", /^[\p{P}\p{S}]+/u, /[^\s\p{P}\p{S}]$/u], ["nextSibling", /[\p{P}\p{S}]+$/u, /^[^\s\p{P}\p{S}]/u]].forEach(function (edge) {
        var beside = text[edge[0]], look = words.get(text), other = words.get(beside), signs = edge[1].exec(text.data);
        if (!signs || !other || beside.nodeType !== 3 || !edge[2].test(beside.data) || means(signs[0], text, beside, edge[0])) { return; }
        var own = { b: look.b && other.b, i: look.i && other.i, blank: false };
        if (own.b === look.b && own.i === look.i) { return; }
        if (signs[0] === text.data) { words.set(text, own); return; }
        var rest = text.splitText(signs.index || signs[0].length);
        words.set(rest, signs.index ? own : look);
        words.set(text, signs.index ? look : own);
        if (!signs.index) { text = rest; }
      });
    });
    // Where bold or italic starts more than once in words that go together, marks between two letters are read as the
    // wrong ones, so a word that changes there is only bold. Text without spaces, such as Japanese, can change between two letters.
    var LETTER = "\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}\\p{Script=Thai}\\u30fc";
    var meets = new RegExp("[^\\s\\p{P}\\p{S}]\\n[^\\s\\p{P}\\p{S}]|[" + LETTER + "]\\n[^\\s|]|[^\\s|]\\n[" + LETTER + "]", "u");
    // The vowel and the two marks here belong to the letter before them, though they count as letters.
    var between = new RegExp("\\s\n|\n\\s|(?:[" + LETTER + "]\\p{M}*\n[\\p{L}\\p{N}]|[\\p{L}\\p{N}]\\p{M}*\n[" + LETTER + "])(?<!\n[\\p{M}\\u0e33\\uff9e\\uff9f])", "u");
    var together = [];
    var settle = function () {
      var starts = 0, was = {}, line = "", changes = [];
      together.forEach(function (leaf, at) {
        var look = words.get(leaf);
        if (!look) { line += "|"; return; }   // a link's or a picture's edge
        starts += (look.b && !was.b) + (look.i && !was.i);
        if (at && (look.b !== was.b || look.i !== was.i) && meets.test(line.slice(-2) + "\n" + leaf.textContent.slice(0, 2))) {
          changes.push(line.length);
        }
        was = look;
        line += leaf.textContent;
      });
      var from = 0;
      if (starts > 2 && changes.length) {
        var splits = function (at) { return at <= 0 || at >= line.length || between.test(line.slice(Math.max(0, at - 8), at) + "\n" + line.slice(at, at + 2)); };
        var plain = changes.map(function (change) {
          var start = change - 1, end = change + 1;
          while (!splits(start)) { start--; }
          while (!splits(end)) { end++; }
          return [start, end];
        });
        together.forEach(function (leaf) {
          var look = words.get(leaf), start = from;
          if (!look) { from++; return; }
          var ends = [from + leaf.textContent.length], add = function (at) { if (at > from && at < ends[0]) { ends.push(at); } };
          if (leaf.nodeType === 3 && look.b) {
            leaf.data.replace(/\s+|\S+/g, function (piece, at) { add(start + at); });
          } else if (leaf.nodeType === 3) {
            plain.forEach(function (part) { part.forEach(add); });
          }
          from = ends[0];
          ends.sort(function (one, other) { return one - other; }).forEach(function (end) {
            if (end === start) { return; }
            var rest = end < from && leaf.splitText(end - start), piece = leaf.textContent;
            var changed = /\S/.test(piece) && plain.some(function (part) { return part[0] < end && part[1] > start; });
            words.set(leaf, { b: look.b, i: look.i && !changed, blank: look.blank || !/\S/.test(piece) });
            start = end;
            leaf = rest;
          });
        });
      }
      together = [];
    };
    (function visit(node) {
      var look = words.get(node), apart = node.nodeType === 1 && node.matches(PASTED_BLOCKS + ",br"), edge = node.nodeType === 1 && node.matches("a,img");
      if (apart || (look && !look.b && !look.i)) { settle(); }
      if (edge) { together.push(node); }
      if (look) { if (look.b || look.i) { together.push(node); } } else { Array.from(node.childNodes).forEach(visit); }
      if (edge) { together.push(node); }
      if (apart) { settle(); }
    })(body);
    settle();
    // Whether every word in a node looks like that; undefined if it has none, such as a picture.
    var all = function (node, kind) {
      var leaf = words.get(node);
      if (leaf) { return !leaf[kind] ? false : leaf.blank ? undefined : true; }
      if (node.nodeType !== 1) { return undefined; }
      if (node.matches(PASTED_BLOCKS + ",br") || node.querySelector(PASTED_BLOCKS + ",br")) { return false; }
      return Array.from(node.childNodes).reduce(function (sofar, child) {
        var own = sofar === false ? false : all(child, kind);
        return own === undefined ? sofar : own;
      }, undefined);
    };
    var reads = function (nodes) { return nodes.map(function (node) { return node.textContent; }).join(""); };
    // Whether a link or the like has a letter right beside it, or a link has one in the paragraph or the like after it,
    // which Lute puts on the same line. Marks between the two would show as stars.
    var touches = function (node, side) {
      var beside = node[side];
      return node.nodeType === 1 && beside && (beside.nodeType === 3 || /^[BI]$/.test(beside.tagName) ||
        (side === "nextSibling" && node.tagName === "A" && !/^(?:A|BR|CODE|DEL|HR|IMG|OL|PRE|S|STRIKE|TABLE|UL)$/.test(beside.tagName))) &&
        (side === "nextSibling" ? /^[^\s\p{P}\p{S}]/u : /[^\s\p{P}\p{S}]$/u).test(beside.textContent);
    };
    var mark = function (nodes, kinds) {
      for (var at = 0; at < nodes.length;) {
        var node = nodes[at], end = at, kind = "";
        kinds.forEach(function (each) {
          if (!all(node, each)) { return; }
          for (var next = at, last = at, look; next < nodes.length && (look = all(nodes[next], each)) !== false; next++) {
            if (look) { last = next; }
          }
          if (last + 1 > end) { end = last + 1; kind = each; }   // the longer run goes outside the other
        });
        kinds.forEach(function (other) {
          if (!kind || other === kind || end === nodes.length || !all(nodes[end], other)) { return; }
          var from = end;
          while (from > at && all(nodes[from - 1], other) !== false) { from--; }
          if (from === at || from === end) { return; }
          // The other look starts in this run and goes on after it. Marks can't cross, so one of them stops at a space;
          // without one, the words that are both are only bold.
          if (/\s$/.test(reads(nodes.slice(at, from))) || /^\s/.test(reads(nodes.slice(from, end)))) { end = from; return; }
          if (/\s$/.test(reads(nodes.slice(from, end))) || /^\s/.test(reads(nodes.slice(end)))) { return; }
          words.forEach(function (look, leaf) {
            if (nodes.slice(from, end).some(function (part) { return part.contains(leaf); })) { look.i = false; }
          });
          if (kind === "i") { end = from; }
        });
        while (end > at + 1 && touches(nodes[end - 1], "nextSibling")) { end--; }
        if (!kind || (end === at + 1 && node.tagName === "A") || touches(node, "previousSibling") ||
            (end === at + 1 && touches(node, "nextSibling"))) {
          if (node.nodeType === 1 && !words.has(node) && node.tagName !== "PRE") { mark(Array.from(node.childNodes), kinds); }
          at++;
          continue;
        }
        var run = nodes.slice(at, end), element = document.createElement(kind);
        node.before(element);
        element.append.apply(element, run);
        mark(run, kinds.filter(function (each) { return each !== kind; }));
        at = end;
      }
    };
    mark(Array.from(body.childNodes), ["b", "i"]);
    return true;
  }

  // Rich text copied from chat, mail and web pages: emoji sent as pictures become
  // characters, a blob: picture (it exists only in the app it came from) becomes
  // its description, a span's hover title goes, bold and italic go to the words that look it, and spaces at the edges
  // of emphasis move outside it so Lute doesn't put them inside Markdown's emphasis markers.
  function pasteCleaned(e, dt) {
    if (e.ouroCleaned) { return; }
    var body = new DOMParser().parseFromString(dt.getData("text/html"), "text/html").body;
    var spaced = false;
    var marked = markPastedWords(body);
    Array.from(body.querySelectorAll("b,strong,i,em,del,s,strike")).reverse().forEach(function (element) {
      if (element.querySelector("table")) { return; }
      function edge(node, side) {
        while (node && node.nodeType === 1 && /^(SPAN|FONT|A|B|STRONG|I|EM|DEL|S|STRIKE)$/.test(node.tagName)) {
          node = node[side];
        }
        return node;
      }
      var first = edge(element.firstChild, "firstChild"), last = edge(element.lastChild, "lastChild");
      var leading = first && first.nodeType === 3 && /^\s+/.exec(first.data);
      var trailing = last && last.nodeType === 3 && /\s+$/.exec(last.data);
      if (leading) {
        first.data = first.data.slice(leading[0].length);
        element.before(document.createTextNode(leading[0]));
        spaced = true;
      }
      if (trailing) {
        var suffix = first === last ? /\s+$/.exec(last.data) : trailing;
        if (suffix) {
          last.data = last.data.slice(0, -suffix[0].length);
          element.after(document.createTextNode(suffix[0]));
          spaced = true;
        }
      }
    });
    var pictures = Array.from(body.querySelectorAll("img")).filter(function (img) {
      return /^blob:/.test(img.getAttribute("src")) || (img.alt && /\/Emoji$/.test(img.getAttribute("itemtype"))) ||
        /^(?=.*[\p{Extended_Pictographic}\p{Regional_Indicator}\u20e3])[\p{Extended_Pictographic}\p{Emoji_Component}]+$/u.test(img.alt);
    });
    var titled = body.querySelectorAll("span[title]");
    if (!pictures.length && !titled.length && !spaced && !marked) { return; }
    e.preventDefault();
    e.stopImmediatePropagation();
    pictures.forEach(function (img) { img.replaceWith(img.alt || "[image]"); });
    titled.forEach(function (span) { span.removeAttribute("title"); });
    var clean = new DataTransfer();
    // Without <body>, Vditor loses the line end some apps start with, which it knows copied code by.
    clean.setData("text/html", "<body>" + body.innerHTML);
    clean.setData("text/plain", spaced ? dt.getData("text/plain").replace(/\u00a0/g, " ") : dt.getData("text/plain"));
    var paste = new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: clean });
    paste.ouroCleaned = true;
    e.target.dispatchEvent(paste);
  }

  // Vditor reads what's pasted as a document of its own, where a first line of --- starts front matter. Only a
  // document's own first lines can be that, so anywhere else the rule is written as ***.
  function pasteRule(e, dt) {
    var html = dt.getData("text/html"), text = html ? vditor.vditor.lute.HTML2Md(html) : dt.getData("text/plain");
    var rule = /^((?:\s*\n)? {0,3})---(?=[^\S\n]*(?:\n|$))/, sel = window.getSelection(), root = editingSurface();
    if (state.mode === "sv" || !rule.test(text) || !sel.rangeCount || !root.contains(sel.focusNode) || copiedAsCode(html)) { return; }
    var range = sel.getRangeAt(0), at = range.startContainer, near = at.nodeType === 1 ? at : at.parentElement;
    if (codeAt(range) || near.closest("[data-type$='-block'],[data-type='yaml-front-matter']")) { return; }
    var ahead = document.createRange(), block = near;
    ahead.selectNodeContents(root);
    ahead.setEnd(at, range.startOffset);
    while (block !== root && block.parentElement !== root) { block = block.parentElement; }
    while (block && (block = block.previousElementSibling) && block.tagName === "P") { /* a blank line */ }
    if (!block && !hasWordsIn(ahead) && /^\s*---[^\S\n]*\n(?:[\s\S]*\n)?---[^\S\n]*(?:\n|$)/.test(text)) { return; }
    e.preventDefault();
    e.stopImmediatePropagation();
    var clean = new DataTransfer();
    // Lute drops the space behind the last words.
    var space = html ? / *(?=[\r\n]*$)/.exec(dt.getData("text/plain"))[0] : "";
    clean.setData("text/plain", text.replace(rule, "$1***").replace(/\s*$/, function (end) { return space + end; }));
    e.target.dispatchEvent(new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: clean }));
  }

  // Vditor writes a pasted heading's words twice when they're underlined with === or ---, so give it one with #.
  function pasteHeadings(e, dt) {
    var text = dt.getData("text/plain");
    if (state.mode === "sv" || dt.getData("text/html") || !/^[ >]*(=+|-+)[ \t]*$/m.test(text)) { return; }
    var at = window.getSelection().anchorNode, near = at && (at.nodeType === 1 ? at : at.parentElement);
    if (near && near.closest("code,[data-type$='-block'],[data-type='yaml-front-matter']")) { return; }
    var lute = vditor.vditor.lute, page = new DOMParser().parseFromString(lute.Md2VditorIRDOM(text), "text/html").body;
    var headings = page.querySelectorAll("h1[data-marker='='],h2[data-marker='-']");
    if (!headings.length) { return; }
    headings.forEach(function (heading) {
      var marks = heading.tagName === "H1" ? "# " : "## ", mark = heading.querySelector("[data-type='heading-marker']");
      mark.remove();
      heading.querySelectorAll("br").forEach(function (line) { line.replaceWith(" "); });
      heading.setAttribute("data-marker", "#");
      var walk = document.createTreeWalker(heading, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) { walk.currentNode.data = walk.currentNode.data.replace(/\s*\n\s*/g, " "); }
      // At the end of a heading that starts with one, a # would be left out.
      var end = heading.lastChild;
      if (end && end.nodeType === 3) { end.data = end.data.replace(/(^|\s)(#+\s*)$/, "$1\\$2"); }
      mark.textContent = marks;
      heading.prepend(mark);
    });
    e.preventDefault();
    e.stopImmediatePropagation();
    var clean = new DataTransfer();
    clean.setData("text/plain", lute.VditorIRDOM2Md(page.innerHTML).replace(/\n+$/, "") + / *$/.exec(text)[0]);
    e.target.dispatchEvent(new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: clean }));
  }

  // Vditor reads pasted text as a paragraph of its own, and Markdown drops the spaces at a paragraph's ends. Inside a
  // line they keep two words apart, so type them: the ones in front now, the ones behind once the paste is in, which
  // also leaves the caret after them. Four spaces at the start mean a code block, and text of several blocks goes on
  // lines of its own. Vditor can't save a paste into inline code, and ignores one of only spaces, so type those whole.
  function pasteTyped(e, dt) {
    var text = dt.getData("text/plain"), html = dt.getData("text/html"), source = state.mode === "sv";
    var sel = window.getSelection();
    if (!text || !state.editable || !sel.rangeCount) { return; }
    if (caretCell() && /\S/.test(text)) {
      var from = sel.anchorNode, at = sel.anchorOffset, to = sel.focusNode, until = sel.focusOffset;
      if (sel.isCollapsed) {
        if (plainSpaces && breakableSpaces("", plainSpaces)) { pastedAt = placeInCell(); }
      } else {
        // WebKit deletes a space along with a word that was double-clicked, but not along with letters selected one by one.
        sel.collapse(from, at);
        sel.setBaseAndExtent(from, at, to, until);
        keepSpacesAround(sel.getRangeAt(0), text);
      }
      plainSpaces = 0;
      typedSpaces = null;
    }
    var range = sel.getRangeAt(0);
    var node = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
    var line = node && node.closest(source ? ".vditor-sv" : "p,h1,h2,h3,h4,h5,h6,li,td,th");
    // The editor itself is a <pre>, so only a code block inside the line counts, such as one in a list.
    if (!line || !line.contains(range.endContainer) || (!source && line.contains(node.closest("pre")))) { return; }
    var code = codeAt(range), inCode = !source && !!code && line.contains(code);
    if (inCode || /^ +$/.test(text)) {
      e.preventDefault();
      e.stopImmediatePropagation();
      insertAtCursor(inCode ? text.replace(/\s*\n\s*/g, " ") : text);
      return;
    }
    var cell = !source && /^(TD|TH)$/.test(line.tagName) ? line : null, lines = null;
    if (cell) {
      // A backslash that's already there, or the last one pasted, stays a word when a bar comes right after it.
      var beside = document.createRange(), odd = function (words) { return /\\*$/.exec(words)[0].length % 2 === 1; };
      beside.selectNodeContents(cell);
      beside.setEnd(range.startContainer, range.startOffset);
      var afterBackslash = odd(beside.toString());
      beside.selectNodeContents(cell);
      beside.setStart(range.endContainer, range.endOffset);
      var beforeBar = /^\|/.test(beside.toString());
      if (beforeBar && odd(text) && isOneParagraph(text, html)) {
        var typed = html ? vditor.vditor.lute.HTML2Md(html).trim() : text.trim();
        if (odd(typed) && !/[\r\n\u2028\u2029]/.test(typed)) {
          e.preventDefault();
          e.stopImmediatePropagation();
          // Pasted, not typed: typing would put a non-breaking space where code has two together.
          var whole = new DataTransfer();
          whole.setData("text/plain", / {0,3}$/.exec(text.slice(0, text.search(/\S/)))[0] + typed + "\\");
          e.target.dispatchEvent(new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: whole }));
          return;
        }
      }
      lines = linesForCell(text, html);
    }
    if (lines) {
      e.preventDefault();
      e.stopImmediatePropagation();
      // A space just inside bold text's or a link's own marks would show the marks.
      var marked = node.closest(".vditor-ir__node"), inside = marked && line.contains(marked) ? marked : line;
      var words = function (after) {
        var part = document.createRange();
        part.selectNodeContents(inside);
        if (!after) { part.setEnd(range.startContainer, range.startOffset); }
        else if (inside.contains(range.endContainer)) { part.setStart(range.endContainer, range.endOffset); }
        return hasWordsIn(part);
      };
      var front = /^ /.test(text) && words(false) ? " " : "", behind = / [\r\n]*$/.test(text) && (inside === line || words(true)) ? " " : "";
      if (!front && afterBackslash && /^\\*\ufdd0/.test(lines)) { lines = "\\" + lines; }
      if (!behind && beforeBar && odd(lines)) { lines += "\\"; }
      // Typed over a selection, they take its formatting. At the end of a cell only a typed space is kept.
      if (range.collapsed) {
        beside.selectNodeContents(cell);
        beside.setStart(range.endContainer, range.endOffset);
        var more = /[^\s\u200b]/.test(beside.toString());
        putWords(range, front + lines + (more ? behind : ""));
        vditor.vditor.ir.element.dispatchEvent(new InputEvent("input", { bubbles: true }));
        if (behind && !more) { insertAtCursor(behind); }
      } else {
        insertAtCursor(front + lines + behind);
      }
      return;
    }
    // Several blocks go below the line, where only the space behind them counts.
    if (!source && !isOneParagraph(text, html)) {
      var behind = /([ \u00a0]+)[\r\n]*$/.exec(text);
      if (behind && endsInWords(text, html)) {
        setTimeout(function () {
          // Vditor makes a code block, spaces and all, of what an editor such as Xcode copies as paragraphs.
          var caret = sel.anchorNode && (sel.anchorNode.nodeType === 1 ? sel.anchorNode : sel.anchorNode.parentElement);
          if (!caret || caret.closest('[data-type="code-block"]')) { return; }
          if (sel.anchorNode.nodeType !== 3 || !/[ \u00a0]$/.test(sel.anchorNode.data.slice(0, sel.anchorOffset))) { insertAtCursor(behind[1]); }
        }, 0);
      }
      return;
    }
    var edges = /^( {0,3})\S(?:[\s\S]*\S)?( *)$/.exec(text);
    // Vditor puts this line in the cell, where a bar would take the backslash that's already there.
    if (cell && afterBackslash && /^\\*\|/.test(text)) { insertAtCursor("\\"); }
    // Source mode keeps plain text as it is.
    if (!edges || !(edges[1] || edges[2]) || (source && !html)) { return; }
    var side = document.createRange();
    side.selectNodeContents(line);
    side.setEnd(range.startContainer, range.startOffset);
    if (edges[1] && (source || side.toString().trim())) {
      if (!cell) {
        insertAtCursor(edges[1]);
        breakableSpaces();
      } else if (range.collapsed) { putWords(range, edges[1]); } else { typeSpacesOver(cell, range, edges[1]); }
    }
    if (edges[2]) {
      setTimeout(function () {
        var cell = !source && caretCell();
        insertAtCursor(cell ? " " : edges[2]);
        cell = cell && caretCell();
        if (!cell) { return; }
        // At the very end of a cell a plain space would be dropped, and the next word typed would join on.
        var rest = document.createRange();
        rest.selectNodeContents(cell);
        rest.setStart(sel.anchorNode, sel.anchorOffset);
        if (rest.toString().trim() && breakableSpaces()) {
          vditor.vditor.ir.element.dispatchEvent(new InputEvent("input", { bubbles: true }));
        }
        // Typing a word makes WebKit turn it non-breaking again.
        plainSpaces = 1;
        noteTypedSpaces();
      }, 0);
    }
  }

  var plainSpaces = 0;
  function caretCell() {
    var at = window.getSelection().anchorNode;
    return at && (at.nodeType === 1 ? at : at.parentElement).closest("td,th");
  }

  // Every character in a cell and where it is. A formula's picture and the hidden mark that holds a caret aren't words.
  function cellLetters(cell) {
    var walk = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT), letters = [];
    while (walk.nextNode()) {
      var node = walk.currentNode;
      if (node.parentElement.closest(".vditor-ir__preview")) { continue; }
      for (var i = 0; i < node.data.length; i++) {
        if (node.data[i] !== "\u200b") { letters.push({ node: node, at: i, letter: node.data[i] }); }
      }
    }
    return letters;
  }
  // Puts words in a cell at the caret, as Vditor's own paste does. Typed, they'd make WebKit pick new kinds for all the
  // spaces beside them.
  function putWords(range, words) {
    var typed = document.createTextNode(words);
    range.insertNode(typed);
    window.getSelection().collapse(typed, words.length);
  }
  function lettersAround(cell, range) {
    var front = [], back = [];
    cellLetters(cell).forEach(function (one) {
      if (range.comparePoint(one.node, one.at) < 0) { front.push(one.letter); }
      else if (range.comparePoint(one.node, one.at + 1) > 0) { back.push(one.letter); }
    });
    return { front: front, back: back };
  }
  // Typed over a selection, spaces take its formatting, as other words would. Then the spaces beside them are put back.
  function typeSpacesOver(cell, range, spaces) {
    var words = lettersAround(cell, range), sel = window.getSelection();
    insertAtCursor(spaces);
    cell = caretCell();
    if (!cell) { return; }
    // WebKit can drop one of several spaces that come together.
    var now = lettersAround(cell, sel.getRangeAt(0)), run = function (letters) { return /[ \u00a0]*$/.exec(letters.join(""))[0].length; };
    var ahead = run(words.front) + spaces.length - run(now.front), behind = run(words.back.slice().reverse()) - run(now.back.slice().reverse());
    if (ahead > 0) { putWords(sel.getRangeAt(0), " ".repeat(ahead)); }
    if (behind > 0) {
      var node = sel.anchorNode, offset = sel.anchorOffset;
      if (node.nodeType === 3) { node.insertData(offset, " ".repeat(behind)); sel.collapse(node, offset); }
    }
    var caret = sel.getRangeAt(0);
    var typed = cellLetters(cell).filter(function (one) { return caret.comparePoint(one.node, one.at) < 0; });
    keepSpaces(typed.slice(-spaces.length), spaces.split(""));
    keepSpaces(cellLetters(cell), words.front);
    keepSpaces(cellLetters(cell).reverse(), words.back.reverse());
  }
  function cellNumber(cell) { return Array.from(editingSurface().querySelectorAll("td,th")).indexOf(cell); }
  // Putting `text` over a selection can leave non-breaking spaces at its ends, which would stay in the file.
  function keepSpacesAround(range, text) {
    var cell = caretCell(), words = cell.contains(range.startContainer) && cell.contains(range.endContainer) && lettersAround(cell, range);
    if (!words) { return; }
    var front = words.front, back = words.back.reverse();
    // Vditor drops a pasted end space that comes next to a non-breaking one.
    if (/\S/.test(front.join("")) && !/^[^\S\u00a0]+\u00a0/.test(text)) { front = front.concat(/^ */.exec(text)[0].split("")); }
    if (/\S/.test(back.join("")) && !/\u00a0[^\S\u00a0]+$/.test(text)) { back = back.concat(/ *$/.exec(text)[0].split("")); }
    var place = cellNumber(cell);
    setTimeout(function () {
      cell = caretCell();
      if (!cell || cellNumber(cell) !== place) { return; }
      var ahead = keepSpaces(cellLetters(cell), front), behind = keepSpaces(cellLetters(cell).reverse(), back);
      if (ahead || behind) { vditor.vditor.ir.element.dispatchEvent(new InputEvent("input", { bubbles: true })); }
    }, 0);
  }
  // Goes only as far as the words are the same: formatting's own marks can change when part of it is deleted.
  function keepSpaces(letters, words) {
    var sel = window.getSelection(), caret = sel.anchorNode, offset = sel.anchorOffset, changed = false;
    for (var i = 0; i < words.length && letters[i]; i++) {
      var now = letters[i].letter;
      if (now === words[i]) { continue; }
      if (!/[ \u00a0]/.test(now) || !/[ \u00a0]/.test(words[i])) { break; }
      letters[i].node.replaceData(letters[i].at, 1, words[i]);
      changed = true;
    }
    if (changed) { sel.collapse(caret, offset); }
    return changed;
  }

  // In a table cell WebKit types a non-breaking space beside formatted text or at the cell's end, which would stay in
  // the file. This makes the ones in front of `typed`, the text just before the caret, plain, or only the last `count`.
  function breakableSpaces(typed, count) {
    var sel = window.getSelection(), at = sel.anchorNode, end = sel.anchorOffset, from = end - (typed || "").length;
    if (!at || at.nodeType !== 3 || from < 0 || at.data.slice(from, end) !== (typed || "") || !/\u00a0+$/.test(at.data.slice(0, from))) { return false; }
    at.data = at.data.slice(0, from).replace(/\u00a0+$/, function (s) {
      var kept = Math.max(0, s.length - (count || s.length));
      return s.slice(0, kept) + " ".repeat(s.length - kept);
    }) + at.data.slice(from);
    sel.collapse(at, end);
    return true;
  }

  // Runs before Vditor reads the page. Until a word follows, the space has to stay non-breaking, or Vditor drops it.
  // One typed on purpose, with Option-Space, stays.
  function plainSpaceBeforeWord(e) {
    if (state.mode === "sv" || /^(insert|delete)Composition/.test(e.inputType)) { return; }
    var word = /^insert(Text|FromComposition)$/.test(e.inputType) && e.data || "";
    if (plainSpaces && /^\S/.test(word) && caretCell()) { breakableSpaces(word, plainSpaces); }
    plainSpaces = word === " " ? plainSpaces + 1 : 0;
    noteTypedSpaces();
  }
  // The last spaces typed in a table: how many, and the table's text up to them.
  var typedSpaces = null;
  function tableToCaret() {
    var cell = caretCell(), sel = window.getSelection();
    if (!cell) { return ""; }
    var range = document.createRange();
    range.setStart(cell.closest("table"), 0);
    range.setEnd(sel.anchorNode, sel.anchorOffset);
    var words = range.cloneContents();
    // A formula is drawn some time after undo.
    words.querySelectorAll(".vditor-ir__preview").forEach(function (drawn) { drawn.remove(); });
    return words.textContent.replace(/\u200b/g, "");
  }
  function noteTypedSpaces() { typedSpaces = plainSpaces && caretCell() ? { count: plainSpaces, text: tableToCaret() } : null; }
  function undoStep() { return vditor.vditor.undo[vditor.vditor.currentMode].undoStack.slice(-1)[0]; }
  function recallTypedSpaces() {
    var step = undoStep();
    typedSpaces = step && step.typedSpaces || null;
    plainSpaces = typedSpaces && typedSpaces.text === tableToCaret() ? typedSpaces.count : 0;
  }
  // Where a paste began, when it made the spaces in front of it plain. By its text, undo looks like it changed those too.
  var pastedAt = null;
  function cellWords(letters) { return letters.map(function (one) { return one.letter; }).join("").replace(/\u00a0/g, " "); }
  function placeInCell() {
    var cell = caretCell(), letters = cellLetters(cell), caret = window.getSelection().getRangeAt(0);
    var front = letters.filter(function (one) { return caret.comparePoint(one.node, one.at) < 0; });
    return { cell: cellNumber(cell), front: front.length, words: cellWords(letters) };
  }
  function caretWherePasted() {
    var step = undoStep(), place = step && step.pastedAt, cell = place && editingSurface().querySelectorAll("td,th")[place.cell];
    var letters = cell ? cellLetters(cell) : [], last = place && letters[place.front - 1];
    if (!last || cellWords(letters) !== place.words) { return false; }
    window.getSelection().collapse(last.node, last.at + 1);
    return true;
  }
  function caretMoved(e) {
    if (e.type === "mousedown" || /^(Arrow|Page|Home|End|Tab)/.test(e.key)) { plainSpaces = 0; }
  }

  // Vditor stops halfway through a paste over words that end in inline code: it's on the page, but never reported.
  function countPaste() {
    var page = vditor.vditor.ir.element, before = page.textContent, seen = edits;
    setTimeout(function () {
      if (edits === seen && page.textContent !== before) { page.dispatchEvent(new InputEvent("input", { bubbles: true })); }
    }, 0);
  }

  // Selected from its first letter, code starts in the hidden backtick in front of it.
  function codeAt(range) {
    var node = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
    var end = range.endContainer.nodeType === 1 ? range.endContainer : range.endContainer.parentElement;
    var code = node.closest("code") || (node.closest(".vditor-ir__marker") && end.closest("code"));
    return code && (code.contains(node) || code.parentElement === node.parentElement) ? code : null;
  }

  // Whether there are words or a picture in it, besides the marks that make them bold, a link and so on.
  function hasWordsIn(range) {
    var part = range.cloneContents();
    // A tag written in the file is all marker. A picture's or a comment stands for something, <kbd> only for its words.
    part.querySelectorAll(".vditor-ir__marker").forEach(function (mark) {
      if (!mark.closest("[data-type='html-inline']") || !/^<(!--|(img|input|embed|iframe|video|audio|picture|object|svg)\b)/i.test(mark.textContent)) { mark.remove(); }
    });
    return /[^\s\u200b]/.test(part.textContent) || !!part.querySelector("img");
  }

  function isOneParagraph(text, html) {
    var blocks = pastedBlocks(text, html);
    return blocks.length === 1 && blocks[0].tagName === "P";
  }

  // Whether the last thing pasted is a paragraph, a heading or a list item, which a space behind it belongs to.
  function endsInWords(text, html) {
    var last = pastedBlocks(text, html).pop();
    while (last && /^(UL|OL|LI|BLOCKQUOTE)$/.test(last.tagName) && last.lastElementChild && /^(UL|OL|LI|BLOCKQUOTE|P)$/.test(last.lastElementChild.tagName)) { last = last.lastElementChild; }
    return !!last && /^(P|LI|H[1-6])$/.test(last.tagName);
  }

  // Pasting into a list item, Vditor puts a bulleted list's items below it and drops whatever came after that list.
  function keepAfterList(dt) {
    var root = editingSurface(), at = window.getSelection().focusNode, near = at && (at.nodeType === 1 ? at : at.parentElement);
    var item = near && near.closest("li");
    if (!item || near.closest("code,[data-type$='-block']")) { return; }
    var blocks = pastedBlocks(dt.getData("text/plain"), dt.getData("text/html"));
    if (blocks.length < 2 || blocks[0].tagName !== "UL") { return; }
    // Vditor writes the list anew as it pastes, along with any list right after it, so go by what stands below.
    var below = item;
    while (below.parentElement !== root) { below = below.parentElement; }
    do { below = below.nextElementSibling; } while (below && /^[UO]L$/.test(below.tagName));
    setTimeout(function () {
      var behind = splitListBehind(root, blocks[0].childElementCount);
      if (behind !== undefined) { below = behind; }
      var rest = document.createElement("div");
      rest.innerHTML = Lute.Sanitize(blocks.slice(1).map(function (block) { return block.outerHTML; }).join(""));
      var last = rest.lastElementChild;
      Array.from(rest.childNodes).forEach(function (node) {
        root.insertBefore(node, below && below.parentElement === root ? below : null);
      });
      if (/^(P|H[1-6]|UL|OL|BLOCKQUOTE)$/.test(last.tagName)) {
        window.getSelection().selectAllChildren(last);
        window.getSelection().collapseToEnd();
      } else {
        caretOnLineAfter(last);
      }
      root.dispatchEvent(new InputEvent("input", { bubbles: true }));
    }, 0);
  }

  // The pasted items follow the caret's item, in a list of their own if their bullets differ. Ends the list after them
  // and returns what now stands below it.
  function splitListBehind(root, pasted) {
    var at = window.getSelection().focusNode, near = at && root.contains(at) && (at.nodeType === 1 ? at : at.parentElement);
    var item = near && near.closest("li");
    for (; item && pasted; pasted -= 1) {
      var next = item.nextElementSibling, following = item.parentElement.nextElementSibling;
      item = next || (following && /^[UO]L$/.test(following.tagName) ? following.firstElementChild : null);
    }
    while (item && item.parentElement && item.parentElement.parentElement !== root) { item = item.parentElement; }
    var list = item && item.parentElement;
    if (!list || item.nodeName !== "LI" || !/^[UO]L$/.test(list.tagName)) { return undefined; }
    if (item.nextElementSibling) {
      var behind = list.cloneNode(false);
      if (list.tagName === "OL") { behind.start = list.start + Array.from(list.children).indexOf(item) + 1; }
      while (item.nextSibling) { behind.appendChild(item.nextSibling); }
      list.after(behind);
    }
    return list.nextElementSibling;
  }

  // Vditor's own test for what a code editor or a terminal copied, which it pastes as code, line for line.
  function copiedAsCode(html) {
    if (!html) { return false; }
    var page = document.createElement("template"), body = Lute.Sanitize(new DOMParser().parseFromString(html, "text/html").body.innerHTML);
    page.innerHTML = body;
    var only = page.content.childElementCount === 1 && page.content.firstElementChild;
    return body.indexOf('\n<p class="p1">') === 0 || (!!only && (only.style.fontFamily.indexOf("monospace") > -1 ||
      page.content.querySelectorAll("pre").length === 1 ||
      (only.tagName === "TABLE" && !!only.querySelector(".line-number") && !!only.querySelector(".line-content"))));
  }

  function pastedBlocks(text, html) {
    var lute = vditor.vditor.lute;
    // One line of code goes in among the words, unless its line end came along.
    if (copiedAsCode(html)) { return blocksOf(/\n/.test(text || html) || /<pre[\s>]/i.test(html) ? "<pre></pre>" : "<p></p>"); }
    return blocksOf(html ? lute.HTML2VditorIRDOM(html) : lute.Md2VditorIRDOM(text));
  }

  function blocksOf(html) {
    return Array.from(new DOMParser().parseFromString(html, "text/html").body.children);
  }

  // Lines of ordinary text stay in the table cell they're pasted into, as Markdown. Null for anything a cell can't
  // hold, such as a list, code or rows from a spreadsheet, which Vditor puts below the table, and for one line of text,
  // which Vditor puts in the cell itself.
  function linesForCell(text, html) {
    // TextEdit ends a line inside a paragraph with U+2028.
    var lute = vditor.vditor.lute, typed = text.replace(/\r\n?|[\u2028\u2029]/g, "\n").replace(/^\n+|\s+$/g, "");
    var plain = typed.replace(/^(?:[^\S\n]*\n)+/, "");
    // A paragraph that starts with a tab or four spaces is code in Markdown, which a cell can't hold.
    var indented = /^(?: {0,3}\t| {4})/.test(plain);
    if (!indented && !/\n/.test(typed)) { return null; }
    if (html) {
      var body = new DOMParser().parseFromString(html, "text/html").body;
      if (body.querySelector("table,pre,ul,ol,blockquote,h1,h2,h3,h4,h5,h6,hr") || /monospace/.test(html) ||
          (/<p class="p1">/.test(html) && /^[^\S\n]/m.test(plain))) { return null; }
      // Lute drops a space or tab that has a tag to itself.
      plain = lute.HTML2Md(html.replace(/<span[^>]*>[ \t]+<\/span>/g, " ").replace(/[\u2028\u2029]/g, "<br>")).trim();
      if (!indented && !/\n/.test(plain)) { return null; }
    }
    // Each of its lines loses the same indent, so a list or a code fence among them still shows. One indented deeper
    // shows only without any indent. A heading there is more likely a comment in a script.
    var indent = null, flat = [];
    plain = plain.split("\n").map(function (line) {
      if (!/\S/.test(line)) { indent = null; flat.push(line); return line; }
      var words = line.replace(/^[ \t]+/, ""), width = 0;
      for (var i = 0; i < line.length - words.length; i += 1) { width += line[i] === "\t" ? 4 - width % 4 : 1; }
      if (indent === null) { indent = width < 4 ? 0 : width; }
      flat.push(indent ? words : line);
      return indent ? " ".repeat(Math.max(0, width - indent)) + words : line;
    }).join("\n");
    flat = flat.join("\n");
    var only = function (tags, markdown) { return blocksOf(lute.Md2VditorIRDOM(markdown)).every(function (block) { return tags.test(block.tagName); }); };
    if (!only(/^P$/, plain) || (flat !== plain && !only(/^(P|H[1-6])$/, flat))) { return null; }
    // Code ends at as many backticks as it began with, in the same paragraph. On one line, one that isn't code could pair with the next.
    var code = /(`+)(?!`)(?:(?!\n[^\S\n]*\n)[\s\S])*?[^`]\1(?!`)|`+/g;
    if (/\\`/.test(plain) || (plain.match(code) || []).some(function (run) { return /^`+$/.test(run); })) { return null; }
    // A line end inside bold text or a link would split the row, a bar would start a new column, and typing two spaces
    // together puts a non-breaking one in the file. A tab can't make a column there, so it's a space between two words.
    // Lute keeps the backslash of a bar in a link's address.
    return plain.trim().replace(code, function (run) { return run.replace(/\s*\n\s*/g, " "); }).replace(/\s*\n\s*/g, "<br />").replace(/[ \t]+/g, " ")
      .replace(/\]\((?:[^()\s]|\([^()\s]*\))*/g, function (link) { return link.replace(/\\?\|/g, "%7C"); })
      // One backslash is only there for the bar. In a run of them, the pairs are words.
      .replace(/\\*\|/g, function (bar) { return bar.slice(0, bar.length - (bar.length % 2 ? 1 : 2)) + CELL_BAR; });
  }

  function onTransfer(e) {
    var dt = e.clipboardData || e.dataTransfer;
    if (!dt) { return; }
    if (e.type === "paste") { startPaste(); }
    // Smart link: pasting a URL over a selection wraps it as a Markdown link.
    if (e.type === "paste" && dt.getData) {
      var text = dt.getData("text/plain");
      var sel = window.getSelection();
      if (text && /^https?:\/\/\S+$/.test(text.trim()) && sel && sel.toString().length > 0) {
        e.preventDefault();
        e.stopPropagation();
        insertAtCursor("[" + sel.toString() + "](" + text.trim() + ")");
        return;
      }
    }
    if (!dt.files || dt.files.length === 0) {
      if (e.type === "drop") { pasteDrop(e, dt); if (!e.defaultPrevented) { dropInSource(e, dt); } }
      if (e.type === "paste") {
        if (!e.ouroCleaned) { pasteCleaned(e, dt); }
        if (!e.defaultPrevented) { pasteRule(e, dt); }
        if (!e.defaultPrevented) { pasteHeadings(e, dt); }
        if (!e.defaultPrevented) { pasteTyped(e, dt); }
        if (!e.defaultPrevented && state.mode !== "sv") { makeRoom(dt); keepAfterList(dt); countPaste(); }
      }
      return;
    }
    var imgs = [];
    for (var i = 0; i < dt.files.length; i++) {
      var f = dt.files[i];
      if (f.type && f.type.indexOf("image/") === 0) { imgs.push(f); }
    }
    if (imgs.length === 0) { return; }
    e.preventDefault();
    e.stopPropagation();
    imgs.forEach(function (file) {
      var reader = new FileReader();
      reader.onload = function () {
        if (vditor) {
          vditor.insertValue("\n![" + (file.name || "image") + "](" + reader.result + ")\n");
        }
      };
      reader.readAsDataURL(file);
    });
  }

  function wrapSelection(prefix, suffix) {
    var sel = window.getSelection();
    var selected = sel ? sel.toString() : "";
    document.execCommand("insertText", false, prefix + selected + suffix);
  }

  // Typing several lines would lose their line ends in Source mode and add blank lines in the normal view, so those are
  // pasted, once the words they replace are gone: Vditor would make a link of an address put over them.
  function pastePlain(text) {
    var sel = window.getSelection(), root = editingSurface();
    if (!state.editable) { return; }
    if (!root || !sel || !root.contains(sel.focusNode) || !/[\r\n]/.test(text) || !/\S/.test(text)) {
      if (root) { afterEditorSettles(function () { revealCaret(root); }, root); }
      insertAtCursor(text);
      return;
    }
    if (!sel.isCollapsed) { startPaste(); document.execCommand("delete"); }
    if (state.mode !== "sv") { splitParagraph(root, text, ""); }
    var at = window.getSelection().focusNode;
    var plain = new DataTransfer();
    plain.setData("text/plain", text);
    (at.nodeType === 1 ? at : at.parentElement).dispatchEvent(new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: plain }));
  }

  function makeRoom(dt) {
    var text = dt.getData("text/plain"), html = dt.getData("text/html"), sel = window.getSelection(), root = editingSurface();
    var at = sel.rangeCount && root.contains(sel.focusNode) && sel.getRangeAt(0).startContainer;
    if (!state.editable || !at || !splittableAt(root, at) || !/\S/.test(html || text) || !pastedBlocks(text, html).length || isOneParagraph(text, html)) { return; }
    if (!sel.isCollapsed) { document.execCommand("delete"); }
    splitParagraph(root, text, html);
  }

  // The paragraph at a place, if it stands on its own or in a quote.
  function splittableAt(root, at) {
    var line = at && (at.nodeType === 1 ? at : at.parentElement).closest("p"), above = line && line.parentElement;
    while (above && above !== root && above.tagName === "BLOCKQUOTE") { above = above.parentElement; }
    return above === root ? line : null;
  }

  // Vditor puts several blocks below the paragraph they're pasted into, so the words behind the caret go below them
  // first. It puts a single paragraph in among the words there and drops the line ends around it.
  function splitParagraph(root, text, html) {
    var sel = window.getSelection(), single = isOneParagraph(text, html);
    var before = single && /^[^\S\r\n]*[\r\n]/.test(text), after = !single || /[\r\n]\s*$/.test(text);
    if (!before && !after) { return; }
    function side(within, ahead) {
      var part = document.createRange();
      part.selectNodeContents(within);
      if (ahead) { part.setEnd(sel.focusNode, sel.focusOffset); } else { part.setStart(sel.focusNode, sel.focusOffset); }
      return hasWordsIn(part);
    }
    function putBeside(first, last, wordsAhead) {
      var beside = document.createRange();
      if (wordsAhead) { beside.setStartAfter(last); } else { beside.setStartBefore(first); }
      sel.removeAllRanges();
      sel.addRange(beside);
    }
    function hasWords(ahead) {
      var line = splittableAt(root, sel.focusNode);
      return !!line && side(line, ahead);
    }
    function texts(within) {
      var walk = document.createTreeWalker(within, NodeFilter.SHOW_TEXT), found = [];
      while (walk.nextNode()) { if (/[^\u200b]/.test(walk.currentNode.data)) { found.push(walk.currentNode); } }
      return found;
    }
    // WebKit makes a space at either side of the split non-breaking, which would stay in the file.
    function split() {
      var within = splittableAt(root, sel.focusNode), ahead = document.createRange(), behind = document.createRange();
      ahead.selectNodeContents(within);
      ahead.setEnd(sel.focusNode, sel.focusOffset);
      behind.selectNodeContents(within);
      behind.setStart(sel.focusNode, sel.focusOffset);
      var spaceAhead = / $/.test(ahead.toString()), spaceBehind = /^ /.test(behind.toString());
      document.execCommand("insertParagraph");
      var below = splittableAt(root, sel.focusNode), first = below && texts(below)[0];
      var last = below && below.previousElementSibling && texts(below.previousElementSibling).pop();
      if (spaceBehind && first) { first.data = first.data.replace(/^\u00a0/, " "); }
      if (spaceAhead && last) { last.data = last.data.replace(/\u00a0$/, " "); }
    }
    // Split in two, bold text or a link would show its marks, so the paste goes beside it.
    var line = splittableAt(root, sel.focusNode), at = sel.focusNode, marked = null;
    for (; line && at !== line; at = at.parentNode) { if (at.nodeType === 1 && at.classList.contains("vditor-ir__node")) { marked = at; } }
    if (marked) {
      var ahead = document.createRange();
      ahead.selectNodeContents(marked);
      ahead.setEnd(sel.focusNode, sel.focusOffset);
      putBeside(marked, marked, marked.getAttribute("data-type") === "html-inline" ? !!ahead.toString() : side(marked, true));
    }
    // So would the words between two tags, such as <kbd> and </kbd>. The outermost pair around the caret comes last.
    var open = [], pair = null;
    (line ? Array.from(line.querySelectorAll("[data-type='html-inline']")) : []).forEach(function (tag) {
      var name = /^<(\/?)([a-z][\w-]*)/i.exec(tag.textContent.replace(/\u200b/g, ""));
      if (!name) { return; }
      if (!name[1]) { open.push({ tag: tag, name: name[2].toLowerCase() }); return; }
      for (var i = open.length - 1; i >= 0 && open[i].name !== name[2].toLowerCase(); i -= 1) { /* a tag that isn't closed */ }
      if (i < 0) { return; }
      var around = document.createRange(), first = open[i].tag;
      open.length = i;
      around.setStartAfter(first);
      around.setEndBefore(tag);
      if (around.comparePoint(sel.focusNode, sel.focusOffset) === 0) { pair = [first, tag]; }
    });
    if (pair) {
      var inside = document.createRange();
      inside.setStartAfter(pair[0]);
      inside.setEnd(sel.focusNode, sel.focusOffset);
      putBeside(pair[0], pair[1], hasWordsIn(inside));
    }
    if (before && hasWords(true)) { split(); }
    if (!after || !hasWords(false)) { return; }
    if (!hasWords(true)) {
      var words = splittableAt(root, sel.focusNode), empty = words.cloneNode(false);
      empty.appendChild(document.createElement("br"));
      words.before(empty);
      sel.collapse(empty, 0);
      setTimeout(function () {
        if (!empty.isConnected || /[^\s\u200b]/.test(empty.textContent) || empty.querySelector("img") || empty.contains(sel.focusNode)) { return; }
        empty.remove();
        root.dispatchEvent(new InputEvent("input", { bubbles: true }));
      }, 0);
      return;
    }
    split();
    var above = splittableAt(root, sel.focusNode);
    above = above && above.previousElementSibling;
    if (above) { sel.selectAllChildren(above); sel.collapseToEnd(); }
  }

  function insertAtCursor(text) {
    if (!state.editable) { return; }
    document.execCommand("insertText", false, text);
  }

  function textNodesUnder(root) {
    if (!root) { return []; }
    var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode: function (node) {
        if (!node.nodeValue || !node.nodeValue.trim()) { return NodeFilter.FILTER_REJECT; }
        var parent = node.parentElement;
        if (parent && parent.closest && parent.closest("script,style")) { return NodeFilter.FILTER_REJECT; }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    var nodes = [];
    while (walker.nextNode()) { nodes.push(walker.currentNode); }
    return nodes;
  }

  function activeEditorRoot() {
    var roots = document.querySelectorAll("#editor .vditor-reset");
    for (var i = 0; i < roots.length; i++) {
      if (isVisibleTextRoot(roots[i])) { return roots[i]; }
    }
    for (var j = 0; j < roots.length; j++) {
      if ((roots[j].textContent || "").trim()) { return roots[j]; }
    }
    if (vditor && vditor.vditor) {
      var mode = vditor.vditor.currentMode || state.mode;
      var surface = vditor.vditor[mode] && vditor.vditor[mode].element;
      if (surface) { return surface; }
    }
    return document.querySelector(".vditor-reset") || document.getElementById("editor") || document.body;
  }

  function isVisibleTextRoot(root) {
    if (!root || !(root.textContent || "").trim()) { return false; }
    var style = window.getComputedStyle ? window.getComputedStyle(root) : null;
    if (style && (style.display === "none" || style.visibility === "hidden")) { return false; }
    var rect = root.getBoundingClientRect ? root.getBoundingClientRect() : null;
    return !!(rect && rect.width > 0 && rect.height > 0);
  }

  function selectTextRange(node, start, length) {
    if (!node || length <= 0) { return false; }
    recordRevealDiagnostic({
      phase: "selectTextRange",
      requested: node.nodeValue || "",
      start: start,
      length: length
    });
    var range = document.createRange();
    range.setStart(node, start);
    range.setEnd(node, start + length);
    var sel = window.getSelection();
    if (!sel) { return false; }
    sel.removeAllRanges();
    sel.addRange(range);
    var rect = range.getBoundingClientRect();
    var el = node.parentElement || node.parentNode;
    if (el && el.scrollIntoView) {
      el.scrollIntoView({ behavior: "smooth", block: "center", inline: "nearest" });
    } else if (rect && rect.top) {
      window.scrollTo({ top: Math.max(0, window.scrollY + rect.top - editorViewportTop() - 120), behavior: "smooth" });
    }
    recordRevealDiagnostic({
      phase: "selected",
      requested: node.nodeValue || "",
      start: start,
      length: length,
      selection: String(sel),
      rangeCount: sel.rangeCount,
      anchorNode: sel.anchorNode ? sel.anchorNode.nodeName : ""
    });
    return true;
  }

  function recordRevealDiagnostic(payload) {
    if (window.__ouroCaptureRevealDiagnostics) { window.__ouroLastReveal = payload; }
  }

  function revealTextOccurrence(text, ordinal, caseSensitive) {
    if (!text) { return false; }
    var root = activeEditorRoot();
    var needle = caseSensitive ? text : text.toLowerCase();
    var seen = 0;
    var nodes = textNodesUnder(root);
    recordRevealDiagnostic({ phase: "text", needle: needle, ordinal: ordinal, nodes: nodes.length, root: root && root.className });
    for (var n = 0; n < nodes.length; n++) {
      var raw = nodes[n].nodeValue || "";
      var haystack = caseSensitive ? raw : raw.toLowerCase();
      var index = haystack.indexOf(needle);
      while (index !== -1) {
        if (seen === ordinal) { return selectTextRange(nodes[n], index, text.length); }
        seen += 1;
        index = haystack.indexOf(needle, index + Math.max(1, needle.length));
      }
    }
    return false;
  }

  function revealSearchOccurrence(query, opts, ordinal) {
    if (!query) { return false; }
    var re = buildSearchRegex(query, opts, true);
    if (!re) { return false; }
    var root = activeEditorRoot();
    var seen = 0;
    var nodes = textNodesUnder(root);
    recordRevealDiagnostic({ phase: "search", query: query, pattern: re.source, ordinal: ordinal, nodes: nodes.length, root: root && root.className });
    for (var n = 0; n < nodes.length; n++) {
      var raw = nodes[n].nodeValue || "";
      re.lastIndex = 0;
      var match;
      while ((match = re.exec(raw)) !== null) {
        var value = match[0] || "";
        if (value.length > 0) {
          if (seen === ordinal) { return selectTextRange(nodes[n], match.index, value.length); }
          seen += 1;
        }
        if (match.index === re.lastIndex) { re.lastIndex += 1; }
      }
    }
    return false;
  }

  // Replaces the current line's text via fn(oldLine) -> newLine.
  function transformLine(fn) {
    if (!state.editable) { return; }
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0) { return; }
    sel.modify("move", "backward", "lineboundary");
    sel.modify("extend", "forward", "lineboundary");
    var line = sel.toString();
    insertAtCursor(fn(line));
  }

  function stripBlockMarkers(t) {
    return t.replace(/^\s*#{1,6}\s+/, "")
            .replace(/^\s*>\s?/, "")
            .replace(/^\s*- \[[ xX]\]\s+/, "")
            .replace(/^\s*[-*+]\s+/, "")
            .replace(/^\s*\d+\.\s+/, "");
  }

  // Focus mode: mark the top-level block containing the caret as .ouro-active.
  function updateActiveBlock() {
    var reset = document.querySelector(".vditor-reset");
    if (!reset) { return; }
    var sel = window.getSelection();
    if (!sel || !sel.anchorNode) { return; }
    var node = sel.anchorNode;
    while (node && node.parentNode !== reset) { node = node.parentNode; }
    var prev = reset.querySelector(".ouro-active");
    if (prev && prev !== node) { prev.classList.remove("ouro-active"); }
    if (node && node.nodeType === 1) { node.classList.add("ouro-active"); }
  }

  window.__ouroAnchorTest = {
    slugs: function (texts) {
      var counts = Object.create(null);
      var used = Object.create(null);
      return (texts || []).map(function (text) {
        var base = headingBaseSlug((text || "").replace(/\r\n?|\n/g, " "));
        return nextUniqueHeadingSlug(base, counts, used);
      });
    },
    normalizeHTML: normalizeHeadingIDsInHTML,
    footnoteReservations: footnoteReservationsForMarkdown,
    anchorGeneration: function () { return anchorRequestGeneration; },
    referenceDestinations: function () {
      return referenceLinkDestinations(activeEditorRoot());
    },
    referenceError: function () { return referenceLinkError; }
  };

  window.ouro = {
    setValue: function (md) {
      changeMarks.reset();
      state.value = state.given = (md == null) ? "" : md;
      invalidateReferenceLinkCache();
      cancelAnchorRequests();
      if (vditor && ready) { show(state.value, true); }
      queueTableScrollReset();
      schedulePostRender();
      dirty = reportDue = false;
      postCount(state.value);
    },
    // Synchronously recompute the layout-derived decorations (table cell sizing
    // and the scroll affordance) against the CURRENT layout. Decorations are
    // normally applied on a render frame, so a caller that measures immediately
    // after a late layout change (font swap, etc.) can call this first to avoid
    // reading a stale affordance. Used by the headless table-wrap probe.
    refreshDecorations: function () { postRender(); },
    reloadValue: function (md) {
      // Like setValue, but preserves the reader's scroll position — used when
      // the open file is rewritten externally (agent edit) and we live-reload.
      var scroller = pageScroller();
      var prevY = scroller ? scroller.scrollTop : window.scrollY;
      var cueTicket = changeMarks.begin((md == null) ? "" : md);
      state.value = state.given = (md == null) ? "" : md;
      invalidateReferenceLinkCache();
      cancelAnchorRequests();
      if (vditor && ready) { show(state.value, true); }
      // Mark what the agent changed without moving the reader: an edit
      // elsewhere in the file must not pull their place away. Measured once
      // rendering settles. The ticket keeps the external replacement separate
      // from local typing that happens while rendering is still settling.
      afterEditorSettles(function () { changeMarks.finish(cueTicket); });
      queueTableScrollReset();
      schedulePostRender();
      dirty = reportDue = false;
      postCount(state.value);
      var restore = function () {
        if (scroller) { scroller.scrollTop = prevY; } else { window.scrollTo(0, prevY); }
      };
      requestAnimationFrame(function () { restore(); requestAnimationFrame(restore); });
    },
    applyEdit: function (md) {
      // An assistant's rewrite (Siri, Shortcuts): replace the content as one
      // undoable step, keep the reader's place, and mark the document edited so
      // autosave persists it.
      var next = (md == null) ? "" : md;
      if (!vditor || !ready) { state.value = state.given = next; edited(); postCount(next); return; }
      var beforeText = "";
      try { beforeText = changeText(changeRoot()); } catch (e) { beforeText = ""; }
      var scroller = pageScroller();
      var prevY = scroller ? scroller.scrollTop : window.scrollY;
      // Vditor records undo steps after its input delay. Record any typing
      // still waiting as its own step, replace the text, then record the
      // assistant's edit now in place of Vditor's delayed one, so one undo
      // reverts exactly that edit.
      var inner = vditor.vditor;
      var undo = inner && inner.undo;
      var pending = function () { return inner && inner[inner.currentMode] && inner[inner.currentMode].processTimeoutId; };
      try {
        if (pending()) { clearTimeout(pending()); inner[inner.currentMode].processTimeoutId = 0; if (undo) { undo.addToUndoStack(inner); } }
      } catch (e) { /* undo bookkeeping must never lose the edit */ }
      var known = versionsSoFar();
      show(next, false);
      try {
        if (pending()) { clearTimeout(pending()); inner[inner.currentMode].processTimeoutId = 0; }
        if (undo && typeof undo.addToUndoStack === "function") { undo.addToUndoStack(inner); }
      } catch (e) { /* undo bookkeeping must never lose the edit */ }
      state.value = state.given = next;
      setVersions(known.concat([{ now: vditor.getValue(), text: next, page: shortFor(pageNow()) }]));
      invalidateReferenceLinkCache();
      cancelAnchorRequests();
      queueTableScrollReset();
      schedulePostRender();
      edited();
      postCount(next);
      var restore = function () {
        if (scroller) { scroller.scrollTop = prevY; } else { window.scrollTo(0, prevY); }
      };
      // Keep the reader's place, then bring the assistant's change into view
      // and highlight it, so they can see what Siri or Shortcuts did.
      requestAnimationFrame(function () { restore(); requestAnimationFrame(restore); });
      afterEditorSettles(function () {
        restore();
        try { if (beforeText) { flashChange(beforeText, true); } } catch (e) { /* never break an edit */ }
      });
    },
    getValue: function () {
      try { lastRead = vditor ? vditor.getValue() : state.value; } catch (e) { lastRead = state.value; }
      changedSinceRead = "";
      lastGiven = vditor ? fileText(lastRead) : lastRead;
      return lastGiven;
    },
    getHTML: function (profilePreparation) {
      try {
        if (!vditor) { return ""; }
        var start = profilePreparation ? performance.now() : 0;
        var html = vditor.getHTML();
        var normalizedStart = profilePreparation ? performance.now() : 0;
        var normalized = normalizeHeadingIDsInHTML(html);
        if (profilePreparation) {
          window.__ouroPrintHTMLProfile = {render_html: normalizedStart - start, normalize_headings: performance.now() - normalizedStart};
        }
        return normalized;
      } catch (e) { return ""; }
    },
    setTheme: function (uiMode, css, codeTheme, background) {
      var prevMode = state.uiTheme;
      if (uiMode) { state.uiTheme = uiMode; }
      if (codeTheme) { state.codeTheme = codeTheme; }
      background = background || (window.__ouroInitialTheme && window.__ouroInitialTheme.background) || "";
      if (!window.__ouroInitialTheme) { window.__ouroInitialTheme = {}; }
      window.__ouroInitialTheme.uiMode = state.uiTheme;
      window.__ouroInitialTheme.codeTheme = state.codeTheme;
      window.__ouroInitialTheme.background = background;
      window.__ouroInitialTheme.css = css || "";
      applyThemeBackground(background);
      var tag = document.getElementById("ouro-theme");
      if (tag) { tag.textContent = css || ""; }
      if (vditor) { try { vditor.setTheme(state.uiTheme, undefined, state.codeTheme); } catch (e) { /* ignore */ } }
      applyHeaderFlowPadding();
      // Vditor.setTheme updates options.theme but does NOT re-render already-processed
      // Mermaid diagrams — Mermaid bakes light/dark colors into the SVG at render time
      // (the block is cached via data-processed). So a light↔dark switch would otherwise
      // strand a light diagram in a dark page (or vice versa). When the mode actually
      // flips and diagrams are on screen, re-render from source (preserving the reader's
      // scroll) so the diagrams pick up the new Mermaid theme.
      var modeFlipped = (prevMode === "dark") !== (state.uiTheme === "dark");
      if (vditor && ready && modeFlipped && document.querySelector(".language-mermaid")) {
        var scroller = pageScroller();
        var prevY = scroller ? scroller.scrollTop : window.scrollY;
        var due = reportDue, ahead = savedAhead;
        if (due) {
          state.value = vditor.getValue();   // it has words `input` hasn't heard of yet
          if (dueText === null) { dueText = state.value; }
        }
        vditor.setValue(state.value, true);
        reportDue = due;
        savedAhead = ahead;
        reportWhatWasDue();
        queueTableScrollReset();
        schedulePostRender();
        var restore = function () {
          if (scroller) { scroller.scrollTop = prevY; } else { window.scrollTo(0, prevY); }
        };
        requestAnimationFrame(function () { restore(); requestAnimationFrame(restore); });
      }
    },
    setMode: function (mode) {
      if (!mode || mode === state.mode) { return; }
      state.mode = mode;
      rebuild();
    },
    setOutline: function (on) {
      on = !!on;
      if (on === state.outline) { return; }
      state.outline = on;
      rebuild();
    },
    setFocusMode: function (on) {
      state.focus = !!on;
      document.body.classList.toggle("ouro-focus", state.focus);
      if (state.focus) { updateActiveBlock(); }
    },
    setTypewriter: function (on) {
      on = !!on;
      if (on === state.typewriter) { return; }
      state.typewriter = on;
      rebuild();
    },
    setAutoPair: function (on) { autoPair = !!on; },
    setWritingToolsActive: function (on) {
      var next = !!on;
      // Returns, at the end of a session, whether Writing Tools changed the text.
      if (next === writingToolsActive) { return false; }
      writingToolsActive = next;
      return next ? false : endWritingToolsSession();
    },
    isWritingToolsActive: function () { return writingToolsActive; },
    exec: function (cmd) {
      if (!state.editable) { return; }
      switch (cmd) {
        case "bold": wrapSelection("**", "**"); break;
        case "italic": wrapSelection("*", "*"); break;
        case "strike": wrapSelection("~~", "~~"); break;
        case "code": wrapSelection("`", "`"); break;
        case "link": {
          var sel = window.getSelection();
          var t = sel ? sel.toString() : "";
          insertAtCursor("[" + (t || "text") + "](url)");
          break;
        }
        case "h1": case "h2": case "h3": case "h4": case "h5": case "h6": {
          var n = parseInt(cmd.slice(1), 10);
          transformLine(function (line) {
            return new Array(n + 1).join("#") + " " + stripBlockMarkers(line);
          });
          break;
        }
        case "paragraph": transformLine(stripBlockMarkers); break;
        case "quote": transformLine(function (l) { return "> " + stripBlockMarkers(l); }); break;
        case "ul": transformLine(function (l) { return "- " + stripBlockMarkers(l); }); break;
        case "ol": transformLine(function (l) { return "1. " + stripBlockMarkers(l); }); break;
        case "task": transformLine(function (l) { return "- [ ] " + stripBlockMarkers(l); }); break;
        case "codeblock": insertAtCursor("\n```\n\n```\n"); break;
        case "table": insertAtCursor("\n| Column | Column |\n| --- | --- |\n| Cell | Cell |\n"); break;
        case "math": insertAtCursor("\n$$\n\n$$\n"); break;
        case "hr": insertAtCursor("\n\n---\n\n"); break;
        default: break;
      }
    },
    setEditable: function (editable) {
      state.editable = !!editable;
      if (vditor) {
        if (state.editable) { vditor.enable(); } else { vditor.disabled(); }
      }
    },
    // `saved` is the text the app read and wrote.
    markSaved: function (saved) {
      // Half an emoji comes back from the app as a replacement character.
      var holdsLastRead = (lastGiven || "").replace(/\p{Cs}/gu, "\ufffd") === saved;
      // Vditor's report of the last words typed may be still to come, and this save already holds them.
      savedAhead = holdsLastRead ? lastRead : saved;
      var reported = dirty && !typing;
      dirty = typing = false;
      // An edit made while the file was being written isn't in it.
      if (changedSinceRead === "typed") { postTyping(); return; }
      if (changedSinceRead || !holdsLastRead) { setDirty(true); return; }
      // Vditor's report may have reached the app after the save did, and marked the document edited again.
      if (reported && (state.value === lastRead || state.value === lastGiven)) { post("dirty", { dirty: false }); }
    },
    undo: function () {
      if (!state.editable) { return; }
      if (!vditor || !vditor.vditor || !vditor.vditor.undo) { return; }
      try {
        recordSourceEdits();
        if (stepVersion(-1)) { return; }
        var undoState = vditor.vditor.undo[vditor.vditor.currentMode || state.mode];
        if (!undoState || !undoState.undoStack || undoState.undoStack.length < 2) { return; }
        var root = editingSurface(), changed = root.textContent;
        takeStep("undo");
        if (!caretWherePasted()) { caretAtChange(root, changed); }
        recallTypedSpaces();
        afterEditorSettles(function () { revealCaret(root); }, root);
        state.value = vditor.getValue();
        if (versions.length) { fileText(state.value, -1); }   // so the next edit starts from the text this brought back
        edited();
        postCount(state.value);
      } catch (e) { /* ignore */ }
    },
    redo: function () {
      if (!state.editable) { return; }
      if (!vditor || !vditor.vditor || !vditor.vditor.undo) { return; }
      try {
        recordSourceEdits();
        if (stepVersion(1)) { return; }
        var undoState = vditor.vditor.undo[vditor.vditor.currentMode || state.mode];
        if (!undoState || !undoState.redoStack || undoState.redoStack.length === 0) { return; }
        takeStep("redo");
        var root = editingSurface();
        afterEditorSettles(function () { revealCaret(root); }, root);
        state.value = vditor.getValue();
        if (versions.length) { fileText(state.value, 1); }   // so the next edit starts from the text this brought back
        edited();
        postCount(state.value);
      } catch (e) { /* ignore */ }
    },
    focus: function () { if (vditor) { try { vditor.focus(); } catch (e) { /* ignore */ } } },
    insertText: function (text) { if (text) { pastePlain(text); } },
    // Explicit Edit ▸ Copy as ▸ {markdown, plain, html}. Sets the mode for the
    // unified copy handler above, then fires a synthetic copy so that handler
    // writes the requested flavor to the clipboard.
    copyAs: function (mode) {
      pendingCopyMode = (mode === "markdown" || mode === "plain" || mode === "html") ? mode : null;
      if (!pendingCopyMode) { return; }
      try { document.execCommand("copy"); } catch (e) { /* ignore */ }
      pendingCopyMode = null;
    },
    setDocBase: function (dir) { docBase = dir || ""; rewriteRelativeImages(); },
    scrollToHeading: function (index) {
      var hs = outlineHeadings();
      if (!hs[index]) { return; }
      if (state.mode !== "sv") {
        putCursorAfterHeading(hs[index]);
        // The cursor is in a raw HTML heading's source, just above what's drawn, so show both when they fit.
        var raw = hs[index].closest("[data-type='html-block']");
        (raw && raw.offsetHeight < window.innerHeight / 2 ? raw : hs[index]).scrollIntoView({ behavior: "smooth", block: "start" });
        return;
      }
      // Look again each time: a redraw makes new headings.
      var showPreview = function () {
        var heading = outlineHeadings()[index];
        if (heading) { heading.scrollIntoView({ block: "start" }); }
      };
      var source = headingInSource(hs[index]);
      if (!source) { showPreview(); return; }
      var side = pageScroller(), from = side.scrollTop;
      if (source.at === undefined) {
        var words = lastWordsAbove(source.node);
        putCursorAfterHeading(words);
        // Words can be bare text, such as an emoji's name; what follows is on the same line.
        (words.nodeType === 3 ? words.nextElementSibling || words.parentElement : words).scrollIntoView({ block: "start" });
      } else {
        if (state.editable) { putCursorInRawHeading(side, source.node, source.at); }
        // A whole block of raw HTML is one element, so go to the heading's own line in it.
        var tag = textAt(side, source.node, source.at), line = document.createRange();
        line.setStart(tag.node, tag.offset - 1);
        line.setEnd(tag.node, tag.offset);
        side.scrollTop += line.getBoundingClientRect().top - side.getBoundingClientRect().top - editorViewportTop();
      }
      // Vditor answers that scroll by moving the preview to about the same place, so put it on the heading after that.
      if (side.scrollTop === from) { showPreview(); } else { side.addEventListener("scroll", showPreview, { once: true }); }
    },
    scrollToAnchor: function (fragment) {
      return scrollToAnchorTarget(fragment, renderedAnchorRoot());
    },
    scrollToAnchorWhenReady: function (fragment) {
      scrollToAnchorWhenReady(fragment);
    },
    find: function (query, opts) {
      if (!query) { return; }
      opts = opts || {};
      try {
        window.find(query, !!opts.caseSensitive, !!opts.backward, true, !!opts.wholeWord, false, false);
      } catch (e) { /* ignore */ }
    },
    revealSearchMatch: function (opts) {
      opts = opts || {};
      var ordinal = Math.max(0, opts.matchOrdinal || 0);
      var text = opts.matchedText || "";
      var query = opts.query || text;
      var reveal = function () {
        if (query && revealSearchOccurrence(query, opts, ordinal)) { return; }
        if (text && revealTextOccurrence(text, 0, !!opts.caseSensitive)) { return; }
        if (query) {
          try { window.find(query, !!opts.caseSensitive, false, true, !!opts.wholeWord, false, false); } catch (e) { /* ignore */ }
        }
      };
      var didReveal = false;
      var runReveal = function () {
        if (didReveal) { return; }
        didReveal = true;
        reveal();
      };
      requestAnimationFrame(function () { requestAnimationFrame(runReveal); });
      setTimeout(runReveal, 80);
    },
    replaceNext: function (query, replacement, opts) { return doReplace(query, replacement, opts, false); },
    replaceAll: function (query, replacement, opts) { return doReplace(query, replacement, opts, true); },
    clearFind: function () { try { window.getSelection().removeAllRanges(); } catch (e) { /* ignore */ } }
  };

  function buildSearchRegex(query, opts, global) {
    opts = opts || {};
    var pattern = opts.regexp ? query : query.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    if (opts.wholeWord) { pattern = "\\b" + pattern + "\\b"; }
    var flags = global ? "g" : "";
    if (!opts.caseSensitive) { flags += "i"; }
    try { return new RegExp(pattern, flags); } catch (e) { return null; }
  }

  // Replace on the markdown source (correct for a markdown editor), preserving
  // scroll and marking the buffer dirty so auto-save picks it up. Returns count.
  function doReplace(query, replacement, opts, all) {
    if (!query || !vditor || !state.editable) { return 0; }
    var re = buildSearchRegex(query, opts, all);
    if (!re) { return 0; }
    // The engine's own text can lack a line break, and has link addresses in other places.
    var md = fileText(vditor.getValue());
    var count = 0;
    var out = md.replace(re, function () { count++; return replacement; });
    if (count > 0 && out !== md) {
      var scroller = pageScroller();
      var y = scroller ? scroller.scrollTop : 0;
      state.value = state.given = out;
      if (ready) { show(out, true); }
      edited();
      postCount(out);
      requestAnimationFrame(function () { if (scroller) { scroller.scrollTop = y; } });
    }
    return count;
  }

  document.addEventListener("selectionchange", function () {
    if (state.focus) { updateActiveBlock(); }
    updateAlertEditing();
    if (glueWaits && !writingToolsActive) { glueWaits = false; annotateNoOrphanGlue(); }
  });

  // Putting the cursor in bold text shows its stars, and leaving it hides them, so the first click of a double-click
  // can slide another word under the pointer. The second click then selects the word the person pressed on.
  var pressed = null, wordDrag = null;

  // The letter under the pointer, or null when there is no text there.
  function letterAt(x, y) {
    var caret = document.caretRangeFromPoint(x, y), node = caret && caret.startContainer;
    // A click on rendered code or math swaps it for its source, so its letters are gone by the second press.
    if (!node || node.nodeType !== 3 || node.parentElement.closest(".vditor-ir__preview")) { return null; }
    var letter = document.createRange();
    for (var at = Math.max(0, caret.startOffset - 1); at <= caret.startOffset && at < node.length; at++) {
      letter.setStart(node, at);
      letter.setEnd(node, at + 1);
      var box = letter.getBoundingClientRect();
      if (x >= box.left && x <= box.right) { return { letter: letter, left: box.left, top: box.top }; }
    }
    return null;
  }

  // An underscore counts as part of the word beside it, so italic text written with underscores would bring them along.
  function withoutMarks(word, node) {
    var block = node.parentElement.closest("[data-block]"), own = node.parentElement.closest(".vditor-ir__marker");
    // The source of a code block is inside a mark too, and has words of its own.
    if (!block || (own && own.matches(".vditor-ir__marker--pre"))) { return word; }
    if (own) {
      if (word.comparePoint(own, 0) >= 0) { word.setStart(own, 0); }
      if (word.comparePoint(own, own.childNodes.length) <= 0) { word.setEnd(own, own.childNodes.length); }
      return word;
    }
    block.querySelectorAll(".vditor-ir__marker").forEach(function (mark) {
      if (!mark.getBoundingClientRect().width || !word.intersectsNode(mark)) { return; }
      if (mark.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING) { word.setStartAfter(mark); } else { word.setEndBefore(mark); }
    });
    return word;
  }

  // Asks WebKit for the word, because typing can leave one word in two text nodes. This moves the selection.
  function wordAround(letter) {
    var node = letter.startContainer, at = letter.startOffset, selection = window.getSelection();
    selection.collapse(node, at + 1);
    selection.modify("move", "backward", "word");
    selection.modify("extend", "forward", "word");
    var word = selection.getRangeAt(0).cloneRange();
    if (word.isPointInRange(node, at) && word.isPointInRange(node, at + 1)) { return withoutMarks(word, node); }
    // A space or a mark is in no word.
    var part = new Intl.Segmenter(undefined, { granularity: "word" }).segment(node.data).containing(at);
    word.setStart(node, part.index);
    word.setEnd(node, part.index + part.segment.length);
    return word;
  }

  document.addEventListener("mousedown", function (e) {
    var first = pressed;
    pressed = null;
    endWordDrag();
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) { return; }
    if (!e.target.closest || !e.target.closest("#editor .vditor-ir")) { return; }
    if (e.detail === 1) { pressed = letterAt(e.clientX, e.clientY); }
    if (e.detail !== 2 || !first || first.letter.collapsed || !first.letter.startContainer.isConnected) { return; }
    var box = first.letter.getBoundingClientRect();
    if (Math.abs(box.left - first.left) < 1 && Math.abs(box.top - first.top) < 1) { return; }
    e.preventDefault();
    var word = wordAround(first.letter), under = letterAt(e.clientX, e.clientY);
    wordDrag = { word: word, under: under && wordAround(under.letter), x: e.clientX };
    window.getSelection().setBaseAndExtent(word.startContainer, word.startOffset, word.endContainer, word.endOffset);
  }, true);

  // Dragging on from a double-click selects word by word, and scrolls once the pointer is above or below the page.
  function dragWords(x, y) {
    var edge = editorViewportTop(), top = Math.max(edge + 1, Math.min(y, window.innerHeight - 1)), hit = letterAt(x, top);
    if (!hit) {
      var caret = document.caretRangeFromPoint(x, top), node = caret && caret.startContainer;
      if (!node || node.nodeType !== 3 || !node.length || node.parentElement.closest(".vditor-ir__preview")) { return; }
      var letter = document.createRange(), at = Math.max(0, caret.startOffset - 1);
      letter.setStart(node, at);
      letter.setEnd(node, at + 1);
      hit = { letter: letter };
    }
    if (!hit.letter.startContainer.parentElement.closest("#editor .vditor-ir")) { return; }
    var word = wordDrag.word, under = wordDrag.under;
    // The pointer starts on whatever slid under it, which isn't part of the drag until the pointer leaves it or moves
    // further that way.
    if (under && under.isPointInRange(hit.letter.startContainer, hit.letter.startOffset) &&
        under.isPointInRange(hit.letter.endContainer, hit.letter.endOffset)) {
      var further = under.compareBoundaryPoints(Range.START_TO_START, word) < 0 ? wordDrag.x - x : x - wordDrag.x;
      if (further < 4) { return; }
    }
    wordDrag.under = null;
    var to = wordAround(hit.letter), selection = window.getSelection();
    if (to.compareBoundaryPoints(Range.START_TO_START, word) < 0) {
      selection.setBaseAndExtent(word.endContainer, word.endOffset, to.startContainer, to.startOffset);
    } else {
      selection.setBaseAndExtent(word.startContainer, word.startOffset, to.endContainer, to.endOffset);
    }
  }

  function endWordDrag() {
    if (wordDrag) { clearInterval(wordDrag.scrolling); }
    wordDrag = null;
  }

  document.addEventListener("mousemove", function (e) {
    if (!wordDrag) { return; }
    if (!(e.buttons & 1)) { endWordDrag(); return; }
    // A window that reaches the bottom of the screen leaves no room below it, so its last few pixels scroll too.
    var past = e.clientY < editorViewportTop() ? -1 : e.clientY >= window.innerHeight - 4 ? 1 : 0;
    wordDrag.past = past;
    wordDrag.at = [e.clientX, e.clientY];
    if (!past) { clearInterval(wordDrag.scrolling); wordDrag.scrolling = null; }
    if (past && !wordDrag.scrolling) {
      wordDrag.scrolling = setInterval(function () {
        pageScroller().scrollTop += wordDrag.past * 24;
        dragWords(wordDrag.at[0], wordDrag.at[1]);
      }, 50);
    }
    dragWords(e.clientX, e.clientY);
  }, true);

  document.addEventListener("mouseup", function (e) {
    // When the first click landed in selected text, WebKit would clear the selection here.
    if (wordDrag) { e.preventDefault(); }
    endWordDrag();
  }, true);

  // Track the heading nearest the top of the viewport so the outline can
  // highlight the section you're reading.
  var activeHeadingIndex = -1;
  function updateActiveHeading() {
    var hs = outlineHeadings();
    var idx = hs.length ? 0 : -1;
    var threshold = editorViewportTop() + 90;
    for (var i = 0; i < hs.length; i++) {
      if (hs[i].getBoundingClientRect().top <= threshold) { idx = i; } else { break; }
    }
    if (idx !== activeHeadingIndex) { activeHeadingIndex = idx; post("activeHeading", { index: idx }); }
  }
  var headingScrollTimer = null;
  window.addEventListener("scroll", function () {
    if (headingScrollTimer) { return; }
    headingScrollTimer = setTimeout(function () { headingScrollTimer = null; updateActiveHeading(); }, 120);
  }, true);

  // Show the scroll indicator while the page or a pane scrolls, then let it fade away.
  // Capture, because element scroll events do not bubble.
  var scrollIndicatorTimer = null;
  window.addEventListener("scroll", function () {
    var text = document.querySelector(".vditor-reset") || document.body;
    document.documentElement.style.setProperty("--ouro-scroll-thumb", getComputedStyle(text).color);
    document.documentElement.classList.add("ouro-scrolling");
    clearTimeout(scrollIndicatorTimer);
    scrollIndicatorTimer = setTimeout(function () {
      document.documentElement.classList.remove("ouro-scrolling");
    }, 1000);
  }, { passive: true, capture: true });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", create);
  } else {
    create();
  }
})();
