#!/usr/bin/env bash
# Static checks (CI "lint" job). Tools that are missing locally are skipped
# with a warning; CI installs all of them.
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

rc=0
have() { command -v "$1" >/dev/null || { echo "WARN: $1 not installed; skipping" >&2; return 1; }; }
run() { echo "--- $*"; "$@" || rc=1; }

mapfile -t shell_files < <(
	{ git ls-files -co --exclude-standard 'scripts/*.sh' 'scripts/**/*.sh' 'images/**/*.sh'
	  git ls-files -co --exclude-standard lib/factory | while read -r f; do head -1 "$f" | grep -q bash && echo "$f"; done
	} | sort -u)
have shellcheck && run shellcheck -x "${shell_files[@]}"
have actionlint && run actionlint
have zizmor && run zizmor --min-severity medium .github/workflows

echo "--- python syntax"
run python3 -m py_compile scripts/*.py

echo "--- unit tests"
run python3 -I -m unittest discover -s tests

echo "--- CIS exception files"
# The build (exception) and the CIS gate (deploy-time) fail on rule ids that the
# SCAP datastream doesn't have.
awk '/^[[:space:]]*(#|$)/ { next }
	$1 !~ /^(exception|deploy-time)$/ || $2 !~ /^[A-Za-z0-9_.-]+$/ || NF < 3 {
		print FILENAME ":" FNR ": expected: <exception|deploy-time> <rule> <reason>"; bad = 1
	}
	END { exit bad }' images/base/cis-exceptions.txt images/roles/*/cis-exceptions.txt || rc=1

echo "--- role metadata"
finalize="RUN --mount=type=bind,from=factory,target=/run/factory bash /run/factory/finalize"
for r in images/roles/*/; do
	n=$(basename "$r")
	[[ $n == _* ]] && continue
	[[ -f $r/.containerignore ]] || { echo "$r: missing .containerignore"; rc=1; }
	[[ $(yq '.name' "$r/role.yaml") == "$n" ]] || { echo "$r/role.yaml: name must be '$n'"; rc=1; }
done
for f in images/base/Containerfile images/roles/*/Containerfile; do
	[[ $(grep -v '^\s*$' "$f" | tail -1) == "$finalize" ]] ||
		{ echo "$f: the LAST instruction must be: $finalize"; rc=1; }
done

echo "--- app images are embedded, not bound"
# bootc install can't copy a digest-pinned bound image (ADR 0008).
if git ls-files -c 'images/**/bound-images.d/*' | grep -q .; then
	echo "bound-images.d: pin the image in usr/share/bootc-factory/app-images.d/ instead"
	rc=1
fi
# Each .image unit must load a pinned app, under the one name that its cleanup
# relies on, and no .container may name a registry image: hosts can't pull any.
while read -r f; do
	app=$(basename "$f" .image)
	name=localhost/$app:embedded
	for line in "Image=oci:/usr/lib/containers-image-cache/$app:$name" "ImageTag=$name"; do
		grep -qxF "$line" "$f" || { echo "$f: needs $line"; rc=1; }
	done
	grep -qE "^[A-Z0-9_]+=[^:@]+/$app:[^:@]+@sha256:[0-9a-f]{64}\$" "${f%%/rootfs/*}"/rootfs/usr/share/bootc-factory/app-images.d/*.env ||
		{ echo "$f: no pin for $app in app-images.d"; rc=1; }
done < <(git ls-files -co --exclude-standard 'images/**/containers/systemd/*.image')
while read -r f; do
	for line in "Image=$(basename "$f" .container).image" Pull=never; do
		grep -qxF "$line" "$f" || { echo "$f: needs $line"; rc=1; }
	done
done < <(git ls-files -co --exclude-standard 'images/**/containers/systemd/*.container')
# finalize skips an app the base embedded, so a role must not replace base.env
# or pin the same app again.
while read -r f; do
	owner=$(basename "${f%%/rootfs/*}")
	[[ $(basename "$f") == "$owner.env" ]] || { echo "$f: must be named $owner.env"; rc=1; }
done < <(git ls-files -co --exclude-standard 'images/**/app-images.d/*')
for f in images/roles/*/rootfs/usr/share/bootc-factory/app-images.d/*.env; do
	[[ -f $f ]] || continue
	dup=$(sed -nE 's|^[A-Z0-9_]+=.*/([^/:]+):[^:]*@.*|\1|p' "$f" images/base/rootfs/usr/share/bootc-factory/app-images.d/base.env | sort | uniq -d)
	[[ -z $dup ]] || { echo "$f: $dup is pinned twice or already in the base"; rc=1; }
done

echo "--- JSON files"
# Tracked files, plus untracked ones that are non-empty regular files: the
# Claude Code sandbox puts placeholders (device nodes, empty files) at
# protected names such as .mcp.json while a command runs.
mapfile -t json_files < <(
	git ls-files -c '*.json'
	git ls-files -o --exclude-standard '*.json' | while read -r f; do [[ -f $f && -s $f ]] && echo "$f"; done
)
for f in "${json_files[@]}"; do run python3 -I -m json.tool "$f" >/dev/null; done

exit "$rc"
