#!/usr/bin/env bash
# release-tag-regexes.sh — the release tag shapes the cleanup scripts agree on.
#
# Source this file and match with an unquoted variable:
#
#   source "$SCRIPT_DIR/../shared/release-tag-regexes.sh"
#   if [[ "$tag" =~ $RELEASE_TAG_FINAL_RE ]]; then
#     prefix="${BASH_REMATCH[2]}"   # "" or e.g. "meta" / "monolith-java"
#     version="${BASH_REMATCH[3]}"  # X.Y.Z
#   fi
#
# One definition keeps the safety net (never delete a final release tag) in
# step with the categoriser. Every regex has the same groups: 2 = the
# optional pipeline prefix without its trailing dash, 3 = the X.Y.Z version.
# Matching is case-sensitive; callers must not enable nocasematch around it.

# The variables are used by the scripts that source this file, not here.
# shellcheck disable=SC2034

# Final release: "v1.0.0", "meta-v1.0.0", "monolith-java-v1.0.0"
RELEASE_TAG_FINAL_RE='^(([a-z][a-z0-9-]*)-)?v([0-9]+\.[0-9]+\.[0-9]+)$'
# Prerelease, no status suffix: "v1.0.0-rc.1", "meta-v1.0.0-rc.5"
RELEASE_TAG_PRERELEASE_RE='^(([a-z][a-z0-9-]*)-)?v([0-9]+\.[0-9]+\.[0-9]+)-[a-zA-Z0-9_]+\.[0-9]+$'
# Status tag on a prerelease: "v1.0.0-rc.5-qa-approved"
RELEASE_TAG_STATUS_RE='^(([a-z][a-z0-9-]*)-)?v([0-9]+\.[0-9]+\.[0-9]+)-[a-zA-Z0-9_]+\.[0-9]+-.+$'
