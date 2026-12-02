#!/usr/bin/env bash
# AICROSS 配下の各リポジトリを更新する。先に、日報に載っている開いた PR のうちワークツリーがないものを git-wt で作る。
# そのうえで元のワークツリー（develop / main / master）は fish の gp で pull し、git-wt のワークツリーには fish の gum と同じ手順で PR の base をマージする。
# PR がマージ済みのワークツリーは、マージせずにワークツリーとローカル・リモートのブランチを消す。
# rebase と違ってコミットの SHA が変わらないので、force push が要らない。最後に結果を TSV で標準出力へ出す。
#   使い方: git-repo-update.sh [root] [nippo]
#     root の既定は ~/develop/github.com/AICROSS、nippo の既定は enterprise-agent-ssot の ai-cross-memo/nippo/nippo.md、なければ nippo.adoc
#   終了コード: 0 = OK と SKIP だけ、1 = CONFLICT か FAIL がある、2 = root がない、または gp / git-wt を読み込めない
set -u

root=${1:-$HOME/develop/github.com/AICROSS}
nippo_dir=$HOME/develop/github.com.sogen/seiei-sogen/enterprise-agent-ssot/enterprises/ai-cross-memo/nippo
nippo=${2:-$nippo_dir/nippo.md}
[ $# -ge 2 ] || [ -f "$nippo" ] || nippo=$nippo_dir/nippo.adoc # 日報は md・adoc のどちらでもよく、両方あれば md を使う
[ -d "$root" ] || { echo "$root がありません。" >&2; exit 2; }
fish -c 'functions -q gp' || { echo "fish の gp を読み込めません。" >&2; exit 2; }
command -v git-wt >/dev/null || { echo "git-wt がありません。" >&2; exit 2; }
owner=$(basename "$root") # 日報の PR の URL https://github.com/<owner>/<repo>/pull/<n> の <repo> を root/<repo> で探す

summary=$'RESULT\tKIND\tBRANCH\tPATH\tNOTE\n'
status=0
add() { # add <RESULT> <KIND> <BRANCH> <PATH> [NOTE]
  summary+="$1"$'\t'"$2"$'\t'"$3"$'\t'"$4"$'\t'"${5:-}"$'\n'
  case $1 in CONFLICT | FAIL) status=1 ;; esac
}

# rebase / merge の途中か、未解消のファイルが残っていれば成功を返す。
stuck() {
  local gd
  gd=$(git -C "$1" rev-parse --absolute-git-dir) || return 1
  [ -d "$gd/rebase-merge" ] || [ -d "$gd/rebase-apply" ] || [ -f "$gd/MERGE_HEAD" ] ||
    [ -n "$(git -C "$1" diff --name-only --diff-filter=U)" ]
}

has_worktree() { git -C "$1" worktree list --porcelain | grep -qxF "branch refs/heads/$2"; }

# fish の gum（linux-xdg-config-dotfiles の alias_git.fish）と同じ手順。
# PR があれば GitHub 側で base をマージし、その結果を pull --no-rebase で取り込む。できなければ（競合や PR なし）手元で origin/<target> をマージする。
# gum と同じく --autostash は付けず、未コミットの変更は残したまま進める。マージが触るファイルと重なれば git が止める。
# 競合したときのマーカーは、解消に使う git-upstream-sync と同じ zdiff3 にする。取り込んだ元の ref を src に入れる。
merge_base() { # merge_base <path> <branch> <target> <PR の base（PR がなければ空）>
  src=origin/$3
  if [ -n "$4" ] && (cd "$1" && gh pr update-branch); then
    src=origin/$2
    git -C "$1" -c merge.conflictstyle=zdiff3 pull --no-rebase --no-edit origin "$2"
  else
    git -C "$1" fetch origin && git -C "$1" -c merge.conflictstyle=zdiff3 merge --no-edit "$src"
  fi
}

in_pr() { # in_pr <path> <コミット> <PR の head のコミット> <PR の base>: コミットが PR の head か base に入っていれば成功
  git -C "$1" merge-base --is-ancestor "$2" "$3" 2>/dev/null || git -C "$1" merge-base --is-ancestor "$2" "origin/$4" 2>/dev/null
}

