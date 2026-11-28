function promptLooksFingerprint(text) {
  var s = String(text || "").toLowerCase()
  return s.indexOf("finger") !== -1 || s.indexOf("fprint") !== -1 || s.indexOf("swipe") !== -1
}

function fingerprintConfiguredFromPamConfig(raw) {
  // Fingerprint is available whenever pam_fprintd appears anywhere in the auth
  // stack — it need not be the first module. A clamshell gate (pam_exec) may
  // legitimately precede it to skip fingerprint while the lid is closed.
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].replace(/^\s+|\s+$/g, "")
    if (!line || line.charAt(0) === "#") continue
    if (!line.match(/^auth\s+/)) continue
    if (line.indexOf("pam_fprintd.so") !== -1) return true
  }
  return false
}

function extractCommand(message) {
  var text = String(message || "")
  var match = text.match(/^Authentication is (?:needed|required) to run [`']([^`']+)[`'] as /i)
  return match ? match[1] : ""
}

function extractTargetUser(message) {
  var text = String(message || "")
  var match = text.match(/^Authentication is (?:needed|required) to run [`'][^`']+[`'] as (.+)$/i)
  return match ? match[1].replace(/\.$/, "") : ""
}

function authorizationLabel(message, tr) {
  var t = typeof tr === "function" ? tr : function(key, english) { return english }
  var text = String(message || "")
  var cmd = extractCommand(text)
  return cmd ? t("polkit.authorizeRunning", "Authorize running '%1'").replace("%1", cmd) : text
}

function pruneExpected(entries, nowMs, ttlMs) {
  var out = []
  var list = Array.isArray(entries) ? entries : []
  var limit = ttlMs || 60000
  for (var i = 0; i < list.length; i++) {
    var item = list[i]
    if (item && (nowMs - item.at) <= limit) out.push(item)
  }
  return out
}

function consumeExpectedLabel(entries, shortCmd, nowMs, ttlMs) {
  var kept = pruneExpected(entries, nowMs, ttlMs)
  var label = ""
  var remaining = []
  var matched = false
  for (var i = kept.length - 1; i >= 0; i--) {
    var item = kept[i]
    if (!matched && item.command === shortCmd) {
      label = item.label
      matched = true
    } else {
      remaining.unshift(item)
    }
  }
  return { label: label, entries: remaining }
}

if (typeof module !== "undefined") {
  module.exports = {
    promptLooksFingerprint: promptLooksFingerprint,
    fingerprintConfiguredFromPamConfig: fingerprintConfiguredFromPamConfig,
    extractCommand: extractCommand,
    extractTargetUser: extractTargetUser,
    authorizationLabel: authorizationLabel,
    pruneExpected: pruneExpected,
    consumeExpectedLabel: consumeExpectedLabel
  }
}
