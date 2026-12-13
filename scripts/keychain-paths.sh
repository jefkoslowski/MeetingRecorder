#!/bin/sh
# One keychain path per line, from `security list-keychains` or `security default-keychain` output.
# A path may contain spaces. Splitting the line would drop that keychain from the search list.
while IFS= read -r line || [ -n "$line" ]; do
  line=${line#"${line%%[![:space:]]*}"}
  line=${line%"${line##*[![:space:]]}"}
  case "$line" in
    \"*\") line=${line#\"}; line=${line%\"} ;;
  esac
  [ -n "$line" ] && printf '%s\n' "$line"
done
