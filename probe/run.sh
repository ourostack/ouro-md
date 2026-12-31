cd probe
sed -i 's/^  function cleanedPaste(/  setTimeout(function () { window.__clean = cleanedPaste; }, 0);\n&/' ../Sources/OuroMD/web/bridge.js
node h.js ../Sources/OuroMD/web ./space.js || true
node h.js ../Sources/OuroMD/web ./fuzz.js
node h.js ../Sources/OuroMD/web ./cases.js
