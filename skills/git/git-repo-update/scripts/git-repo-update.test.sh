#!/usr/bin/env bash
# git-repo-update.sh を一時ディレクトリのリポジトリで動かす。gp は本物の fish 関数を使い、gh だけを差し替える。
# 差し替えた gh は feat-ok だけ GitHub 側のマージを再現し、ほかの PR では失敗させて手元でのマージの経路を通す。
#   使い方: bash git-repo-update.test.sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
# 普段の ~/.gitconfig（commit.gpgsign やフックなど）で一時リポジトリのコミットが失敗しないようにする。
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

mkdir -p "$t/bin"
export GH_FAKE_TMP=$t
cat >"$t/bin/gh" <<'EOF'
#!/usr/bin/env bash
# 開いた PR は feat-ok・feat-conflict・fix/gone・feat-stale・feat-diverged・feat-pruned・feat-dirty・feat-overlap・feat-pullconf で、base はどれも develop。
# feat-merged で始まる5つと、main から develop へのリリースを模した main はマージ済みで、PR の head は $GH_FAKE_TMP/oid-<ブランチ> に書いたコミット。
# feat-closed はマージせずに閉じた。
# pr update-branch は、feat-ok と feat-pullconf なら別の clone で origin/develop をマージして push し、GitHub 側のマージを再現する。
if [ "$1 $2" = "pr update-branch" ]; then
  b=$(git branch --show-current)
  case $b in feat-ok | feat-pullconf) ;; *) exit 1 ;; esac
  s=$(mktemp -d "$GH_FAKE_TMP/server.XXXX")
  git clone -q "$(git remote get-url origin)" "$s" && git -C "$s" switch -q "$b" &&
    git -C "$s" merge -q --no-edit origin/develop && git -C "$s" push -q origin "$b"
  exit
fi
# pr view は日報の URL（https://github.com/root/app/pull/<n>）の番号から、--jq を当てた後の「状態<TAB>ブランチ」を返す。
if [ "$1 $2" = "pr view" ]; then
  case ${3##*/} in
    1) printf 'OPEN\tfeat-ok\n' ;; 2) printf 'OPEN\tfix/gone\n' ;; 3) printf 'OPEN\tfeat-stale\n' ;;
    4) printf 'OPEN\tfeat-diverged\n' ;; 6) printf 'OPEN\tfeat-pruned\n' ;; 5) printf 'MERGED\tfeat-merged\n' ;; *) exit 1 ;;
  esac
  exit
fi
# pr list --base は、そのブランチを base にする開いた PR の番号を返す。feat-merged-stacked の上に PR #9 が積まれている。
# pr list --head は --jq を当てた後の「状態<TAB>番号<TAB>base<TAB>head のコミット」を返す。
[ "$1 $2" = "pr list" ] || exit 1
head= base=
while [ $# -gt 0 ]; do case $1 in --head) head=$2 ;; --base) base=$2 ;; esac; shift; done
if [ -n "$base" ]; then [ "$base" != feat-merged-stacked ] || echo 9; exit 0; fi
case $head in
  feat-ok | feat-conflict | fix/gone | feat-stale | feat-diverged | feat-pruned | feat-dirty | feat-overlap | feat-pullconf) printf 'OPEN\t1\tdevelop\t-\n' ;;
  feat-merged* | main) printf 'MERGED\t5\tdevelop\t%s\n' "$(cat "$GH_FAKE_TMP/oid-$head")" ;;
  feat-closed) printf 'CLOSED\t7\tdevelop\t-\n' ;;
esac
EOF
# git は本物に渡すが、feat-merged-race を消す直前の読み直しの前にだけ、別の場所から1コミット push する。確かめたあとの push を再現する。
export REAL_GIT
REAL_GIT=$(command -v git)
cat >"$t/bin/git" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" ls-remote origin refs/heads/feat-merged-race "*)
    s=$GH_FAKE_TMP/seed
    "$REAL_GIT" -C "$s" switch -q feat-merged-race && echo race >"$s/race.txt" && "$REAL_GIT" -C "$s" add race.txt &&
      "$REAL_GIT" -C "$s" commit -qm race && "$REAL_GIT" -C "$s" push -q origin feat-merged-race ;;
