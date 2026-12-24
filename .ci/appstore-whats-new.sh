#!/bin/bash

# Prints "What's New in This Version" for the App Store: the titles of the pull requests merged since
# the previous version of this platform submitted for review, as in the "What's Changed" list of a GitHub release.
#
# Required: VERSION, GITHUB_REPOSITORY and GH_TOKEN, and the v${VERSION}-appstore tag on the remote.
# Optional: APPSTORE_PLATFORM (macos by default, ios or tvos); APPSTORE_WHATS_NEW, printed as is when set.
set -euo pipefail

# App Store Connect's limit for "What's New".
MAX_LENGTH=4000
DEFAULT="Bug fixes and improvements."

if [ -n "${APPSTORE_WHATS_NEW:-}" ]; then
	printf '%s\n' "${APPSTORE_WHATS_NEW}"
	exit 0
fi

# The workflow tags a version once a platform has submitted it. Without such a tag, GitHub compares with the latest release.
SUFFIX="appstore-submitted-${APPSTORE_PLATFORM:-macos}"
PREVIOUS_TAG=$(git tag --merged HEAD --list "v*-${SUFFIX}" --sort=-version:refname | awk -v current="v${VERSION}-${SUFFIX}" '$0 != current && !found { print; found = 1 }')

ARGS=(-f "tag_name=v${VERSION}-appstore")

if [ -n "${PREVIOUS_TAG}" ]; then
	ARGS+=(-f "previous_tag_name=${PREVIOUS_TAG}")
fi

# The text must not hold the release back: without GitHub's notes, the default one is printed.
if ! NOTES=$(gh api "repos/${GITHUB_REPOSITORY}/releases/generate-notes" "${ARGS[@]}" --jq .body); then
	echo "Warning: could not get the notes from GitHub, using the default text." >&2
	NOTES=""
fi

# "* <title> by @<author> in <url>" becomes "• <title>".
TITLES=$(sed -n -E 's/^\* (.*) by @[^ ]+ in https:.*$/• \1/p' <<<"${NOTES}")
# GitHub lists the oldest first: when too long, drop whole lines from the top to keep the newest changes.
TITLES=$(awk -v max="${MAX_LENGTH}" '{ line[NR] = $0 } END { for (first = NR; first > 0; first--) { total += length(line[first]) + 1; if (total > max) break } for (i = first + 1; i <= NR; i++) print line[i] }' <<<"${TITLES}")

printf '%s\n' "${TITLES:-${DEFAULT}}"
