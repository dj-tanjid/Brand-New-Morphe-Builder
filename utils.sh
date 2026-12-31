#!/usr/bin/env bash

MODULE_TEMPLATE_DIR="module"
CWD=$(pwd)
TEMP_DIR="temp"
BIN_DIR="bin"
BUILD_DIR="build"
# Prioritized source list: APKMirror -> Uptodown -> GitHub -> Direct override -> Archive
DL_SRCS=("apkmirror" "uptodown" "github" "direct" "archive")

if [ "${GITHUB_TOKEN-}" ]; then GH_HEADER="Authorization: token ${GITHUB_TOKEN}"; else GH_HEADER=; fi
NEXT_VER_CODE=${NEXT_VER_CODE:-$(date +'%Y%m%d')}
OS=$(uname -o)

DEF_PATCHES_SRC="github:MorpheApp/morphe-patches"
DEF_CLI_SRC="github:MorpheApp/morphe-desktop"

toml_prep() {
	if [ ! -f "$1" ]; then return 1; fi
	if [ "${1##*.}" == toml ]; then
		__TOML__=$($TOML --output json --file "$1" .)
	elif [ "${1##*.}" == json ]; then
		__TOML__=$(cat "$1")
	else abort "config extension not supported"; fi
}
toml_get_table_names() { jq -r -e 'to_entries[] | select(.value | type == "object") | .key' <<<"$__TOML__"; }
toml_get_table_main() { jq -r -e 'to_entries | map(select(.value | type != "object")) | from_entries' <<<"$__TOML__"; }
toml_get_table() { jq -r -e ".\"${1}\"" <<<"$__TOML__"; }
toml_get() {
	local op quote_placeholder=$'\001'
	op=$(jq -r ".\"${2}\" | if type == \"array\" then join(\" \") else . end | values" <<<"$1" 2>/dev/null)
	if [[ -n "$op" && "$op" != "null" ]]; then
		op=$(echo "$op" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
		op=${op//\\\'/$quote_placeholder}
		op=${op//"''"/$quote_placeholder}
		op=${op//"'"/'"'}
		op=${op//$quote_placeholder/$'\''}
		echo "$op"
	else return 1; fi
}

pr() { echo -e "\033[0;32m[+] ${1}\033[0m"; }
epr() {
	echo >&2 -e "\033[0;31m[-] ${1}\033[0m"
	if [ -n "${GITHUB_REPOSITORY:-}" ]; then echo >&2 -e "::error::utils.sh [-] ${1}\n"; fi
}
wpr() {
	echo >&2 -e "\033[0;33m[!] ${1}\033[0m"
	if [ -n "${GITHUB_REPOSITORY:-}" ]; then echo >&2 -e "::warning::utils.sh [!] ${1}\n"; fi
}

_clean_tmp() {
	rm -rf ./${TEMP_DIR}/*tmp.* ./${TEMP_DIR}/*tmp_* ./${TEMP_DIR}/*/*tmp.* ./${TEMP_DIR}/*-temporary-files ./*-temporary-files ./${TEMP_DIR}/patches_cl_map.tsv ./${TEMP_DIR}/apkeep_tmp.* ./${TEMP_DIR}/dup_libs.* ./${TEMP_DIR}/apkpure_vc.*
}

abort() {
	epr "ABORT: ${1-}"
	_clean_tmp
	trap - SIGTERM SIGINT EXIT
	kill -9 -- -$$ 2>/dev/null
	exit 1
}

java() {
	if [ "${JAVA_HOME_21_X64-}" ]; then
		env -i JAVA_HOME="$JAVA_HOME_21_X64" "$JAVA_HOME_21_X64"/bin/java --enable-native-access=ALL-UNNAMED "$@"
	else
		env -i java --enable-native-access=ALL-UNNAMED "$@"
	fi
}

get_prebuilts() {
	local cli_src=${1:-$DEF_CLI_SRC} cli_ver=${2:-latest}
	local patches_src=${3:-$DEF_PATCHES_SRC} patches_ver=${4:-latest}

	read -r -a p_src_arr <<< "$(echo "$patches_src" | tr ',' ' ')"
	read -r -a p_ver_arr <<< "$(echo "$patches_ver" | tr ',' ' ')"

	local collected_patch_files=()

	for i in "${!p_src_arr[@]}"; do
		local raw_p_src="${p_src_arr[$i]}"
		local p_ver="${p_ver_arr[$i]:-${p_ver_arr[0]:-latest}}"

		local host="github"
		local clean_src="$raw_p_src"
		if [[ "$raw_p_src" =~ ^gitlab:(.+) ]]; then
			host="gitlab"
			clean_src="${BASH_REMATCH[1]}"
		elif [[ "$raw_p_src" =~ ^github:(.+) ]]; then
			host="github"
			clean_src="${BASH_REMATCH[1]}"
		fi

		local org="${clean_src%/*}"
		local dir="${TEMP_DIR}/${clean_src,,}-rv"
		[[ -d "$dir" ]] || mkdir -p "$dir"

		pr "Getting prebuilts (${clean_src})" >&2

		local name_ver="*"
		if [[ "$p_ver" != "latest" ]]; then
			name_ver="$p_ver"
		fi

		local file=""
		file=$(find "$dir" -maxdepth 1 -name "*patches-${name_ver#v}.*" -type f 2>/dev/null)
		if [[ -n "$file" ]]; then
			if [ "$p_ver" = "latest" ]; then
				file=$(grep -v '/[^/]*dev[^/]*$' <<<"$file" | head -1)
			else
				file=$(grep "/[^/]*${p_ver#v}[^/]*\$" <<<"$file" | head -1)
			fi
		fi

		local grab_cl=true
		if [[ -z "$file" ]]; then
			local resp="" matches="" asset="" name="" tag_name=""
			if [ "$host" = "gitlab" ]; then
				local project_enc="${clean_src//\//%2F}"
				local gl_rel="https://gitlab.com/api/v4/projects/${project_enc}/releases"
				if [[ "$p_ver" == "dev" ]]; then
					resp=$(gl_req "$gl_rel" -) || return 1
					p_ver=$(jq -e -r '.[].tag_name' <<<"$resp" | get_highest_ver) || return 1
				fi
				if [[ "$p_ver" == "latest" ]]; then
					resp=$(gl_req "${gl_rel}/permalink/latest" -) || return 1
				else
					resp=$(gl_req "${gl_rel}/${p_ver}" -) || return 1
				fi
				tag_name=$(jq -r '.tag_name // empty' <<<"$resp") || return 1
				matches=$(jq -e '.assets.links // [] | map(select(.name | (endswith("asc") or endswith("json")) | not))' <<<"$resp" 2>/dev/null || jq -e '.assets // []' <<<"$resp") || return 1
			else
				local gh_rel="https://api.github.com/repos/${clean_src}/releases"
				if [[ "$p_ver" == "dev" ]]; then
					resp=$(gh_req "$gh_rel" -) || return 1
					p_ver=$(jq -e -r '.[] | .tag_name' <<<"$resp" | get_highest_ver) || return 1
				fi
				if [[ "$p_ver" == "latest" ]]; then
					gh_rel+="/latest"
				else
					gh_rel+="/tags/${p_ver}"
				fi
				resp=$(gh_req "$gh_rel" -) || return 1
				tag_name=$(jq -r '.tag_name' <<<"$resp") || return 1
				matches=$(jq -e '.assets | map(select(.name | (endswith("asc") or endswith("json")) | not))' <<<"$resp") || return 1
			fi

			# Patch bundles must be .mpp files; ignore checksum and other release assets.
			matches=$(jq -e 'map(select(.name | endswith(".mpp")))' <<<"$matches") || return 1

			if [[ "$(jq 'length' <<<"$matches")" -gt 1 ]]; then
				local matches_new
				matches_new=$(jq -e -r 'map(select(.name | contains("-dev") | not))' <<<"$matches" 2>/dev/null)
				if [[ "$(jq 'length' <<<"$matches_new")" -eq 1 ]]; then
					matches=$matches_new
				fi
			fi

			if [[ "$(jq 'length' <<<"$matches")" -eq 0 ]]; then
				epr "No patch asset was found for ${raw_p_src}"
				return 1
			elif [[ "$(jq 'length' <<<"$matches")" -gt 1 ]]; then
				wpr "More than 1 patch asset was found for ${raw_p_src}. Falling back to the first one found..."
			fi

			asset=$(jq -r ".[0]" <<<"$matches")
			name=$(jq -r '.name' <<<"$asset")

			if [[ ! "$name" =~ [0-9] ]]; then
				local name_only="${name%.*}"
				local name_ext="${name##*.}"
				name="${name_only}-${tag_name#v}.${name_ext}"
			fi

			file="${dir}/${name}"

			if [ "$host" = "gitlab" ]; then
				local direct_url raw_url
				direct_url=$(jq -r '.direct_asset_url // empty' <<<"$asset")
				raw_url=$(jq -r '.url // empty' <<<"$asset")
				gl_dl "$file" "$project_enc" "$direct_url" "$raw_url" || return 1
			else
				local url
				url=$(jq -r '.url' <<<"$asset")
				gh_dl "$file" >&2 "$url" || return 1
			fi
		else
			grab_cl=false
			name=$(basename "$file")
			local v_extracted
			v_extracted=$(grep -oE '[0-9]+(\.[0-9]+)+(-[a-zA-Z0-9.]+)?' <<<"$name" | head -1 || true)
			if [[ -n "$v_extracted" ]]; then
				tag_name="v${v_extracted#v}"
			else
				tag_name=$(cut -d'-' -f2- <<<"$name")
				tag_name=v${tag_name%.*}
			fi
		fi

		local cl_str=""
		if [ "$host" = "gitlab" ]; then
			cl_str="⚙️ » Patches: \`${clean_src}/${name}\` ([Changelog](https://gitlab.com/${clean_src}/-/releases/${tag_name}))"
		else
			cl_str="⚙️ » Patches: \`${clean_src}/${name}\` ([Changelog](https://github.com/${clean_src}/releases/tag/${tag_name}))"
		fi
		if ! grep -qF "${file}|" "${TEMP_DIR}/patches_cl_map.tsv" 2>/dev/null; then
			printf '%s|%s\n' "$file" "$cl_str" >>"${TEMP_DIR}/patches_cl_map.tsv"
		fi

		if [[ "${REMOVE_RV_INTEGRATIONS_CHECKS:-}" == true ]]; then
			local extensions_ext
			extensions_ext=$(unzip -l "${file}" "extensions/shared.*" 2>/dev/null | grep -o "shared\..*") || true
			extensions_ext="${extensions_ext#*.}"
			if [[ -n "$extensions_ext" ]]; then
				if ! (
					mkdir -p "${file}-zip" || return 1
					unzip -qo "${file}" -d "${file}-zip" || return 1
					java -cp "${BIN_DIR}/paccer.jar:${BIN_DIR}/dexlib2.jar" com.jhc.Main "${file}-zip/extensions/shared.${extensions_ext}" "${file}-zip/extensions/shared-patched.${extensions_ext}" || return 1
					mv -f "${file}-zip/extensions/shared-patched.${extensions_ext}" "${file}-zip/extensions/shared.${extensions_ext}" || return 1
					rm "${file}" || return 1
					cd "${file}-zip" || abort
					zip -0rq "${CWD}/${file}" . || return 1
				) >&2; then
					echo >&2 "Patching revanced-integrations failed"
				fi
				rm -rf "${file}-zip" || :
			fi
		fi

		collected_patch_files+=("$file")
	done

	# Fetch CLI
	local cli_host="github"
	local clean_cli="$cli_src"
	if [[ "$cli_src" =~ ^gitlab:(.+) ]]; then
		cli_host="gitlab"
		clean_cli="${BASH_REMATCH[1]}"
	elif [[ "$cli_src" =~ ^github:(.+) ]]; then
		cli_host="github"
		clean_cli="${BASH_REMATCH[1]}"
	fi

	local cli_org="${clean_cli%/*}"
	local cli_dir="${TEMP_DIR}/${cli_org,,}-rv"
	[[ -d "$cli_dir" ]] || mkdir -p "$cli_dir"

	local cli_name_ver="*"
	if [[ "$cli_ver" != "latest" ]]; then
		cli_name_ver="$cli_ver"
	fi

	local cli_file=""
	cli_file=$(find "$cli_dir" -maxdepth 1 -name "*cli-${cli_name_ver#v}*.jar" -o -name "*desktop-${cli_name_ver#v}*.jar" -type f 2>/dev/null)
	if [[ -n "$cli_file" ]]; then
		if [ "$cli_ver" = "latest" ]; then
			cli_file=$(grep -v '/[^/]*dev[^/]*$' <<<"$cli_file" | head -1)
		else
			cli_file=$(grep "/[^/]*${cli_ver#v}[^/]*\$" <<<"$cli_file" | head -1)
		fi
	fi

	if [[ -z "$cli_file" ]]; then
		local resp="" matches="" asset="" name="" tag_name=""
		if [ "$cli_host" = "gitlab" ]; then
			local project_enc="${clean_cli//\//%2F}"
			local gl_rel="https://gitlab.com/api/v4/projects/${project_enc}/releases"
			if [[ "$cli_ver" == "dev" ]]; then
				resp=$(gl_req "$gl_rel" -) || return 1
				cli_ver=$(jq -e -r '.[].tag_name' <<<"$resp" | get_highest_ver) || return 1
			fi
			if [[ "$cli_ver" == "latest" ]]; then
				resp=$(gl_req "${gl_rel}/permalink/latest" -) || return 1
			else
				resp=$(gl_req "${gl_rel}/${cli_ver}" -) || return 1
			fi
			tag_name=$(jq -r '.tag_name // empty' <<<"$resp") || return 1
			matches=$(jq -e '.assets.links // [] | map(select(.name | (endswith("asc") or endswith("json")) | not))' <<<"$resp" 2>/dev/null || jq -e '.assets // []' <<<"$resp") || return 1
		else
			local gh_rel="https://api.github.com/repos/${clean_cli}/releases"
			if [[ "$cli_ver" == "dev" ]]; then
				resp=$(gh_req "$gh_rel" -) || return 1
				cli_ver=$(jq -e -r '.[] | .tag_name' <<<"$resp" | get_highest_ver) || return 1
			fi
			if [[ "$cli_ver" == "latest" ]]; then
				gh_rel+="/latest"
			else
				gh_rel+="/tags/${cli_ver}"
			fi
			resp=$(gh_req "$gh_rel" -) || return 1
			tag_name=$(jq -r '.tag_name' <<<"$resp") || return 1
			matches=$(jq -e '.assets | map(select(.name | (endswith("asc") or endswith("json")) | not))' <<<"$resp") || return 1
		fi

		if [[ "$(jq 'length' <<<"$matches")" -gt 1 ]]; then
			local matches_new
			matches_new=$(jq -e -r 'map(select(.name | contains("-dev") | not))' <<<"$matches" 2>/dev/null)
			if [[ "$(jq 'length' <<<"$matches_new")" -eq 1 ]]; then
				matches=$matches_new
			fi
		fi

		if [[ "$(jq 'length' <<<"$matches")" -eq 0 ]]; then
			epr "No CLI asset was found for ${cli_src}"
			return 1
		elif [[ "$(jq 'length' <<<"$matches")" -gt 1 ]]; then
			wpr "More than 1 CLI asset was found for ${cli_src}. Falling back to the first one found..."
		fi

		asset=$(jq -r ".[0]" <<<"$matches")
		name=$(jq -r '.name' <<<"$asset")

		if [[ ! "$name" =~ [0-9] ]]; then
			local name_only="${name%.*}"
			local name_ext="${name##*.}"
			name="${name_only}-${tag_name#v}.${name_ext}"
		fi

		cli_file="${cli_dir}/${name}"

		if [ "$cli_host" = "gitlab" ]; then
			local direct_url raw_url
			direct_url=$(jq -r '.direct_asset_url // empty' <<<"$asset")
			raw_url=$(jq -r '.url // empty' <<<"$asset")
			gl_dl "$cli_file" "$project_enc" "$direct_url" "$raw_url" || return 1
		else
			local url
			url=$(jq -r '.url' <<<"$asset")
			gh_dl "$cli_file" >&2 "$url" || return 1
		fi
	else
		name=$(basename "$cli_file")
	fi

	if ! grep -qF "CLI: \`${cli_org}/${name}\`" "${TEMP_DIR}/cli_changelog.md" 2>/dev/null; then
		echo "⚙️ » CLI: \`${cli_org}/${name}\`" >>"${TEMP_DIR}/cli_changelog.md"
	fi

	echo "${collected_patch_files[*]} ${cli_file}"
}

set_prebuilts() {
	APKSIGNER="${BIN_DIR}/apksigner.jar"
	local arch
	arch=$(uname -m)
	if [ "$arch" = aarch64 ]; then arch=arm64; elif [ "${arch:0:5}" = "armv7" ]; then arch=arm; fi
	HTMLQ="${BIN_DIR}/htmlq/htmlq-${arch}"
	AAPT2="${BIN_DIR}/aapt2/aapt2-${arch}"
	TOML="${BIN_DIR}/toml/tq-${arch}"
}

config_update() {
	if [ ! -f build.md ]; then abort "build.md not available"; fi
	declare -A sources
	: >"$TEMP_DIR"/skipped
	local upped=()
	local prcfg=false
	for table_name in $(toml_get_table_names); do
		if [ -z "$table_name" ]; then continue; fi
		t=$(toml_get_table "$table_name")
		enabled=$(toml_get "$t" enabled) || enabled=true
		if [ "$enabled" = "false" ]; then continue; fi

		PATCHES_SRC=$(toml_get "$t" patches-source) || PATCHES_SRC=$DEF_PATCHES_SRC
		PATCHES_VER=$(toml_get "$t" patches-version) || PATCHES_VER=$DEF_PATCHES_VER

		read -r -a p_src_arr <<< "$(echo "$PATCHES_SRC" | tr ',' ' ')"
		read -r -a p_ver_arr <<< "$(echo "$PATCHES_VER" | tr ',' ' ')"

		for i in "${!p_src_arr[@]}"; do
			local raw_src="${p_src_arr[$i]}"
			local p_ver="${p_ver_arr[$i]:-${p_ver_arr[0]:-latest}}"

			local host="github"
			local clean_src="$raw_src"
			if [[ "$raw_src" =~ ^gitlab:(.+) ]]; then
				host="gitlab"
				clean_src="${BASH_REMATCH[1]}"
			elif [[ "$raw_src" =~ ^github:(.+) ]]; then
				host="github"
				clean_src="${BASH_REMATCH[1]}"
			fi
			local org="${clean_src%/*}"

			if [[ -v sources["$raw_src/$p_ver"] ]]; then
				if [ "${sources["$raw_src/$p_ver"]}" = 1 ]; then upped+=("$table_name"); fi
			else
				sources["$raw_src/$p_ver"]=0
				local resp="" rel_json="" matches="" last_patches="" tag_name=""
				local target_ver="$p_ver"

				if [ "$host" = "gitlab" ]; then
					local project_enc="${clean_src//\//%2F}"
					local gl_rel="https://gitlab.com/api/v4/projects/${project_enc}/releases"
					if [ "$target_ver" = "dev" ]; then
						resp=$(gl_req "$gl_rel" -) || continue
						target_ver=$(jq -e -r '.[].tag_name' <<<"$resp" | get_highest_ver) || continue
					fi
					if [ "$target_ver" = "latest" ]; then
						rel_json=$(gl_req "$gl_rel/permalink/latest" -) || continue
					else
						rel_json=$(gl_req "$gl_rel/${target_ver}" -) || continue
					fi
					tag_name=$(jq -r '.tag_name // empty' <<<"$rel_json") || continue
					matches=$(jq -e '.assets.links // [] | map(select(.name | endswith(".mpp")))' <<<"$rel_json" 2>/dev/null) || matches="[]"
					if [[ "$(jq 'length' <<<"$matches")" -eq 0 ]]; then
						matches=$(jq -e '.assets.links // [] | map(select(.name | (endswith("asc") or endswith("json")) | not))' <<<"$rel_json" 2>/dev/null || jq -e '.assets // []' <<<"$rel_json") || continue
					fi
				else
					local rv_rel="https://api.github.com/repos/${clean_src}/releases"
					if [ "$target_ver" = "dev" ]; then
						resp=$(gh_req "$rv_rel" -) || continue
						target_ver=$(jq -e -r '.[].tag_name' <<<"$resp" | get_highest_ver) || continue
					fi
					if [ "$target_ver" = "latest" ]; then
						rel_json=$(gh_req "$rv_rel/latest" -) || continue
					else
						rel_json=$(gh_req "$rv_rel/tags/${target_ver}" -) || continue
					fi
					tag_name=$(jq -r '.tag_name // empty' <<<"$rel_json") || continue
					matches=$(jq -e '.assets // [] | map(select(.name | endswith(".mpp")))' <<<"$rel_json" 2>/dev/null) || matches="[]"
					if [[ "$(jq 'length' <<<"$matches")" -eq 0 ]]; then
						matches=$(jq -e '.assets // [] | map(select(.name | (endswith("asc") or endswith("json")) | not))' <<<"$rel_json" 2>/dev/null) || continue
					fi
				fi

				if [[ "$(jq 'length' <<<"$matches")" -gt 1 ]]; then
					local matches_new
					matches_new=$(jq -e 'map(select(.name | contains("-dev") | not))' <<<"$matches" 2>/dev/null) || matches_new="[]"
					if [[ "$(jq 'length' <<<"$matches_new")" -eq 1 ]]; then
						matches=$matches_new
					fi
				fi

				last_patches=$(jq -r '.[0].name // empty' <<<"$matches")

				if [ -n "$last_patches" ]; then
					if [[ ! "$last_patches" =~ [0-9] ]]; then
						local name_only="${last_patches%.*}"
						local name_ext="${last_patches##*.}"
						last_patches="${name_only}-${tag_name#v}.${name_ext}"
					fi

					if ! OP=$(grep -F "/${last_patches}\`" build.md 2>/dev/null | grep -Fi "${clean_src}/"); then
						sources["$raw_src/$p_ver"]=1
						prcfg=true
						upped+=("$table_name")
					else
						local skipped_line="${OP%%$'\n'*}"
						skipped_line=$(sed -E 's/^[[:space:]>]+//; s/[[:space:]]+$//' <<<"$skipped_line")
						if [ ! -s "$TEMP_DIR"/skipped ]; then
							echo "> ${skipped_line}" >>"$TEMP_DIR"/skipped
						else
							echo " ${skipped_line}" >>"$TEMP_DIR"/skipped
						fi
					fi
				fi
			fi
		done
	done

	if [ "$prcfg" = true ]; then
		local query=""
		for table in "${upped[@]}"; do
			if [ -n "$query" ]; then query+=" or "; fi
			query+=".key == \"$table\""
		done
		jq "to_entries | map(select(${query} or (.value | type != \"object\"))) | from_entries" <<<"$__TOML__"
	fi
}

_req() {
	local ip="$1" op="$2"
	shift 2
	local dlp="$op"
	if [ "$op" != - ]; then
		if [ -f "$op" ]; then return; fi
		dlp="$(dirname "$op")/tmp.$(basename "$op")"
		if [ -f "$dlp" ]; then
			while [ -f "$dlp" ]; do sleep 1; done
			return
		fi
	fi
	ip=$(echo "$ip" | xargs)

	if ! curl -L --connect-timeout 20 --retry 3 --retry-delay 4 -b "$TEMP_DIR/cookie.txt" -c "$TEMP_DIR/cookie.txt" --fail -s -S "$@" "$ip" -o "$dlp"; then
		epr "Request failed: $ip"
		if [ "$dlp" != - ]; then rm -f "$dlp"; fi
		return 1
	fi
	if [ "$dlp" != - ]; then
		mv -f "$dlp" "$op"
	fi
}

req() { _req "$1" "$2" -H "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"; }
gh_req() { _req "$1" "$2" -H "$GH_HEADER"; }
gh_dl() {
	if [ ! -f "$1" ]; then
		pr "Getting '$1' from '$2'"
		_req "$2" "$1" -H "$GH_HEADER" -H "Accept: application/octet-stream"
	fi
}
gl_req() {
	if [[ -n "${GITLAB_TOKEN:-}" ]]; then
		_req "$1" "$2" -H "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" -H "PRIVATE-TOKEN: ${GITLAB_TOKEN}"
	else
		req "$1" "$2"
	fi
}
gl_dl() {
	local dest=$1 project_enc=$2 direct_url=${3:-} raw_url=${4:-}
	if [ -f "$dest" ]; then return 0; fi

	local candidates=()
	local u rewritten
	for u in "$raw_url" "$direct_url"; do
		[[ -z "$u" || "$u" == "null" ]] && continue
		if [[ "$u" =~ ^https://gitlab\.com/.+/-/packages/generic/(.+)$ ]]; then
			rewritten="https://gitlab.com/api/v4/projects/${project_enc}/packages/generic/${BASH_REMATCH[1]}"
			if ! isoneof "$rewritten" "${candidates[@]}"; then
				candidates+=("$rewritten")
			fi
		elif [[ "$u" == *"/api/v4/projects/"* ]]; then
			if ! isoneof "$u" "${candidates[@]}"; then
				candidates+=("$u")
			fi
		fi
	done
	for u in "$direct_url" "$raw_url"; do
		[[ -z "$u" || "$u" == "null" ]] && continue
		if ! isoneof "$u" "${candidates[@]}"; then
			candidates+=("$u")
		fi
	done

	for u in "${candidates[@]}"; do
		pr "Getting '$dest' from '$u'" >&2
		if gl_req "$u" "$dest"; then
			# Reject HTML login/error pages returned with HTTP 200 on web routes
			if head -c 512 "$dest" 2>/dev/null | grep -qiE '<!doctype[[:space:]]+html|<html'; then
				wpr "GitLab returned an HTML page instead of binary asset from '$u'; trying next URL..."
				rm -f "$dest"
				continue
			fi
			return 0
		fi
	done
	return 1
}

log() { echo -e "$1  " >>"build.md"; }

get_highest_ver() {
	local vers m
	vers=$(tee)
	m=$(head -1 <<<"$vers")
	if ! semver_validate "$m"; then 
		echo "$m"
	else 
		sort -s -t- -k1,1Vr <<<"$vers" 2>/dev/null | { head -1; cat >/dev/null 2>&1; } || true
	fi
}

semver_validate() {
	local a="${1%-*}"
	local a="${a#v}"
	local ac="${a//[.0-9]/}"
	[[ ${#ac} -eq 0 ]]
}

export __TARGET_VERSION_CODE__=""
export __TARGET_VERSION__=""

get_patch_last_supported_ver() {
	local list_patches=$1 pkg_name=$2 inc_sel=${3:-} is_experimental=${4:-false} arch=${5:-arm64-v8a}
	local op
	export __TARGET_VERSION_CODE__=""
	export __TARGET_VERSION__=""

	local arch_key="ARM64_V8A"
	if [[ "$arch" == "arm-v7a" ]]; then arch_key="ARMEABI_V7A"
	elif [[ "$arch" == "x86" ]]; then arch_key="X86"
	elif [[ "$arch" == "x86_64" ]]; then arch_key="X86_64"; fi

	if [[ -n "$inc_sel" ]]; then
		if ! op=$(awk '{$1=$1}1' <<<"$list_patches"); then
			epr "list-patches: '$op'"
			return 1
		fi
		local ver vers="" NL=$'\n'
		while IFS= read -r line; do
			line="${line:1:${#line}-2}"
			ver=$(sed -n "/^Name: $line\$/,/^\$/p" <<<"$op" | sed -n "/^Compatible versions:\$/,/^\$/p" | tail -n +2 | grep -E '^[0-9]' || true)
			if [[ -n "$ver" ]]; then
				vers=${vers}${ver}${NL}
			fi
		done <<<"$(list_args "$inc_sel")"
		vers=$(awk '{$1=$1}1' <<<"$vers")
		if [[ -n "$vers" ]]; then
			local best_ver=$(get_highest_ver <<<"$vers" || true)
			if [[ -n "$best_ver" && "$best_ver" =~ ^[0-9] ]]; then
				if [[ "$best_ver" =~ $arch_key=([0-9]+) ]]; then
					export __TARGET_VERSION_CODE__="${BASH_REMATCH[1]}"
				fi
				local clean_ver="${best_ver%%[\[:]*}"
				clean_ver=$(sed -E 's/-(all|arm64-v8a|armeabi-v7a|arm-v7a|x86_64|x86)$//I' <<<"$clean_ver")
				export __TARGET_VERSION__=$(echo "${clean_ver}" | tr -d '[:space:]')
				return 0
			fi
		fi
	fi

	if ! op=$(patches_list_versions "${args[cli]}" "${args[ptjar]}" "$pkg_name" "$is_experimental"); then
		return 1
	fi
	op=$(sed -n '/Most common compatible versions:/,$p' <<<"$op" | sed '1d' | awk '{$1=$1}1' | grep -E '^[0-9]' || true)
	if [[ -z "$op" || "$op" == "Any" ]]; then
		return 0
	fi

	pcount=$(head -1 <<<"$op") pcount=${pcount#*(} pcount=${pcount% *}
	if [[ -z "$pcount" ]]; then
		if grep -Fq "$pkg_name" <<<"$list_patches"; then
			return 0
		else
			abort "No patches found for '$pkg_name' in patches '${args[ptjar]}'"
		fi
	fi
	local best_ver=$(grep -F "($pcount patch" <<<"$op" | sed 's/ (.* patch.*//' | get_highest_ver || true)
	if [[ -n "$best_ver" && "$best_ver" =~ ^[0-9] ]]; then
		if [[ "$best_ver" =~ $arch_key=([0-9]+) ]]; then
			export __TARGET_VERSION_CODE__="${BASH_REMATCH[1]}"
		fi
		local clean_ver="${best_ver%%[\[:]*}"
		clean_ver=$(sed -E 's/-(all|arm64-v8a|armeabi-v7a|arm-v7a|x86_64|x86)$//I' <<<"$clean_ver")
		export __TARGET_VERSION__=$(echo "${clean_ver}" | tr -d '[:space:]')
		return 0
	fi
	return 0
}

patches_list_versions() {
	local cli_jar=$1 patches_jars=$2 pkg_name=$3 is_experimental=$4
	local combined_op="" op="" cmd cmd_base="java -jar '$cli_jar' list-versions"
	local cli_name
	cli_name=$(basename "$cli_jar")
	if [ "${cli_name::8}" = "revanced" ]; then
		cmd_base+=" -b"
	elif [ "$is_experimental" = "true" ]; then
		cmd_base+=" -x"
	fi

	for pj in $patches_jars; do
		cmd="${cmd_base} --patches='$pj' -f '$pkg_name'"
		if op=$(eval "$cmd" 2>&1); then
			combined_op+="$op"$'\n'
			continue
		fi
		cmd="${cmd_base} '$pj' -f '$pkg_name'"
		if op=$(eval "$cmd" 2>&1); then
			combined_op+="$op"$'\n'
		fi
	done

	if [[ -n "$combined_op" ]]; then
		echo "$combined_op"
		return 0
	fi
	epr "Could not list versions ($pkg_name) $cli_jar"
	return 1
}

patches_list() {
	local cli_jar=$1 patches_jars=$2 pkg_name=$3 is_experimental=$4
	local combined_op="" op=""
	for pj in $patches_jars; do
		if op=$(java -jar "$cli_jar" list-patches -p "$pj" --filter-package-name "$pkg_name" --versions --packages -b 2>&1); then
			combined_op+="$op"$'\n'
		else
			local cmd="java -jar '$cli_jar' list-patches --patches '$pj' -f '$pkg_name' --with-versions --with-packages"
			if [ "$is_experimental" = "true" ]; then cmd+=" -x"; fi
			if op=$(eval "$cmd" 2>&1); then
				combined_op+="$op"$'\n'
			fi
		fi
	done

	if [[ -z "$combined_op" ]]; then
		epr "Could not get patches list ($pkg_name) $cli_jar"
		return 1
	fi
	echo "$combined_op"
}

isoneof() {
	local i=$1 v
	shift
	for v; do [[ "$v" == "$i" ]] && return 0; done
	return 1
}

patch_apk() {
	local stock_input=$1 patched_apk=$2 patcher_args=$3 cli_jar=$4 patches_jars=$5
	
	# Convert relative paths to absolute paths to prevent CLI 2.0.0+ path resolution bugs
	[[ "$stock_input" != /* ]] && stock_input="${CWD}/${stock_input}"
	[[ "$patched_apk" != /* ]] && patched_apk="${CWD}/${patched_apk}"
	[[ "$cli_jar" != /* ]] && cli_jar="${CWD}/${cli_jar}"

	local p_flags=()
	for pj in $patches_jars; do
		[[ "$pj" != /* ]] && pj="${CWD}/${pj}"
		p_flags+=("-p" "$pj")
	done
	
	local cmd="java -jar '$cli_jar' patch '$stock_input' -o '$patched_apk' "${p_flags[@]}" --keystore=ks.keystore \
    --keystore-entry-password=123456789 --keystore-password=123456789 --signer=jhc --keystore-entry-alias=jhc -t '${patched_apk}-tmp' $patcher_args"
	
	local cli_name
	cli_name=$(basename "$cli_jar")
	if [[ "${cli_name::8}" == revanced ]]; then cmd+=" -b"; fi

	if [[ "$OS" == Android ]]; then cmd+=" --custom-aapt2-binary='${AAPT2}'"; fi
	pr "$cmd"
	if (set -o pipefail; eval "$cmd" 2>&1 | grep -vE "INFO: Processing|INFO: Writing|INFO: Wrote|INFO: Stripping|INFO: Compiling"); then
		[[ -f "$patched_apk" ]]
	else
		rm -f "$patched_apk" 2>/dev/null || :
		return 1
	fi
}

check_sig() {
	local file=$1 pkg_name=$2
	local sig
	if grep -q "$pkg_name" sig.txt; then
		sig=$(java -jar "$APKSIGNER" verify --print-certs "$file" | grep ^Signer | grep SHA-256 | tail -1 | awk '{print $NF}')
		echo "$pkg_name signature: ${sig}"
		grep -qFx "$sig $pkg_name" sig.txt
	fi
}

# ----------------- Pure Python Independent Engine -----------------
setup_python_backend() {
	mkdir -p "$TEMP_DIR"
	if [ ! -f "$TEMP_DIR/network_engine.py" ]; then
		export PIP_BREAK_SYSTEM_PACKAGES=1
		python3 -m pip install -q "curl_cffi>=0.17.0" "beautifulsoup4>=4.15.0" "urllib3>=2.8.0" requests >/dev/null 2>&1 || true
		cat << 'EOF' > "$TEMP_DIR/network_engine.py"
import sys, os, re, time, json, random, socket, zipfile, io
from urllib.parse import urljoin, urlsplit, unquote
from concurrent.futures import ThreadPoolExecutor, as_completed

def log(msg):
    sys.stderr.write(f"[Scraper] {msg}\n")
    sys.stderr.flush()

try:
    from curl_cffi import requests as cffi_requests
    from bs4 import BeautifulSoup
    import requests
except ImportError as e:
    log(f"Fatal Import Error: {e}. Missing dependencies.")
    if len(sys.argv) > 1 and sys.argv[1].endswith("_pkg"):
        print("PKG:UNKNOWN")
        sys.exit(0)
    sys.exit(1)

COOKIE_JAR = "/tmp/apkmirror_cookies.json"
BROWSER_CFG = "/tmp/apkmirror_browser.txt"
UA_CFG = "/tmp/apkmirror_ua.txt"
PROXY_CFG = "/tmp/apkmirror_proxy.txt"
ALIVE_PROXIES_CACHE = "/tmp/apkmirror_alive_proxies.json"
FAILED_PROXIES_CACHE = "/tmp/apkmirror_failed_proxies.json"
LAST_GOOD_PROXY_CFG = "/tmp/apkmirror_last_proxy.txt"
DIRECT_BLOCKED_CACHE = "/tmp/apkmirror_direct_blocked.json"

SOLVER_URL = os.getenv("CF_SOLVER_URL", "http://localhost:8191")
LEGACY_SOLVER_URL = os.getenv("CF_LEGACY_SOLVER_URL", "http://localhost:8000")
PROXY_FILE = os.getenv("PROXY_FILE", "proxies.txt")
PROXY_TCP_TIMEOUT = float(os.getenv("PROXY_TCP_TIMEOUT", "5.0"))
PROXY_HTTPS_TIMEOUT = float(os.getenv("PROXY_HTTPS_TIMEOUT", "6.0"))
PROXY_HTTPS_TEST_URL = os.getenv("PROXY_HTTPS_TEST_URL", "https://cp.cloudflare.com/generate_204")
MAX_PROXY_ATTEMPTS = int(os.getenv("CF_MAX_PROXY_ATTEMPTS", "3"))

def mask_proxy(proxy_url):
    if not proxy_url:
        return "direct"
    try:
        parts = urlsplit(proxy_url)
        host = parts.hostname or ""
        port = f":{parts.port}" if parts.port else ""
        auth = "***@" if parts.username else ""
        return f"{parts.scheme}://{auth}{host}{port}"
    except Exception:
        return "proxy"

def parse_byparr_proxy_headers(proxy_url):
    if not proxy_url:
        return {}
    parts = urlsplit(proxy_url)
    if not parts.scheme or not parts.hostname:
        return {}
    server = f"{parts.scheme}://{parts.hostname}" + (f":{parts.port}" if parts.port else "")
    hdrs = {"X-Proxy-Server": server}
    if parts.username:
        hdrs["X-Proxy-Username"] = unquote(parts.username)
    if parts.password:
        hdrs["X-Proxy-Password"] = unquote(parts.password)
    return hdrs

def _extract_host(url):
    try:
        return (urlsplit(url).hostname or "").lower()
    except Exception:
        return ""

def _is_direct_blocked(url):
    host = _extract_host(url)
    if not host:
        return False
    try:
        if os.path.exists(DIRECT_BLOCKED_CACHE):
            with open(DIRECT_BLOCKED_CACHE, "r", encoding="utf-8") as f:
                data = json.load(f)
            ts = float(data.get(host, 0))
            if ts and (time.time() - ts) < 900:
                return True
    except Exception:
        pass
    return False

def _mark_direct_blocked(url):
    host = _extract_host(url)
    if not host:
        return
    data = {}
    try:
        if os.path.exists(DIRECT_BLOCKED_CACHE):
            with open(DIRECT_BLOCKED_CACHE, "r", encoding="utf-8") as f:
                data = json.load(f)
    except Exception:
        data = {}
    data[host] = time.time()
    try:
        with open(DIRECT_BLOCKED_CACHE, "w", encoding="utf-8") as f:
            json.dump(data, f)
    except Exception:
        pass

def load_configured_proxies():
    raw_entries = []
    for env_name in ("PROXY_URLS", "PROXY_URL"):
        env_val = os.getenv(env_name, "").strip()
        if env_val:
            raw_entries.extend(re.split(r"[\r\n,]+", env_val))

    if PROXY_FILE and os.path.isfile(PROXY_FILE):
        try:
            with open(PROXY_FILE, "r", encoding="utf-8") as fh:
                for line in fh:
                    cleaned = line.split("#", 1)[0].strip()
                    if cleaned:
                        raw_entries.append(cleaned)
        except Exception as e:
            log(f"Could not read {PROXY_FILE}: {e}")

    deduped = []
    seen = set()
    for raw in raw_entries:
        cand = raw.strip()
        if not cand or cand.startswith("#"):
            continue
        if "://" not in cand:
            cand = f"http://{cand}"
        if cand not in seen:
            seen.add(cand)
            deduped.append(cand)
    return deduped

def _load_failed_proxies():
    try:
        if os.path.exists(FAILED_PROXIES_CACHE):
            with open(FAILED_PROXIES_CACHE, "r", encoding="utf-8") as f:
                return set(json.load(f))
    except Exception:
        pass
    return set()

def _mark_proxy_failed(proxy_url):
    if not proxy_url:
        return
    failed = _load_failed_proxies()
    failed.add(proxy_url)
    try:
        with open(FAILED_PROXIES_CACHE, "w", encoding="utf-8") as f:
            json.dump(sorted(failed), f)
    except Exception:
        pass
    try:
        if os.path.exists(LAST_GOOD_PROXY_CFG):
            with open(LAST_GOOD_PROXY_CFG, "r", encoding="utf-8") as f:
                if f.read().strip() == proxy_url:
                    os.remove(LAST_GOOD_PROXY_CFG)
    except Exception:
        pass

def _get_last_good_proxy():
    try:
        if os.path.exists(LAST_GOOD_PROXY_CFG):
            with open(LAST_GOOD_PROXY_CFG, "r", encoding="utf-8") as f:
                p = f.read().strip()
                if p:
                    return p
    except Exception:
        pass
    return None

def _save_last_good_proxy(proxy_url):
    if not proxy_url:
        return
    try:
        with open(LAST_GOOD_PROXY_CFG, "w", encoding="utf-8") as f:
            f.write(proxy_url)
    except Exception:
        pass

def _measure_proxy_tcp(proxy_url, timeout=PROXY_TCP_TIMEOUT):
    parts = urlsplit(proxy_url)
    host = parts.hostname
    port = parts.port or (1080 if parts.scheme.startswith("socks") else 8080)
    if not host:
        return proxy_url, None
    t0 = time.monotonic()
    try:
        sock = socket.create_connection((host, port), timeout=timeout)
        elapsed_ms = (time.monotonic() - t0) * 1000.0
        sock.close()
        return proxy_url, elapsed_ms
    except Exception:
        return proxy_url, None

def _measure_proxy_https(proxy_url, timeout=PROXY_HTTPS_TIMEOUT):
    """Verifies the proxy actually supports HTTPS CONNECT/SOCKS tunneling to Cloudflare's edge."""
    t0 = time.monotonic()
    try:
        r = cffi_requests.get(
            PROXY_HTTPS_TEST_URL,
            proxies={"http": proxy_url, "https": proxy_url},
            timeout=timeout,
            allow_redirects=False,
        )
        if 200 <= r.status_code < 400:
            return proxy_url, (time.monotonic() - t0) * 1000.0
    except Exception:
        pass
    return proxy_url, None

def get_reachable_proxies():
    configured = load_configured_proxies()
    if not configured:
        return []

    failed = _load_failed_proxies()
    last_good = _get_last_good_proxy()

    # Reuse cached HTTPS-verified probe result within the same CI run (15 min TTL)
    alive = None
    try:
        if os.path.exists(ALIVE_PROXIES_CACHE):
            with open(ALIVE_PROXIES_CACHE, "r", encoding="utf-8") as f:
                cached = json.load(f)
            if (
                time.time() - cached.get("ts", 0) < 900
                and cached.get("count") == len(configured)
                and cached.get("https_verified") is True
            ):
                alive = [p for p in cached.get("alive", []) if p in configured]
    except Exception:
        alive = None

    if alive is None:
        t0 = time.monotonic()
        tcp_alive = []
        workers = min(32, max(1, len(configured)))
        with ThreadPoolExecutor(max_workers=workers) as ex:
            futs = [ex.submit(_measure_proxy_tcp, p, PROXY_TCP_TIMEOUT) for p in configured]
            for fut in as_completed(futs):
                p, ms = fut.result()
                if ms is not None:
                    tcp_alive.append(p)

        https_results = []
        if tcp_alive:
            h_workers = min(24, len(tcp_alive))
            with ThreadPoolExecutor(max_workers=h_workers) as ex:
                futs = [ex.submit(_measure_proxy_https, p, PROXY_HTTPS_TIMEOUT) for p in tcp_alive]
                for fut in as_completed(futs):
                    p, ms = fut.result()
                    if ms is not None:
                        https_results.append((p, ms))
            https_results.sort(key=lambda x: x[1])

        alive = [p for p, _ in https_results]
        elapsed = time.monotonic() - t0
        sample = ", ".join(f"{mask_proxy(p)} ({int(ms)}ms)" for p, ms in https_results[:5])
        extra = f" (+{len(https_results)-5} more)" if len(https_results) > 5 else ""
        log(
            f"Proxy probe: {len(alive)}/{len(configured)} passed HTTPS tunnel check "
            f"({len(tcp_alive)} TCP-alive) in {elapsed:.1f}s"
            + (f" -> {sample}{extra}" if sample else "")
        )
        try:
            with open(ALIVE_PROXIES_CACHE, "w", encoding="utf-8") as f:
                json.dump(
                    {"ts": time.time(), "count": len(configured), "https_verified": True, "alive": alive},
                    f,
                )
        except Exception:
            pass

    ordered = [p for p in alive if p not in failed]
    if last_good and last_good in ordered:
        ordered = [last_good] + [p for p in ordered if p != last_good]
    return ordered

def is_arch_compat(row_arch, target_arch):
    ra = (row_arch or "").lower()
    ta = (target_arch or "").lower()
    if ta in ("all", "both", "") or "universal" in ra or "noarch" in ra or ta in ra:
        return True
    if ta in ("armeabi-v7a", "arm-v7a") and ("armeabi" in ra or "arm-v7a" in ra):
        return True
    return False

class Scraper:
    def __init__(self):
        self.session = None
        self.current_browser = "chrome"
        self.current_proxy = None

    def _create_session(self, browser, proxy=None):
        sess = cffi_requests.Session(impersonate=browser)
        sess.headers.update({"Accept-Language": "en-US,en;q=0.9"})
        if proxy:
            sess.proxies = {"http": proxy, "https": proxy}
        return sess

    def save_state(self):
        if self.session and self.current_browser:
            try:
                with open(BROWSER_CFG, "w") as f: f.write(self.current_browser)
                with open(COOKIE_JAR, "w") as f: json.dump(self.session.cookies.get_dict(), f)
                if "User-Agent" in self.session.headers:
                    with open(UA_CFG, "w") as f: f.write(self.session.headers["User-Agent"])
                if self.current_proxy:
                    with open(PROXY_CFG, "w") as f: f.write(self.current_proxy)
                elif os.path.exists(PROXY_CFG):
                    os.remove(PROXY_CFG)
            except Exception: pass

    def load_state(self):
        try:
            if os.path.exists(BROWSER_CFG) and os.path.exists(COOKIE_JAR):
                with open(BROWSER_CFG, "r") as f: self.current_browser = f.read().strip()
                saved_proxy = None
                if os.path.exists(PROXY_CFG):
                    with open(PROXY_CFG, "r") as f:
                        saved_proxy = f.read().strip() or None
                if saved_proxy and saved_proxy in _load_failed_proxies():
                    return False
                self.current_proxy = saved_proxy
                self.session = self._create_session(self.current_browser, proxy=saved_proxy)
                with open(COOKIE_JAR, "r") as f:
                    for k, v in json.load(f).items():
                        self.session.cookies.set(k, v)
                if os.path.exists(UA_CFG):
                    with open(UA_CFG, "r") as f:
                        ua = f.read().strip()
                        if ua: self.session.headers["User-Agent"] = ua
                return True
        except Exception: pass
        return False

    def clear_state(self):
        self.current_proxy = None
        for p in (BROWSER_CFG, COOKIE_JAR, UA_CFG, PROXY_CFG):
            try:
                if os.path.exists(p): os.remove(p)
            except Exception: pass

    class _SolverResponse:
        def __init__(self, text, status_code=200, url=""):
            self.text = text or ""
            self.status_code = status_code
            self.url = url
            self.content = self.text.encode("utf-8", errors="ignore")

    def _apply_solver_cookies(self, cookies, user_agent, proxy=None):
        if not cookies and not user_agent:
            return False
        self.clear_state()
        browser = "firefox" if user_agent and "firefox" in user_agent.lower() else "chrome"
        self.current_browser = browser
        self.current_proxy = proxy
        sess = self._create_session(browser, proxy=proxy)

        if isinstance(cookies, dict):
            for k, v in cookies.items():
                sess.cookies.set(k, v)
        elif isinstance(cookies, list):
            for c in cookies:
                if isinstance(c, dict) and "name" in c and "value" in c:
                    domain = c.get("domain")
                    if domain:
                        try:
                            sess.cookies.set(c["name"], c["value"], domain=domain)
                        except Exception:
                            sess.cookies.set(c["name"], c["value"])
                    else:
                        sess.cookies.set(c["name"], c["value"])

        if user_agent:
            sess.headers["User-Agent"] = user_agent
        self.session = sess
        self.save_state()
        if proxy:
            _save_last_good_proxy(proxy)
        return True

    def _solve_via_byparr(self, url, proxy=None, max_timeout_ms=35000):
        solver_base = SOLVER_URL.rstrip("/")
        if not solver_base:
            return False, None
        route_lbl = mask_proxy(proxy)
        try:
            log(f"Attempting Cloudflare solve via Byparr (/v1, {route_lbl}) for {url}...")
            req_headers = {"Content-Type": "application/json"}
            if proxy:
                req_headers.update(parse_byparr_proxy_headers(proxy))
            resp = requests.post(
                f"{solver_base}/v1",
                headers=req_headers,
                json={"cmd": "request.get", "url": url, "maxTimeout": max_timeout_ms},
                timeout=(max_timeout_ms / 1000.0) + 12,
            )
            if resp.status_code == 200:
                data = resp.json()
                sol = data.get("solution") or {}
                if data.get("status") == "ok" and sol:
                    cookies = sol.get("cookies", [])
                    user_agent = sol.get("userAgent") or sol.get("user_agent") or ""
                    html = sol.get("response") or ""
                    sol_status = int(sol.get("status") or 200)
                    self._apply_solver_cookies(cookies, user_agent, proxy=proxy)
                    log(f"Byparr Cloudflare bypass synchronized ({route_lbl}).")
                    return True, self._SolverResponse(html, status_code=sol_status, url=sol.get("url", url))
                log(f"Byparr ({route_lbl}) returned status={data.get('status')}: {data.get('message', '')}")
            elif resp.status_code not in (404, 405):
                log(f"Byparr ({route_lbl}) returned HTTP {resp.status_code}")
        except requests.exceptions.ConnectionError:
            pass
        except Exception as e:
            log(f"Byparr ({route_lbl}) error: {e}")
        return False, None

    def _solve_via_legacy_cfbypass(self, url, proxy=None, req_timeout=40):
        base = (LEGACY_SOLVER_URL or "").rstrip("/")
        if not base:
            return False, None

        route_lbl = mask_proxy(proxy)
        params = {"url": url}
        if proxy:
            params["proxy"] = proxy

        # Call /html first: returns solved HTML directly in a single pass AND populates CF_CACHE_ENABLED cookie cache
        try:
            log(f"Attempting Cloudflare solve via Brave/DrissionPage (/html, {route_lbl}) for {url}...")
            resp_h = requests.get(f"{base}/html", params=params, timeout=req_timeout)
            if resp_h.status_code == 200 and resp_h.text:
                final_url = resp_h.headers.get("x-cf-bypasser-final-url") or url
                sr = self._SolverResponse(resp_h.text, status_code=200, url=final_url)
                if not self.is_challenge(sr):
                    # Sync cached cookies quickly (<5s) so subsequent curl_cffi / download calls inherit clearance
                    synced = False
                    try:
                        rc = requests.get(f"{base}/cookies", params=params, timeout=6)
                        if rc.status_code == 200:
                            cdata = rc.json()
                            if cdata.get("cookies") and cdata.get("user_agent"):
                                synced = self._apply_solver_cookies(cdata["cookies"], cdata["user_agent"], proxy=proxy)
                    except Exception:
                        pass
                    if not synced:
                        ua_hdr = resp_h.headers.get("x-cf-bypasser-user-agent") or ""
                        self.current_proxy = proxy
                        if proxy:
                            _save_last_good_proxy(proxy)
                        if not self.session:
                            self.current_browser = "chrome"
                            self.session = self._create_session("chrome", proxy=proxy)
                        if ua_hdr:
                            self.session.headers["User-Agent"] = ua_hdr
                        self.save_state()
                    log(f"Brave/DrissionPage /html returned solved page ({route_lbl}).")
                    return True, sr
                log(f"Brave/DrissionPage ({route_lbl}) /html still returned challenge page.")
            elif resp_h.status_code not in (404, 405):
                log(f"Brave/DrissionPage ({route_lbl}) /html returned HTTP {resp_h.status_code}")
        except requests.exceptions.ConnectionError:
            pass
        except Exception as e:
            log(f"Brave/DrissionPage ({route_lbl}) error: {e}")

        return False, None

    def _solve_via_docker_service(self, url, proxy=None):
        solved, solver_resp = self._solve_via_byparr(url, proxy=proxy)
        if solved:
            return True, solver_resp
        return self._solve_via_legacy_cfbypass(url, proxy=proxy)

    def is_challenge(self, r):
        if not r: return True
        if r.status_code in (403, 503, 429): return True
        body = (r.text or "").lower()
        return (
            "cf-browser-verification" in body
            or "just a moment" in body
            or "attention required" in body
            or "checking your browser" in body
        )

    def _normalize_solver_response(self, r):
        if not r or not r.text:
            return r
        txt = r.text.strip()
        if txt.startswith("<") and "<pre" in txt.lower():
            soup_tmp = BeautifulSoup(txt, 'html.parser')
            pre = soup_tmp.find("pre")
            if pre:
                inner = pre.get_text().strip()
                if inner.startswith(("{", "[")):
                    try:
                        json.loads(inner)
                        return self._SolverResponse(inner, status_code=r.status_code, url=r.url)
                    except Exception:
                        pass
        return r

    def _try_single_proxy(self, proxy, url, headers):
        route_lbl = mask_proxy(proxy)
        # 1. Fast direct curl_cffi attempt through proxy (~2-5s when proxy IP is clean)
        try:
            sess = self._create_session("chrome", proxy=proxy)
            r = sess.get(url, headers=headers, timeout=12, allow_redirects=True)
            if not self.is_challenge(r):
                self.session = sess
                self.current_browser = "chrome"
                self.current_proxy = proxy
                self.save_state()
                _save_last_good_proxy(proxy)
                log(f"Proxy {route_lbl} cleared page directly via curl_cffi.")
                return BeautifulSoup(r.text, 'html.parser'), r
        except Exception:
            pass

        # 2. Try Byparr + Brave/DrissionPage (/html) through this proxy
        solved, solver_resp = self._solve_via_docker_service(url, proxy=proxy)
        if solved:
            if solver_resp and solver_resp.text and not self.is_challenge(solver_resp):
                norm_resp = self._normalize_solver_response(solver_resp)
                return BeautifulSoup(norm_resp.text, 'html.parser'), norm_resp
            if self.session:
                try:
                    r = self.session.get(url, headers=headers, timeout=18, allow_redirects=True)
                    if not self.is_challenge(r):
                        self.save_state()
                        _save_last_good_proxy(proxy)
                        return BeautifulSoup(r.text, 'html.parser'), r
                except Exception:
                    pass
        return None, None

    def _try_via_proxies(self, url, headers, skip_proxy=None):
        proxies = get_reachable_proxies()
        if skip_proxy:
            proxies = [p for p in proxies if p != skip_proxy]
        if not proxies:
            return None, None

        candidates = proxies[:MAX_PROXY_ATTEMPTS]
        log(f"Routing via proxy pool: trying up to {len(candidates)} HTTPS-verified proxy(ies)...")

        for proxy in candidates:
            soup_p, r_p = self._try_single_proxy(proxy, url, headers)
            if soup_p is not None:
                return soup_p, r_p
            log(f"Evicting proxy {mask_proxy(proxy)} for remainder of run.")
            _mark_proxy_failed(proxy)

        return None, None

    def get_soup(self, url, referer=None, force_solve=False):
        headers = {"Referer": referer} if referer else {}
        time.sleep(random.uniform(0.8, 1.8))

        direct_blocked = _is_direct_blocked(url)
        sticky_proxy = None

        # 0. Reuse active/cached session (including sticky proxy across hops)
        if not force_solve:
            has_state = self.load_state() or (self.session is not None)
            if has_state and self.session:
                if self.current_proxy:
                    sticky_proxy = self.current_proxy
                    try:
                        r = self.session.get(url, headers=headers, timeout=18, allow_redirects=True)
                        if not self.is_challenge(r):
                            self.save_state()
                            return BeautifulSoup(r.text, 'html.parser'), r
                    except Exception:
                        pass
                elif not direct_blocked:
                    try:
                        r = self.session.get(url, headers=headers, timeout=18, allow_redirects=True)
                        if not self.is_challenge(r):
                            self.save_state()
                            return BeautifulSoup(r.text, 'html.parser'), r
                    except Exception:
                        pass
            elif not direct_blocked:
                self.current_browser = "chrome"
                self.current_proxy = None
                self.session = self._create_session("chrome")
                try:
                    r = self.session.get(url, headers=headers, timeout=18, allow_redirects=True)
                    if not self.is_challenge(r):
                        self.save_state()
                        return BeautifulSoup(r.text, 'html.parser'), r
                except Exception:
                    pass

        # If we have a sticky working proxy (or saved last-good proxy when direct is known blocked),
        # try solving directly through that proxy BEFORE failing over or retrying direct!
        if not sticky_proxy and direct_blocked:
            lg = _get_last_good_proxy()
            if lg and lg not in _load_failed_proxies():
                sticky_proxy = lg

        if sticky_proxy:
            log(f"Reusing sticky proxy {mask_proxy(sticky_proxy)} for {url}...")
            solved_s, solver_resp_s = self._solve_via_docker_service(url, proxy=sticky_proxy)
            if solved_s and solver_resp_s and solver_resp_s.text and not self.is_challenge(solver_resp_s):
                norm_resp = self._normalize_solver_response(solver_resp_s)
                return BeautifulSoup(norm_resp.text, 'html.parser'), norm_resp
            if solved_s and self.session:
                try:
                    r = self.session.get(url, headers=headers, timeout=18, allow_redirects=True)
                    if not self.is_challenge(r):
                        self.save_state()
                        return BeautifulSoup(r.text, 'html.parser'), r
                except Exception:
                    pass
            log(f"Sticky proxy {mask_proxy(sticky_proxy)} failed on next hop; evicting.")
            _mark_proxy_failed(sticky_proxy)
            self.clear_state()

        # 1. Try direct dual solvers + curl_cffi rotation ONLY if this host isn't already known direct-blocked
        if not direct_blocked:
            solved, solver_resp = self._solve_via_docker_service(url, proxy=None)
            if solved:
                if solver_resp and solver_resp.text and not self.is_challenge(solver_resp):
                    norm_resp = self._normalize_solver_response(solver_resp)
                    return BeautifulSoup(norm_resp.text, 'html.parser'), norm_resp
                if self.session:
                    try:
                        r = self.session.get(url, headers=headers, timeout=18, allow_redirects=True)
                        if not self.is_challenge(r):
                            self.save_state()
                            return BeautifulSoup(r.text, 'html.parser'), r
                    except Exception:
                        pass

            self.clear_state()
            browsers = ["chrome", "chrome152", "chrome150", "chrome146", "safari", "firefox"]
            random.shuffle(browsers)

            for browser in browsers:
                try:
                    time.sleep(random.uniform(1.2, 2.0))
                    new_session = self._create_session(browser)
                    r = new_session.get(url, headers=headers, timeout=16, allow_redirects=True)
                    if self.is_challenge(r):
                        continue
                    self.session = new_session
                    self.current_browser = browser
                    self.current_proxy = None
                    self.save_state()
                    return BeautifulSoup(r.text, 'html.parser'), r
                except Exception:
                    time.sleep(0.5)

            _mark_direct_blocked(url)
        else:
            log(f"Skipping direct retries for {_extract_host(url)} (cached direct CF block).")

        # 2. Proxy pool fallback (proxies.txt / PROXY_URLS)
        soup_p, r_p = self._try_via_proxies(url, headers, skip_proxy=sticky_proxy)
        if soup_p is not None:
            return soup_p, r_p

        log("All browsers, solvers, and proxies failed Cloudflare checks.")
        return None, None

    def _save_apk_bytes(self, content, dest_path, is_bundle):
        real_is_bundle = is_bundle
        try:
            with zipfile.ZipFile(io.BytesIO(content)) as z:
                names = z.namelist()
                has_inner_apks = any(n.endswith(".apk") for n in names)
                if has_inner_apks:
                    real_is_bundle = True
                elif "AndroidManifest.xml" in names or any(n.startswith("classes") for n in names):
                    real_is_bundle = False
        except Exception:
            pass

        real_dest = f"{dest_path}.apkm" if real_is_bundle else dest_path
        with open(real_dest, "wb") as f:
            f.write(content)
        with open(f"{dest_path}.is_bundle", "w") as f:
            f.write("true" if real_is_bundle else "false")
        return real_dest

    def download(self, url, dest_path, is_bundle, referer):
        headers = {"Referer": referer} if referer else {}
        log(f"Downloading file: {url} (route={mask_proxy(self.current_proxy)})")
        r_file = None
        if self.session:
            try:
                r_file = self.session.get(url, headers=headers, timeout=300, allow_redirects=True)
            except Exception as e:
                log(f"Initial download request error: {e}")

        # If proxied download timed out or failed, also try direct CDN fetch once
        if (not r_file or r_file.status_code != 200 or not r_file.content.startswith(b"PK")) and self.current_proxy:
            try:
                log("Proxied binary download failed; trying direct CDN download...")
                direct_sess = self._create_session(self.current_browser or "chrome")
                r_file = direct_sess.get(url, headers=headers, timeout=300, allow_redirects=True)
            except Exception as e:
                log(f"Direct CDN fallback error: {e}")

        if not r_file or r_file.status_code != 200 or not r_file.content.startswith(b"PK"):
            status = r_file.status_code if r_file else "None"
            log(f"Download attempt returned HTTP {status}. Triggering Cloudflare solver bypass...")
            solve_target = referer if referer else url
            solved_dl, _ = self._solve_via_docker_service(solve_target, proxy=self.current_proxy)
            if solved_dl and self.session:
                if referer:
                    headers["Referer"] = referer
                try:
                    r_file = self.session.get(url, headers=headers, timeout=300, allow_redirects=True)
                except Exception as e:
                    log(f"Retry download error: {e}")

        if r_file and r_file.status_code == 200 and r_file.content.startswith(b"PK"):
            self._save_apk_bytes(r_file.content, dest_path, is_bundle)
            log("SUCCESS")
        else:
            status = r_file.status_code if r_file else "No response"
            valid_pk = r_file.content.startswith(b"PK") if (r_file and r_file.content) else False
            log(f"Download failed. HTTP {status}. Valid Zip: {valid_pk}")
            sys.exit(1)

def download_apkpure_direct(pkg_name, version, dest_path, arch="arm64-v8a", version_code="", include_stock=""):
    if arch == "arm-v7a":
        arch = "armeabi-v7a"
    abi_hdr = arch if arch not in ("all", "both", "universal", "") else "arm64-v8a,armeabi-v7a"
    prefer_xapk = (include_stock == "split")

    def _is_valid_zip_file(path):
        try:
            with open(path, "rb") as f:
                if f.read(2) != b"PK":
                    return False, False
            with zipfile.ZipFile(path, "r") as z:
                names = z.namelist()
                if not names:
                    return False, False
                has_apks = any(n.endswith(".apk") for n in names)
                has_manifest = "AndroidManifest.xml" in names
                if not has_apks and not has_manifest:
                    return False, False
                return True, has_apks
        except Exception:
            return False, False

    def _has_meta_dex_spo(path, is_bundle):
        if pkg_name != "com.facebook.katana":
            return False
        target_marker = "assets/secondary-program-dex-jars/store-0.dex.spo"
        try:
            with zipfile.ZipFile(path, "r") as z:
                names = z.namelist()
                if target_marker in names:
                    return True
                if is_bundle:
                    for inner in names:
                        if inner.endswith(".apk") and (inner in ("base.apk", f"{pkg_name}.apk") or "split" not in inner):
                            try:
                                raw = z.read(inner)
                                with zipfile.ZipFile(io.BytesIO(raw), "r") as iz:
                                    if target_marker in iz.namelist():
                                        return True
                            except Exception:
                                pass
        except Exception:
            pass
        return False

    def _stream_download(dl_url, extra_headers=None):
        sess = cffi_requests.Session(impersonate="chrome")
        hdrs = {
            "User-Agent": "Mozilla/5.0 (Linux; Android 14; Pixel 8 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36",
            "Accept-Language": "en-US,en;q=0.9",
        }
        if extra_headers:
            hdrs.update(extra_headers)
        tmp_out = f"{dest_path}.apkpure_tmp"
        try:
            if os.path.exists(tmp_out):
                os.remove(tmp_out)
            r = sess.get(dl_url, headers=hdrs, timeout=180, allow_redirects=True)
            if r.status_code != 200 or not r.content or not r.content.startswith(b"PK"):
                log(f"[APKPure] {dl_url} -> HTTP {r.status_code} (zip={bool(r.content and r.content.startswith(b'PK'))})")
                return None, False
            with open(tmp_out, "wb") as fh:
                fh.write(r.content)
            ok, is_bundle = _is_valid_zip_file(tmp_out)
            if not ok:
                os.remove(tmp_out)
                return None, False
            if _has_meta_dex_spo(tmp_out, is_bundle):
                log(f"[APKPure] Rejected Android 9 Facebook build (contains store-0.dex.spo) from {dl_url}")
                os.remove(tmp_out)
                return None, False
            return tmp_out, is_bundle
        except Exception as e:
            log(f"[APKPure] Download error for {dl_url}: {e}")
            try:
                if os.path.exists(tmp_out):
                    os.remove(tmp_out)
            except Exception:
                pass
            return None, False

    def _finalize(tmp_file, is_bundle):
        final_dest = f"{dest_path}.apkm" if is_bundle else dest_path
        os.replace(tmp_file, final_dest)
        with open(f"{dest_path}.is_bundle", "w") as f:
            f.write("true" if is_bundle else "false")
        log("SUCCESS")
        return True

    # Tier 1: Direct d.apkpure.com by exact versionCode
    if version_code:
        kind_order = ["XAPK", "APK"] if prefer_xapk else ["XAPK", "APK"]
        candidates = []
        for kind in kind_order:
            candidates.append(f"https://d.apkpure.com/b/{kind}/{pkg_name}?versionCode={version_code}")
            if arch not in ("all", "both", "universal", ""):
                candidates.append(f"https://d.apkpure.com/b/{kind}/{pkg_name}?versionCode={version_code}&nc={arch}&sv=34")
        for cand_url in candidates:
            log(f"[APKPure] Trying direct versionCode URL: {cand_url}")
            tmp_f, is_b = _stream_download(cand_url)
            if tmp_f:
                return _finalize(tmp_f, is_b)

    # Tier 2: APKPure mobile JSON API (x-sv: 34 = Android 14, avoids Android 9 .dex.spo variants)
    try:
        api_url = f"https://api.pureapk.com/m/v3/cms/app_version?hl=en-US&package_name={pkg_name}"
        log(f"[APKPure] Querying mobile API (Android 14 / {abi_hdr}) for {pkg_name}...")
        sess = cffi_requests.Session(impersonate="chrome")
        api_hdrs = {
            "x-cv": "3172501",
            "x-sv": "34",
            "x-abis": abi_hdr,
            "x-supported-abis": abi_hdr,
            "User-Agent": "Dalvik/2.1.0 (Linux; U; Android 14; Pixel 8 Pro Build/UQ1A.240205.004)",
            "Accept": "application/json",
        }
        r_api = sess.get(api_url, headers=api_hdrs, timeout=25)
        if r_api.status_code == 200:
            payload = r_api.json()
            entries = payload.get("version_list") or payload.get("data") or []
            if isinstance(entries, dict):
                entries = entries.get("version_list") or entries.get("list") or []
            norm_target = re.sub(r"\s+", "", (version or "")).lower()

            matched_urls = []
            # Pass 1: exact version_code match
            if version_code:
                for item in entries:
                    vc = str(item.get("version_code") or item.get("versionCode") or "").strip()
                    if vc == str(version_code):
                        asset = item.get("asset") or {}
                        u = asset.get("url") or item.get("download_url") or item.get("url")
                        if u:
                            matched_urls.append(u)
            # Pass 2: version_name match (only when no specific version_code required)
            if not matched_urls and not version_code and norm_target:
                for item in entries:
                    vn = re.sub(r"\s+", "", str(item.get("version_name") or item.get("versionName") or "")).lower()
                    if vn == norm_target:
                        asset = item.get("asset") or {}
                        u = asset.get("url") or item.get("download_url") or item.get("url")
                        if u:
                            matched_urls.append(u)

            for u in matched_urls:
                log(f"[APKPure] Trying mobile API asset URL...")
                tmp_f, is_b = _stream_download(u, extra_headers=api_hdrs)
                if tmp_f:
                    return _finalize(tmp_f, is_b)
        else:
            log(f"[APKPure] Mobile API returned HTTP {r_api.status_code}")
    except Exception as e:
        log(f"[APKPure] Mobile API error: {e}")

    return False

def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    url = sys.argv[2] if len(sys.argv) > 2 else ""
    
    scraper = Scraper()
    
    # ------------------ GITHUB HANDLERS ------------------
    if mode.startswith("github_"):
        gh_token = os.environ.get("GITHUB_TOKEN", "")
        gh_headers = {"User-Agent": "Morphe-DeVanced-Builder"}
        if gh_token:
            gh_headers["Authorization"] = f"token {gh_token}"

        gh_match = re.search(r"github\.com/([^/]+)/([^/]+)/releases/tags?/([^/]+)", url)
        if not gh_match:
            log(f"Invalid GitHub release URL: {url}")
            sys.exit(1)

        owner, repo, tag = gh_match.groups()
        api_url = f"https://api.github.com/repos/{owner}/{repo}/releases/tags/{tag}"

        try:
            r = requests.get(api_url, headers=gh_headers, timeout=20)
            if r.status_code != 200:
                log(f"GitHub API error {r.status_code}: {r.text}")
                sys.exit(1)
            release_data = r.json()
        except Exception as e:
            log(f"Failed to fetch GitHub release: {e}")
            sys.exit(1)

        arch_suffix = re.compile(r"(?:-(all|arm64-v8a|armeabi-v7a|x86_64|x86))?(?:\.apk\.apkm|\.apk|\.apkm|\.xapk|\.zip)$", re.I)

        if mode == "github_pkg":
            pkg_name = release_data.get("name") or release_data.get("tag_name") or "UNKNOWN"
            print(f"PKG:{pkg_name}")

        elif mode == "github_vers":
            pkg_name = release_data.get("name") or release_data.get("tag_name") or ""
            prefix = f"{pkg_name}-"
            seen = {}
            for asset in release_data.get("assets", []):
                name = asset.get("name", "")
                if name.startswith(prefix) and name.endswith((".apk", ".apkm", ".xapk", ".zip")):
                    ver = arch_suffix.sub("", name[len(prefix):])
                    seen[ver] = None
            versions = list(seen.keys()) or [release_data.get("tag_name", "")]
            for v in versions:
                if v:
                    print(v)

        elif mode == "github_dl":
            version = sys.argv[3].strip() if len(sys.argv) > 3 else ""
            dest_path = sys.argv[4].strip() if len(sys.argv) > 4 else ""
            arch = sys.argv[5].strip() if len(sys.argv) > 5 else "all"
            dpi = sys.argv[6].strip() if len(sys.argv) > 6 else ""
            version_code = sys.argv[7].strip() if len(sys.argv) > 7 else ""

            if arch == "arm-v7a":
                arch = "armeabi-v7a"
            version_f = version.replace(" ", "").lstrip("v")

            apk_assets = [a for a in release_data.get("assets", []) if a.get("name", "").endswith((".apk", ".apkm", ".xapk", ".zip"))]
            target_asset = None

            def is_arch_ok(file_arch, target_arch):
                if target_arch in ("all", "both", ""): return True
                return file_arch == target_arch or file_arch == "all"

            # 1st Pass: Match version string AND version code
            if version_code:
                for a in apk_assets:
                    name = a.get("name", "")
                    if version_f not in name or version_code not in name: continue
                    m = arch_suffix.search(name)
                    file_arch = m.group(1).lower() if m and m.group(1) else "all"
                    if not is_arch_ok(file_arch, arch): continue
                    target_asset = a
                    break

            # 2nd Pass: Fallback matching version string only
            if not target_asset:
                for a in apk_assets:
                    name = a.get("name", "")
                    if version_f and version_f not in name: continue
                    m = arch_suffix.search(name)
                    file_arch = m.group(1).lower() if m and m.group(1) else "all"
                    if not is_arch_ok(file_arch, arch): continue
                    target_asset = a
                    break

            if not target_asset and apk_assets and not version_f:
                target_asset = apk_assets[0]

            if not target_asset:
                log(f"No matching GitHub asset found for arch '{arch}' and version '{version}'")
                sys.exit(1)

            dl_url = target_asset.get("browser_download_url")
            is_bundle = target_asset.get("name", "").endswith((".apkm", ".xapk", ".zip"))

            log(f"Downloading GitHub asset: {target_asset.get('name')}")
            dl_headers = gh_headers.copy()
            dl_headers["Accept"] = "application/octet-stream"

            r_file = requests.get(dl_url, headers=dl_headers, timeout=300, allow_redirects=True)
            if r_file.status_code == 200 and r_file.content.startswith(b"PK"):
                real_is_bundle = is_bundle
                if is_bundle:
                    try:
                        import zipfile, io
                        with zipfile.ZipFile(io.BytesIO(r_file.content)) as z:
                            names = z.namelist()
                            has_inner_apks = any(n.endswith(".apk") for n in names)
                            if not has_inner_apks and ("AndroidManifest.xml" in names or any(n.startswith("classes") for n in names)):
                                real_is_bundle = False
                    except Exception:
                        pass
                
                final_dest = f"{dest_path}.apkm" if real_is_bundle else dest_path
                with open(final_dest, "wb") as f:
                    f.write(r_file.content)
                with open(f"{dest_path}.is_bundle", "w") as f:
                    f.write("true" if real_is_bundle else "false")
                log("SUCCESS")
            else:
                log(f"Download failed. HTTP {r_file.status_code}")
                sys.exit(1)

    # ------------------ APKMIRROR HANDLERS ------------------
    elif mode == "apkmirror_pkg":
        resolved_pkg = None
        if "youtube-music" in url: resolved_pkg = "com.google.android.apps.youtube.music"
        elif "youtube" in url: resolved_pkg = "com.google.android.youtube"
        elif "photos" in url: resolved_pkg = "com.google.android.apps.photos"
        elif "reddit" in url: resolved_pkg = "com.reddit.frontpage"
        elif "twitter" in url or "x-corp" in url: resolved_pkg = "com.twitter.android"
        elif "messenger" in url: resolved_pkg = "com.facebook.orca"
        elif "facebook" in url: resolved_pkg = "com.facebook.katana"
        elif "threads" in url: resolved_pkg = "com.instagram.barcelona"
        elif "instagram" in url: resolved_pkg = "com.instagram.android"
        elif "waze" in url: resolved_pkg = "com.waze"

        soup, r = scraper.get_soup(url)
        if r and r.text:
            m = re.search(r"play\.google\.com/store/apps/details\?id=([\w.]+)", r.text)
            if m: 
                print(f"PKG:{m.group(1)}")
                return
        print(f"PKG:{resolved_pkg}" if resolved_pkg else "PKG:UNKNOWN")

    elif mode == "apkmirror_vers":
        cat = url.rstrip("/").split("/")[-1]
        soup, _ = scraper.get_soup(f"https://www.apkmirror.com/uploads/?appcategory={cat}")
        if soup:
            for a in soup.select("#primary a.fontBlack[href*='-release/']"):
                txt = a.get_text(strip=True)
                if txt and "beta" not in txt.lower() and "alpha" not in txt.lower():
                    print(txt.split()[-1])

    elif mode == "apkmirror_dl":
        version = sys.argv[3].strip() if len(sys.argv) > 3 else ""
        dest_path = sys.argv[4].strip() if len(sys.argv) > 4 else ""
        arch = sys.argv[5].strip() if len(sys.argv) > 5 else "all"
        dpi = sys.argv[6].strip() if len(sys.argv) > 6 else ""
        version_code = sys.argv[7].strip() if len(sys.argv) > 7 else ""
        if arch == "arm-v7a": arch = "armeabi-v7a"
        
        cat = url.rstrip("/").split("/")[-1]
        
        release_url = None
        exact_release_url = None
        
        clean_ver = re.sub(r'-(all|arm64-v8a|armeabi-v7a|arm-v7a|x86_64|x86)$', '', version, flags=re.I).strip()
        search_term = clean_ver.split("-")[0].strip()
        clean_target = re.sub(r'[^a-zA-Z0-9]', '', search_term.lower())
        clean_target_full = re.sub(r'[^a-zA-Z0-9]', '', clean_ver.lower())

        req_suffix = None
        if "-" in clean_ver:
            req_suffix = clean_ver.split("-", 1)[1].strip().lower()

        def is_beta_or_alpha(s):
            s = s.lower()
            return "beta" in s or "alpha" in s or "lite" in s

        def extract_release_url(soup_obj, require_cat=True):
            exact = None
            fallback = None
            if not soup_obj:
                return None
            for a in soup_obj.select("a.fontBlack[href*='-release/']"):
                href = a.get("href", "")
                if require_cat and f"/{cat}/" not in href:
                    continue
                txt = a.get_text(strip=True)
                clean_slug = re.sub(r'[^a-zA-Z0-9]', '', href.lower())
                clean_txt = re.sub(r'[^a-zA-Z0-9]', '', txt.lower())
                if clean_target_full in clean_slug or clean_target_full in clean_txt:
                    exact = urljoin("https://www.apkmirror.com", href)
                    break
                if fallback is None and (clean_target in clean_slug or clean_target in clean_txt):
                    if req_suffix and not is_beta_or_alpha(req_suffix) and is_beta_or_alpha(clean_slug):
                        continue
                    fallback = urljoin("https://www.apkmirror.com", href)
            return exact or fallback

        base_url = f"{url.rstrip('/')}/"
        search_url = base_url
        log(f"Checking APKMirror app page: {base_url}")
        soup_base, _ = scraper.get_soup(base_url)
        if soup_base is None:
            log("APKMirror base page blocked by Cloudflare after all bypass attempts; skipping redundant search retries.")
            sys.exit(1)
        release_url = extract_release_url(soup_base, require_cat=True)

        if not release_url:
            search_url = f"{url.rstrip('/')}/?s={search_term}"
            log(f"Searching APKMirror via exact path: {search_url}")
            soup_search, _ = scraper.get_soup(search_url, referer=base_url)
            release_url = extract_release_url(soup_search, require_cat=True)

        if not release_url:
            log("APKMirror release URL not found via path search, trying global search...")
            search_url = f"https://www.apkmirror.com/?post_type=app_release&searchtype=apk&s={cat}+{search_term}"
            soup_search, _ = scraper.get_soup(search_url, referer=base_url)
            release_url = extract_release_url(soup_search, require_cat=False)

        if not release_url:
            log("APKMirror release URL not found.")
            sys.exit(1)
            
        soup_rel, r_rel = scraper.get_soup(release_url, referer=search_url)
        if not soup_rel:
            sys.exit(1)
            
        rows = soup_rel.select("div.table-row.headerFont")
        if not rows:
            rows = [r for r in soup_rel.select("div.table-row") if len(r.select("div.table-cell")) >= 4]

        def find_candidate_row(check_func, match_dpi=True):
            for target_type in ["APK", "BUNDLE"]:
                for row in reversed(rows):
                    cells = row.select("div.table-cell")
                    if len(cells) < 4: continue
                    badge = cells[0].select_one(".apkm-badge")
                    b_type = badge.get_text(strip=True).upper() if badge else "APK"
                    if b_type != target_type: continue
                    
                    arch_text = cells[1].get_text(strip=True)
                    dpi_text = cells[3].get_text(strip=True)
                    
                    if not is_arch_compat(arch_text, arch):
                        continue
                    
                    dpi_ok = (not dpi) or (dpi in dpi_text) or (dpi_text in {"nodpi", "anydpi"}) or bool(re.search(r"\d+-\d+dpi", dpi_text))
                    if match_dpi and not dpi_ok:
                        continue
                    
                    link = row.find("a", href=re.compile(r"/download/")) or cells[0].find("a")
                    href = link.get("href", "") if link else ""
                    if not href: continue
                    
                    row_text = row.get_text()
                    if check_func(row_text, href):
                        return urljoin("https://www.apkmirror.com", href), (target_type == "BUNDLE")
            return None, False

        dl_sub_url = None
        is_bundle = False

        # Priority 1: Match version_code AND requested suffix (bypassing restrictive DPI range filters)
        if version_code and req_suffix:
            dl_sub_url, is_bundle = find_candidate_row(
                lambda t, h: version_code in t and (
                    req_suffix in f"{t} {h}".lower() and
                    not (req_suffix == "release" and is_beta_or_alpha(t))
                ),
                match_dpi=False
            )

        # Priority 2: Match version_code exactly (bypassing restrictive DPI range filters)
        if not dl_sub_url and version_code:
            dl_sub_url, is_bundle = find_candidate_row(
                lambda t, h: version_code in t,
                match_dpi=False
            )

        # Priority 3: Match clean_ver or requested suffix (e.g. "release", excluding "lite" / "beta")
        if not dl_sub_url and req_suffix:
            dl_sub_url, is_bundle = find_candidate_row(
                lambda t, h: clean_ver.lower() in t.lower() or (
                    req_suffix in f"{t} {h}".lower() and 
                    not (req_suffix == "release" and is_beta_or_alpha(t))
                ),
                match_dpi=True
            )

        # Priority 4: Match search_term avoiding beta/alpha/lite
        if not dl_sub_url:
            dl_sub_url, is_bundle = find_candidate_row(
                lambda t, h: search_term.lower() in t.lower() and not is_beta_or_alpha(f"{t} {h}"),
                match_dpi=True
            )

        # Priority 5: Match search_term
        if not dl_sub_url:
            dl_sub_url, is_bundle = find_candidate_row(
                lambda t, h: search_term.lower() in t.lower() and (
                    not req_suffix or is_beta_or_alpha(req_suffix) or not is_beta_or_alpha(f"{t} {h}")
                ),
                match_dpi=True
            )

        # Priority 6: Fallback to any matching arch
        if not dl_sub_url:
            dl_sub_url, is_bundle = find_candidate_row(
                lambda t, h: not req_suffix or is_beta_or_alpha(req_suffix) or not is_beta_or_alpha(f"{t} {h}"),
                match_dpi=False
            )

        if not dl_sub_url:
            sys.exit(1)
            
        soup_dl, _ = scraper.get_soup(dl_sub_url, referer=release_url)
        if not soup_dl:
            sys.exit(1)
            
        btn = soup_dl.select_one("a.downloadButton") or soup_dl.select_one("a.btn") or soup_dl.find("a", class_=re.compile("download"))
        if not btn:
            sys.exit(1)
            
        btn_url = urljoin("https://www.apkmirror.com", btn["href"])
        soup_final, _ = scraper.get_soup(btn_url, referer=dl_sub_url)
        if not soup_final:
            sys.exit(1)
            
        dl_link = soup_final.select_one("a[data-google-vignette='false'][rel='nofollow']") or soup_final.select_one("span > a[rel=nofollow]") or soup_final.find("a", string=re.compile("here", re.I))
        if not dl_link:
            sys.exit(1)
            
        final_download_url = urljoin("https://www.apkmirror.com", dl_link["href"])
        scraper.download(final_download_url, dest_path, is_bundle, btn_url)

    # ------------------ UPTODOWN HANDLERS ------------------
    elif mode == "uptodown_pkg":
        resolved_pkg = None
        if "youtube-music" in url: resolved_pkg = "com.google.android.apps.youtube.music"
        elif "youtube" in url: resolved_pkg = "com.google.android.youtube"
        elif "photos" in url: resolved_pkg = "com.google.android.apps.photos"
        elif "reddit" in url: resolved_pkg = "com.reddit.frontpage"
        elif "twitter" in url or "x-corp" in url: resolved_pkg = "com.twitter.android"
        elif "messenger" in url: resolved_pkg = "com.facebook.orca"
        elif "facebook" in url: resolved_pkg = "com.facebook.katana"
        elif "threads" in url: resolved_pkg = "com.instagram.barcelona"
        elif "instagram" in url: resolved_pkg = "com.instagram.android"
        elif "waze" in url: resolved_pkg = "com.waze"

        soup, _ = scraper.get_soup(f"{url}/download")
        if soup:
            th = soup.find(lambda e: e.name in ("th", "td") and "package name" in e.text.lower())
            if th and th.find_next_sibling("td"):
                pkg = th.find_next_sibling("td").get_text(strip=True)
                if pkg and "." in pkg:
                    print(f"PKG:{pkg}")
                    return
            m = re.search(r'play\.google\.com/store/apps/details\?id=([\w.]+)', str(soup))
            if m:
                print(f"PKG:{m.group(1)}")
                return
        print(f"PKG:{resolved_pkg}" if resolved_pkg else "PKG:UNKNOWN")

    elif mode == "uptodown_vers":
        soup, _ = scraper.get_soup(f"{url}/versions")
        if soup:
            for el in soup.select(".version"):
                if t := el.get_text(strip=True): print(t)

    elif mode == "uptodown_dl":
        version = sys.argv[3].strip() if len(sys.argv) > 3 else ""
        dest_path = sys.argv[4].strip() if len(sys.argv) > 4 else ""
        arch = sys.argv[5].strip() if len(sys.argv) > 5 else "all"
        dpi = sys.argv[6].strip() if len(sys.argv) > 6 else ""
        version_code = sys.argv[7].strip() if len(sys.argv) > 7 else ""
        if arch == "arm-v7a": arch = "armeabi-v7a"
        
        soup, _ = scraper.get_soup(f"{url}/versions")
        
        def get_data_code(s):
            if not s: return None
            detail_app = s.select_one("#detail-app-name")
            if detail_app and "data-code" in detail_app.attrs:
                return detail_app["data-code"]
            elem = s.find(attrs={"data-code": True})
            if elem:
                return elem["data-code"]
            m = re.search(r'data-code=["\'](\d+)["\']', str(s))
            if m:
                return m.group(1)
            return None

        data_code = get_data_code(soup)
        if not data_code:
            log(f"Uptodown data-code not found, forcing Cloudflare solver for {url}...")
            soup, _ = scraper.get_soup(f"{url}/versions", force_solve=True)
            data_code = get_data_code(soup)

        if not data_code:
            log(f"Detail app data-code not found on Uptodown page for {url}")
            sys.exit(1)
            
        ver_url_data = None
        is_bundle = False
        entry_file_id = None

        def find_version(match_code=True):
            clean_target_v = re.sub(r'-(all|arm64-v8a|armeabi-v7a|arm-v7a|x86_64|x86)$', '', version, flags=re.I).strip()
            norm_v = version.replace(" ", "").lower()
            norm_clean = clean_target_v.replace(" ", "").lower()
            for i in range(1, 21):
                _, r = scraper.get_soup(f"{url}/apps/{data_code}/versions/{i}", referer=f"{url}/versions")
                if not r or not r.text: continue
                try:
                    data = json.loads(r.text).get("data", [])
                except Exception:
                    continue
                if not data:
                    break
                for entry in data:
                    entry_ver = str(entry.get("version", "")).strip()
                    norm_entry = entry_ver.replace(" ", "").lower()
                    if entry_ver in (version, clean_target_v) or norm_entry in (norm_v, norm_clean):
                        if match_code and version_code and str(entry.get("versionCode", "")) != str(version_code):
                            continue
                        f_id = entry.get("fileID") or entry.get("fileId")
                        return entry.get("versionURL", {}), (str(entry.get("kindFile", "")).lower() == "xapk"), (str(f_id) if f_id else None)
            return None, False, None

        ver_url_data, is_bundle, entry_file_id = find_version(match_code=True)
        if not ver_url_data and version_code:
            ver_url_data, is_bundle, entry_file_id = find_version(match_code=False)

        if not ver_url_data:
            log(f"Uptodown version {version} not found.")
            sys.exit(1)

        def build_ver_url(vdata):
            if isinstance(vdata, str):
                return vdata.strip()
            if isinstance(vdata, dict):
                parts = [
                    str(vdata.get("url", "")).strip("/"),
                    str(vdata.get("extraURL", "")).strip("/"),
                    str(vdata.get("versionID", "")).strip("/"),
                ]
                return "/".join(p for p in parts if p)
            return ""

        ver_url = build_ver_url(ver_url_data)
        if not ver_url:
            log("Uptodown version URL could not be constructed.")
            sys.exit(1)

        dl_page_url = ver_url
        soup_ver, _ = scraper.get_soup(ver_url, referer=f"{url}/versions")
        if not soup_ver: sys.exit(1)
        
        btn_variants = soup_ver.select_one(".button.variants")
        matched_id = None

        if btn_variants and (data_version := btn_variants.get("data-version")):
            base_url = url.rsplit("/", 1)[0]
            _, r_files = scraper.get_soup(f"{base_url}/app/{data_code}/version/{data_version}/files", referer=ver_url)
            files_html = ""
            if r_files and r_files.text:
                try:
                    files_html = json.loads(r_files.text).get("content", "")
                except Exception:
                    files_html = ""
            soup_files = BeautifulSoup(files_html, 'html.parser')
            content = soup_files.select_one(".content")
            
            first_id = None
            first_is_bundle = False
            node_arch = ""
            if content:
                for child in content.children:
                    if not getattr(child, "name", None): continue
                    if "variant" not in child.get("class", []):
                        node_arch = child.get_text(strip=True)
                        continue
                    
                    file_type_tag = child.select_one(".v-file > span")
                    cur_bundle = file_type_tag.get_text(strip=True).lower() == "xapk" if file_type_tag else False
                    v_rep = child.select_one(".v-report")
                    cur_id = v_rep["data-file-id"] if v_rep and "data-file-id" in v_rep.attrs else None
                    if not cur_id: continue

                    if first_id is None:
                        first_id = cur_id
                        first_is_bundle = cur_bundle

                    if is_arch_compat(node_arch, arch):
                        matched_id = cur_id
                        is_bundle = cur_bundle
                        break

            if not matched_id and first_id:
                matched_id = first_id
                is_bundle = first_is_bundle

            if matched_id:
                dl_page_url = f"{url}/download/{matched_id}-x"
                soup_ver, _ = scraper.get_soup(dl_page_url, referer=ver_url)

        def extract_uptodown_dl(soup_obj):
            if not soup_obj:
                return None
            btn = (
                soup_obj.select_one("#detail-download-button[data-url]")
                or soup_obj.select_one("button.download[data-url]")
                or soup_obj.select_one("a.download[data-url]")
                or soup_obj.select_one("[id*='download'][data-url]")
                or soup_obj.select_one(".button-group [data-url]")
            )
            if btn and btn.get("data-url"):
                raw = btn["data-url"].strip()
                if raw.startswith(("http://", "https://")):
                    return raw
                return f"https://dw.uptodown.com/dwn/{raw.lstrip('/')}"
            direct_a = soup_obj.select_one("a[href*='dw.uptodown.com/dwn/']")
            if direct_a and direct_a.get("href"):
                return direct_a["href"].strip()
            m = re.search(r"https://dw\.uptodown\.com/dwn/[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]+", str(soup_obj))
            if m:
                return m.group(0)
            return None

        final_dl_url = extract_uptodown_dl(soup_ver)

        # Fallback: try direct /download/<fileID>-x page from versions JSON if not yet visited
        if not final_dl_url and entry_file_id and entry_file_id != matched_id:
            dl_page_url = f"{url}/download/{entry_file_id}-x"
            soup_ver, _ = scraper.get_soup(dl_page_url, referer=ver_url)
            final_dl_url = extract_uptodown_dl(soup_ver)

        # Fallback: retry final download page once with fresh session cookies
        if not final_dl_url:
            soup_ver, _ = scraper.get_soup(dl_page_url, referer=ver_url, force_solve=True)
            final_dl_url = extract_uptodown_dl(soup_ver)

        if not final_dl_url:
            page_html = str(soup_ver).lower() if soup_ver else ""
            if "turnstile" in page_html or "ondownloadturnstileapiloaded" in page_html:
                log("Uptodown download is gated behind Cloudflare Turnstile on this page; falling back to next source.")
            else:
                log("Uptodown download button missing.")
            sys.exit(1)

        scraper.download(final_dl_url, dest_path, is_bundle, dl_page_url)

    # ------------------ APKPURE DIRECT / VERSIONCODE HANDLER ------------------
    elif mode == "apkpure_dl":
        pkg_name = url.strip()
        version = sys.argv[3].strip() if len(sys.argv) > 3 else ""
        dest_path = sys.argv[4].strip() if len(sys.argv) > 4 else ""
        arch = sys.argv[5].strip() if len(sys.argv) > 5 else "arm64-v8a"
        version_code = sys.argv[6].strip() if len(sys.argv) > 6 else ""
        include_stock = sys.argv[7].strip() if len(sys.argv) > 7 else ""
        if not download_apkpure_direct(pkg_name, version, dest_path, arch, version_code, include_stock):
            sys.exit(1)

if __name__ == "__main__":
    main()
EOF
	fi
}

run_python_backend() {
	python3 -u "$TEMP_DIR/network_engine.py" "$@"
}

setup_python_backend

# -------------------- github wrappers --------------------
get_github_resp() {
	__GITHUB_URL__="${1%/}"
	__GITHUB_RESP__=$(run_python_backend "github_pkg" "$__GITHUB_URL__") || return 1
}

get_github_pkg_name() { 
	local pkg=$(grep -oP '^PKG:\K.*' <<<"${__GITHUB_RESP__:-}" | head -1)
	echo "${pkg:-UNKNOWN}"
}

get_github_vers() { 
	run_python_backend "github_vers" "${__GITHUB_URL__:-}"
}

dl_github() {
	local url="${1%/}" version=$2 output=$3 arch=$4 dpi=$5 vcode=${6:-}
	rm -f "${output}" "${output}.apkm" "${output}.is_bundle" "${output}.apkm.is_bundle"

	if ! run_python_backend "github_dl" "$url" "$version" "$output" "$arch" "$dpi" "$vcode" >/dev/null; then
		return 1
	fi
	[[ -f "$output" || -f "${output}.apkm" ]]
}

# -------------------- apkmirror wrappers --------------------
get_apkmirror_resp() {
	__APKMIRROR_URL__="${1%/}"
	__APKMIRROR_CAT__="${__APKMIRROR_URL__##*/}"
	__APKMIRROR_RESP__=$(run_python_backend "apkmirror_pkg" "$__APKMIRROR_URL__") || return 1
}

get_apkmirror_pkg_name() { 
	local pkg=$(grep -oP '^PKG:\K.*' <<<"${__APKMIRROR_RESP__:-}" | head -1)
	if [ -z "$pkg" ] || [ "$pkg" = "UNKNOWN" ]; then
		case "${__APKMIRROR_URL__,,}" in
			*youtube-music*) pkg="com.google.android.apps.youtube.music" ;;
			*youtube*) pkg="com.google.android.youtube" ;;
			*photos*) pkg="com.google.android.apps.photos" ;;
			*reddit*) pkg="com.reddit.frontpage" ;;
			*twitter*|*x*) pkg="com.twitter.android" ;;
			*messenger*) pkg="com.facebook.orca" ;;
			*facebook*) pkg="com.facebook.katana" ;;
			*threads*) pkg="com.instagram.barcelona" ;;
			*instagram*) pkg="com.instagram.android" ;;
		esac
	fi
	echo "${pkg:-UNKNOWN}"
}

