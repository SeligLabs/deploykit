# shellcheck shell=bash
# Settings: the per-machine values a deploy needs (store keys, signing keys,
# the AWS profile), by one set of names in every app (CONTRACT.md lists them).
#
# dk_setting <NAME> prints the first value found, from:
#   1. the shell environment
#   2. an alias's old name (dk_alias), with a one-time deprecation warning
#   3. AWS Parameter Store (dk_config parameters): see dk_parameter_setting
#   4. the app's settings_source_hook <NAME>, when it defines one (the
#      keychain, 1Password, anything that can print a value)
#   5. the settings files, in order (dk_config settings_files; default
#      env/.env), KEY=value lines as the env files have
#   6. a declared default (dk_setting_declare)
# and nothing when none has it; dk_setting_source says which one answered.
#
# dk_setting_require <NAME> ... stops with each missing one's hint.
# dk_settings_export <NAME> ... exports the resolved values (for fastlane).
#
# Runs on macOS's bash 3.2: no associative arrays, so the declarations live
# in DKS_<NAME>_<field> variables.

DK_SETTING_NAMES=()
DK_SETTING_WARNED=" "

# dk_setting_declare <NAME> <hint> [<default>]: a setting a driver or the app
# needs, with what to do when it's missing.
dk_setting_declare() {
  local name=$1
  [[ " ${DK_SETTING_NAMES[*]:-} " == *" $name "* ]] || DK_SETTING_NAMES+=("$name")
  printf -v "DKS_${name}_hint" '%s' "$2"
  printf -v "DKS_${name}_default" '%s' "${3:-}"
}

# dk_alias <NAME> <OLD_NAME> ...: read old names while an app moves to the
# normalized ones.
dk_alias() {
  local name=$1
  shift
  printf -v "DKS_${name}_aliases" '%s' "$*"
}

