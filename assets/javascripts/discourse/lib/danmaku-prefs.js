const STORAGE_KEY = "video-room:danmaku-prefs";

const DEFAULTS = {
  opacity: 100,
  speed: 100,
  area: 1,
  font: "medium",
  showScroll: true,
  showTop: true,
  showBottom: true,
  showColor: true,
  keyword: "",
  blockedUsers: [],
};

const FONT_SCALES = { small: 0.85, medium: 1, large: 1.2 };

export function loadDanmakuPrefs() {
  try {
    const raw = JSON.parse(localStorage.getItem(STORAGE_KEY) || "null");
    if (raw && typeof raw === "object") {
      const merged = { ...DEFAULTS, ...raw };
      merged.blockedUsers = Array.isArray(merged.blockedUsers)
        ? merged.blockedUsers.filter((name) => typeof name === "string")
        : [];
      return merged;
    }
  } catch {
    // 隐私模式 / 配额满 / 旧数据格式：回落到默认值
  }
  return { ...DEFAULTS };
}

export function saveDanmakuPrefs(prefs) {
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(prefs));
  } catch {
    // 写不进去只影响下次是否记住，不影响当前会话
  }
}

export function fontScaleOf(font) {
  return FONT_SCALES[font] || 1;
}

export function parseKeywords(text) {
  return String(text || "")
    .split(/[,，\s]+/)
    .map((word) => word.trim().toLowerCase())
    .filter(Boolean);
}

export function rowBlocked(row, prefs) {
  if (!row || !prefs) {
    return false;
  }
  const style = row.style || "scroll";
  if (style === "scroll" && prefs.showScroll === false) {
    return true;
  }
  if (style === "top" && prefs.showTop === false) {
    return true;
  }
  if (style === "bottom" && prefs.showBottom === false) {
    return true;
  }
  if (
    prefs.showColor === false &&
    row.color &&
    row.color.toLowerCase() !== "#ffffff"
  ) {
    return true;
  }
  if (
    row.username &&
    Array.isArray(prefs.blockedUsers) &&
    prefs.blockedUsers.includes(row.username)
  ) {
    return true;
  }
  const keywords = parseKeywords(prefs.keyword);
  if (keywords.length) {
    const body = String(row.body || "").toLowerCase();
    if (keywords.some((word) => body.includes(word))) {
      return true;
    }
  }
  return false;
}
