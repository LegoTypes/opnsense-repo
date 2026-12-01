#!/usr/bin/env bash
# Copyright (C) 2026 cayossarian
# framework-current.sh
# Whether the pinned framework (repo.conf FRAMEWORK) is upstream master's: the four directories a
# package is built with, Mk/, Keywords/, Templates/ and Scripts/ (plugins.mk reads its includes from
# Mk/, SCRIPTSDIR and TEMPLATESDIR, and pkg create's keywords from PORTSDIR=the plugins tree), must
# have the same git tree at the pin as at opnsense/plugins master, and the pin must be an ancestor of
# master. Publish runs it in the review job and again in the sign job before the key is staged, and
# refuses on anything but exit 0; there is no override: upstream's change is adopted by moving
# FRAMEWORK in a reviewed commit first (README: The pinned framework). The canary runs it too, so a
# change that alters no package still says that publishing is blocked.
# master is read once, as a commit: every later answer is about that commit, never about whatever
# master is by then. Prints one line, "framework: the pin <pin> holds upstream master's Mk/, Keywords/,
# Templates/ and Scripts/ (master <commit>)", and exits 0; or prints one "framework: ..." line per
# reason and exits 1; or, when an answer cannot be read, one line naming it and exits 2 (the ERR trap
# too: never 0 without the line). Nothing read from GitHub reaches a line but checked hex and the four
# directory names.
# gh takes the token from GH_TOKEN.
set -eEuo pipefail
trap 'exit 2' ERR

here=$(cd "$(dirname "$0")" && pwd)
die() {
	echo "framework: $*"
	exit 2
}

[[ $# -eq 0 ]] || die "usage: framework-current.sh"
pin=$(sh "$here/repo.sh" framework) || die "cannot read the pinned framework (repo.conf FRAMEWORK)"
repo=opnsense/plugins
dirs=(Mk Keywords Templates Scripts)

# ghi <endpoint>: gh api -i, whose status line is the status (the exit code says only that it is not 2xx);
# sets code (three digits, or empty when there is no status line) and body
ghi() {
	local out first
	out=$(gh api -i "$1" 2>/dev/null) || true
	first=$(head -n 1 <<<"$out" | tr -d '\r')
	code=$(awk '$1 ~ /^HTTP/ && $2 ~ /^[0-9][0-9][0-9]$/ { print $2 }' <<<"$first")
	body=$(awk 'f { print } !f && /^\r?$/ { f = 1 }' <<<"$out")
}
hex40() { jq -r "$1 | strings | select(test(\"\\\\A[0-9a-f]{40}\\\\z\"))" <<<"$body" 2>/dev/null || true; }

# heads/master: the branch, never a tag that happens to be named master
ghi "repos/$repo/commits/heads/master"
[[ $code == 200 ]] || die "cannot read $repo master (HTTP ${code:-status missing})"
master=$(hex40 .sha)
[[ -n $master ]] || die "$repo master's commit is not 40 lower-case hex digits"

# trees <commit>: the root tree's entries for the four directories, "<dir> <tree sha>" per line
declare -A at=()
trees() {
	local c=$1 d t
	ghi "repos/$repo/git/trees/$c"
	[[ $code == 200 ]] || die "cannot read the tree of $repo $c (HTTP ${code:-status missing})"
	[[ $(jq -r '.truncated' <<<"$body" 2>/dev/null) == false ]] ||
		die "the tree of $repo $c is not complete (truncated is not false)"
	for d in "${dirs[@]}"; do
		t=$(hex40 "[.tree[]? | select(.path == \"$d\" and .type == \"tree\") | .sha] | if length == 1 then .[0] else null end")
		[[ -n $t ]] || die "the tree of $repo $c has no single $d/ tree"
		at[$c/$d]=$t
	done
}
trees "$pin"
trees "$master"

stale=0
for d in "${dirs[@]}"; do
	if [[ ${at[$pin/$d]} != "${at[$master/$d]}" ]]; then
		echo "framework: upstream master $master has moved $d/ past the pin $pin; move FRAMEWORK first (README: The pinned framework)"
		stale=1
	fi
done

# the pin must be an ancestor of master: ahead (master is past it) or identical
ghi "repos/$repo/compare/$pin...$master?per_page=1"
[[ $code == 200 ]] || die "cannot compare the pin $pin with $repo master $master (HTTP ${code:-status missing})"
st=$(jq -r '.status | strings | select(test("\\A[a-z]+\\z"))' <<<"$body" 2>/dev/null) || st=''
case $st in
ahead | identical) ;;
'') die "the compare of the pin $pin with $repo master $master has no plain status" ;;
*)
	echo "framework: the pin $pin is not an ancestor of upstream master $master (compare says $st)"
	stale=1
	;;
esac

((stale == 0)) || exit 1
echo "framework: the pin $pin holds upstream master's Mk/, Keywords/, Templates/ and Scripts/ (master $master)"