esac
exec "$REAL_GIT" "$@"
EOF
chmod +x "$t/bin/gh" "$t/bin/git"
export PATH="$t/bin:$PATH"

commit() { echo "$2" >"$1/$3"; git -C "$1" add "$3"; git -C "$1" commit -qm "$2"; }

git init -q --bare -b main "$t/origin.git"
git clone -q "$t/origin.git" "$t/seed" 2>/dev/null
commit "$t/seed" base shared.txt
git -C "$t/seed" push -q origin main
git -C "$t/seed" switch -qc develop
commit "$t/seed" dev1 dev.txt
git -C "$t/seed" push -q origin develop
merged="feat-merged feat-merged-local feat-merged-dirty feat-merged-remote feat-merged-gone feat-merged-stacked feat-merged-race"
for b in feat-ok feat-conflict feat-nopr fix/gone feat-stale feat-diverged feat-pruned feat-dirty feat-overlap feat-pullconf feat-closed $merged; do
  git -C "$t/seed" switch -qc "$b" develop
  commit "$t/seed" "$b" "$([ $b = feat-conflict ] && echo shared.txt || echo ${b//\//-}.txt)"
  git -C "$t/seed" push -q origin "$b"
done
for b in $merged main; do git -C "$t/seed" rev-parse "$b" >"$t/oid-$b"; done

root=$t/root
mkdir -p "$root/notes"
git clone -q "$t/origin.git" "$root/app"
git -C "$root/app" switch -q develop
git -C "$root/app" config wt.basedir ../.worktrees
# status が未追跡のファイルを隠す設定でも、未追跡のファイルを見落とさない。
git -C "$root/app" config status.showUntrackedFiles no
# 後片付けでワークツリーだけ消え、ローカルブランチが残った状態。feat-stale は origin より古く、feat-diverged は origin と分岐している。
git -C "$root/app" branch -q feat-stale origin/develop
git -C "$root/app" branch -q feat-diverged origin/develop
# feat-pruned はディレクトリだけ消え、ワークツリーの登録が残った状態。
git -C "$root/app" worktree add -q "$root/.worktrees/app-feat-pruned" feat-pruned && rm -rf "$root/.worktrees/app-feat-pruned"
commit "$root/app" local-only develop-local.txt && git -C "$root/app" branch -qf feat-diverged HEAD && git -C "$root/app" reset -q --hard origin/develop
for b in feat-ok feat-conflict feat-nopr feat-dirty feat-overlap feat-pullconf; do git -C "$root/app" worktree add -q "$root/.worktrees/app-$b" "$b"; done
# マージ済みの PR のワークツリーを、スクリプトの外（手で作ったなど）で作った状態。日報からは作らないので、別の名前にする。
# feat-merged と、GitHub で先にブランチを消した feat-merged-gone だけが消してよい。無視されるファイル（node_modules など）は消す妨げにならない。
# local・dirty・remote の3つはマージのあとの作業が残っている。main は長く使うブランチなので、マージ済みの PR があっても消さない。
# stacked は開いた PR の base になっている。race は確かめたあとに push されるので、リモートを消さずに FAIL にする。
for b in $merged main feat-closed; do git -C "$root/app" worktree add -q "$root/.worktrees/manual-$b" "$b"; done
git -C "$t/seed" push -q origin --delete feat-merged-gone
echo ignored.txt >>"$root/app/.git/info/exclude"
touch "$root/.worktrees/manual-feat-merged/ignored.txt" "$root/.worktrees/manual-feat-merged-dirty/untracked.txt"
commit "$root/.worktrees/manual-feat-merged-local" after-merge after-merge.txt
# 未コミットの変更。gum と同じく、マージと重ならなければマージを進め、重なれば git が止める。
touch "$root/.worktrees/app-feat-dirty/untracked.txt" "$root/.worktrees/app-feat-conflict/untracked.txt"
echo local >"$root/.worktrees/app-feat-overlap/shared.txt"
# feat-pullconf は push 前のコミットが、GitHub 側でマージした結果（origin/feat-pullconf）と競合する。
commit "$root/.worktrees/app-feat-pullconf" local-change shared.txt
# マージなら、元のコミットは SHA を変えずに残る。
orig_ok=$(git -C "$t/seed" rev-parse feat-ok) orig_gone=$(git -C "$t/seed" rev-parse fix/gone)
git -C "$root/app" worktree add -q --detach "$root/.worktrees/app-detached" develop
git clone -q "$t/origin.git" "$root/other"
git -C "$root/other" switch -qc chore/x

