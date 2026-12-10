#!/usr/bin/env bash
# lib.sh — pure helpers for file-sonar-findings (no network), sourced by
# file.sh and by test.sh.
#
# A finding is one line: "<key> <severity> <rule> <path>[:<line>] <message>"
# (spaces in the path written as %20). The ticket body keeps these lines
# between the begin/end markers, so the next run can tell what changed.

BEGIN_MARK='<!-- sonar-findings:begin -->'
END_MARK='<!-- sonar-findings:end -->'

# jq without carriage returns in its output (jq on Windows writes CRLF);
# keeps jq's exit status (callers run with pipefail).
jq() { command jq "$@" | tr -d '\r'; }

# severity_rank <severity>: INFO 0 .. BLOCKER 4; prints nothing for an unknown one.
severity_rank() {
  case "${1^^}" in
    INFO) echo 0 ;; MINOR) echo 1 ;; MAJOR) echo 2 ;; CRITICAL) echo 3 ;; BLOCKER) echo 4 ;;
  esac
}

# render_title <template> <project-key>
render_title() {
  local t="$1"
  t="${t//\{project\}/$2}"
  printf '%s' "$t"
}

# findings_from_json <project-key> <min-severity>: reads api/issues/search
# pages (one JSON object per page, concatenated) on stdin and prints one
# finding line per issue at or above the floor, most severe first, then by
# path and line.
findings_from_json() {
  local floor
  floor="$(severity_rank "$2")"
  jq -r --arg p "$1" --argjson floor "${floor:-0}" '
    def rank: {"INFO":0,"MINOR":1,"MAJOR":2,"CRITICAL":3,"BLOCKER":4}[(. // "INFO") | ascii_upcase] // 0;
    .issues[]?
    | select((.severity | rank) >= $floor)
    | (if .component == $p then "(project)" else (.component | ltrimstr($p + ":")) end | gsub(" "; "%20")) as $path
    | [ (4 - (.severity | rank)), $path, (.line // 0),
        ([ .key, (.severity // "INFO" | ascii_upcase), .rule,
           ($path + (if .line then ":\(.line)" else "" end)),
           ((.message // "") | gsub("[\r\n\t]+"; " ") | gsub("```"; "'\'''\'''\''") | gsub("<!--"; "<! --")
             | if length > 200 then .[0:197] + "..." else . end)
         ] | join(" ")) ]
    | @json' \
  | jq -s -r 'sort_by(.[0], .[1], .[2]) | .[] | .[3]' | tr -d '\r'
}

# findings_from_body <body>: the finding lines a ticket body lists.
findings_from_body() {
  printf '%s\n' "$1" | tr -d '\r' | awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
    $0 == b { on = 1; next }
    $0 == e { on = 0; next }
    on && $0 !~ /^```/ && NF >= 4 { print }'
}

# diff_findings <previous-file> <current-file>: prints "new<TAB><line>" for
# each current finding the previous list lacks and "gone<TAB><line>" for each
# previous finding no longer there. A finding matches on its key; failing
# that (SonarCloud re-keys findings in a re-analysis) on rule and path:line;
# failing that (the line moved) on rule and path. Each line matches once.
diff_findings() {
  awk '
    function loc_path(l,   i) { i = match(l, /:[0-9]+$/); return i ? substr(l, 1, i - 1) : l }
    FILENAME == ARGV[1] { np++; pk[np] = $1; pr[np] = $3; pl[np] = $4; pp[np] = loc_path($4); pline[np] = $0; next }
              { nc++; ck[nc] = $1; cr[nc] = $3; cl[nc] = $4; cp[nc] = loc_path($4); cline[nc] = $0 }
    END {
      for (pass = 1; pass <= 3; pass++)
        for (c = 1; c <= nc; c++) {
          if (cm[c]) continue
          for (p = 1; p <= np; p++) {
            if (pm[p]) continue
            if ((pass == 1 && pk[p] == ck[c]) ||
                (pass == 2 && pr[p] == cr[c] && pl[p] == cl[c]) ||
                (pass == 3 && pr[p] == cr[c] && pp[p] == cp[c])) { cm[c] = 1; pm[p] = 1; break }
          }
        }
      for (c = 1; c <= nc; c++) if (!cm[c]) print "new\t" cline[c]
      for (p = 1; p <= np; p++) if (!pm[p]) print "gone\t" pline[p]
    }' "$1" "$2"
}

# iso_epoch <iso-8601 date>: seconds since the epoch; accepts SonarCloud's
# "2026-12-01T10:00:00+0100" as well as "+01:00" and "Z".
iso_epoch() {
  jq -rn --arg d "$1" '
    ($d[0:19] + "Z" | fromdateiso8601)
    - ($d[19:] | if . == "" or . == "Z" then 0
        else ((if .[0:1] == "-" then -1 else 1 end) * ((.[1:3] | tonumber) * 3600 + (.[-2:] | tonumber) * 60)) end)' | tr -d '\r'
}

# age_days <iso-8601 date> <now-epoch>: whole days between the two.
age_days() {
  local then_epoch
  then_epoch="$(iso_epoch "$1")" || return 1
  echo $(( ($2 - then_epoch) / 86400 ))
}

# counts <findings-file>: "<n> BLOCKER, <n> MAJOR ..." and the top rules.
counts() {
  awk '{ s[$2]++; r[$3]++ }
    END {
      n = split("BLOCKER CRITICAL MAJOR MINOR INFO", order, " "); out = ""
      for (i = 1; i <= n; i++) if (s[order[i]]) out = out (out ? ", " : "") s[order[i]] " " order[i]
      print "By severity: " out
      top = ""
      for (k = 0; k < 5; k++) {
        best = ""; bn = 0
        for (x in r) if (r[x] > bn || (r[x] == bn && x < best)) { best = x; bn = r[x] }
        if (!bn) break
        top = top (top ? ", " : "") best " (" bn ")"; delete r[best]
      }
      print "Top rules: " top
    }' "$1"
}