get_apkmirror_vers() { run_python_backend "apkmirror_vers" "${__APKMIRROR_URL__:-}"; }

dl_apkmirror() {
	local url="${1%/}" version=$2 output=$3 arch=$4 dpi=$5 vcode=${6:-}
	if [[ -f "${output}.apkm" || -f "${output}" ]]; then return 0; fi
	rm -f "${output}.is_bundle" "${output}.apkm.is_bundle"
	
	if ! run_python_backend "apkmirror_dl" "$url" "$version" "$output" "$arch" "$dpi" "$vcode" >/dev/null; then
		return 1
	fi
	[[ -f "$output" || -f "${output}.apkm" ]]
}

# -------------------- uptodown wrappers --------------------
get_uptodown_resp() { 
	__UPTODOWN_URL__="${1%/}"
	__UPTODOWN_RESP__=$(run_python_backend "uptodown_pkg" "$__UPTODOWN_URL__") || return 1
}

get_uptodown_pkg_name() { 
	local pkg=$(grep -oP '^PKG:\K.*' <<<"${__UPTODOWN_RESP__:-}" | head -1)
	if [ -z "$pkg" ] || [ "$pkg" = "UNKNOWN" ]; then
		case "${__UPTODOWN_URL__,,}" in
			*youtube-music*) pkg="com.google.android.apps.youtube.music" ;;
			*youtube*) pkg="com.google.android.youtube" ;;
			*photos*) pkg="com.google.android.apps.photos" ;;
			*reddit*) pkg="com.reddit.frontpage" ;;
			*twitter*|*x*) pkg="com.twitter.android" ;;
			*messenger*) pkg="com.facebook.orca" ;;
			*facebook*) pkg="com.facebook.katana" ;;
			*threads*) pkg="com.instagram.barcelona" ;;
			*instagram*) pkg="com.instagram.android" ;;
		esac
	fi
	echo "${pkg:-UNKNOWN}"
}