nippo=$t/nippo.adoc
printf -- '- https://github.com/root/app/pull/%s\n' 1 2 3 4 5 6 >"$nippo"
echo '- https://github.com/root/nope/pull/9' >>"$nippo"

# マージのあと、別の場所から feat-merged-remote に push された状態。
git -C "$t/seed" switch -q feat-merged-remote
commit "$t/seed" after-merge after-merge.txt
git -C "$t/seed" push -q origin feat-merged-remote
# 元のワークツリーより origin/develop を先へ進め、feat-conflict と同じ行を変える。
git -C "$t/seed" switch -q develop
commit "$t/seed" dev2 shared.txt
git -C "$t/seed" push -q origin develop

set +e
out=$(bash "$here/git-repo-update.sh" "$root" "$nippo" 2>"$t/log")
code=$?
set -e
printf '%s\n' "$out"

fail=0
expect() { # expect <RESULT> <BRANCH> <PATH の末尾> [NOTE の一部]
  printf '%s\n' "$out" | awk -F'\t' -v r="$1" -v b="$2" -v p="$3" -v n="${4:-}" \
    '$1 == r && $3 == b && $4 ~ (p "$") && (n == "" || index($5, n)) { found = 1 } END { exit !found }' ||
    { echo "NG: $*" >&2; fail=1; }
}
expect OK develop /app
expect OK feat-ok /app-feat-ok
expect CONFLICT feat-conflict /app-feat-conflict "merge origin/develop"
expect CONFLICT feat-conflict /app-feat-conflict "未追跡"
expect CONFLICT feat-pullconf /app-feat-pullconf "merge origin/feat-pullconf"
expect SKIP feat-nopr /app-feat-nopr "開いた PR がなく"
expect OK feat-merged /manual-feat-merged "ローカル・リモートのブランチを消した"
expect OK feat-merged-gone /manual-feat-merged-gone "ワークツリーとローカルのブランチを消した"
expect SKIP feat-merged-local /manual-feat-merged-local "手元のコミット"
expect SKIP feat-merged-dirty /manual-feat-merged-dirty "未コミット"
expect SKIP feat-merged-remote /manual-feat-merged-remote "origin/feat-merged-remote"
expect SKIP main /manual-main "長く使うブランチ"
expect SKIP feat-merged-stacked /manual-feat-merged-stacked "開いた PR #9 の base"
expect FAIL feat-merged-race /manual-feat-merged-race "origin/feat-merged-race が変わった"
# 共通のルールで force の push（--force-with-lease を含む）を禁じているので、スクリプトに戻さない。
! grep -n -e '--force' "$here/git-repo-update.sh" >&2 || { echo "NG: git-repo-update.sh に --force がある" >&2; fail=1; }
expect SKIP feat-closed /manual-feat-closed "CLOSED"
# 報告の手順は KIND が delete の行を「消したブランチ」として拾う。
for b in $merged main; do
  printf '%s\n' "$out" | awk -F'\t' -v b="$b" '$2 == "delete" && $3 == b { found = 1 } END { exit !found }' ||
    { echo "NG: $b の行の KIND が delete ではない" >&2; fail=1; }
done
expect OK feat-dirty /app-feat-dirty
expect FAIL feat-overlap /app-feat-overlap "merge origin/develop"
expect SKIP - /app-detached "detached"
expect SKIP chore/x /other "develop / main / master ではない"
expect OK fix/gone /app-fix-gone "作成"
expect OK fix/gone /app-fix-gone "git push が必要"
expect OK feat-stale /app-feat-stale "作成"
expect SKIP feat-diverged /app "分岐"
expect OK feat-pruned /app-feat-pruned "作成"
expect SKIP - /nope "ローカルにリポジトリがない"
[ ! -e "$root/.worktrees/app-feat-merged" ] || { echo "NG: マージ済みの PR のワークツリーを作った" >&2; fail=1; }
[ "$(printf '%s\n' "$out" | awk -F'\t' '$2 == "create" && $3 == "feat-ok"' | wc -l)" -eq 0 ] ||
  { echo "NG: ワークツリーがある feat-ok を作り直した" >&2; fail=1; }
