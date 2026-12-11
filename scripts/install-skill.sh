#!/bin/sh
set -eu

usage() {
  echo "Usage: scripts/install-skill.sh [--copy] [--remove] [SKILLS_DIR ...]"
  echo "Links skills/simrex into each SKILLS_DIR (default: ~/.claude/skills and ~/.agents/skills)."
  echo "  --copy    copy instead of linking, for a folder that is synced or committed"
  echo "  --remove  remove the skill from each SKILLS_DIR"
}

source_dir="$(cd "$(dirname "$0")/.." && pwd)/skills/simrex"
mode=link
targets=""

for argument in "$@"; do
  case "$argument" in
    --copy) mode=copy ;;
    --remove) mode=remove ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; exit 2 ;;
    *) targets="$targets
$argument" ;;
  esac
done

if [ -z "$targets" ]; then
  targets="$HOME/.claude/skills
$HOME/.agents/skills"
fi

[ -f "$source_dir/SKILL.md" ] || { echo "skills/simrex/SKILL.md is missing in $source_dir" >&2; exit 1; }

echo "$targets" | while IFS= read -r skills_dir; do
  [ -n "$skills_dir" ] || continue
  destination="$skills_dir/simrex"
  if [ "$mode" = remove ]; then
    if [ -L "$destination" ] || [ -d "$destination" ]; then
      rm -rf "$destination"
      echo "Removed $destination"
    fi
    continue
  fi
  mkdir -p "$skills_dir"
  if [ -e "$destination" ] && [ ! -L "$destination" ] && [ "$mode" = link ]; then
    echo "$destination exists and is not a link; remove it or use --copy" >&2
    exit 1
  fi
  rm -rf "$destination"
  if [ "$mode" = copy ]; then
    cp -R "$source_dir" "$destination"
    echo "Copied the skill to $destination"
  else
    ln -s "$source_dir" "$destination"
    echo "Linked $destination -> $source_dir"
  fi
done

[ "$mode" = remove ] || echo "Start a new agent session, then say: use simrex to …"
