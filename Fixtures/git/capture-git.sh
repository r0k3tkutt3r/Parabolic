#!/bin/sh
# Rebuilds the git fixtures from a scratch repository: a rename, a binary file, a file without a
# final newline, new, deleted and mode-changed files, and a file both staged and changed again.
set -eu
out=$(cd "$(dirname "$0")" && pwd)
repo=$(mktemp -d)
trap 'rm -rf "$repo"' EXIT
cd "$repo"
git init -q -b main
git config user.email fixture@example.com
git config user.name Fixture
mkdir src
printf 'one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\n' > src/moved.txt
printf 'alpha\nbeta\n' > no-newline.txt
printf '\000\001\002png' > image.bin
printf 'gone\n' > deleted.txt
printf '#!/bin/sh\necho hi\n' > script.sh
printf 'first\nsecond\nthird\n' > both.txt
printf 'keep\n' > 'name with spaces.txt'
git add -A && git commit -qm initial

git mv src/moved.txt src/renamed.txt
printf 'one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nTEN\n' > src/renamed.txt
printf 'alpha\nbeta\ngamma' > no-newline.txt
printf '\000\001\002png2' > image.bin
git rm -q deleted.txt
chmod +x script.sh
printf 'first\nSECOND\nthird\n' > both.txt
printf 'brand\nnew\n' > added.txt
git add -A
printf 'first\nSECOND\nthird\nfourth\n' > both.txt
printf 'keep\nmore\n' > 'name with spaces.txt'
printf 'untracked\n' > untracked.txt
mkdir -p notes && printf 'a\nb\n' > notes/todo.md

git status --porcelain=v2 -z --untracked-files=all > "$out/status.txt"
git -c core.quotePath=false diff --cached -M --no-color --no-ext-diff > "$out/staged.diff"
git -c core.quotePath=false diff -M --no-color --no-ext-diff > "$out/unstaged.diff"

# A merge conflict, which git shows as a combined diff.
conflict=$(mktemp -d)
trap 'rm -rf "$repo" "$conflict"' EXIT
cd "$conflict"
git init -q -b main
git config user.email fixture@example.com
git config user.name Fixture
printf 'shared\nline\n' > clash.txt
git add -A && git commit -qm base
git checkout -qb other
printf 'shared\ntheirs\n' > clash.txt
git commit -qam theirs
git checkout -q main
printf 'shared\nours\n' > clash.txt
git commit -qam ours
git merge -q other >/dev/null 2>&1 || true
git status --porcelain=v2 -z --untracked-files=all > "$out/conflict-status.txt"
git -c core.quotePath=false diff -M --no-color --no-ext-diff > "$out/conflict.diff"
