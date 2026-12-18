// Site definitions shared by the content script, background and popup.
// Each option hides CSS selectors and/or redirects routes while it is "on".
// `routes` send matching paths to the site's safePath; `redirect(location)` returns a specific URL.
// `when` limits CSS to matching pathnames (SPA route changes are tracked).
// Selectors were checked against live pages on 2026-11-18; sites change their DOM,
// so expect to touch these occasionally.

const GRAYSCALE = { id: "grayscale", label: "Grayscale", rawCss: "html { filter: grayscale(1) !important; }" };

function flIgRegularHome(loc) {
  return loc.pathname === "/" && new URLSearchParams(loc.search).get("variant") !== "following";
}

const FL_SITES = {
  instagram: {
    label: "Instagram",
    hosts: ["instagram.com"],
    safePath: "/direct/inbox/",
    options: [
      // While "forYou" is on, the regular home page never shows its posts:
      //  - Stories hidden  -> home is sent to the Following feed (followed accounts only; it has no Stories tray).
      //  - Stories visible -> home stays put so the tray can be used, with its posts hidden.
      // `redirect(location, isHidden)` returns a URL to go to, or null. `when` may be a regex on the path or a function.
      { id: "forYou", label: "For-you feed (forces Following)",
        redirect: (loc, isHidden) => flIgRegularHome(loc) && isHidden("stories") ? "/?variant=following" : null,
        when: (loc) => flIgRegularHome(loc), css: ["main article", "main [data-visualcompletion='loading-state']"] },
      { id: "feed", label: "Following feed", when: (loc) => loc.pathname === "/" && !flIgRegularHome(loc),
        css: ["main article", "main [data-visualcompletion='loading-state']"] },
      { id: "stories", label: "Stories", css: ["[data-pagelet='story_tray']"] },
      { id: "reels", label: "Reels", css: ["div:has(> span > div > a[href='/reels/'])", "a[href='/reels/']"], routes: [/^\/reels?\//] },
      { id: "explore", label: "Explore", css: ["div:has(> span > div > a[href='/explore/'])", "a[href='/explore/']"], routes: [/^\/explore\//] },
      { id: "suggestions", label: "Suggested accounts", css: ["div:has(> div > a[href='/explore/people/'])"] },
      GRAYSCALE,
    ],
  },
  youtube: {
    label: "YouTube",
    hosts: ["youtube.com"],
    safePath: "/feed/subscriptions",
    options: [
      { id: "home", label: "Home feed", css: ["ytd-browse[page-subtype='home'] #contents", "ytd-browse[page-subtype='home'] #header"] },
      { id: "shorts", label: "Shorts", css: [
          "ytd-reel-shelf-renderer", "ytd-rich-shelf-renderer[is-shorts]", "grid-shelf-view-model",
          "ytd-guide-entry-renderer:has(a[title='Shorts'])", "ytd-mini-guide-entry-renderer:has(a[title='Shorts'])",
          "yt-chip-cloud-chip-renderer:has([title='Shorts'])"],
        routes: [/^\/shorts\//] },
      { id: "related", label: "Recommendations next to videos", css: ["#related", "ytd-watch-next-secondary-results-renderer", ".ytp-endscreen-content", ".ytp-ce-element", ".ytp-autonav-endscreen-upnext-container"] },
      { id: "comments", label: "Comments", css: ["ytd-comments#comments"] },
      GRAYSCALE,
    ],
  },
  x: {
    label: "X / Twitter",
    hosts: ["x.com", "twitter.com"],
    safePath: "/notifications",
    options: [
      { id: "timeline", label: "Home timeline", when: /^\/home\/?$/, css: ["[data-testid='primaryColumn'] section"] },
      { id: "trends", label: "Trends / What's happening", css: ["[data-testid='sidebarColumn'] section:has([data-testid='trend'])", "[aria-label='Timeline: Trending now']"] },
      { id: "whoToFollow", label: "Who to follow", css: ["[data-testid='sidebarColumn'] aside", "aside[aria-label='Who to follow']"] },
      { id: "explore", label: "Explore", css: ["a[href='/explore']"], routes: [/^\/explore/] },
      GRAYSCALE,
    ],
  },
  reddit: {
    label: "Reddit",
    hosts: ["reddit.com"],
    safePath: "/message/inbox/",
    options: [
      { id: "feed", label: "Home / Popular / All feeds", when: /^\/($|\?|best|hot|new|top|rising|r\/(popular|all)\/?)/, css: ["shreddit-feed", "main"] },
      { id: "sidebar", label: "Sidebar recommendations", css: ["#right-sidebar-container", "recent-posts"] },
      GRAYSCALE,
    ],
  },
  linkedin: {
    label: "LinkedIn",
    hosts: ["linkedin.com"],
    safePath: "/messaging/",
    options: [
      // /feed/ redirects to /feed/foryou/; /feed/update/... is a single shared post, keep it.
      { id: "feed", label: "Feed", when: /^\/feed(\/(?!update)|$)/, css: ["main"] },
      { id: "news", label: "News sidebar", css: ["#feed-news-module", "aside[aria-label='Aside']"] },
      GRAYSCALE,
    ],
  },
  facebook: {
    label: "Facebook",
    hosts: ["facebook.com"],
    safePath: "/messages/",
    options: [
      { id: "feed", label: "News feed + stories", when: /^\/(\?.*)?$/, css: ["[role='main']"] },
      { id: "reels", label: "Reels & Watch", css: ["a[href*='/reel/']", "a[href$='/watch/']", "a[href*='/reels/']"], routes: [/^\/(reel|reels|watch)\//] },
      GRAYSCALE,
    ],
  },
};

// Defaults used when the native guard is not connected (fail closed: everything hidden).
const FL_DEFAULT_CONFIG = {
  // delayOverrides: per-item wait in minutes, keyed "site.option"; other items use delayMinutes.
  unlock: { delayMinutes: 2, typing: false, durationMinutes: 15, maxDurationMinutes: 30, delayOverrides: { "instagram.stories": 0.5, "instagram.feed": 0.5 } },
  sites: Object.fromEntries(Object.entries(FL_SITES).map(([k, s]) => [k, Object.fromEntries(s.options.map(o => [o.id, "hide"]))])),
};


function flSiteForHost(hostname) {
  for (const [key, site] of Object.entries(FL_SITES)) {
    if (site.hosts.some(h => hostname === h || hostname.endsWith("." + h))) return key;
  }
  return null;
}

// "hide"  = hidden, can be temporarily unlocked from the popup
// "lock"  = hidden, no unlock from the popup (edit config.json with sudo)
// "show"  = not hidden
function flOptionMode(config, siteKey, optId) {
  const v = config?.sites?.[siteKey]?.[optId];
  return v === "show" || v === "lock" ? v : "hide";
}

function flIsHidden(config, unlocks, siteKey, optId, now = Date.now()) {
  const mode = flOptionMode(config, siteKey, optId);
  if (mode === "show") return false;
  if (mode === "lock") return true;
  const u = unlocks?.[`${siteKey}.${optId}`];
  return !(u && u.state === "active" && u.expiresAt > now);
}