# PR がマージ済みのブランチを、リモート・ワークツリー・ローカルの順に消す。
# 消すのは、開いた PR の base でなく、未コミットの変更もなく、手元とリモートの先頭がどちらも PR の head か base に入っているときだけ。
# マージのあとに足した作業と、積み重ねた PR の土台は残す。
delete_merged() { # delete_merged <repo> <path> <branch> <PR 番号> <PR の head のコミット> <PR の base>
  local stacked remote why=
  stacked=$(cd "$2" && gh pr list --base "$3" --state open --json number --jq '.[0].number // empty') &&
    remote=$(git -C "$2" ls-remote --heads origin "refs/heads/$3") &&
    { [ -z "$remote" ] || git -C "$2" fetch -q origin "+refs/heads/$3:refs/remotes/origin/$3"; } ||
    { add FAIL delete "$3" "$2" "gh pr list か origin からの取得に失敗"; return; }
  # スカッシュでマージされ、リモートのブランチも消えていると、PR の head は GitHub の refs/pull にしか残らない。取れなければ判定は残す側に倒れる。
  git -C "$2" fetch -q origin "refs/pull/$4/head" 2>/dev/null
  if [ -n "$stacked" ]; then
    why="開いた PR #$stacked の base になっている"
  elif [ -n "$(git -C "$2" status --porcelain --untracked-files=all)" ]; then
    why="未コミットの変更か未追跡のファイルがある"
  elif ! in_pr "$2" HEAD "$5" "$6"; then
    why="PR に入っていない手元のコミットがある"
  elif [ -n "$remote" ] && ! in_pr "$2" "origin/$3" "$5" "$6"; then
    why="PR に入っていないコミットが origin/$3 にある"
  fi
  [ -z "$why" ] || { add SKIP delete "$3" "$2" "PR #$4 はマージ済みだが、${why}ので消さない"; return; }
  echo "== delete: $2 ($3)" >&2
  # 確かめたあとに別の場所から push されていれば、消さずに失敗させる。force-with-lease も force の push に当たるので使わず、消す直前に読み直す。
  # shortcut: 読み直してから push --delete までのごく短い間に push されたコミットは消える。force を使わない条件つきの削除が git か GitHub にできたら置き換える。
  if [ -n "$remote" ] && [ "$(git -C "$2" ls-remote origin "refs/heads/$3" | cut -f1)" != "$(git -C "$2" rev-parse "origin/$3")" ]; then
    add FAIL delete "$3" "$2" "確かめたあとに origin/$3 が変わったか、読み直せなかったので消さない"
    return
  fi
  if [ -n "$remote" ] && ! git -C "$2" push -q origin --delete "$3" >&2; then
    add FAIL delete "$3" "$2" "git push origin --delete に失敗"
    return
  fi
  git -C "$1" worktree remove "$2" >&2 && git -C "$1" branch -q -D "$3" >&2 ||
    { add FAIL delete "$3" "$2" "ワークツリーかローカルのブランチを消せなかった${remote:+（リモートは消した）}"; return; }
  add OK delete "$3" "$2" "PR #$4 はマージ済みなので、ワークツリーとローカル${remote:+・リモート}のブランチを消した"
}

# 自動の後片付けでワークツリーだけ消えた、開いた PR のブランチを作り直す。作ったものは下のループでマージの対象になる。
if [ ! -f "$nippo" ]; then
  add SKIP create - "$nippo" "日報がない"
