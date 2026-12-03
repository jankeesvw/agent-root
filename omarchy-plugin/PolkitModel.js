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

function parseAnsiPalette(raw) {
  var out = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var m = lines[i].match(/^\s*(color(?:[0-9]|1[0-5])|foreground|background|accent|muted|red)\s*=\s*["']?(#[0-9A-Fa-f]{6})/)
    if (m) out[m[1]] = m[2]
  }
  return out
}

function parseZshStyleSpec(spec) {
  var result = { fg: "", bold: false, italic: false, underline: false }
  var parts = String(spec || "").split(",")
  for (var i = 0; i < parts.length; i++) {
    var part = parts[i].replace(/^\s+|\s+$/g, "")
    if (!part || part === "none") continue
    if (part === "bold") result.bold = true
    else if (part === "italic") result.italic = true
    else if (part === "underline") result.underline = true
    else if (part.indexOf("fg=") === 0) {
      var val = part.slice(3)
      if (/^#[0-9A-Fa-f]{6}$/.test(val)) result.fg = val
    }
  }
  return result
}

function parseZshHighlightStyles(raw) {
  var out = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].replace(/^\s+|\s+$/g, "")
    if (!line || line.charAt(0) === "#") continue
    var m = line.match(/^ZSH_HIGHLIGHT_STYLES\[([A-Za-z0-9_-]+)\]=["']([^"']*)["']/)
    if (m) out[m[1]] = parseZshStyleSpec(m[2])
  }
  return out
}

