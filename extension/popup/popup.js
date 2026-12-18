const PASSAGES = [
  "I am choosing to open this on purpose, not out of habit, and I will close it when the timer ends.",
  "The feed is designed to keep me scrolling; I only need one specific thing and then I am done.",
  "Nothing I miss in the next ten minutes will matter tomorrow, but my attention right now does.",
  "If I am bored, tired or avoiding something, scrolling will not fix that; I will name it first.",
  "I am unlocking this for a reason I could say out loud, and it will lock itself again soon.",
];

let state = { config: FL_DEFAULT_CONFIG, unlocks: {}, guard: null };
let challengeKey = null;

const $ = (s, el = document) => el.querySelector(s);
const fmt = (ms) => { const s = Math.max(0, Math.ceil(ms / 1000)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; };
const unlockCfg = () => ({ ...FL_DEFAULT_CONFIG.unlock, ...(state.config.unlock || {}) });
const delayFor = (key) => { const u = unlockCfg(); const d = u.delayOverrides?.[key]; return typeof d === "number" && d >= 0 ? d : u.delayMinutes; };
const fmtWait = (min) => min <= 0 ? "no wait" : min < 1 ? `${Math.round(min * 60)}s wait` : `${min} min wait`;

async function load() {
  const s = await chrome.storage.local.get(["config", "unlocks", "guard"]);
  state.config = s.config || FL_DEFAULT_CONFIG;
  state.unlocks = s.unlocks || {};
  state.guard = s.guard || null;
  render();
}

async function saveUnlocks() { await chrome.storage.local.set({ unlocks: state.unlocks }); }

async function requestUnlock(key) {
  const u = unlockCfg();
  const now = Date.now();
  state.unlocks[key] = {
    state: "pending",
    createdAt: now,
    readyAt: now + delayFor(key) * 60000,
    challenge: u.typing ? PASSAGES[Math.floor(Math.random() * PASSAGES.length)] : null,
  };
  await saveUnlocks();
  render();
}

async function activate(key) {
  const u = unlockCfg();
  const minutes = Math.min(u.durationMinutes, u.maxDurationMinutes || u.durationMinutes);
  state.unlocks[key] = { state: "active", expiresAt: Date.now() + minutes * 60000 };
  await saveUnlocks();
  challengeKey = null;
  render();
}

async function cancel(key) {
  delete state.unlocks[key];
  if (challengeKey === key) challengeKey = null;
  await saveUnlocks();
  render();
}

function renderGuard() {
  const g = state.guard;
  const el = $("#guard");
  if (g?.connected) {
    const d = g.daemon;
    let text = "Guard connected";
    if (d?.blocked) text += " · sites blocked (recovering)";
    else if (d && !d.armed) text += " · daemon arming";
    if (g.configError) text += ` · config error: ${g.configError}`;
    el.textContent = text;
    el.className = "guard ok";
  } else {
    el.textContent = "Guard not connected: using built-in defaults (everything hidden)";
    el.className = "guard bad";
  }
}

function renderChallenge() {
  const box = $("#challenge");
  const u = challengeKey && state.unlocks[challengeKey];
  if (!u || u.state !== "pending" || Date.now() < u.readyAt) { box.hidden = true; return; }
  const [siteKey, optId] = challengeKey.split(".");
  const opt = FL_SITES[siteKey].options.find(o => o.id === optId);
  if (box.hidden) {
    $(".ch-title", box).textContent = `Unlock ${FL_SITES[siteKey].label}: ${opt.label} for ${unlockCfg().durationMinutes} min`;
    $(".ch-text", box).textContent = u.challenge;
    $("textarea", box).value = "";
    $(".ch-error", box).textContent = "";
    box.hidden = false;
    $("textarea", box).focus();
  }
}

function optionRow(siteKey, opt, now) {
  const key = `${siteKey}.${opt.id}`;
  const mode = flOptionMode(state.config, siteKey, opt.id);
  const u = state.unlocks[key];
  const row = document.createElement("div");
  row.className = "opt";
  const left = document.createElement("div");
  left.innerHTML = `<div></div><div class="state"></div>`;
  left.firstChild.textContent = opt.label;
  const st = left.lastChild;
  const btn = document.createElement("button");

  if (mode === "show") {
    st.textContent = "Not hidden (config)";
  } else if (mode === "lock") {
    st.textContent = "Locked by config";
    btn.textContent = "Locked"; btn.disabled = true; btn.className = "secondary";
  } else if (u?.state === "active" && u.expiresAt > now) {
    st.textContent = `Shown, re-hides in ${fmt(u.expiresAt - now)}`; st.classList.add("active");
    btn.textContent = "Hide now"; btn.className = "secondary";
    btn.onclick = () => cancel(key);
  } else if (u?.state === "pending") {
    if (now < u.readyAt) {
      st.textContent = `Cooling down: ${fmt(u.readyAt - now)}`;
      btn.textContent = "Cancel"; btn.className = "secondary";
      btn.onclick = () => cancel(key);
    } else {
      st.textContent = "Ready to confirm";
      btn.textContent = u.challenge ? "Type to unlock" : "Unlock";
      btn.onclick = () => { if (u.challenge) { challengeKey = key; $("#challenge").hidden = true; render(); } else activate(key); };
    }
  } else {
    st.textContent = `Hidden · ${fmtWait(delayFor(key))}`;
    btn.textContent = "Unlock…";
    btn.onclick = () => requestUnlock(key);
  }
  row.append(left);
  if (mode !== "show") row.append(btn);
  return row;
}

function render() {
  renderGuard();
  renderChallenge();
  const now = Date.now();
  const main = $("#sites");
  const open = new Set([...main.querySelectorAll("details[open]")].map(d => d.dataset.site));
  if (!main.children.length) {
    // open the current tab's site by default
    chrome.tabs?.query({ active: true, currentWindow: true }, (tabs) => {
      try { const k = flSiteForHost(new URL(tabs[0].url).hostname); if (k) { open.add(k); const d = main.querySelector(`[data-site="${k}"]`); if (d) d.open = true; } } catch {}
    });
  }
  main.textContent = "";
  for (const [siteKey, site] of Object.entries(FL_SITES)) {
    const det = document.createElement("details");
    det.dataset.site = siteKey;
    det.open = open.has(siteKey);
    const hidden = site.options.filter(o => flIsHidden(state.config, state.unlocks, siteKey, o.id, now)).length;
    det.innerHTML = `<summary><span></span><span class="count"></span></summary>`;
    det.querySelector("summary span").textContent = site.label;
    det.querySelector(".count").textContent = `${hidden}/${site.options.length} hidden`;
    for (const opt of site.options) det.append(optionRow(siteKey, opt, now));
    main.append(det);
  }
  const u = unlockCfg();
  $("#footer").textContent = `Unlock: wait${u.typing ? " + typing" : ""}, then shown for ${u.durationMinutes} min. Change in config.json (needs sudo).`;
}

const ta = $("#challenge textarea");
ta.addEventListener("paste", (e) => e.preventDefault());
ta.addEventListener("drop", (e) => e.preventDefault());
$(".ch-cancel").onclick = () => { if (challengeKey) cancel(challengeKey); };
$(".ch-confirm").onclick = () => {
  const u = state.unlocks[challengeKey];
  const norm = (s) => s.trim().replace(/\s+/g, " ");
  if (u && norm(ta.value) === norm(u.challenge)) activate(challengeKey);
  else $(".ch-error").textContent = "Doesn't match. Type it exactly.";
};

chrome.storage.onChanged.addListener((c, area) => { if (area === "local") load(); });
setInterval(render, 1000); // countdowns; the challenge textarea is outside the re-rendered list
load();
