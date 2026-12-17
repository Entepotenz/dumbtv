#!/usr/bin/env bash
# Runs on the HOST before the container is created. Resolves the effective
# global git config for this workspace (including `includeIf "gitdir:..."`
# profiles, which cannot match inside the container) and writes a flattened
# copy that the container uses via GIT_CONFIG_GLOBAL.
#
# Only allowlisted keys are copied: the output lives in the (container-writable)
# workspace, so anything that may carry secrets, host paths or host commands
# (credential.*, http.*, url.*, include*, core.sshcommand, gpg.program,
# *.textconv, filter.*, ...) is skipped.
set -o errexit
set -o pipefail
set -o nounset
if [[ "${TRACE-0}" == "1" ]]; then set -o xtrace; fi

umask 077

# Don't let the caller's environment redirect which repository/config is read.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES \
	GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

die() {
	echo "initializeCommand: $*" >&2
	exit 1
}

[[ $# -le 1 ]] || die "usage: $0 [workspace-folder]"

workspace="${1:-$PWD}"
[[ -d "$workspace" ]] || die "workspace '$workspace' is not a directory"
workspace="$(cd -P -- "$workspace" && pwd -P)"

devcontainer_dir="$workspace/.devcontainer"
out_dir="$devcontainer_dir/.generated"
out_file="$out_dir/gitconfig"

# Refuse symlinks so the host never writes outside the workspace.
[[ -d "$devcontainer_dir" && ! -L "$devcontainer_dir" ]] ||
	die "'$devcontainer_dir' must be a real directory"
if [[ -e "$out_dir" || -L "$out_dir" ]]; then
	[[ -d "$out_dir" && ! -L "$out_dir" ]] || die "'$out_dir' must be a real directory"
else
	mkdir -- "$out_dir"
fi
if [[ -e "$out_file" || -L "$out_file" ]]; then
	[[ -f "$out_file" && ! -L "$out_file" ]] || die "'$out_file' must be a regular file"
fi

tmp_file="$(mktemp "$out_dir/gitconfig.XXXXXX")"
trap 'rm -f -- "$tmp_file"' EXIT

# Keys are reported by git with section and variable names lowercased.
is_allowed() {
	case "$1" in
	user.name | user.email | user.signingkey | \
		gpg.format | commit.gpgsign | tag.gpgsign | tag.forcesignannotated | \
		core.autocrlf | core.eol | core.whitespace | core.quotepath | \
		init.defaultbranch | \
		pull.* | push.default | push.autosetupremote | push.followtags | \
		fetch.prune | fetch.prunetags | fetch.fsckobjects | \
		rebase.autosquash | rebase.autostash | rebase.updaterefs | \
		merge.conflictstyle | merge.ff | rerere.enabled | \
		diff.algorithm | diff.colormoved | diff.renames | diff.mnemonicprefix | \
		branch.sort | tag.sort | column.ui | help.autocorrect | color.* | \
		protocol.allow | protocol.*.allow | transfer.fsckobjects | receive.fsckobjects | \
		alias.*)
		return 0
		;;
	esac
	return 1
}

skipped=""
while IFS= read -r -d '' entry; do
	key="${entry%%$'\n'*}"
	if [[ "$entry" == *$'\n'* ]]; then
		value="${entry#*$'\n'}"
	else
		# Valueless boolean (e.g. "[core] foo" without "=").
		value="true"
	fi
	if ! is_allowed "$key"; then
		skipped+="$key"$'\n'
		continue
	fi
	git config --file "$tmp_file" --add "$key" "$value"
done < <(git -C "$workspace" config --global --list --includes -z)

mv -f -- "$tmp_file" "$out_file"
trap - EXIT

if [[ -n "$skipped" ]]; then
	echo "Skipped non-allowlisted git config keys: $(printf '%s' "$skipped" | sort -u | paste -s -d ' ' -)" >&2
fi
echo "Generated $out_file for $(git config --file "$out_file" --get user.email || echo '<no user.email>')"
