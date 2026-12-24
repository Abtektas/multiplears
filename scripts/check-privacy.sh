#!/usr/bin/env bash
# Fails if tracked files or commits contain personal data that must not be published.
# With --release it also rejects links to private chats in files and commit messages.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

failed=0
report() {
    echo "Found $1:"
    echo "$2" | sed 's/^/  /'
    failed=1
}

search() {
    # git grep exits with 1 when nothing matches; anything above that is a real error.
    git grep -nIE -e "$1" -- . ':!scripts/check-privacy.sh' || [ $? -eq 1 ]
}

email='[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
allowed='@users\.noreply\.github\.com|noreply@github\.com|noreply@anthropic\.com'

hits=$(search "$email" | grep -vE "$allowed" || true)
[ -z "$hits" ] || report "email addresses in files" "$hits"

hits=$(search '/Users/[A-Za-z0-9._-]+|/home/[A-Za-z0-9._-]+')
[ -z "$hits" ] || report "home folder paths" "$hits"

hits=$(search '([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}')
[ -z "$hits" ] || report "hardware addresses" "$hits"

hits=$(search '-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|AKIA[0-9A-Z]{16}')
[ -z "$hits" ] || report "keys or tokens" "$hits"

hits=$(git log --format='%h %ae%n%h %ce' | sort -u | grep -vE "$allowed" || true)
[ -z "$hits" ] || report "commit identities that are not noreply addresses" "$hits"

hits=$(git log --format='%h %B' | grep -E "$email" | grep -vE "$allowed" || true)
[ -z "$hits" ] || report "email addresses in commit messages" "$hits"

if [ "${1:-}" = "--release" ]; then
    link='claude\.ai/(code|chat|share)/[A-Za-z]'
    hits=$(search "$link")
    [ -z "$hits" ] || report "private chat links in files" "$hits"
    hits=$(git log --format='%h %B' | grep -E "$link" || true)
    [ -z "$hits" ] || report "private chat links in commit messages" "$hits"
fi

[ "$failed" -eq 0 ] && echo "No personal data found."
exit "$failed"
