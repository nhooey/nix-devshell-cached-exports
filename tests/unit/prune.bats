#!/usr/bin/env bats
# Cache folder forgetting (--forget), capture auto-pruning, and age/gone-root pruning (--prune).

bats_require_minimum_version 1.5.0

load ../helpers/unit

setup() {
  unit_setup
}

@test "--forget deletes one root's cache folder, and only that one" {
  captured_with_worktree flake-worktree
  run ndce
  [ "$status" -eq 0 ]
  wt_folder=$(dirname "$(ndce --print-cache-path)")
  main_folder=$(dirname "$(ndce --dir "$proj" --print-cache-path)")
  [ -d "$wt_folder" ] && [ -d "$main_folder" ]

  run ndce --forget "$wt" --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"$wt_folder/last-good"* ]]
  [ -d "$wt_folder" ]

  cd "$BATS_TEST_TMPDIR"
  git -C "$proj" worktree remove --force "$wt"
  # Gone from disk, the root is taken as written.
  run --separate-stderr ndce --forget "$wt/"
  [ "$status" -eq 0 ]
  [[ $stderr == *"forgot $wt "* ]]
  [ ! -e "$wt_folder" ]
  [ -d "$main_folder" ]

  run --separate-stderr ndce --forget "$wt"
  [ "$status" -eq 0 ]
  [[ $stderr == *"nothing cached for $wt"* ]]
}

@test "--forget usage errors" {
  run ndce --forget
  [ "$status" -eq 2 ]
  run ndce --forget /x --refresh
  [ "$status" -eq 2 ]
  run ndce --forget /x --keep-days 3
  [ "$status" -eq 2 ]
  run ndce --forget /x --prune
  [ "$status" -eq 2 ]
}

