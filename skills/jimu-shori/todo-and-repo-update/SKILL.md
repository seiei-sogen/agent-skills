---
name: todo-and-repo-update
description: git-repo-update で日報の開いた PR のワークツリーを作り直し、マージ済みの PR のブランチをローカル・リモートから消して、AICROSS 配下のリポジトリを更新し、続けて next-action-update でその結果を看板 ticket-kanban の ToDo に書く。リポジトリと ToDo をまとめて最新にしたいときに使う。
disable-model-invocation: true
---

# todo-and-repo-update

リポジトリを先に更新し、その結果で看板の ToDo を更新する。
next-action-update は、git-repo-update で分かったマージ済みの PR や残った作業を材料にするので、順番を逆にしない。

1. [`git-repo-update`](../../git/git-repo-update/SKILL.md) の手順1〜3を行う。
2. [`next-action-update`](../../develop-flow/next-action-update/SKILL.md) の手順1〜5を、手順1の結果を材料にして行う。
   - 終わった作業は、PR がマージ済みで消したブランチ（KIND が `delete` の OK の行）の作業とする。消したブランチがなければ、next-action-update の手順3から行う。
   - 次の作業は、`git push` が必要なブランチ、解消できなかった競合、FAIL の行、git-repo-update の手順3でカードのネクストアクションに書いた作業とする。
   - 出典リンクの `github` には、日報に載っている PR の URL を使う。
   - next-action-update の手順6（カードの書き直し）は、git-repo-update の手順3で済んでいるので飛ばす。
3. 2つのスキルの報告の手順を合わせて、1つの報告にする。作ったワークツリー、消したブランチ、`git push` が必要なブランチ、失敗と SKIP の理由、看板のカードを書いた課題、動かした・足した ToDo と並べた順を伝える。
