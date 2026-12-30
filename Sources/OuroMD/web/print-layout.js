(function () {
  var config = window.__ouroPrintLayoutConfig || {};
  var DEFAULT_GAP = Number(config.pageGap || 24);
  var GENERATED_PREFIX = "ouro-print-generated";
  var cachedMetrics = null;
  var applied = false;
  var noteDefinitions = Object.create(null);
  var sources = Object.create(null);
  var noteLayer = null;
  var pageFooters = Object.create(null);
  var activeFooter = null;
  var pageLinks = [];
  var typographyPrepared = false;
  var profile = window.__ouroPrintProfiling ? {steps: {}, rectReads: 0, anchorRectReads: 0, anchorQueries: 0} : null;
  if (profile) {
    window.__ouroPrintLayoutProfile = profile;
    var originalRects = Element.prototype.getClientRects;
    Element.prototype.getClientRects = function () {
      profile.rectReads += 1;
      if (this.tagName === "A") { profile.anchorRectReads += 1; }
      return originalRects.call(this);
    };
    var originalQuery = Element.prototype.querySelectorAll;
    Element.prototype.querySelectorAll = function (selector) {
      if (selector === "a[href]") { profile.anchorQueries += 1; }
      return originalQuery.call(this, selector);
    };
  }

  function measuredStep(code, operation) {
    if (!profile) { return operation(); }
    var start = performance.now();
    try { return operation(); } finally { profile.steps[code] = (profile.steps[code] || 0) + performance.now() - start; }
  }

  function prepareTypography() {
    if (typographyPrepared || !config.typography) { return; }
    var source = document.createElement("style");
    source.media = "not all";
    source.textContent = config.typography.fontCSS + "\n" + config.typography.css;
    document.head.appendChild(source);
    var properties = ["font", "font-family", "font-size", "font-size-adjust", "font-weight", "font-style", "font-stretch", "font-variant", "font-variant-ligatures", "font-variant-caps", "font-variant-alternates", "font-variant-east-asian", "font-variant-numeric", "font-variant-position", "font-feature-settings", "font-variation-settings", "font-kerning", "font-optical-sizing", "font-synthesis", "text-rendering", "letter-spacing", "word-spacing", "line-height", "tab-size"];
    var lengthVariables = new Set();
    var variableValues = Object.create(null);
    function collectReferences(value) {
      value.replace(/var\(\s*(--[\w-]+)/g, function (_, name) { lengthVariables.add(name); return _; });
    }
    function collectLengthVariables(rules) {
      Array.prototype.forEach.call(rules, function (rule) {
        if (rule.type === CSSRule.STYLE_RULE) {
          ["font", "font-size", "letter-spacing", "word-spacing", "line-height", "tab-size"].forEach(function (property) { collectReferences(rule.style.getPropertyValue(property)); });
          Array.prototype.forEach.call(rule.style, function (property) {
            if (property.indexOf("--") === 0) {
              if (!variableValues[property]) { variableValues[property] = []; }
              variableValues[property].push(rule.style.getPropertyValue(property));
            }
          });
          if (rule.cssRules) { collectLengthVariables(rule.cssRules); }
        } else if (rule.cssRules) {
          collectLengthVariables(rule.cssRules);
        }
      });
    }
    function scaleLengths(value) {
      return value.replace(/("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|(^|[^\w-])(-?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?)(px|pt|pc|in|cm|mm|q)\b/gi, function (match, quoted, prefix, number, unit) {
        return quoted || prefix + "calc(" + number + unit + " * var(--ouro-print-type-scale, 1))";
      });
    }
    function projectRules(rules) {
      var output = "";
      Array.prototype.forEach.call(rules, function (rule) {
        if (rule.type === CSSRule.STYLE_RULE) {
          var declarations = "";
          var customProperties = Array.prototype.filter.call(rule.style, function (property) { return property.indexOf("--") === 0 && property.indexOf("--ouro-") !== 0; });
          properties.concat(customProperties).forEach(function (property) {
            var value = rule.style.getPropertyValue(property);
            if (!value) { return; }
            if (["font", "font-size", "line-height", "letter-spacing", "word-spacing", "tab-size"].includes(property) || lengthVariables.has(property)) { value = scaleLengths(value); }
            declarations += property + ":" + value + (rule.style.getPropertyPriority(property) ? " !important" : "") + ";";
          });
          if (["font", "font-variant", "font-variant-ligatures", "font-feature-settings"].some(function (property) { return rule.style.getPropertyValue(property); })) {
            var features = rule.style.getPropertyValue("font-feature-settings");
            var disabledLigatures = '"liga" 0,"clig" 0,"dlig" 0,"hlig" 0';
            declarations += "font-variant-ligatures:none !important;font-feature-settings:" + (features && features !== "normal" ? features + "," : "") + disabledLigatures + " !important;";
          }
          var nested = rule.cssRules ? projectRules(rule.cssRules) : "";
          var selector = rule.selectorText.replace(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|#editor(?![\w-])/g, function (match) { return match === "#editor" ? ":is(#editor,body[data-ouro-print-editor])" : match; });
          if (declarations || nested) { output += selector + "{" + declarations + nested + "}\n"; }
        } else if (rule.type === CSSRule.FONT_FACE_RULE) {
          var face = rule.cssText;
          if (config.typography.baseURL) {
            face = face.replace(/url\(\s*(?:"([^"]*)"|'([^']*)'|([^)\s]+))\s*\)/g, function (_, doubleQuoted, singleQuoted, unquoted) {
              return "url(" + JSON.stringify(new URL(doubleQuoted || singleQuoted || unquoted, config.typography.baseURL).href) + ")";
            });
          }
          output += face + "\n";
        } else if (rule.type === CSSRule.MEDIA_RULE || rule.type === CSSRule.SUPPORTS_RULE) {
          output += (rule.type === CSSRule.MEDIA_RULE ? "@media " : "@supports ") + rule.conditionText + "{" + projectRules(rule.cssRules) + "}\n";
        } else if (rule.type === CSSRule.IMPORT_RULE) {
          if (!rule.styleSheet) { throw new Error("The print theme's imported typography is unavailable. Use a self-contained theme stylesheet."); }
          output += projectRules(rule.styleSheet.cssRules);
        } else if (/^@layer\b/.test(rule.cssText)) {
          output += rule.cssRules ? rule.cssText.slice(0, rule.cssText.indexOf("{")) + "{" + projectRules(rule.cssRules) + "}\n" : rule.cssText + "\n";
        }
      });
      return output;
    }
    try {
      collectLengthVariables(source.sheet.cssRules);
      var previousVariableCount = -1;
      while (previousVariableCount !== lengthVariables.size) {
        previousVariableCount = lengthVariables.size;
        Array.from(lengthVariables).forEach(function (name) { (variableValues[name] || []).forEach(collectReferences); });
      }
      var projected = document.createElement("style");
      projected.id = "ouro-print-theme-typography";
      projected.textContent = projectRules(source.sheet.cssRules);
      document.head.appendChild(projected);
    } finally {
      source.remove();
    }
    var root = article();
    var bodyStyle = getComputedStyle(root);
    var themeSize = parseFloat(bodyStyle.fontSize);
    var rootSize = parseFloat(getComputedStyle(document.documentElement).fontSize);
    if (!(themeSize > 0) || !(rootSize > 0)) { throw new Error("The print theme must define a positive body font size."); }
    var scale = Number(config.fontSize) / themeSize;
    document.documentElement.style.setProperty("--ouro-print-type-scale", String(scale));
    document.documentElement.style.setProperty("font-size", (rootSize * scale) + "px", "important");
    document.body.style.setProperty("font-family", bodyStyle.fontFamily, "important");
    document.body.style.setProperty("font-size", config.fontSize + "px", "important");
    document.body.style.setProperty("line-height", String(config.lineSpacing), "important");
    root.style.setProperty("font-size", config.fontSize + "px", "important");
    root.style.setProperty("line-height", String(config.lineSpacing), "important");
    typographyPrepared = true;
    // Real text must participate in layout before awaiting its requested web fonts.
    void root.offsetHeight;
  }

  function article() {
    return document.querySelector(".markdown-body") || document.body;
  }

  function toFiniteNumber(value, fallback) {
    return Number.isFinite(value) ? value : fallback;
  }

  function reserveID(base) {
    var candidate = base;
    var suffix = 1;
    while (document.getElementById(candidate)) {
      candidate = base + "-" + suffix;
      suffix += 1;
    }
    return candidate;
  }

  function pageIndexForRect(rect, rootRect, stride) {
    return Math.max(0, Math.floor((rect.left - rootRect.left + 0.5) / stride));
  }

  function pageLocationForRect(rect, pageIndex, rootRect, stride) {
    return {
      x: rect.left - rootRect.left - (pageIndex * stride),
      y: rect.top - rootRect.top
    };
  }

  function normalizedExternalURL(anchor) {
    if (!anchor || shouldSkipReference(anchor)) { return null; }
    try {
      var url = new URL(anchor.getAttribute("href"), document.baseURI || window.location.href);
      if (!["http:", "https:", "file:", "mailto:", "tel:"].includes(url.protocol)) { return null; }
      return url.href;
    } catch (error) {
      return null;
    }
  }

  function shouldSkipReference(anchor) {
    if (!anchor) { return true; }
    if (anchor.closest("pre, code, svg")) { return true; }
    var href = (anchor.getAttribute("href") || "").trim();
    if (!href || href.charAt(0) === "#") { return true; }
    return false;
  }

  function removeExistingReferences(root) {
    Array.prototype.forEach.call(root.querySelectorAll("[data-ouro-print-generated='true']"), function (node) {
      node.remove();
    });
  }

  function uniquifyClonedIDs(root) {
    var seen = new Set();
    Array.prototype.forEach.call(root.querySelectorAll("[id]"), function (node) {
      var id = node.id;
      if (seen.has(id)) {
        node.id = reserveID(id + "-ouro-copy");
      }
      seen.add(node.id);
    });
  }

  function applyReferences() {
    var root = article();
    removeExistingReferences(root);
    if (!config.includeExternalLinkReferences) { return; }

    var referenceRecords = [];
    var numbersByURL = Object.create(null);
    Array.prototype.forEach.call(root.querySelectorAll("a[href]"), function (anchor) {
      var url = normalizedExternalURL(anchor);
      if (!url) { return; }
      var number = numbersByURL[url];
      if (!number) {
        number = referenceRecords.length + 1;
        numbersByURL[url] = number;
        referenceRecords.push({ number: number, url: url });
      }
      var marker = document.createElement("sup");
      marker.className = "ouro-print-reference-marker";
      marker.dataset.ouroPrintGenerated = "true";
      marker.setAttribute("aria-label", "Reference " + number);
      marker.textContent = "[S" + number + "]";
      anchor.insertAdjacentElement("afterend", marker);
    });
    if (!referenceRecords.length) { return; }
    var section = document.createElement("section");
    section.className = "ouro-print-external-links";
    section.dataset.ouroPrintGenerated = "true";
    var heading = document.createElement("h2");
    heading.id = reserveID(GENERATED_PREFIX + "-external-links-heading");
    heading.textContent = "Link sources (endnotes)";
    section.setAttribute("aria-labelledby", heading.id);
    section.appendChild(heading);
    var list = document.createElement("ol");
    referenceRecords.forEach(function (reference) {
      var item = document.createElement("li");
      item.id = reserveID(GENERATED_PREFIX + "-reference-" + reference.number);
      var link = document.createElement("a");
      link.className = "ouro-print-reference-url";
      link.href = reference.url;
      link.textContent = "[S" + reference.number + "] " + reference.url;
      item.appendChild(link);
      list.appendChild(item);
    });
    section.appendChild(list);
    root.appendChild(section);
  }

  function applySectionBreaks() {
    var root = article();
    var walker = document.createTreeWalker(root, NodeFilter.SHOW_COMMENT);
    var comments = [];
    while (walker.nextNode()) {
      if (/^\s*pagebreak\s*$/i.test(walker.currentNode.nodeValue)) { comments.push(walker.currentNode); }
    }
    comments.forEach(function (comment) {
      var marker = document.createElement("div");
      marker.className = "page-break";
      comment.parentNode.replaceChild(marker, comment);
    });
    var selector = ".page-break";
    var level = Number(config.headingBreakLevel);
    if (level >= 1 && level <= 6) { selector += ", h" + level; }
    var first = root.firstElementChild;
    Array.prototype.forEach.call(root.querySelectorAll(selector), function (node) {
      if (node.closest(".footnotes, .footnotes-defs-div, .ouro-print-external-links") || node.dataset.ouroPrintGenerated) { return; }
      if (node === first) { return; }
      if (node.classList.contains("page-break")) {
        var next = node.nextElementSibling;
        if (next) { next.classList.add("ouro-print-section-break"); }
        node.style.display = "none";
      } else {
        node.classList.add("ouro-print-section-break");
      }
    });
  }

  function preparePageFootnotes() {
    var root = article();
    var numbers = Object.create(null);
    var next = 1;
    Array.prototype.forEach.call(root.querySelectorAll("a[href]"), function (anchor) {
      var url = normalizedExternalURL(anchor);
      if (!url) { return; }
      var key = numbers[url];
      if (!key) {
        key = "S" + next++;
        numbers[url] = key;
        sources[key] = url;
      }
      var marker = document.createElement("sup");
      marker.className = "ouro-print-reference-marker";
      marker.dataset.ouroSource = key;
      marker.textContent = "[" + key + "]";
      anchor.dataset.ouroSource = key;
      anchor.insertAdjacentElement("afterend", marker);
    });
    Array.prototype.forEach.call(root.querySelectorAll(".footnotes li[id], .footnotes-defs-div li[id]"), function (note) {
      var id = note.id;
      var refs = Array.prototype.filter.call(root.querySelectorAll("a[href]"), function (anchor) {
        return anchor.getAttribute("href") === "#" + id && !anchor.closest(".footnotes, .footnotes-defs-div");
      });
      if (!refs.length) { return; } // Unreferenced authored definitions remain in the body.
      refs.forEach(function (ref) { ref.dataset.ouroNote = id; });
      noteDefinitions[id] = note.cloneNode(true);
      note.remove();
    });
    Array.prototype.forEach.call(root.querySelectorAll(".footnotes, .footnotes-defs-div"), function (section) {
      if (!section.querySelector("li")) { section.remove(); }
    });
  }

  // Every page gives up as much room as the tallest notes need, so drawings and formulas in notes are made smaller until
  // the notes fill no more than half the page. Notes with many words of their own keep a quarter page for them.
  function fitNote(footer, pageHeight) {
    var parts = Array.prototype.map.call(footer.querySelectorAll(".ouro-drawing svg, .ouro-drawing img, .katex-display > .katex"), function (node) {
      return { node: node, height: node.ownerSVGElement ? 0 : node.getBoundingClientRect().height };
    }).filter(function (part) { return part.height > 0; });
    var tall = parts.reduce(function (sum, part) { return sum + part.height; }, 0);
    var words = footer.getBoundingClientRect().height - tall;
    var room = Math.min(pageHeight - 110, Math.max(pageHeight / 2, words + pageHeight / 4)) - words;
    if (room <= 0 || tall <= room) { return; }
    parts.forEach(function (part) {
      var scale = 0.98 * room / tall;
      if (part.node.classList.contains("katex")) {
        part.node.style.fontSize = (scale * parseFloat(getComputedStyle(part.node).fontSize)) + "px";
      } else {
        part.node.style.maxHeight = (scale * part.height) + "px";
      }
    });
  }

  function buildPageFootnotes() {
    var root = article();
    var fullHeight = Number(config.pageContentHeight);
    var stride = Number(config.pageContentWidth) + Number(config.pageGap || DEFAULT_GAP);
    var reserved = 0;
    noteLayer = document.createElement("div");
    noteLayer.className = "ouro-print-note-layer";
    root.parentNode.appendChild(noteLayer);
    for (var round = 0; round < 16; round++) {
      noteLayer.replaceChildren();
      root.style.height = (fullHeight - reserved) + "px";
      root.style.setProperty("--ouro-page-content-height", (fullHeight - reserved) + "px");
      fitFormulas(fullHeight - reserved);
      var rootRect = root.getBoundingClientRect();
      var pages = Object.create(null);
      // Batch geometry reads before attaching any of the footer DOM.
      Array.prototype.forEach.call(root.querySelectorAll("[data-ouro-source], [data-ouro-note]"), function (marker) {
        Array.prototype.forEach.call(marker.getClientRects(), function (rect) {
          if (rect.width <= 0 || rect.height <= 0) { return; }
          var page = pageIndexForRect(rect, rootRect, stride);
          if (!pages[page]) { pages[page] = { sources: new Set(), notes: new Set(), references: Object.create(null) }; }
          var record = pages[page];
          if (marker.dataset.ouroSource) { record.sources.add(marker.dataset.ouroSource); }
          if (marker.dataset.ouroNote) {
            var noteID = marker.dataset.ouroNote;
            record.notes.add(noteID);
            if (!record.references[noteID]) { record.references[noteID] = []; }
            if (!record.references[noteID].includes(marker)) { record.references[noteID].push(marker); }
            Array.prototype.forEach.call(noteDefinitions[noteID].querySelectorAll("[data-ouro-source]"), function (nested) {
              record.sources.add(nested.dataset.ouroSource);
            });
          }
        });
      });
      var footers = [];
      Object.keys(pages).forEach(function (page) {
        var record = pages[page];
        var footer = document.createElement("aside");
        footer.className = "ouro-print-page-notes";
        footer.style.left = (Number(page) * stride) + "px";
        footer.style.top = "0px";
        footer.dataset.ouroNotePage = page;
        record.notes.forEach(function (id) {
          var entry = document.createElement("div");
          entry.className = "ouro-print-authored-note";
          var definition = noteDefinitions[id];
          entry.innerHTML = definition.innerHTML;
          entry.id = id + "-ouro-page-" + page;
          var label = document.createElement("span");
          var ref = root.querySelector('[data-ouro-note="' + CSS.escape(id) + '"]');
          label.textContent = "Note " + (ref ? ref.textContent : id) + ". ";
          entry.prepend(label);
          // A drawing's styles and arrowheads go by its names, so those change everywhere in it at once.
          Array.prototype.forEach.call(entry.querySelectorAll("svg"), function (svg) {
            if (!svg.ownerSVGElement) { svg.outerHTML = svg.outerHTML.replace(/ouro-drawing-\d+-/g, "$&page-" + page + "-"); }
          });
          Array.prototype.forEach.call(entry.querySelectorAll("[id]"), function (node) {
            if (!node.closest("svg")) { node.id += "-ouro-page-" + page; }
          });
          Array.prototype.forEach.call(entry.querySelectorAll("a[href]"), function (backlink) {
            var isBacklink = backlink.matches(".footnote-backref, .vditor-footnotes__goto-ref, [role='doc-backlink']") || /^[↩↵][\uFE0E\uFE0F]?$/.test(backlink.textContent.trim());
            var href = backlink.getAttribute("href") || "";
            if (!isBacklink || href.charAt(0) !== "#") { return; }
            var target = document.getElementById(href.slice(1));
            var references = record.references[id];
            if (target && references.some(function (reference) { return target === reference || target.contains(reference); })) { return; }
            var localReference = references[0];
            if (!localReference.id) { localReference.id = reserveID(GENERATED_PREFIX + "-note-reference"); }
            backlink.setAttribute("href", "#" + localReference.id);
          });
          footer.appendChild(entry);
        });
        record.sources.forEach(function (key) {
          var entry = document.createElement("p");
          entry.appendChild(document.createTextNode("[" + key + "] "));
          var link = document.createElement("a");
          link.href = sources[key];
          link.textContent = sources[key];
          entry.appendChild(link);
          footer.appendChild(entry);
        });
        footers.push(footer);
      });
      footers.forEach(function (footer) { noteLayer.appendChild(footer); fitNote(footer, fullHeight); });
      var heights = footers.map(function (footer) { return Math.ceil(footer.getBoundingClientRect().height); });
      var required = heights.reduce(function (max, height) { return Math.max(max, height + 12); }, 0);
      if (required > fullHeight - 96) {
        throw new Error("Page footnotes leave less than 96 pt for body text. Choose Endnotes or Original links, reduce text size, or use wider paper/margins.");
      }
      if (required <= reserved || required === 0) {
        footers.forEach(function (footer, index) {
          footer.style.top = (fullHeight - heights[index]) + "px";
          pageFooters[footer.dataset.ouroNotePage] = footer;
        });
        Array.prototype.forEach.call(root.querySelectorAll("[data-ouro-note]"), function (ref) {
          var page = pageIndexForRect(ref.getBoundingClientRect(), rootRect, stride);
          ref.setAttribute("href", "#" + ref.dataset.ouroNote + "-ouro-page-" + page);
        });
        return;
      }
      reserved = required;
    }
    throw new Error("Page footnote layout did not converge. Choose Endnotes or Original links, or adjust the page geometry.");
  }

  function wrapTablesForPagination() {
    Array.prototype.forEach.call(article().querySelectorAll("table"), function (table) {
      if (table.dataset.ouroPrintSplit === "true") { return; }
      var parent = table.parentElement;
      if (parent && parent.classList && parent.classList.contains("ouro-print-keep-together")) { return; }
      var wrapper = document.createElement("div");
      wrapper.className = "ouro-print-keep-together";
      table.parentNode.insertBefore(wrapper, table);
      wrapper.appendChild(table);
    });
  }

  function cloneTableFragment(table, rows, includeFooter) {
    var clone = table.cloneNode(false);
    Array.prototype.forEach.call(table.children, function (child) {
      var tag = child.tagName && child.tagName.toLowerCase();
      if (tag === "caption" || tag === "colgroup" || tag === "thead" || (includeFooter && tag === "tfoot")) {
        clone.appendChild(child.cloneNode(true));
      }
    });
    var body = document.createElement("tbody");
    rows.forEach(function (row) { body.appendChild(row); });
    clone.appendChild(body);
    clone.dataset.ouroPrintSplit = "true";
    return clone;
  }

  function maximumFragmentHeight(node) {
    return Array.prototype.reduce.call(node.getClientRects(), function (height, rect) {
      return Math.max(height, rect.height || 0);
    }, 0);
  }

  function splitTablesForPages() {
    var replacements = [];
    Array.prototype.forEach.call(article().querySelectorAll("table"), function (table) {
      if (table.dataset.ouroPrintSplit === "true") { return; }
      if (table.querySelector("table") || table.querySelector("tbody [rowspan], tbody [colspan], thead [rowspan], thead [colspan]")) { return; }
      var rows = Array.prototype.slice.call(table.querySelectorAll("tbody > tr"));
      if (!rows.length) { return; }
      var contentHeight = toFiniteNumber(Number(config.pageContentHeight), 684);
      var headerHeight = 0;
      var footerHeight = 0;
      Array.prototype.forEach.call(table.children, function (child) {
        var tag = child.tagName && child.tagName.toLowerCase();
        if (tag === "tfoot") {
          footerHeight += maximumFragmentHeight(child);
        } else if (tag === "thead" || tag === "caption") {
          headerHeight += maximumFragmentHeight(child);
        }
      });
      var rowHeights = rows.map(maximumFragmentHeight);
      var safeHeight = Math.max(1, contentHeight - headerHeight - footerHeight - 18);
      var groups = [];
      var current = [];
      var currentHeight = 0;
      rows.forEach(function (row, index) {
        if (current.length && currentHeight + rowHeights[index] > safeHeight) {
          groups.push(current);
          current = [];
          currentHeight = 0;
        }
        current.push(row);
        currentHeight += rowHeights[index];
      });
      if (current.length) { groups.push(current); }
      if (groups.length <= 1) { return; }
      replacements.push({ table: table, groups: groups });
    });
    // Finish all live geometry reads before moving rows out of their source tables.
    replacements.forEach(function (replacement) {
      var table = replacement.table;
      var groups = replacement.groups;
      var container = document.createElement("div");
      container.className = "ouro-print-split-table-group";
      groups.forEach(function (group, index) {
        var wrapper = document.createElement("div");
        wrapper.className = "ouro-print-keep-together";
        wrapper.appendChild(cloneTableFragment(table, group, index === groups.length - 1));
        container.appendChild(wrapper);
      });
      table.parentNode.insertBefore(container, table);
      table.remove();
    });
  }

  function pageMetrics() {
    var root = article();
    if (cachedMetrics) { return cachedMetrics; }
    var pageWidth = toFiniteNumber(Number(config.pageWidth), root.clientWidth || 1);
    var pageHeight = toFiniteNumber(Number(config.pageHeight), root.clientHeight || 1);
    var contentWidth = toFiniteNumber(Number(config.pageContentWidth), pageWidth);
    var contentHeight = toFiniteNumber(Number(config.pageContentHeight), pageHeight);
    var pageGap = toFiniteNumber(Number(config.pageGap), DEFAULT_GAP);
    var stride = contentWidth + pageGap;
    var rootRect = root.getBoundingClientRect();
    var usedPages = new Set([0]);
    var fragmentedProofIDs = [];
    var destinations = {};
    var geometryRoot = root.parentNode;
    Array.prototype.forEach.call(geometryRoot.querySelectorAll("[id]"), function (node) {
      if (!node.getBoundingClientRect) { return; }
      var rect = node.getBoundingClientRect();
      if (rect.width <= 0 && rect.height <= 0) { return; }
      var pageIndex = pageIndexForRect(rect, rootRect, stride);
      var local = pageLocationForRect(rect, pageIndex, rootRect, stride);
      destinations[node.id] = {
        pageIndex: pageIndex,
        x: local.x,
        y: local.y
      };
    });
    Array.prototype.forEach.call(geometryRoot.querySelectorAll("*"), function (node, index) {
      if (node === root || node === noteLayer) { return; }
      // The parts of a drawing are on its page, and a root sign's line runs far past what it shows.
      if (node.ownerSVGElement) { return; }
      if (!node.getBoundingClientRect) { return; }
      var fragments = Array.prototype.filter.call(node.getClientRects(), function (rect) { return rect.width > 0 && rect.height > 0; });
      if (!fragments.length) { return; }
      var pages = Array.from(new Set(fragments.map(function (rect) {
        return pageIndexForRect(rect, rootRect, stride);
      }))).sort(function (a, b) { return a - b; });
      pages.forEach(function (page) { usedPages.add(page); });
      if (pages.length > 1) {
        fragmentedProofIDs.push(node.getAttribute("data-proof-id") || (node.tagName.toLowerCase() + "-" + index));
      }
    });
    var sortedPages = Array.from(usedPages).sort(function (a, b) { return a - b; });
    var pageCount = (sortedPages.length ? sortedPages[sortedPages.length - 1] : 0) + 1;
    cachedMetrics = {
      contentWidth: contentWidth,
      contentHeight: contentHeight,
      pageGap: pageGap,
      pageStride: stride,
      totalWidth: root.scrollWidth,
      pageCount: pageCount,
      fragmentedProofIDs: fragmentedProofIDs,
      links: [],
      destinations: destinations
    };
    Array.prototype.forEach.call(geometryRoot.querySelectorAll("a[href]"), function (anchor) {
      if (anchor.ownerSVGElement) { return; }
      var href = (anchor.getAttribute("href") || "").trim();
      var destination = href.charAt(0) === "#" ? destinations[href.slice(1)] : null;
      if (href.charAt(0) === "#" && !destination) { return; }
      Array.prototype.forEach.call(anchor.getClientRects(), function (rect) {
        var page = pageIndexForRect(rect, rootRect, stride);
        var local = pageLocationForRect(rect, page, rootRect, stride);
        if (rect.width <= 0 || rect.height <= 0 || local.x + rect.width < 0 || local.x > contentWidth || local.y + rect.height < 0 || local.y > contentHeight) { return; }
        if (!pageLinks[page]) { pageLinks[page] = []; }
        pageLinks[page].push({
          x: Math.max(0, local.x),
          y: Math.max(0, local.y),
          width: rect.width,
          height: rect.height,
          url: destination ? null : anchor.href,
          destinationPageIndex: destination ? destination.pageIndex : null,
          destinationX: destination ? destination.x : null,
          destinationY: destination ? destination.y : null
        });
      });
    });
    return cachedMetrics;
  }

  // Lines break between the parts of a formula, never inside one, and paper can't scroll: a part wider than its column
  // is made smaller until all of it is on the page. So is one taller than the page, such as a long derivation.
  function fitFormulas(pageHeight) {
    var formulas = Array.prototype.map.call(article().querySelectorAll(".katex"), function (formula) {
      var column = formula.parentElement;
      while (column.parentElement && getComputedStyle(column).display.indexOf("inline") === 0) { column = column.parentElement; }
      var style = getComputedStyle(column);
      var needs = Math.max.apply(null, [0].concat(Array.prototype.map.call(formula.querySelectorAll(".base"), function (part) {
        return part.getBoundingClientRect().width;
      })));
      // One on a line of its own never breaks at all.
      if (formula.closest(".katex-display")) { needs = Math.max(needs, formula.scrollWidth); }
      return { node: formula, needs: needs, size: parseFloat(getComputedStyle(formula).fontSize),
        // Its place on the pages is cut at the end of each page, so a long one measures as one page there.
        tall: formula.offsetHeight,
        room: column.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight) };
    });
    formulas.forEach(function (formula) {
      var scale = formula.room > 0 && formula.needs > formula.room ? 0.98 * formula.room / formula.needs : 1;
      // An inline formula's lines can go on different pages. Tall notes leave little of a page, and large text would
      // then take all of it for the space around a formula.
      var height = Math.max(pageHeight - 4 * formula.size, pageHeight / 2);
      if (formula.node.closest(".katex-display") && formula.tall * scale > height) { scale = 0.98 * height / formula.tall; }
      if (scale < 1) { formula.node.style.fontSize = (scale * formula.size) + "px"; }
    });
  }

  function applyLayout() {
    if (applied) { return pageMetrics(); }
    cachedMetrics = null;
    article().style.transform = "translateX(0px)";
    Array.prototype.forEach.call(article().querySelectorAll("details"), function (details) { details.open = true; });
    measuredStep("fit_formulas", function () { fitFormulas(Number(config.pageContentHeight)); });
    if (config.pageFootnotes) { measuredStep("prepare_footnotes", preparePageFootnotes); }
    measuredStep("split_tables", splitTablesForPages);
    measuredStep("wrap_tables", wrapTablesForPagination);
    measuredStep("unique_ids", function () { uniquifyClonedIDs(article()); });
    if (!config.pageFootnotes) { measuredStep("references", applyReferences); }
    measuredStep("section_breaks", applySectionBreaks);
    if (config.pageFootnotes) { measuredStep("build_footnotes", buildPageFootnotes); }
    applied = true;
    return measuredStep("geometry", pageMetrics);
  }

  function showPage(index) {
    var metrics = pageMetrics();
    var normalizedIndex = Math.max(0, Math.min(metrics.pageCount - 1, index || 0));
    var root = article();
    var transform = "translateX(-" + (normalizedIndex * metrics.pageStride) + "px)";
    root.style.transform = transform;
    if (noteLayer) {
      // Hide entire inactive subtrees only after their link geometry has been cached.
      if (noteLayer.dataset.ouroPrintPaging !== "true") { noteLayer.dataset.ouroPrintPaging = "true"; }
      var footer = pageFooters[normalizedIndex] || null;
      if (activeFooter !== footer) {
        if (activeFooter) { activeFooter.classList.remove("ouro-print-active-footer"); }
        if (footer) {
          footer.style.transform = transform;
          footer.classList.add("ouro-print-active-footer");
        }
        activeFooter = footer;
      }
    }
    metrics.links = pageLinks[normalizedIndex] || [];
    return metrics;
  }

  window.OuroPrintLayout = {
    prepareTypography: prepareTypography,
    apply: applyLayout,
    metrics: pageMetrics,
    showPage: showPage
  };

})();