get_uptodown_vers() { run_python_backend "uptodown_vers" "${__UPTODOWN_URL__:-}"; }

dl_uptodown() {
	local url="${1%/}" version=$2 output=$3 arch=$4 dpi=$5 vcode=${6:-}
	rm -f "${output}.is_bundle" "${output}.apkm.is_bundle"
	
	if ! run_python_backend "uptodown_dl" "$url" "$version" "$output" "$arch" "$dpi" "$vcode" >/dev/null; then
		return 1
	fi
	[[ -f "$output" || -f "${output}.apkm" ]]
}

# -------------------- archive --------------------
dl_archive() {
	local url=$1 version=$2 output=$3 arch=$4 dpi=$5 vcode=${6:-}
	local path output_m version=${version// /}
	local version_f=${version#v}

	if [[ -f "${output}.apkm" || -f "${output}" ]]; then return 0; fi

	local arch_query="${arch// /}"
	if [ "$arch_query" = "arm-v7a" ]; then arch_query="armeabi-v7a"; fi

	if ! path=$(grep -m1 "${version_f}-${arch_query}" <<<"${__ARCHIVE_RESP__:-}"); then
		if ! path=$(grep -m1 "${version_f}-${arch// /}" <<<"${__ARCHIVE_RESP__:-}"); then
			path=$(grep -m1 "${version_f}-all" <<<"${__ARCHIVE_RESP__:-}") || return 1
		fi
	fi

	if [ "${path##*.}" = "apkm" ]; then
		req "${url}/${path}" "${output}.apkm" || return 1
	else
		req "${url}/${path}" "${output}" || return 1
	fi
}
get_archive_resp() {
	local r
	r=$(req "$1" -) || return 1
	__ARCHIVE_RESP__=$(sed -n 's;^<a href="\(.*\)"[^"]*;\1;p' <<<"$r")
	__ARCHIVE_PKG_NAME__=$(awk -F/ '{print $NF}' <<<"$1")
}
get_archive_vers() { sed 's/^[^-]*-//;s/-\(all\|arm64-v8a\|arm-v7a\|armeabi-v7a\|x86_64\|x86\)\.apk//g' <<<"${__ARCHIVE_RESP__:-}"; }
get_archive_pkg_name() { echo "${__ARCHIVE_PKG_NAME__:-UNKNOWN}"; }

# -------------------- direct --------------------
dl_direct() {
	local url=$1 version=${2// /-} output=$3 arch=$4 _dpi=$5 vcode=${6:-}
	local version_f=${version#v}
	if ! grep -q "${version_f}-${arch// /}" <<<"$url"; then
		epr "Given direct-dlurl for $output is not compatible. Set proper 'arch' and 'version' options."
		return 1
	fi
	if [[ "${url##*.}" == "apkm" ]]; then
		req "$url" "${output}.apkm" || return 1
	else
		req "$url" "${output}" || return 1
	fi
}
get_direct_vers() { cut -d- -f2 <<<"${__DIRECT_APKNAME__:-}"; }
get_direct_pkg_name() { cut -d- -f1 <<<"${__DIRECT_APKNAME__:-}"; }
get_direct_resp() { __DIRECT_APKNAME__=$(awk -F/ '{print $NF}' <<<"$1"); }

# -------------------- apkpure / apkeep fallback --------------------
get_apkeep() {
	local apkeep_bin="${TEMP_DIR}/apkeep"
	if [[ -x "$apkeep_bin" ]]; then return 0; fi

	local machine target_triple
	machine=$(uname -m)
	case "$machine" in
		x86_64|amd64) target_triple="x86_64-unknown-linux-gnu" ;;
		aarch64|arm64) target_triple="aarch64-unknown-linux-gnu" ;;
		*)
			wpr "apkeep binary not available for architecture '${machine}'"
			return 1
			;;
	esac

	local dl_url="https://github.com/EFForg/apkeep/releases/latest/download/apkeep-${target_triple}"
	pr "Getting '${apkeep_bin}' from '${dl_url}'"
	if [ -n "${GH_HEADER-}" ]; then
		_req "$dl_url" "$apkeep_bin" -H "$GH_HEADER" || return 1
	else
		_req "$dl_url" "$apkeep_bin" || return 1
	fi
	chmod +x "$apkeep_bin"
	[[ -x "$apkeep_bin" ]]
}

validate_apkpure_file() {
	local file_path=$1 pkg_name=$2 req_vcode=${3:-}
	[[ -f "$file_path" ]] || return 1

	# 1. Validate ZIP integrity and guard against legacy Android 9 Facebook (.dex.spo) builds
	local check_res
	check_res=$(python3 - "$file_path" "$pkg_name" << 'PYEOF'
import io, sys, zipfile
p, pkg = sys.argv[1], sys.argv[2]
try:
    with open(p, "rb") as f:
        if f.read(2) != b"PK":
            print("INVALID_ZIP")
            sys.exit(0)
    with zipfile.ZipFile(p, "r") as z:
        names = z.namelist()
        is_bundle = any(n.endswith(".apk") for n in names)
        if not is_bundle and "AndroidManifest.xml" not in names:
            print("INVALID_ZIP")
            sys.exit(0)
        if pkg == "com.facebook.katana":
            marker = "assets/secondary-program-dex-jars/store-0.dex.spo"
            if marker in names:
                print("REJECT_DEX_SPO")
                sys.exit(0)
            if is_bundle:
                for inner in names:
                    if inner.endswith(".apk") and (inner in ("base.apk", f"{pkg}.apk") or "split" not in inner):
                        try:
                            with zipfile.ZipFile(io.BytesIO(z.read(inner)), "r") as iz:
                                if marker in iz.namelist():
                                    print("REJECT_DEX_SPO")
                                    sys.exit(0)
                        except Exception:
                            pass
        print("BUNDLE" if is_bundle else "APK")
except Exception:
    print("INVALID_ZIP")
PYEOF
)

	if [[ "$check_res" == "REJECT_DEX_SPO" ]]; then
		wpr "Rejected legacy Android 9 Facebook archive (contains store-0.dex.spo): $file_path"
		return 1
	elif [[ "$check_res" != "BUNDLE" && "$check_res" != "APK" ]]; then
		wpr "Rejected invalid APKPure archive: $file_path"
		return 1
	fi

	# 2. If an exact versionCode was requested, verify it via aapt/aapt2 when available
	if [[ -n "$req_vcode" ]]; then
		local aapt_bin=""
		if command -v aapt >/dev/null 2>&1; then aapt_bin=$(command -v aapt)
		elif command -v aapt2 >/dev/null 2>&1; then aapt_bin=$(command -v aapt2)
		elif [[ -n "${ANDROID_HOME:-}" ]]; then aapt_bin=$(find "$ANDROID_HOME/build-tools" -name "aapt" -type f 2>/dev/null | sort -V | tail -1)
		elif [[ -f "${AAPT2:-}" ]]; then aapt_bin="$AAPT2"; fi

		if [[ -n "$aapt_bin" && -x "$aapt_bin" ]]; then
			local check_apk="$file_path" tmp_vc_dir=""
			if [[ "$check_res" == "BUNDLE" ]]; then
				tmp_vc_dir=$(mktemp -d -p "$TEMP_DIR" apkpure_vc.XXXXXX)
				unzip -o -q -j "$file_path" "base.apk" -d "$tmp_vc_dir" >/dev/null 2>&1 \
					|| unzip -o -q -j "$file_path" "${pkg_name}.apk" -d "$tmp_vc_dir" >/dev/null 2>&1 \
					|| unzip -o -q -j "$file_path" "*.apk" -d "$tmp_vc_dir" >/dev/null 2>&1
				check_apk=$(find "$tmp_vc_dir" -name "*.apk" | head -1)
			fi
			if [[ -n "$check_apk" && -f "$check_apk" ]]; then
				local actual_vc
				actual_vc=$( ("$aapt_bin" dump badging "$check_apk" 2>/dev/null || true) | grep -m1 "versionCode=" | sed -E "s/.*versionCode='([0-9]+)'.*/\1/" )
				if [[ -n "$actual_vc" && "$actual_vc" != "$req_vcode" ]]; then
					wpr "Rejected APKPure archive for ${pkg_name}: versionCode mismatch (got ${actual_vc}, wanted ${req_vcode})"
					[[ -n "$tmp_vc_dir" ]] && rm -rf "$tmp_vc_dir"
					return 1
				fi
			fi
			[[ -n "$tmp_vc_dir" ]] && rm -rf "$tmp_vc_dir"
		fi
	fi

	echo "$check_res"
	return 0
}

dl_apkeep() {
	local pkg_name=$1 version=$2 output=$3 arch=$4 raw_version=${5:-} vcode=${6:-}
	get_apkeep || return 1

	local apkeep_bin="${TEMP_DIR}/apkeep"
	local apkeep_arch="$arch"
	if [[ "$apkeep_arch" == "arm-v7a" ]]; then apkeep_arch="armeabi-v7a"; fi

	local clean_v
	clean_v=$(sed -E 's/-(all|arm64-v8a|armeabi-v7a|arm-v7a|x86_64|x86)$//I' <<<"$version")

	local ver_candidates=()
	local v_try
	for v_try in "$version" "$clean_v" "$raw_version"; do
		[[ -z "$v_try" ]] && continue
		if ! isoneof "$v_try" "${ver_candidates[@]}"; then
			ver_candidates+=("$v_try")
		fi
		if [[ "$v_try" == *-* && "$v_try" != *" - "* ]]; then
			local spaced="${v_try/-/ - }"
			if ! isoneof "$spaced" "${ver_candidates[@]}"; then
				ver_candidates+=("$spaced")
			fi
		fi
	done

	local opt_candidates=()
	if [[ -n "$apkeep_arch" && "$apkeep_arch" != "all" && "$apkeep_arch" != "both" && "$apkeep_arch" != "universal" ]]; then
		opt_candidates+=("acknowledge_dangers=true,arch=${apkeep_arch}")
	fi
	opt_candidates+=("acknowledge_dangers=true")

	local apkeep_dir
	apkeep_dir=$(mktemp -d -p "$TEMP_DIR" apkeep_tmp.XXXXXX)
	local dl_file="" kind=""

	for v_try in "${ver_candidates[@]}"; do
		for opt in "${opt_candidates[@]}"; do
			rm -f "${apkeep_dir}"/* 2>/dev/null || :
			pr "[apkeep] Trying APKPure: ${pkg_name}@${v_try} (${opt})"
			if "$apkeep_bin" -a "${pkg_name}@${v_try}" -d apk-pure -o "$opt" "$apkeep_dir" 2>&1; then
				dl_file=$(find "$apkeep_dir" -maxdepth 1 -type f \( -name "*.apk" -o -name "*.xapk" -o -name "*.apkm" \) -size +0c | head -1)
				if [[ -n "$dl_file" && -f "$dl_file" ]]; then
					if kind=$(validate_apkpure_file "$dl_file" "$pkg_name" "$vcode"); then
						break 2
					fi
					rm -f "$dl_file"
					dl_file=""
				fi
			fi
		done
	done

	if [[ -z "$dl_file" || ! -f "$dl_file" ]]; then
		rm -rf "$apkeep_dir"
		return 1
	fi

	if [[ "$kind" == "BUNDLE" ]]; then
		mv -f "$dl_file" "${output}.apkm"
	else
		mv -f "$dl_file" "${output}"
	fi

	rm -rf "$apkeep_dir"
	[[ -f "$output" || -f "${output}.apkm" ]]
}

dl_apkpure_direct() {
	local pkg_name=$1 version=$2 output=$3 arch=$4 vcode=${5:-} include_stock=${6:-}
	rm -f "${output}" "${output}.apkm" "${output}.is_bundle" "${output}.apkm.is_bundle"

	# Direct d.apkpure.com (by exact versionCode) + APKPure Android 14 mobile JSON API
	if run_python_backend "apkpure_dl" "$pkg_name" "$version" "$output" "$arch" "$vcode" "$include_stock" >/dev/null; then
		local cand=""
		if [[ -f "${output}.apkm" ]]; then cand="${output}.apkm"
		elif [[ -f "${output}" ]]; then cand="${output}"; fi
		if [[ -n "$cand" ]] && validate_apkpure_file "$cand" "$pkg_name" "$vcode" >/dev/null; then
			return 0
		fi
		rm -f "${output}" "${output}.apkm" "${output}.is_bundle"
	fi
	return 1
}

dl_apkpure() {
	local pkg_name=$1 version=$2 output=$3 arch=$4 raw_version=${5:-} vcode=${6:-} include_stock=${7:-}

	# 1. Try direct d.apkpure.com (by exact versionCode) + APKPure Android 14 mobile JSON API
	if dl_apkpure_direct "$pkg_name" "$version" "$output" "$arch" "$vcode" "$include_stock"; then
		return 0
	fi

	# 2. Fallback to EFForg/apkeep binary (with versionCode & .dex.spo validation)
	dl_apkeep "$pkg_name" "$version" "$output" "$arch" "$raw_version" "$vcode"
}
# --------------------------------------------------

build_rv() {
	eval "declare -A args=${1#*=}"
	export __TARGET_VERSION_CODE__=""
	export __TARGET_VERSION__=""
	local version="" pkg_name=""
	local mode_arg=${args[build_mode]:-} version_mode=${args[version]:-} version_code_mode=${args[version_code]:-}
	local app_name=${args[app_name]:-}
	local app_name_l
	app_name_l=$(iconv -f utf-8 -t ascii//TRANSLIT <<<"$app_name" 2>/dev/null || echo "$app_name")
	app_name_l=$(echo "$app_name_l" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g' | sed -E 's/^-+|-+$//g')
	local table=${args[table]:-}
	local dl_from=${args[dl_from]:-}
	local arch=${args[arch]:-}
	local arch_f="${arch// /}"

	local p_patcher_args=()
	if [[ -n "${args[excluded_patches]:-}" ]]; then p_patcher_args+=("$(join_args "${args[excluded_patches]}" -d)"); fi
	if [[ -n "${args[included_patches]:-}" ]]; then p_patcher_args+=("$(join_args "${args[included_patches]}" -e)"); fi
	[[ "${args[exclusive_patches]:-}" == true ]] && p_patcher_args+=("--exclusive")

	local tried_dl=()
	if [[ -n "${args[pkg_name]:-}" ]]; then
		pkg_name="${args[pkg_name]}"
	else
		for dl_p in "${DL_SRCS[@]}"; do
			if [[ -z "${args[${dl_p}_dlurl]:-}" ]]; then continue; fi
			if ! get_${dl_p}_resp "${args[${dl_p}_dlurl]}" || ! pkg_name=$(get_"${dl_p}"_pkg_name) || [[ -z "$pkg_name" || "$pkg_name" == "UNKNOWN" ]]; then
				args[${dl_p}_dlurl]=""
				epr "ERROR: Could not find ${table} in ${dl_p}"
				continue
			fi
			tried_dl+=("$dl_p")
			dl_from=$dl_p
			break
		done
	fi

	if [[ -z "$pkg_name" || "$pkg_name" == "UNKNOWN" ]]; then
		epr "empty pkg name, not building ${table}."
		return 0
	fi
	pr "Package name of '${table}' is '$pkg_name'"

	local list_patches
	local is_experimental="false"
	if [ "$version_mode" = "experimental" ]; then is_experimental="true"; fi
	list_patches=$(patches_list "${args[cli]}" "${args[ptjar]}" "$pkg_name" "$is_experimental") || return 1

	local get_latest_ver=false
	if isoneof "$version_mode" "auto" "experimental"; then
		get_patch_last_supported_ver "$list_patches" "$pkg_name" "${args[included_patches]:-}" "$is_experimental" "${args[arch]}" || true
		if [[ -z "$__TARGET_VERSION__" ]]; then 
			get_latest_ver="true"
			p_patcher_args+=("-f")
		else
			version="$__TARGET_VERSION__"
			p_patcher_args+=("-f")
		fi
	elif [ "$version_mode" = "latest" ]; then
		get_latest_ver="true"
		p_patcher_args+=("-f")
	elif [ "$version_mode" = "beta" ]; then
		get_latest_ver="true"
		p_patcher_args+=("-f")
	else
		version=$version_mode
		p_patcher_args+=("-f")
	fi

	# Apply manual version code from config.toml if provided
	if [[ -n "${version_code_mode:-}" ]]; then
		export __TARGET_VERSION_CODE__="$version_code_mode"
	fi

	if [[ $get_latest_ver == true ]]; then
		if [[ "$version_mode" == beta ]]; then __AAV__="true"; else __AAV__="false"; fi
		
		# Scan through sources in priority order to securely fetch the latest version
		for dl_p in "${DL_SRCS[@]}"; do
			if [[ -n "${args[${dl_p}_dlurl]:-}" ]]; then
				dl_from=$dl_p
				
				# Initialize the URL variable to prevent unbound variable errors
				if [[ "$dl_p" == "apkmirror" ]]; then __APKMIRROR_URL__="${args[${dl_p}_dlurl]}"
				elif [[ "$dl_p" == "uptodown" ]]; then __UPTODOWN_URL__="${args[${dl_p}_dlurl]}"
				elif [[ "$dl_p" == "github" ]]; then __GITHUB_URL__="${args[${dl_p}_dlurl]}"
				elif [[ "$dl_p" == "archive" ]]; then __ARCHIVE_URL__="${args[${dl_p}_dlurl]}"
				elif [[ "$dl_p" == "direct" ]]; then __DIRECT_APKNAME__=$(awk -F/ '{print $NF}' <<<"${args[${dl_p}_dlurl]}"); fi
				
				if ! get_${dl_p}_resp "${args[${dl_p}_dlurl]}"; then
					continue
				fi
				pkgvers=$(get_"${dl_from}"_vers)
				version=$(get_highest_ver <<<"$pkgvers") || version=$(head -1 <<<"$pkgvers")
				
				# Break out of the loop once a valid version is found
				if [[ -n "$version" ]]; then 
					break
				fi
			fi
		done
	fi
	
	if [[ -z "$version" ]]; then
		epr "empty version, not building ${table}."
		return 0
	fi

	if [[ "$mode_arg" == module ]]; then
		build_mode_arr=(module)
	elif [[ "$mode_arg" == apk ]]; then
		build_mode_arr=(apk)
	elif [[ "$mode_arg" == both ]]; then
		build_mode_arr=(apk module)
	fi

	local version_f=${version// /}
	version_f=${version_f#v}

	if [[ -n "${__TARGET_VERSION_CODE__:-}" ]]; then
		pr "Choosing version '${version_f}' (Code: ${__TARGET_VERSION_CODE__}) for ${table}"
	else
		pr "Choosing version '${version_f}' for ${table}"
	fi

	local stock_apk="${TEMP_DIR}/${pkg_name}-${version_f}-${arch_f}.apk"
	local stock_file=""

	if [[ -f "${stock_apk}.apkm" ]]; then
		stock_file="${stock_apk}.apkm"
	elif [[ -f "${stock_apk}" ]]; then
		stock_file="${stock_apk}"
	fi

	if [[ -z "$stock_file" ]]; then
		local apkpure_fast_tried=false
		for dl_p in "${DL_SRCS[@]}"; do
			if [[ -z "${args[${dl_p}_dlurl]:-}" ]]; then continue; fi
			pr "Downloading '${table}' from '${dl_p}'"
			if [[ "$dl_p" == "archive" ]] && ! isoneof "$dl_p" "${tried_dl[@]}"; then
				if ! get_${dl_p}_resp "${args[${dl_p}_dlurl]}"; then
					epr "ERROR: Could not get '${table}' from '${dl_p}'"
					continue
				fi
			fi
			if ! dl_${dl_p} "${args[${dl_p}_dlurl]}" "$version_f" "$stock_apk" "$arch" "${args[dpi]:-}" "${__TARGET_VERSION_CODE__:-}"; then
				epr "ERROR: Could not download '${table}' from '${dl_p}' with version '${version_f}', arch '${arch}', dpi '${args[dpi]:-}'"
				# Fast-path: when exact versionCode is known and APKMirror fails, try d.apkpure.com (~1.5s) before paginating Uptodown
				if [[ "$dl_p" == "apkmirror" && -n "${__TARGET_VERSION_CODE__:-}" && "$apkpure_fast_tried" != true ]]; then
					apkpure_fast_tried=true
					pr "Fast-path: trying 'apkpure' by exact versionCode '${__TARGET_VERSION_CODE__}' before Uptodown"
					if dl_apkpure_direct "$pkg_name" "$version_f" "$stock_apk" "$arch" "${__TARGET_VERSION_CODE__:-}" "${args[include_stock]:-}"; then
						if [[ -f "${stock_apk}.apkm" ]]; then
							stock_file="${stock_apk}.apkm"
							break
						elif [[ -f "${stock_apk}" ]]; then
							stock_file="${stock_apk}"
							break
						fi
					fi
				fi
				continue
			fi
			if [[ -f "${stock_apk}.apkm" ]]; then
				stock_file="${stock_apk}.apkm"
				break
			elif [[ -f "${stock_apk}" ]]; then
				stock_file="${stock_apk}"
				break
			fi
		done
		if [[ -z "$stock_file" ]]; then
			if [[ "$apkpure_fast_tried" == true ]]; then
				pr "Downloading '${table}' from 'apkpure' (apkeep fallback)"
				if dl_apkeep "$pkg_name" "$version_f" "$stock_apk" "$arch" "$version" "${__TARGET_VERSION_CODE__:-}"; then
					if [[ -f "${stock_apk}.apkm" ]]; then
						stock_file="${stock_apk}.apkm"
					elif [[ -f "${stock_apk}" ]]; then
						stock_file="${stock_apk}"
					fi
				else
					epr "ERROR: Could not download '${table}' from 'apkpure' (apkeep) with version '${version_f}' (code '${__TARGET_VERSION_CODE__:-}'), arch '${arch}'"
				fi
			else
				pr "Downloading '${table}' from 'apkpure' (versionCode + apkeep fallback)"
				if dl_apkpure "$pkg_name" "$version_f" "$stock_apk" "$arch" "$version" "${__TARGET_VERSION_CODE__:-}" "${args[include_stock]:-}"; then
					if [[ -f "${stock_apk}.apkm" ]]; then
						stock_file="${stock_apk}.apkm"
					elif [[ -f "${stock_apk}" ]]; then
						stock_file="${stock_apk}"
					fi
				else
					epr "ERROR: Could not download '${table}' from 'apkpure' with version '${version_f}' (code '${__TARGET_VERSION_CODE__:-}'), arch '${arch}'"
				fi
			fi
		fi
		if [[ -z "$stock_file" ]]; then
			epr "Stock apk not found ($stock_apk)"
			return 0
		fi
	fi

	local sig_op
	if [[ "${stock_file##*.}" == "apkm" ]]; then
		rm -rf "${stock_apk}-zip" || :
		unzip -o -q -j "${stock_file}" -d "${stock_apk}-zip" >/dev/null 2>&1
		for a in "${stock_apk}"-zip/*.apk; do
			if ! sig_op=$(check_sig "$a" "$pkg_name" 2>&1); then
				epr "Not building $table, apk signature mismatch '$a': $sig_op"
				return 0
			fi
		done
		rm -rf "${stock_apk}-zip" || :
	else
		if ! sig_op=$(check_sig "$stock_file" "$pkg_name" 2>&1); then
			epr "Not building $table, apk signature mismatch '$stock_file': $sig_op"
			return 0
		fi
	fi

	# === Extract actual versionName from the fresh stock APK via AAPT2 ===
	local aapt_bin=""
	if command -v aapt >/dev/null 2>&1; then aapt_bin="aapt"
	elif command -v aapt2 >/dev/null 2>&1; then aapt_bin="aapt2"
	elif [[ -n "${ANDROID_HOME:-}" ]]; then aapt_bin=$(find "$ANDROID_HOME/build-tools" -name "aapt" 2>/dev/null | sort -r | head -1)
	elif [[ -f "${AAPT2:-}" ]]; then aapt_bin="$AAPT2"; fi

	if [[ -n "$aapt_bin" && -x "$aapt_bin" ]]; then
		local real_ver=""
		local check_apk="$stock_file"
		if [[ "${stock_file##*.}" == "apkm" ]]; then
			rm -rf "${stock_apk}-aapt" || :
			mkdir -p "${stock_apk}-aapt"
			unzip -o -q -j "${stock_file}" "base.apk" -d "${stock_apk}-aapt" >/dev/null 2>&1 || unzip -o -q -j "${stock_file}" "${pkg_name}.apk" -d "${stock_apk}-aapt" >/dev/null 2>&1 || unzip -o -q -j "${stock_file}" "*.apk" -d "${stock_apk}-aapt" >/dev/null 2>&1
			check_apk=$(find "${stock_apk}-aapt" -name "*.apk" | head -1)
		fi
		if [[ -n "$check_apk" && -f "$check_apk" ]]; then
			# ( ... || true) safely catches the SIGPIPE from grep -m1 closing the pipe early
			real_ver=$( ("$aapt_bin" dump badging "$check_apk" 2>/dev/null || true) | grep -m1 "versionName=" | sed -E "s/.*versionName='([^']+)'.*/\1/" )
			if [[ -n "$real_ver" ]]; then
				version_f="$real_ver"
				version="$real_ver"
			fi
		fi

		rm -rf "${stock_apk}-aapt" 2>/dev/null || :
	fi
	# =====================================================================

	local microg_patch
	microg_patch=$(grep "^Name: " <<<"$list_patches" | grep -i "gmscore\|microg" | head -1 || :)
	microg_patch=${microg_patch#*: }
	if [[ -n "$microg_patch" && "${p_patcher_args[*]}" =~ "$microg_patch" ]]; then
		wpr "You cant include/exclude microg patch as that's done by rvmm builder automatically."
		p_patcher_args=("${p_patcher_args[@]//-[ed] \"${microg_patch}\"/}")
		p_patcher_args=("${p_patcher_args[@]//-[ei] ${microg_patch}/}")
	fi

	# === Auto-filter Legacy vs NewX patches for Twitter/X (crimera/piko) ===
	if [[ "$pkg_name" == "com.twitter.android" ]] && grep -q "^Name: NewX:" <<<"$list_patches"; then
		local tw_major="${version_f%%.*}"
		local tw_patch
		if [[ "$tw_major" =~ ^[0-9]+$ ]] && (( tw_major >= 12 )); then
			pr "Detected Twitter/X v${version_f} (NewX): Auto-disabling legacy pre-v12 patches"
			while IFS= read -r tw_patch; do
				[[ -z "$tw_patch" ]] && continue
				if [[ "$tw_patch" != NewX:* && "$tw_patch" != "Disable Play Store updates" ]]; then
					p_patcher_args+=("-d \"${tw_patch}\"")
				fi
			done < <(grep "^Name: " <<<"$list_patches" | sed 's/^Name: //')
		elif [[ "$tw_major" =~ ^[0-9]+$ ]] && (( tw_major < 12 )); then
			pr "Detected Twitter/X v${version_f} (Legacy): Auto-disabling NewX patches"
			while IFS= read -r tw_patch; do
				[[ -z "$tw_patch" ]] && continue
				if [[ "$tw_patch" == NewX:* ]]; then
					p_patcher_args+=("-d \"${tw_patch}\"")
				fi
			done < <(grep "^Name: " <<<"$list_patches" | sed 's/^Name: //')
		fi
	fi
	# =======================================================================
	
	local patcher_args patched_apk build_mode
	local rv_brand_f
	rv_brand_f=$(iconv -f utf-8 -t ascii//TRANSLIT <<<"${args[rv_brand]}" 2>/dev/null || echo "${args[rv_brand]}")
	rv_brand_f=$(echo "$rv_brand_f" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g' | sed -E 's/^-+|-+$//g')
	if [[ -n "${args[patcher_args]:-}" ]]; then p_patcher_args+=("${args[patcher_args]}"); fi
	for build_mode in "${build_mode_arr[@]}"; do
		patcher_args=("${p_patcher_args[@]}")
		
		local display_mode
		if [[ "$build_mode" == "apk" ]]; then
			display_mode="APK"
		else
			display_mode="Module"
		fi
		pr "running compilation context: building \"${display_mode}\" variant of ${table}"
		
		if [[ -n "$microg_patch" ]]; then
			patched_apk="${TEMP_DIR}/${app_name_l}-${rv_brand_f}-${version_f}-${arch_f}-${build_mode}.apk"
		else
			patched_apk="${TEMP_DIR}/${app_name_l}-${rv_brand_f}-${version_f}-${arch_f}.apk"
		fi
		if [[ -n "$microg_patch" ]]; then
			if [[ "$build_mode" == apk ]]; then
				patcher_args+=("-e \"${microg_patch}\"")
			elif [[ "$build_mode" == module ]]; then
				patcher_args+=("-d \"${microg_patch}\"")
			fi
		fi

		local apk_output="${BUILD_DIR}/${app_name_l}-${rv_brand_f}-v${version_f}-${arch_f}.apk"
		local patch_input="$stock_file"

		if [[ "${NORB:-}" != true || ( ! -f "$patched_apk" && ! -f "$apk_output" ) ]]; then
			if ! patch_apk "$patch_input" "$patched_apk" "${patcher_args[*]}" "${args[cli]}" "${args[ptjar]}"; then
				epr "Building '${table}' failed!"
				return 0
			fi
		fi

		if [[ "$build_mode" == apk ]]; then
			if [[ "${NORB:-}" != true || ( ! -f "$patched_apk" && ! -f "$apk_output" ) ]]; then
				mv -f "$patched_apk" "$apk_output"
			else
				cp -f "$patched_apk" "$apk_output"
			fi
			pr "Built ${table} (non-root): '${apk_output}'"
			continue
		fi
		
		local base_template
		base_template=$(mktemp -d -p "$TEMP_DIR")
		cp -a $MODULE_TEMPLATE_DIR/. "$base_template"
		local upj="${table,,}-update.json"

		module_config "$base_template" "$pkg_name" "$version_f" "$arch"

		local p_vers=()
		for pj in ${args[ptjar]}; do
			local base="${pj##*/}"
			base="${base%.*}"
			# Matches semver patterns like 1.41.0, v1.41.0, 1.41.0-dev.5, v1.41.0-dev.5
			local p_v
			p_v=$(grep -oE 'v?[0-9]+(\.[0-9]+)+(-[a-zA-Z0-9.]+)?' <<<"$base" | head -1 || true)
			if [[ -n "$p_v" ]]; then
				p_vers+=("v${p_v#v}")
			else
				p_vers+=("${base}")
			fi
		done
		local patches_ver="${p_vers[*]}"

		module_prop \
			"${args[module_prop_name]:-}" \
			"${app_name} ${args[rv_brand]:-}" \
			"${version_f} (Patch ${patches_ver})" \
			"${app_name} ${args[rv_brand]:-} module" \
			"https://raw.githubusercontent.com/${GITHUB_REPOSITORY-}/update/${upj}" \
			"$base_template"


		local module_output="${app_name_l}-${rv_brand_f}-module-v${version_f}-${arch_f}.zip"
		pr "Packing module ${table}"
		cp -f "$patched_apk" "${base_template}/base.apk"

		if [[ "${args[include_stock]:-}" != "disable" ]]; then
			mkdir -p "${base_template}/stock/"
			if [[ "${args[include_stock]:-}" == "merged" ]]; then
				if [[ "${stock_file##*.}" == "apk" ]]; then
					cp -f "$stock_file" "${base_template}/stock/base.apk"
				else
					epr "Cannot use include-stock='merged' with a bundle. Please use 'split' in config.toml for $table."
					return 0
				fi
			elif [[ "${args[include_stock]:-}" == "split" ]]; then
				if [[ "${stock_file##*.}" == "apkm" ]]; then
					if [[ "$arch" == "arm64-v8a" ]]; then
						unzip -j "${stock_file}" '*.apk' -x '*x86_64.apk' -x '*x86.apk' -x '*armeabi_v7a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
					elif [[ "$arch" == "arm-v7a" ]]; then
						unzip -j "${stock_file}" '*.apk' -x '*x86_64.apk' -x '*x86.apk' -x '*arm64_v8a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
					elif [[ "$arch" == "x86" ]]; then
						unzip -j "${stock_file}" '*.apk' -x '*x86_64.apk' -x '*arm64_v8a.apk' -x '*armeabi_v7a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
					elif [[ "$arch" == "x86_64" ]]; then
						unzip -j "${stock_file}" '*.apk' -x '*x86.apk' -x '*arm64_v8a.apk' -x '*armeabi_v7a.apk' -d "${base_template}/stock/" >/dev/null 2>&1
					else
						unzip -j "${stock_file}" '*.apk' -x '*x86_64.apk' -x '*x86.apk' -d "${base_template}/stock/" >/dev/null 2>&1
					fi
					# Normalize APKPure XAPK base APK naming (<pkg_name>.apk -> base.apk) for module customize.sh
					if [[ ! -f "${base_template}/stock/base.apk" && -f "${base_template}/stock/${pkg_name}.apk" ]]; then
						mv -f "${base_template}/stock/${pkg_name}.apk" "${base_template}/stock/base.apk"
					fi
					# Strip native libs from mounted base.apk that are already provided by stock split APKs
					# (prevents duplicate .so loading crashes such as React Native / TurboModuleRegistry SIGABRT)
					strip_split_duplicate_libs "${base_template}/base.apk" "${base_template}/stock" "$arch" "$table" "${args[cli]:-}"
				else
					cp -f "$stock_file" "${base_template}/stock/base.apk"
				fi
			fi
		fi

		pushd >/dev/null "$base_template" || abort "Module template dir not found"
		zip -"$COMPRESSION_LEVEL" -FSqr "${CWD}/${BUILD_DIR}/${module_output}" .
		popd >/dev/null || :
		pr "Built ${table} (root): '${BUILD_DIR}/${module_output}'"
	done

	log "📱 » **${table}** (${arch_f}): \`${version_f}\`  "
	if [[ -f "${TEMP_DIR}/patches_cl_map.tsv" ]]; then
		local pj cl_str
		for pj in ${args[ptjar]}; do
			cl_str=$(awk -F'|' -v k="$pj" '$1 == k { sub(/^[^|]*\|/, ""); print; exit }' "${TEMP_DIR}/patches_cl_map.tsv")
			if [[ -n "$cl_str" ]] && ! grep -qFx "$cl_str" "${TEMP_DIR}/patches_changelog.md" 2>/dev/null; then
				echo "$cl_str" >>"${TEMP_DIR}/patches_changelog.md"
			fi
		done
	fi
}

list_args() { tr -d '\t\r' <<<"$1" | tr -s ' ' | sed 's/" "/"\n"/g' | sed 's/\([^"]\)"\([^"]\)/\1'\''\2/g' | grep -v '^$' || :; }
join_args() { list_args "$1" | sed "s/^/${2} /" | paste -sd " " - || :; }

strip_split_duplicate_libs() {
	local base_apk=$1 stock_dir=$2 target_arch=$3 label=${4:-module} cli_jar=${5:-}
	[[ -f "$base_apk" && -d "$stock_dir" ]] || return 0

	local dup_list
	dup_list=$(mktemp -p "$TEMP_DIR" dup_libs.XXXXXX)
	local removed_cnt=0

	removed_cnt=$(python3 - "$base_apk" "$stock_dir" "$target_arch" "$dup_list" << 'PYEOF'
import os, sys, zipfile

base_apk, stock_dir, target_arch, dup_list = sys.argv[1:5]
abi_map = {
    "arm64-v8a": "arm64-v8a",
    "arm-v7a": "armeabi-v7a",
    "armeabi-v7a": "armeabi-v7a",
    "x86": "x86",
    "x86_64": "x86_64",
}
keep_abi = abi_map.get(target_arch.strip().lower(), "")

split_libs = set()
for fname in os.listdir(stock_dir):
    if not fname.endswith(".apk") or fname == "base.apk":
        continue
    fpath = os.path.join(stock_dir, fname)
    try:
        with zipfile.ZipFile(fpath, "r") as z:
            for name in z.namelist():
                if name.startswith("lib/") and not name.endswith("/"):
                    split_libs.add(name)
    except Exception:
        pass

if not split_libs:
    print("0")
    sys.exit(0)

to_remove = []
try:
    with zipfile.ZipFile(base_apk, "r") as z:
        for name in z.namelist():
            if not name.startswith("lib/") or name.endswith("/"):
                continue
            parts = name.split("/")
            abi = parts[1] if len(parts) >= 3 else ""
            if name in split_libs or (keep_abi and abi and abi != keep_abi):
                to_remove.append(name)
except Exception:
    print("0")
    sys.exit(0)

if to_remove:
    with open(dup_list, "w", encoding="utf-8") as out:
        for item in to_remove:
            out.write(item + "\n")

print(str(len(to_remove)))
PYEOF
)

	if [[ "$removed_cnt" =~ ^[0-9]+$ ]] && (( removed_cnt > 0 )) && [[ -s "$dup_list" ]]; then
		local -a rm_entries=()
		mapfile -t rm_entries < "$dup_list"
		if zip -qd "$base_apk" "${rm_entries[@]}"; then
			# Re-align APK (16 KiB page alignment on Build-Tools 35+, falling back to 4 KiB)
			local zipalign_bin=""
			if command -v zipalign >/dev/null 2>&1; then
				zipalign_bin=$(command -v zipalign)
			elif [[ -n "${ANDROID_HOME:-}" ]]; then
				zipalign_bin=$(find "$ANDROID_HOME/build-tools" -name "zipalign" -type f 2>/dev/null | sort -V | tail -1)
			elif [[ -d "/usr/local/lib/android/sdk/build-tools" ]]; then
				zipalign_bin=$(find "/usr/local/lib/android/sdk/build-tools" -name "zipalign" -type f 2>/dev/null | sort -V | tail -1)
			fi

			if [[ -n "$zipalign_bin" && -x "$zipalign_bin" ]]; then
				local aligned_apk="${base_apk}.aligned"
				if "$zipalign_bin" -P 16 -f 4 "$base_apk" "$aligned_apk" >/dev/null 2>&1 || "$zipalign_bin" -p -f 4 "$base_apk" "$aligned_apk" >/dev/null 2>&1; then
					mv -f "$aligned_apk" "$base_apk"
				else
					rm -f "$aligned_apk"
					wpr "zipalign failed for ${label} module base.apk; keeping unaligned stripped APK"
				fi
			fi

			# Re-sign mounted base.apk (never touches stock/*.apk) so v1/v2/v3 signatures stay valid
			local apksigner_jar=""
			if [[ -n "${ANDROID_HOME:-}" ]]; then
				apksigner_jar=$(find "$ANDROID_HOME/build-tools" -name "apksigner.jar" -type f 2>/dev/null | sort -V | tail -1)
			elif [[ -d "/usr/local/lib/android/sdk/build-tools" ]]; then
				apksigner_jar=$(find "/usr/local/lib/android/sdk/build-tools" -name "apksigner.jar" -type f 2>/dev/null | sort -V | tail -1)
			fi
			if [[ -z "$apksigner_jar" || ! -f "$apksigner_jar" ]]; then
				apksigner_jar="${APKSIGNER:-}"
			fi
			[[ -n "$apksigner_jar" && "$apksigner_jar" != /* ]] && apksigner_jar="${CWD}/${apksigner_jar}"
			[[ -n "$cli_jar" && "$cli_jar" != /* ]] && cli_jar="${CWD}/${cli_jar}"

			if [[ -n "$apksigner_jar" && -f "$apksigner_jar" ]]; then
				local signed=false sign_err=""
				# 1. Try ks.keystore as BKS using BouncyCastle bundled in Morphe CLI
				if [[ -f "${CWD}/ks.keystore" && -n "$cli_jar" && -f "$cli_jar" ]]; then
					if sign_err=$(java -cp "${apksigner_jar}:${cli_jar}" com.android.apksigner.ApkSignerTool sign \
						--ks "${CWD}/ks.keystore" \
						--ks-type BKS \
						--provider-class org.bouncycastle.jce.provider.BouncyCastleProvider \
						--ks-key-alias jhc \
						--ks-pass pass:123456789 \
						--key-pass pass:123456789 \
						"$base_apk" 2>&1); then
						signed=true
					fi
				fi

				# 2. Try ks.keystore as standard JKS/PKCS12
				if [[ "$signed" != true && -f "${CWD}/ks.keystore" ]]; then
					if sign_err=$(java -jar "$apksigner_jar" sign \
						--ks "${CWD}/ks.keystore" \
						--ks-key-alias jhc \
						--ks-pass pass:123456789 \
						--key-pass pass:123456789 \
						"$base_apk" 2>&1); then
						signed=true
					fi
				fi

				# 3. Fallback: auto-generate a cached PKCS12 keystore (safe for bind-mounted module base.apk)
				if [[ "$signed" != true ]]; then
					local fallback_ks="${CWD}/${TEMP_DIR}/module-resign.p12"
					if [[ ! -f "$fallback_ks" ]]; then
						local keytool_bin=""
						if [[ -n "${JAVA_HOME_21_X64:-}" && -x "${JAVA_HOME_21_X64}/bin/keytool" ]]; then
							keytool_bin="${JAVA_HOME_21_X64}/bin/keytool"
						elif [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/keytool" ]]; then
							keytool_bin="${JAVA_HOME}/bin/keytool"
						elif command -v keytool >/dev/null 2>&1; then
							keytool_bin=$(command -v keytool)
						fi
						if [[ -n "$keytool_bin" ]]; then
							"$keytool_bin" -genkeypair -noprompt \
								-keystore "$fallback_ks" \
								-storetype PKCS12 \
								-alias jhc \
								-keyalg RSA \
								-keysize 2048 \
								-validity 10000 \
								-storepass 123456789 \
								-keypass 123456789 \
								-dname "CN=jhc" >/dev/null 2>&1 || rm -f "$fallback_ks"
						fi
					fi
					if [[ -f "$fallback_ks" ]]; then
						if sign_err=$(java -jar "$apksigner_jar" sign \
							--ks "$fallback_ks" \
							--ks-type PKCS12 \
							--ks-key-alias jhc \
							--ks-pass pass:123456789 \
							--key-pass pass:123456789 \
							"$base_apk" 2>&1); then
							signed=true
						fi
					fi
				fi

				rm -f "${base_apk}.idsig"
				if [[ "$signed" != true ]]; then
					wpr "apksigner re-sign skipped/failed for ${label} module base.apk: ${sign_err}"
				fi
			fi

			pr "Stripped ${removed_cnt} duplicate split native lib(s) from ${label} module base.apk"
		else
			wpr "Failed to strip duplicate native libs from ${label} module base.apk"
		fi
	fi

	rm -f "$dup_list"
}

module_config() {
	local ma=""
	if [[ "$4" == "arm64-v8a" ]]; then
		ma="arm64"
	elif [[ "$4" == "arm-v7a" ]]; then
		ma="arm"
	fi
	echo "PKG_NAME=\"$2\"
PKG_VER=\"$3\"
MODULE_ARCH=\"$ma\"" >"$1/config"
}

module_prop() {
	echo "id=${1}
name=${2}
version=v${3}
versionCode=${NEXT_VER_CODE}
author=dj_tanjid | j-hc
banner=https://raw.githubusercontent.com/dj-tanjid/Morphe-ReVancedX-Builder/teejay/${1}/banner.webp
description=${4}" >"${6}/module.prop"

	if [[ "$ENABLE_MODULE_UPDATE" == true ]]; then echo "updateJson=${5}" >>"${6}/module.prop"; fi
}
