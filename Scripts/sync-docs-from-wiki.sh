#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "${SCRIPT_DIR}/common.sh"

REMOTE_URL="$(git -C "${PROJECT_ROOT}" config --get remote.origin.url || true)"

echo "🔄 Synchronizing documentation from wiki to GitHub Pages..."

if [[ ! -d "${WIKI_DIR}" ]]; then
  echo "❌ Error: wiki directory not found: ${WIKI_DIR}" >&2
  exit 1
fi

if [[ ! -d "${DOCS_DIR}" ]]; then
  echo "❌ Error: docs directory not found: ${DOCS_DIR}" >&2
  exit 1
fi

# Function to convert wiki markdown to docs markdown
convert_wiki_to_docs() {
  local wiki_file="$1"
  local docs_file="$2"
  local title="$3"
  local nav_order="${4:-}"
  
  echo "  📄 Converting ${wiki_file} → ${docs_file}"
  
  # Create frontmatter
  {
    echo "---"
    echo "layout: default"
    echo "title: ${title}"
    if [[ -n "${nav_order}" ]]; then
      echo "nav_order: ${nav_order}"
    fi
    echo "---"
    echo ""
  } > "${docs_file}"
  
  # Convert wiki content to docs format
  sed \
    -e 's|Resources/CakedAppIcon\.png|{{ "/assets/images/CakedAppIcon.png" \| relative_url }}|g' \
    "${wiki_file}" >> "${docs_file}"

  # Wiki pages carry bilingual content in .lang-fr / .lang-en elements;
  # append the shared include that shows the right one based on browser language.
  if grep -q 'class="lang-fr"' "${docs_file}" && grep -q 'class="lang-en"' "${docs_file}"; then
    echo "" >> "${docs_file}"
    echo '{% include lang-toggle.html %}' >> "${docs_file}"
  fi
}

# Convert individual pages
echo "📝 Converting wiki pages to docs format..."

# User Guide (nav_order: 1)
if [[ -f "${WIKI_DIR}/user-guide.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/user-guide.md" "${DOCS_DIR}/user-guide.md" "User Guide" "1"
fi

# Getting Started (nav_order: 2)
if [[ -f "${WIKI_DIR}/getting-started.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/getting-started.md" "${DOCS_DIR}/getting-started.md" "Getting Started" "2"
fi

# Architecture (nav_order: 3)
if [[ -f "${WIKI_DIR}/architecture.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/architecture.md" "${DOCS_DIR}/architecture.md" "Architecture" "3"
fi

# Development (nav_order: 4)
if [[ -f "${WIKI_DIR}/development.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/development.md" "${DOCS_DIR}/development.md" "Development" "4"
fi

# Command Summary (nav_order: 5)
if [[ -f "${WIKI_DIR}/command-summary.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/command-summary.md" "${DOCS_DIR}/command-summary.md" "Command Summary" "5"
fi

# Troubleshooting (nav_order: 6)
if [[ -f "${WIKI_DIR}/troubleshooting.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/troubleshooting.md" "${DOCS_DIR}/troubleshooting.md" "Troubleshooting" "6"
fi

# FAQ (nav_order: 7)
if [[ -f "${WIKI_DIR}/faq.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/faq.md" "${DOCS_DIR}/faq.md" "FAQ" "7"
fi

# Release Notes (nav_order: 8)
if [[ -f "${WIKI_DIR}/release-notes.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/release-notes.md" "${DOCS_DIR}/release-notes.md" "Release Notes" "8"
fi

# Cheat Sheet (nav_order: 9)
if [[ -f "${WIKI_DIR}/cheat-sheet.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/cheat-sheet.md" "${DOCS_DIR}/cheat-sheet.md" "Cheat Sheet" "9"
fi

# Compose (nav_order: 10)
if [[ -f "${WIKI_DIR}/compose.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/compose.md" "${DOCS_DIR}/compose.md" "Compose" "10"
fi

# Sandbox (nav_order: 11)
if [[ -f "${WIKI_DIR}/sandbox.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/sandbox.md" "${DOCS_DIR}/sandbox.md" "Sandbox" "11"
fi

# .cakerenv environments (nav_order: 12)
if [[ -f "${WIKI_DIR}/cakerenv.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/cakerenv.md" "${DOCS_DIR}/cakerenv.md" "Environments (.cakerenv)" "12"
fi

# IMDS (nav_order: 13)
if [[ -f "${WIKI_DIR}/imds.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/imds.md" "${DOCS_DIR}/imds.md" "IMDS" "13"
fi

# Provisioning & Recording (nav_order: 14)
if [[ -f "${WIKI_DIR}/provisioning.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/provisioning.md" "${DOCS_DIR}/provisioning.md" "Provisioning & Recording" "14"
fi

# Seamless windows (nav_order: 15)
if [[ -f "${WIKI_DIR}/seamless-windows.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/seamless-windows.md" "${DOCS_DIR}/seamless-windows.md" "Seamless windows" "15"
fi

# Privacy Policy (nav_order: 99)
if [[ -f "${WIKI_DIR}/privacy-policy.md" ]]; then
  convert_wiki_to_docs "${WIKI_DIR}/privacy-policy.md" "${DOCS_DIR}/privacy-policy.md" "Privacy Policy / Politique de confidentialité" "99"
fi

# Update main index page from wiki Home
if [[ -f "${WIKI_DIR}/home.md" ]]; then
  echo "  📄 Updating home page from wiki home.md"

  # Create updated index.md
  {
    echo "---"
    echo "layout: default"
    echo "title: Home"
    echo "nav_order: 1"
    echo "---"
    echo ""
    echo "# Caker"
    echo ""
    echo "![Caker App Icon]({{ '/assets/images/CakedAppIcon.png' | relative_url }}){: width=\"192\" }"
    echo ""
    echo "[![Build](https://github.com/${GITHUB_REPOSITORY}/actions/workflows/release.yaml/badge.svg)](https://github.com/${GITHUB_REPOSITORY}/actions/workflows/release.yaml)"
    echo "[![Publish Wiki](https://github.com/${GITHUB_REPOSITORY}/actions/workflows/publish-wiki.yaml/badge.svg?branch=main)](https://github.com/${GITHUB_REPOSITORY}/actions/workflows/publish-wiki.yaml)"
    echo "[![Documentation](https://img.shields.io/badge/docs-GitHub%20Pages-blue)](https://caker.aldunelabs.com)"
    echo "[![License: AGPL v3](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](https://github.com/${GITHUB_REPOSITORY}/blob/main/LICENSE)"
    echo ""

    # Add the full bilingual body from wiki Home
    cat "${WIKI_DIR}/home.md"

    if grep -q 'class="lang-fr"' "${WIKI_DIR}/home.md" && grep -q 'class="lang-en"' "${WIKI_DIR}/home.md"; then
      echo ""
      echo '{% include lang-toggle.html %}'
    fi

  } > "${DOCS_DIR}/index.md"
fi

echo "✅ Wiki to docs synchronization completed!"
echo ""
echo "📋 Updated files:"
find "${DOCS_DIR}" -name "*.md" -type f | sort | while read -r file; do
  echo "  • ${file#${PROJECT_ROOT}/}"
done

echo ""
echo "💡 Next steps:"
echo "  1. Review the changes: git diff"
echo "  2. Commit the updates: git add docs/ && git commit -m 'docs: sync from wiki'"
echo "  3. Push to update GitHub Pages: git push"