@test "a capture prunes this project's cache files untouched for 30 days, and nothing else" {
  load_fixture flake-minimal
  cd "$proj"
  run ndce
  [ "$status" -eq 0 ]
  run ndce --print-cache-path
  cache_file=$output
  dir=${cache_file%/*}
  k=$(key)
  printf 'x' >"$dir/0123456789abcdef0123456789abcdef.sh"
  printf 'x' >"$dir/0123456789abcdef0123456789abcdef.failed"
  printf 'x' >"$dir/.$k.sh.AbCdEf"
  printf 'x' >"$dir/fedcba9876543210fedcba9876543210.sh"
  touch -d '40 days ago' "$dir/0123456789abcdef0123456789abcdef.sh" \
    "$dir/0123456789abcdef0123456789abcdef.failed" "$dir/.$k.sh.AbCdEf" \
    "$dir/$k.sh" "$dir/$k.v3.deps" "$dir/.lock"

  run ndce --refresh
  [ "$status" -eq 0 ]
  [ ! -e "$dir/0123456789abcdef0123456789abcdef.sh" ]
  [ ! -e "$dir/0123456789abcdef0123456789abcdef.failed" ]
  [ ! -e "$dir/.$k.sh.AbCdEf" ]
  [ -e "$dir/fedcba9876543210fedcba9876543210.sh" ]
  [ -e "$dir/$k.v3.deps" ]
  [ -e "$dir/.lock" ]
  [ -s "$cache_file" ]
  [ -L "$dir/last-good" ]
}

# prune_entry DIR KEY AGE : a cache entry as a flake capture leaves it: the
# exports, the deps record and the GC root (profile and generation links),
# all last written AGE ago (a `touch -d` date).
prune_entry() {
  mkdir -p "$1"
  printf 'x' >"$1/$2.sh"
  : >"$1/$2.v3.deps"
  ln -s "$BATS_TEST_TMPDIR/store/$2-env" "$1/$2.profile-1-link"
  ln -s "$2.profile-1-link" "$1/$2.profile"
  touch -h -d "$3" "$1/$2.sh" "$1/$2.v3.deps" "$1/$2.profile" "$1/$2.profile-1-link"
}

# Two project folders. In `a`: entries 40 days old (with a failure marker
# and a temp file), 30 days old (the one last-good names), 10 days old, and
# 2 days old (the newest), plus a fresh temp file; last-good and .lock are
# 40 days old. In `b`: entries 50 and 20 days old.
prune_cache() {
  a=$XDG_CACHE_HOME/nix-devshell-cached-exports/aaaaaaaaaaaaaaaa
  b=$XDG_CACHE_HOME/nix-devshell-cached-exports/bbbbbbbbbbbbbbbb
  old=11111111111111111111111111111111
  mid=22222222222222222222222222222222
  new=33333333333333333333333333333333
  good=44444444444444444444444444444444
  prune_entry "$a" "$old" '40 days ago'
  prune_entry "$a" "$good" '30 days ago'
  prune_entry "$a" "$mid" '10 days ago'
  prune_entry "$a" "$new" '2 days ago'
  printf 'x' >"$a/$old.failed"
  touch -d '40 days ago' "$a/$old.failed"
  ln -s "$good.sh" "$a/last-good"
  printf 'x' >"$a/.$old.sh.AbCdEf"
  printf 'x' >"$a/.$new.sh.GhIjKl"
  touch -h -d '40 days ago' "$a/last-good" "$a/.$old.sh.AbCdEf"
  : >"$a/.lock"
  touch -d '40 days ago' "$a/.lock"
  prune_entry "$b" "$old" '50 days ago'
  prune_entry "$b" "$mid" '20 days ago'
  : >"$b/.lock"
  touch -d '50 days ago' "$b/.lock"
}

@test "--prune: keeps each folder's newest entry, entries newer than --keep-days and last-good's; deletes the rest with their GC roots" {
  prune_cache
  run --separate-stderr ndce --prune --keep-days 7
  [ "$status" -eq 0 ]
  [[ $output == *"removed 3 entries and 3 GC roots (14 files, "*"B) in 2 of 2 project folders"* ]]

  # a: the old entry goes, with its root, record, failure marker and temp file.
  for f in "$old.sh" "$old.v3.deps" "$old.profile" "$old.profile-1-link" "$old.failed" ".$old.sh.AbCdEf"; do
    [ ! -e "$a/$f" ] && [ ! -L "$a/$f" ]
  done
  # The 10-day-old entry goes too: newer ones exist and it is past --keep-days.
  [ ! -e "$a/$mid.sh" ] && [ ! -L "$a/$mid.profile" ]
  # The 2-day-old one stays (newest, and within --keep-days); so does the one
  # last-good names, however old, and last-good, .lock and the fresh temp file.
  for f in "$new.sh" "$new.v3.deps" "$new.profile" "$new.profile-1-link" \
    "$good.sh" "$good.profile" "$good.profile-1-link" last-good .lock ".$new.sh.GhIjKl"; do
    [ -e "$a/$f" ] || [ -L "$a/$f" ]
  done
  # b: everything is old, so only its newest entry stays.
  [ ! -e "$b/$old.sh" ] && [ ! -L "$b/$old.profile" ] && [ ! -L "$b/$old.profile-1-link" ]
  [ -e "$b/$mid.sh" ] && [ -L "$b/$mid.profile" ] && [ -L "$b/$mid.profile-1-link" ]
  [ -e "$b/.lock" ]
}

@test "--prune --keep-days 0 keeps only the newest entry and last-good's; the default keeps 7 days" {
  prune_cache
  run ndce --prune
  [ "$status" -eq 0 ]
  [ -e "$a/$new.sh" ]
  run ndce --prune --keep-days=0
  [ "$status" -eq 0 ]
  [ -e "$a/$new.sh" ] && [ -e "$a/$good.sh" ] && [ -e "$b/$mid.sh" ]
  [ "$(find "$a" -name '*.sh' | wc -l)" -eq 2 ]
}

@test "--prune --dry-run lists what would go, by path, and deletes nothing" {
  prune_cache
  before=$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)
  run --separate-stderr ndce --prune --dry-run
  [ "$status" -eq 0 ]
  [ "$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)" = "$before" ]
  [[ $output == *"$a/$old.profile"$'\n'* ]]
  [[ $output == *"$b/$old.sh"$'\n'* ]]
  [[ $output != *"$new."* && $output != *"$good."* && $output != *last-good* && $output != *.lock* ]]
  [ "$(grep -c '^/' <<<"$output")" -eq 14 ]
  # The summary's size is the listed files' own sizes, symlinks not followed.
  bytes=0
  while IFS= read -r f; do
    bytes=$((bytes + $(find "$f" -maxdepth 0 -printf '%s')))
  done < <(grep '^/' <<<"$output")
  [[ ${lines[-1]} == *"would remove 3 entries and 3 GC roots (14 files, $(numfmt --to=iec-i --suffix=B "$bytes"))"* ]]
}

@test "--prune leaves a folder a capture has locked alone" {
  prune_cache
  exec 9>>"$b/.lock"
  flock 9
  run ndce --prune
  exec 9>&-
  [ "$status" -eq 0 ]
  [[ $output == *"in 1 of 2 project folders"*"skipped 1 folders it could not lock"* ]]
  [ -e "$b/$old.sh" ] && [ -L "$b/$old.profile" ]
  [ ! -e "$a/$old.sh" ]
}

@test "--prune with no cache, or with other modes' options, and those options without it" {
  run ndce --prune --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"0 of 0 project folders"* ]]
  run ndce --prune --refresh
  [ "$status" -eq 2 ]
  run ndce --prune --dir .
  [ "$status" -eq 2 ]
  run ndce --prune --keep-days 1x
  [ "$status" -eq 2 ]
  run ndce --dry-run
  [ "$status" -eq 2 ]
  run ndce --print-key --keep-days 3
  [ "$status" -eq 2 ]
}

# captured_root DIR : the flake-minimal fixture copied to DIR and captured;
# sets `proj` to its root, `folder` to its cache folder and `k` to its key,
# the same for every copy, since the key holds no path.
captured_root() {
  load_fixture flake-minimal "$1"
  cd "$proj"
  run ndce
  [ "$status" -eq 0 ]
  folder=$(dirname "$(ndce --print-cache-path)")
  k=$(key)
}

# live_and_gone : two captured roots, `live` and `gone`, with their folders
# `live_folder` and `gone_folder`; the root `gone` is then deleted.
live_and_gone() {
  captured_root "$BATS_TEST_TMPDIR/live"
  live=$proj live_folder=$folder
  captured_root "$BATS_TEST_TMPDIR/gone"
  gone=$proj gone_folder=$folder
  [ -L "$gone_folder/$k.profile" ]
  cd "$BATS_TEST_TMPDIR"
  rm -rf -- "$gone"
}

@test "a capture records the cache folder's project root" {
  captured_root "$BATS_TEST_TMPDIR/proj"
  [ "$(cat "$folder/root")" = "$proj" ]
  [ -z "$(find "$folder" -name '.root.*')" ]
}

@test "--prune deletes the whole folder of a project root that no longer exists, GC roots too, and keeps a live root's" {
  live_and_gone
  run --separate-stderr ndce --prune
  [ "$status" -eq 0 ]
  [ ! -e "$gone_folder" ]
  [ -e "$live_folder/$k.sh" ] && [ -L "$live_folder/$k.profile" ] && [ -L "$live_folder/last-good" ]
  [ "$(cat "$live_folder/root")" = "$live" ]
  [[ $output == *"removed 1 entries and 1 GC roots ("*") in 1 of 2 project folders: every file of the 1 folders whose project root no longer exists (1 entries, 1 GC roots), "* ]]
  [[ $output != *"no project root it can check"* ]]
}

@test "--prune --dry-run counts and lists a gone root's folder, and deletes nothing" {
  live_and_gone
  files=$(find "$gone_folder" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
  before=$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)
  run --separate-stderr ndce --prune --dry-run
  [ "$status" -eq 0 ]
  [ "$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)" = "$before" ]
  [[ $output == *"$gone_folder/$k.profile"$'\n'* && $output == *"$gone_folder/root"$'\n'* ]]
  [[ $output != *"$live_folder"* ]]
  [ "$(grep -c '^/' <<<"$output")" -eq "$files" ]
  [[ ${lines[-1]} == *"would remove 1 entries and 1 GC roots ($files files, "*") in 1 of 2 project folders: every file of the 1 folders whose project root no longer exists (1 entries, 1 GC roots), "* ]]
}

@test "--prune finds a folder's root in its entries' headers when it has no record: gone, the folder goes; live, it gains its record" {
  live_and_gone
  rm -- "$live_folder/root" "$gone_folder/root"
  run --separate-stderr ndce --prune
  [ "$status" -eq 0 ]
  [ ! -e "$gone_folder" ]
  [ -e "$live_folder/$k.sh" ]
  [ "$(cat "$live_folder/root")" = "$live" ]
}

@test "--prune keeps a folder whose root it can't check, pruning it by age alone" {
  prune_cache
  # Neither names a root whose hash is its folder's name.
  printf '# nix-devshell-cached-exports v3 root=%s key=%s\n' "$BATS_TEST_TMPDIR/nowhere" "$new" >"$a/$new.sh"
  touch -d '2 days ago' "$a/$new.sh"
  printf '%s' "$BATS_TEST_TMPDIR/elsewhere" >"$b/root"
  run --separate-stderr ndce --prune --keep-days 7
  [ "$status" -eq 0 ]
  [ -e "$a/$new.sh" ] && [ -e "$a/$good.sh" ] && [ ! -e "$a/$old.sh" ]
  [ -e "$b/$mid.sh" ] && [ ! -e "$b/$old.sh" ] && [ -e "$b/root" ]
  [[ $output == *"removed 3 entries and 3 GC roots"*"every file of the 0 folders whose project root no longer exists (0 entries, 0 GC roots)"*"; 2 folders name no project root it can check, so only age prunes them" ]]
}

@test "--prune keeps the folder of a root it can't see for lack of permission" {
  [ "$(id -u)" -ne 0 ] || skip "root searches any directory"
  captured_root "$BATS_TEST_TMPDIR/shut/proj"
  cd "$BATS_TEST_TMPDIR"
  chmod u-x "$BATS_TEST_TMPDIR/shut"
  run --separate-stderr ndce --prune
  chmod u+x "$BATS_TEST_TMPDIR/shut"
  [ "$status" -eq 0 ]
  [ -e "$folder/$k.sh" ] && [ -L "$folder/$k.profile" ]
  [[ $output == *"; 1 folders name no project root it can check"* ]]
}
