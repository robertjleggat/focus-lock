// Applies hide rules for the current site. Fails closed: until state loads,
// everything configurable is hidden.
(() => {
  const siteKey = flSiteForHost(location.hostname);
  if (!siteKey) return;
  const site = FL_SITES[siteKey];

  let config = FL_DEFAULT_CONFIG;
  let unlocks = {};
  let loaded = false; // redirects wait for stored config + unlocks; CSS hiding does not (fail closed)
  const style = document.createElement("style");
  style.id = "focuslock-style";

  function mountStyle() {
    const parent = document.head || document.documentElement;
    if (parent && style.parentNode !== parent) parent.appendChild(style);
  }

  // Loop guard: if the site keeps undoing a redirect, stop after 3 tries in 10s.
  function allowRedirect() {
    try {
      const now = Date.now();
      const recent = JSON.parse(sessionStorage.getItem("focuslock-redirects") || "[]").filter(t => now - t < 10000);
      if (recent.length >= 3) return false;
      recent.push(now);
      sessionStorage.setItem("focuslock-redirects", JSON.stringify(recent));
    } catch {}
    return true;
  }

  function render() {
    const path = location.pathname;
    const now = Date.now();
    let css = "";
    for (const opt of site.options) {
      if (!flIsHidden(config, unlocks, siteKey, opt.id, now)) continue;
      if (loaded && opt.routes && opt.routes.some(r => r.test(path)) && path !== site.safePath) {
        location.replace(site.safePath);
        return;
      }
      if (loaded && opt.redirect) {
        const to = opt.redirect(location, (id) => flIsHidden(config, unlocks, siteKey, id, now));
        if (to && allowRedirect()) { location.replace(to); return; }
      }
      if (opt.when && !(typeof opt.when === "function" ? opt.when(location) : opt.when.test(path))) continue;
      if (opt.css?.length) css += opt.css.join(",\n") + " { display: none !important; }\n";
      if (opt.rawCss) css += opt.rawCss + "\n";
    }
    if (style.textContent !== css) style.textContent = css;
    mountStyle();
  }

  render();
  chrome.storage.local.get(["config", "unlocks"], (s) => {
    if (s.config) config = s.config;
    unlocks = s.unlocks || {};
    loaded = true;
    render();
  });
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== "local") return;
    if (changes.config) config = changes.config.newValue || FL_DEFAULT_CONFIG;
    if (changes.unlocks) unlocks = changes.unlocks.newValue || {};
    render();
  });

  // SPA navigation + unlock expiry + style element being removed by the page.
  let lastPath = location.pathname;
  setInterval(() => {
    if (location.pathname !== lastPath) lastPath = location.pathname;
    render();
  }, 500);
})();