function escapeHtml(text) {
  return String(text || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")
}

function safeHex(value, fallback) {
  var s = String(value || "")
  if (/^#[0-9A-Fa-f]{6}$/.test(s)) return s
  return fallback || ""
}

function styleSpan(style, text) {
  var escaped = escapeHtml(text)
  if (!escaped) return ""
  var st = style || {}
  var inner = escaped
  if (st.bold) inner = "<b>" + inner + "</b>"
  if (st.italic) inner = "<i>" + inner + "</i>"
  if (st.underline) inner = "<u>" + inner + "</u>"
  var hex = safeHex(st.fg, "")
  return hex ? ('<font color="' + hex + '">' + inner + "</font>") : inner
}

function fallbackStyle(hex, opts) {
  var o = opts || {}
  return {
    fg: safeHex(hex, ""),
    bold: !!o.bold,
    italic: !!o.italic,
    underline: !!o.underline
  }
}

function resolveZshStyle(zshStyles, key, fallback) {
  if (zshStyles && zshStyles[key]) return zshStyles[key]
  return fallback
}

function renderPath(word, pathStyle) {
  return styleSpan(pathStyle, word)
}

function tokenizeShell(line) {
  var tokens = []
  var s = String(line || "")
  var i = 0
  var n = s.length
  while (i < n) {
    var ch = s.charAt(i)
    if (ch === " " || ch === "\t" || ch === "\n") {
      var wsStart = i
      while (i < n && (s.charAt(i) === " " || s.charAt(i) === "\t" || s.charAt(i) === "\n")) i++
      tokens.push({ type: "ws", text: s.slice(wsStart, i) })
      continue
    }
    if (ch === "'" || ch === '"') {
      var q = ch
      var qStart = i
      var closed = false
      i++
      while (i < n) {
        if (s.charAt(i) === "\\" && q === '"' && i + 1 < n) {
          i += 2
          continue
        }
        if (s.charAt(i) === q) {
          i++
          closed = true
          break
        }
        i++
      }
      tokens.push({ type: q === "'" ? "squote" : "dquote", closed: closed, text: s.slice(qStart, i) })
      continue
    }
    var opMatch = s.slice(i).match(/^(&&|\|\||>>|<<|2>&1|[|;&<>])/)
    if (opMatch) {
      var isRedir = /^(>>|<<|2>&1|[<>])$/.test(opMatch[1])
      tokens.push({ type: isRedir ? "redir" : "sep", text: opMatch[1] })
      i += opMatch[1].length
      continue
    }
    var wStart = i
    while (i < n) {
      var c = s.charAt(i)
      if (c === " " || c === "\t" || c === "\n" || c === "|" || c === ";" || c === "&" || c === "<" || c === ">") break
      if (c === "'" || c === '"') {
        var iq = c
        i++
        while (i < n) {
          if (s.charAt(i) === "\\" && iq === '"' && i + 1 < n) { i += 2; continue }
          if (s.charAt(i) === iq) { i++; break }
          i++
        }
        continue
      }
      i++
    }
    tokens.push({ type: "word", text: s.slice(wStart, i) })
  }
  return tokens
}

function highlightCommand(command, palette, zshStyles) {
  var p = palette || {}
  var z = zshStyles || {}

  var stCommand = resolveZshStyle(z, "command", fallbackStyle(p.string || p.command))
  var stSingleOpt = resolveZshStyle(z, "single-hyphen-option", fallbackStyle(p.flag))
  var stDoubleOpt = resolveZshStyle(z, "double-hyphen-option", fallbackStyle(p.flag))
  var stSQuote = resolveZshStyle(z, "single-quoted-argument", fallbackStyle(p.flag))
  var stSQuoteUnclosed = resolveZshStyle(z, "single-quoted-argument-unclosed", fallbackStyle(p.danger))
  var stDQuote = resolveZshStyle(z, "double-quoted-argument", fallbackStyle(p.flag))
  var stDQuoteUnclosed = resolveZshStyle(z, "double-quoted-argument-unclosed", fallbackStyle(p.danger))
  var stSep = resolveZshStyle(z, "redirection", fallbackStyle(p.foreground))
  var stRedir = resolveZshStyle(z, "redirection", fallbackStyle(p.foreground))
  var rawPath = resolveZshStyle(z, "path", fallbackStyle(p.foreground))
  var stPath = { fg: rawPath.fg, bold: rawPath.bold, italic: rawPath.italic, underline: false }
  var stAssign = resolveZshStyle(z, "assign", fallbackStyle(p.foreground))
  var stUnknown = resolveZshStyle(z, "unknown-token", fallbackStyle(p.danger))
  var stDefault = resolveZshStyle(z, "default", fallbackStyle(p.foreground))

  var tokens = tokenizeShell(command)
  var out = []
  var expectCmd = true

  for (var i = 0; i < tokens.length; i++) {
    var tok = tokens[i]
    if (tok.type === "ws") {
      out.push(escapeHtml(tok.text))
      continue
    }
    if (tok.type === "sep") {
      out.push(styleSpan(stSep, tok.text))
      expectCmd = true
      continue
    }
    if (tok.type === "redir") {
      out.push(styleSpan(stRedir, tok.text))
      continue
    }
    if (tok.type === "squote") {
      out.push(styleSpan(tok.closed ? stSQuote : stSQuoteUnclosed, tok.text))
      expectCmd = false
      continue
    }
    if (tok.type === "dquote") {
      out.push(styleSpan(tok.closed ? stDQuote : stDQuoteUnclosed, tok.text))
      expectCmd = false
      continue
    }

    var word = tok.text
    if (word === "...") {
      out.push(styleSpan(stUnknown, word))
      continue
    }

    if (expectCmd) {
      if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(word)) {
        out.push(styleSpan(stAssign, word))
        continue
      }
      out.push(styleSpan(stCommand, word))
      expectCmd = false
      continue
    }

    if (word.indexOf("--") === 0 && word.length > 2) {
      var eqIdx = word.indexOf("=")
      if (eqIdx > 0) {
        var val = word.slice(eqIdx + 1)
        out.push(
          styleSpan(stDoubleOpt, word.slice(0, eqIdx + 1)) +
          (val.indexOf("/") !== -1 ? renderPath(val, stPath) : styleSpan(stDefault, val))
        )
      } else {
        out.push(styleSpan(stDoubleOpt, word))
      }
      continue
    }

    if (word.charAt(0) === "-" && word.length > 1) {
      out.push(styleSpan(stSingleOpt, word))
      continue
    }

    if (word.charAt(0) === "/" || word.indexOf("./") === 0 || word.indexOf("../") === 0 || word.indexOf("~/") === 0) {
      out.push(renderPath(word, stPath))
      continue
    }

    out.push(styleSpan(stDefault, word))
  }

  return out.join("")
}

if (typeof module !== "undefined") {
  module.exports = {
    promptLooksFingerprint: promptLooksFingerprint,
    fingerprintConfiguredFromPamConfig: fingerprintConfiguredFromPamConfig,
    extractCommand: extractCommand,
    extractTargetUser: extractTargetUser,
    authorizationLabel: authorizationLabel,
    pruneExpected: pruneExpected,
    consumeExpectedLabel: consumeExpectedLabel,
    parseAnsiPalette: parseAnsiPalette,
    parseZshHighlightStyles: parseZshHighlightStyles,
    escapeHtml: escapeHtml,
    highlightCommand: highlightCommand
  }
}