[ -f "$root/.worktrees/app-feat-stale/feat-stale.txt" ] ||
  { echo "NG: 古いローカルの feat-stale を origin まで進めずに作った" >&2; fail=1; }
[ "$code" = 1 ] || { echo "NG: 終了コード ${code}（期待は 1）" >&2; fail=1; }
[ "$(git -C "$root/app" rev-parse HEAD)" = "$(git -C "$root/app" rev-parse origin/develop)" ] ||
  { echo "NG: develop が pull されていない" >&2; fail=1; }
for b in feat-ok fix/gone; do
  git -C "$root/app" merge-base --is-ancestor origin/develop "$b" ||
    { echo "NG: $b に origin/develop が取り込まれていない" >&2; fail=1; }
done
git -C "$root/app" merge-base --is-ancestor "$orig_ok" feat-ok && git -C "$root/app" merge-base --is-ancestor "$orig_gone" fix/gone ||
  { echo "NG: 元のコミットの SHA が変わった（rebase された）" >&2; fail=1; }
[ "$(git -C "$root/app" rev-parse feat-ok)" = "$(git -C "$root/app" rev-parse origin/feat-ok)" ] ||
  { echo "NG: GitHub 側でマージした feat-ok を手元へ取り込んでいない" >&2; fail=1; }
for b in feat-conflict feat-pullconf; do
  git -C "$root/.worktrees/app-$b" rev-parse -q --verify MERGE_HEAD >/dev/null && grep -q "^|||||||" "$root/.worktrees/app-$b/shared.txt" ||
    { echo "NG: $b がマージの途中で止まっていない、または競合マーカーが zdiff3 ではない" >&2; fail=1; }
done
git -C "$root/app" merge-base --is-ancestor origin/develop feat-dirty && [ -f "$root/.worktrees/app-feat-dirty/untracked.txt" ] ||
  { echo "NG: 未追跡のファイルがある feat-dirty をマージしていない、またはファイルが消えた" >&2; fail=1; }
{ ! git -C "$root/app" merge-base --is-ancestor origin/develop feat-overlap &&
  [ "$(cat "$root/.worktrees/app-feat-overlap/shared.txt")" = local ] &&
  ! git -C "$root/.worktrees/app-feat-overlap" rev-parse -q --verify MERGE_HEAD >/dev/null; } ||
  { echo "NG: マージと重なる未コミットの編集がある feat-overlap で、編集が消えたかマージが進んだ" >&2; fail=1; }
for b in feat-merged feat-merged-gone; do
  { [ ! -e "$root/.worktrees/manual-$b" ] && ! git -C "$root/app" show-ref -q --verify "refs/heads/$b" &&
    [ -z "$(git -C "$t/origin.git" branch --list "$b")" ]; } ||
    { echo "NG: マージ済みの $b のワークツリー・ローカル・リモートのどれかが残った" >&2; fail=1; }
done
[ "$(git -C "$t/origin.git" log -1 --format=%s feat-merged-race)" = race ] ||
  { echo "NG: 確かめたあとに push された feat-merged-race のコミットが origin から消えた" >&2; fail=1; }
for b in feat-merged-local feat-merged-dirty feat-merged-remote main feat-merged-stacked feat-merged-race; do
  { [ -d "$root/.worktrees/manual-$b" ] && git -C "$root/app" show-ref -q --verify "refs/heads/$b" &&
    [ -n "$(git -C "$t/origin.git" branch --list "$b")" ]; } ||
    { echo "NG: マージのあとの作業が残る $b を消した" >&2; fail=1; }
done
[ "$fail" = 0 ] || { cat "$t/log" >&2; exit 1; }
echo "PASS"