else
  for url in $(grep -oE "https://github\.com/$owner/[^/]+/pull/[0-9]+" "$nippo" | sort -u); do
    name=${url#https://github.com/$owner/}
    name=${name%%/*} # リポジトリ名
    dir=$root/$name
    [ -d "$dir/.git" ] || { add SKIP create - "$dir" "ローカルにリポジトリがない（${url}）"; continue; }
    info=$(gh pr view "$url" --json state,headRefName --jq '.state + "\t" + .headRefName') ||
      { add FAIL create - "$dir" "gh pr view に失敗（${url}）"; continue; }
    state=${info%%$'\t'*} branch=${info#*$'\t'}
    [ "$state" = OPEN ] || continue
    # ディレクトリだけ消えたワークツリーの登録が残っていると、ブランチが使用中とみなされて作れないので片付ける。
    git -C "$dir" worktree prune
    has_worktree "$dir" "$branch" && continue
    git -C "$dir" fetch -q origin "+refs/heads/$branch:refs/remotes/origin/$branch" ||
      { add FAIL create "$branch" "$dir" "git fetch に失敗（${url}）"; continue; }
    # 消し残りのローカルブランチが古いままだと、手元でマージしたあとの push が origin の新しいコミットとぶつかるので、
    # origin まで進める。push 前のコミットがあればそのまま使い、分岐していれば作らずに人へ任せる。
    if git -C "$dir" show-ref -q --verify "refs/heads/$branch"; then
      if git -C "$dir" merge-base --is-ancestor "$branch" "origin/$branch"; then
        git -C "$dir" branch -qf "$branch" "origin/$branch"
      elif ! git -C "$dir" merge-base --is-ancestor "origin/$branch" "$branch"; then
        add SKIP create "$branch" "$dir" "ローカルのブランチが origin/$branch と分岐している（${url}）"
        continue
      fi
    fi
    echo "== git wt: $dir ($branch)" >&2
    # 置き場所は各リポジトリの wt.basedir。名前にリポジトリ名を付け、別リポジトリの同じブランチ名とぶつけない。
    path=$(cd "$dir" && git wt --nocd -b "$branch" "$name-${branch//\//-}")
    code=$?
    path=${path##*$'\n'} # git-wt は作ったパスを標準出力の最後の行に出す
    if ! has_worktree "$dir" "$branch"; then
      add FAIL create "$branch" "$dir" "git wt に失敗（${url}）"
    elif [ "$code" -ne 0 ]; then
      add OK create "$branch" "$path" "作成。wt.hook が終了コード $code で失敗（${url}）"
    else
      add OK create "$branch" "$path" "作成（${url}）"
    fi
  done
fi

for repo in "$root"/*/; do
  repo=${repo%/}
  [ -d "$repo/.git" ] || continue # git-wt のワークツリー（.git がファイル）と Git 管理外を除く
  base=
  # worktree list の先頭が元のワークツリー。ブランチ名は - で始まれないので、detached HEAD を - で表す。
  while IFS=$'\t' read -r -u 3 kind path branch prunable; do
    dirty=
    if [ "$kind" = base ]; then
      base=$branch
      case $branch in
        develop | main | master) ;;
        *) add SKIP base "$branch" "$path" "develop / main / master ではない"; continue ;;
      esac
    else
      if [ "$prunable" = 1 ]; then add SKIP worktree "$branch" "$path" "ディレクトリがない（git worktree prune の対象）"; continue; fi
      if [ "$branch" = - ]; then add SKIP worktree - "$path" "detached HEAD"; continue; fi
    fi
    if stuck "$path"; then add SKIP "$kind" "$branch" "$path" "rebase / merge が途中で止まっている"; continue; fi
    if [ "$kind" = base ]; then
      cmd=gp
      echo "== gp: $path ($branch)" >&2
      (cd "$path" && fish -c gp) >&2
      code=$?
    else
      # gum と同じくマージは進めるが、競合を解消する git-upstream-sync は git add -A でコミットするので、競合したときに NOTE で知らせる。
      [ -z "$(git -C "$path" status --porcelain --untracked-files=all)" ] || dirty="未コミットの変更か未追跡のファイルがある"
      # 開いた PR があればそれを、なければ最新の PR を「状態<TAB>番号<TAB>base<TAB>head のコミット」で取る。
      pr=$(cd "$path" && gh pr list --head "$branch" --state all --json state,number,baseRefName,headRefOid \
        --jq '(map(select(.state == "OPEN")) + .)[0] // empty | "\(.state)\t\(.number)\t\(.baseRefName)\t\(.headRefOid)"') ||
        { add FAIL worktree "$branch" "$path" "gh pr list に失敗"; continue; }
      IFS=$'\t' read -r pr_state pr_number pr_base pr_head <<<"$pr"
      # gum は PR が閉じたあとも既定ブランチをマージするが、閉じた PR のブランチはもう更新しない。マージ済みなら更新の代わりに消す。
      case $pr_state:$branch in
        # develop から main へのリリースの PR などがマージ済みでも、長く使うブランチは消さない。
        MERGED:develop | MERGED:main | MERGED:master)
          add SKIP delete "$branch" "$path" "PR #$pr_number はマージ済みだが、長く使うブランチなので消さない"; continue ;;
        MERGED:*) delete_merged "$repo" "$path" "$branch" "$pr_number" "$pr_head" "$pr_base"; continue ;;
        CLOSED:*) add SKIP worktree "$branch" "$path" "PR #$pr_number が CLOSED なので更新しない"; continue ;;
      esac
      # PR がなければ origin/HEAD をマージ先にする。元のブランチと違えば（develop で開発し main が既定のリポジトリなど）決めずに飛ばす。
      default=$(git -C "$path" symbolic-ref --quiet --short refs/remotes/origin/HEAD)
      default=${default#origin/}
      if [ -z "$pr_base" ] && [ "$default" != "$base" ]; then
        add SKIP worktree "$branch" "$path" "開いた PR がなく、origin/HEAD の origin/${default:-?} が元のブランチ $base と違うので、マージ先を決めない"
        continue
      fi
      target=${pr_base:-$default}
      echo "== merge origin/$target: $path ($branch)" >&2
      merge_base "$path" "$branch" "$target" "$pr_base" >&2
      code=$?
      cmd="merge $src"
    fi
    if stuck "$path"; then
      add CONFLICT "$kind" "$branch" "$path" "$cmd が競合で止まった${dirty:+。$dirty}"
    elif [ "$code" -ne 0 ]; then
      add FAIL "$kind" "$branch" "$path" "$cmd が終了コード $code で失敗"
    else
      # 元のワークツリーは gp（fast-forward だけ）なので、手元に残る push 前のコミットはこのスキルの結果ではなく、push を促さない。
      note=
      [ "$kind" = base ] || case $(git -C "$path" rev-list --left-right --count "origin/$branch...HEAD" 2>/dev/null) in
        0$'\t'[1-9]*) note="git push が必要" ;;
        [1-9]*$'\t'[1-9]*) note="origin/$branch と分岐。git pull --no-rebase のあと git push が必要" ;;
      esac
      add OK "$kind" "$branch" "$path" "$note"
    fi
  done 3< <(git -C "$repo" worktree list --porcelain | awk '
    /^worktree / { path = substr($0, 10); branch = "-"; prunable = 0 }
    /^branch /   { branch = substr($0, 19) }
    /^prunable/  { prunable = 1 }
    /^$/         { print (n++ ? "worktree" : "base") "\t" path "\t" branch "\t" prunable }')
done

printf '%s' "$summary"
exit "$status"