# dk_setting_file_value <file> <NAME>: the last NAME= line's value, unquoted.
dk_setting_file_value() {
  [[ -f "$1" ]] || return 0
  sed -n "s/^[[:space:]]*$2=//p" "$1" | tail -n 1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

# dk_setting_lookup <NAME>: sets DK_SETTING_VALUE and DK_SETTING_FROM.
dk_setting_lookup() {
  local name=$1 old file var value spec
  DK_SETTING_VALUE="" DK_SETTING_FROM=""
  var="DKS_${name}_aliases"
  # The environment: the name, then its old names.
  if [[ -n "${!name:-}" ]]; then
    DK_SETTING_VALUE="${!name}" DK_SETTING_FROM=env
    return 0
  fi
  for old in ${!var:-}; do
    if [[ -n "${!old:-}" ]]; then
      dk_setting_old "$old" "$name" "${!old}"
      return 0
    fi
  done
  if spec="$(dk_parameter_spec "$name")" && value="$(dk_parameter_setting "$name" "$spec")" && [[ -n "$value" ]]; then
    DK_SETTING_VALUE=$value DK_SETTING_FROM="parameter $spec"
    return 0
  fi
  if declare -F settings_source_hook >/dev/null; then
    value="$(settings_source_hook "$name" 2>/dev/null)" || value=""
    if [[ -n "$value" ]]; then
      DK_SETTING_VALUE=$value DK_SETTING_FROM=hook
      return 0
    fi
  fi
  # The files: the name in any of them first, so a setting renamed in one
  # file beats its old name left in another.
  for file in ${DK_SETTINGS_FILES:-env/.env}; do
    [[ "$file" == /* ]] || file="$ROOT/$file"
    value="$(dk_setting_file_value "$file" "$name")"
    if [[ -n "$value" ]]; then
      DK_SETTING_VALUE=$value DK_SETTING_FROM="${file#"$ROOT"/}"
      return 0
    fi
  done
  for old in ${!var:-}; do
    for file in ${DK_SETTINGS_FILES:-env/.env}; do
      [[ "$file" == /* ]] || file="$ROOT/$file"
      value="$(dk_setting_file_value "$file" "$old")"
      if [[ -n "$value" ]]; then
        dk_setting_old "$old" "$name" "$value"
        return 0
      fi
    done
  done
  var="DKS_${name}_default"
  if [[ -n "${!var:-}" ]]; then
    DK_SETTING_VALUE="${!var}" DK_SETTING_FROM=default
  fi
  return 0
}

# Parameters: settings stored once in AWS Parameter Store, SecureString
# parameters a deploy reads with the parameters_profile login (default
# seliglabs) in parameters_region (default us-east-1; named, so an app's own
# AWS_REGION doesn't send the read elsewhere). dk_config parameters "NAME=/parameter[#field] ..." maps a
# setting to one; #field picks a key out of a JSON value. A NAME ending in
# _PATH gets a file holding the value, written owner-only into the run's
# work directory and erased when the run ends (dk_parameters_erase); any
# other NAME gets the value itself. A parameter that can't be read, or still
# holds PLACEHOLDER (made by Terraform, its value not put yet), counts as
# missing, so the next source can answer. Values are read once a run.

# dk_parameter_spec <NAME>: its "/parameter[#field]", or fail.
dk_parameter_spec() {
  local spec
  for spec in $(dk_c parameters); do
    if [[ "${spec%%=*}" == "$1" ]]; then
      printf '%s' "${spec#*=}"
      return 0
    fi
  done
  return 1
}

# dk_parameter_fetch <parameter> <file>: its value into the file, as is.
dk_parameter_fetch() {
  (
    umask 077
    aws ssm get-parameter --profile "$(dk_c parameters_profile seliglabs)" --region "$(dk_c parameters_region us-east-1)" \
      --name "$1" --with-decryption --output json 2>/dev/null | jq -j '.Parameter.Value // empty' >"$2"
  ) && [[ -s "$2" && "$(head -c 12 "$2")" != PLACEHOLDER ]]
}

# dk_parameter_setting <NAME> <spec>: the setting's value (or its file's
# path), or fail.
dk_parameter_setting() {
  local name=$1 parameter=${2%%#*} field="" dir raw out
  [[ "$2" == *#* ]] && field=${2#*#}
  if [[ -z "${WORK:-}" || ! -d "$WORK" ]]; then
    # No run (yarn deploy settings): check it's there, write nothing.
    raw="$(mktemp "${TMPDIR:-/tmp}/dk-parameter.XXXXXX")"
    if dk_parameter_fetch "$parameter" "$raw" && { [[ -z "$field" ]] || jq -e --arg f "$field" '.[$f] // empty' "$raw" >/dev/null 2>&1; }; then
      dk_erase "$raw"
      if [[ "$name" == *_PATH ]]; then
        printf '(a file at deploy time)'
      elif [[ -z "$field" ]]; then
        printf 'set'
      else
        dk_parameter_field_preview "$name" "$parameter" "$field"
      fi
      return 0
    fi
    dk_erase "$raw"
    return 1
  fi
  dir="$WORK/parameters"
  (umask 077 && mkdir -p "$dir") || return 1
  raw="$dir/$(printf '%s' "$parameter" | tr '/' '_')"
  if [[ ! -s "$raw" ]]; then
    if ! { dk_parameter_fetch "$parameter" "$raw.$$" && mv "$raw.$$" "$raw"; }; then
      dk_erase "$raw.$$"
      return 1
    fi
  fi
  if [[ "$name" == *_PATH ]]; then
    out="$dir/$name"
    if [[ ! -s "$out" ]]; then
      if ! {
        (
          umask 077
          if [[ -n "$field" ]]; then jq -j --arg f "$field" '.[$f] // empty' "$raw" >"$out.$$"; else cat "$raw" >"$out.$$"; fi
        ) && [[ -s "$out.$$" ]] && mv "$out.$$" "$out"
      }; then
        dk_erase "$out.$$"
        return 1
      fi
    fi
    printf '%s' "$out"
  elif [[ -n "$field" ]]; then
    jq -j --arg f "$field" '.[$f] // empty' "$raw"
  else
    cat "$raw"
  fi
}

# dk_parameter_field_preview <NAME> <parameter> <field>: a field's value for
# yarn deploy settings (masked like the rest of the report).
dk_parameter_field_preview() {
  local raw value
  raw="$(mktemp "${TMPDIR:-/tmp}/dk-parameter.XXXXXX")"
  dk_parameter_fetch "$2" "$raw" && value="$(jq -j --arg f "$3" '.[$f] // empty' "$raw")"
  dk_erase "$raw"
  printf '%s' "${value:-}"
}

# dk_erase <file>...: secret files, gone. BSD rm (macOS) overwrites them first
# with -P; GNU rm has no -P, so plain removal there.
dk_erase() { rm -Pf "$@" 2>/dev/null || rm -f "$@"; }

# dk_parameters_erase: the run's parameter files, gone (dk_cleanup).
dk_parameters_erase() {
  [[ -n "${WORK:-}" && -d "$WORK/parameters" ]] || return 0
  dk_erase "$WORK/parameters/"*
  rmdir "$WORK/parameters" 2>/dev/null
  return 0
}

# dk_setting_old <old> <name> <value>: found under an old name; says so once
# per run (lookups run in subshells, so what was said is kept in $WORK).
dk_setting_old() {
  local warned="${WORK:-}/settings-warned"
  DK_SETTING_VALUE=$3 DK_SETTING_FROM="alias $1"
  if [[ -n "${WORK:-}" && -d "$WORK" ]]; then
    grep -qxF "$1" "$warned" 2>/dev/null && return 0
    echo "$1" >>"$warned"
  else
    [[ "$DK_SETTING_WARNED" != *" $1 "* ]] || return 0
    DK_SETTING_WARNED+="$1 "
  fi
  warn "Setting $1 is the old name of $2: rename it (deploykit CONTRACT.md, Settings)."
}

# dk_setting <NAME>: the value, or nothing.
dk_setting() {
  dk_setting_lookup "$1"
  printf '%s' "$DK_SETTING_VALUE"
}

# dk_setting_path <NAME>: the value as an absolute path: a leading ~
# expanded, a relative one taken from the app's root.
dk_setting_path() {
  local v
  v="$(dk_setting "$1")"
  v="${v/#\~/$HOME}"
  [[ -z "$v" || "$v" == /* ]] || v="$ROOT/$v"
  printf '%s' "$v"
}

# dk_setting_require <NAME> ...: stop on the first missing one, with its hint.
dk_setting_require() {
  local name hint
  for name in "$@"; do
    dk_setting_lookup "$name"
    [[ -n "$DK_SETTING_VALUE" ]] && continue
    hint="DKS_${name}_hint"
    die "Setting $name is empty (${DK_SETTINGS_FILES:-env/.env}, the environment, or settings_source_hook).${!hint:+ ${!hint}}"
  done
}

# dk_settings_export <NAME> ...: export each one's resolved value, so tools
# the deploy runs (fastlane) read them from the environment.
dk_settings_export() {
  local name
  for name in "$@"; do
    dk_setting_lookup "$name"
    [[ -n "$DK_SETTING_VALUE" ]] || continue
    # Paths absolute, so they hold from any directory.
    if [[ "$name" == *_PATH ]]; then export "$name=$(dk_setting_path "$name")"; else export "$name=$DK_SETTING_VALUE"; fi
  done
}

# dk_settings_report: every declared setting, where its value came from
# (masked), or what's missing. `yarn deploy settings`.
dk_settings_report() {
  local name shown missing=0 hint
  printf '\e[1mSettings\e[0m (files: %s)\n' "${DK_SETTINGS_FILES:-env/.env}"
  for name in ${DK_SETTING_NAMES[@]+"${DK_SETTING_NAMES[@]}"}; do
    dk_setting_lookup "$name"
    if [[ -z "$DK_SETTING_VALUE" ]]; then
      hint="DKS_${name}_hint"
      printf '  \e[31m✗\e[0m %-36s missing  %s\n' "$name" "${!hint:-}"
      missing=$((missing + 1))
      continue
    fi
    case "$name" in
      *PASSWORD* | *SECRET* | *TOKEN*) shown="••••••" ;;
      *) shown="$DK_SETTING_VALUE" ;;
    esac
    ((${#shown} > 48)) && shown="${shown:0:45}..."
    printf '  \e[32m✓\e[0m %-36s %-48s \e[2m%s\e[0m\n' "$name" "$shown" "$DK_SETTING_FROM"
  done
  ((missing == 0)) || printf '%d missing.\n' "$missing"
  return "$((missing > 0))"
}

# dk_from_keychain <service> <NAME>: a generic-password item's value, for a
# settings_source_hook (macOS only; nothing elsewhere).
dk_from_keychain() {
  command -v security >/dev/null 2>&1 || return 0
  security find-generic-password -s "$1" -a "$2" -w 2>/dev/null || true
}

# dk_from_op <vault/item> <field>: a 1Password field, for a
# settings_source_hook (needs the op CLI, signed in).
dk_from_op() {
  command -v op >/dev/null 2>&1 || return 0
  op read "op://$1/$2" 2>/dev/null || true
}
