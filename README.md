# offline-ai-stack

完全オフラインで動くローカルRAGとAIエージェントを、段階的に作るプロジェクト。LLMをはじめ、部品は設定で入れ替えられるようにする。

- 現在の段階：**ver0（骨格）** のステップ4（トレース）まで。進み具合は `docs/progress.md`
- 構成：Ollama / Weaviate / 自作RAG API / Open WebUI / RAGAS を Podman（podman compose）で動かす
- 利用者は日本語で質問し、日本語と英語の文書を検索して、日本語で回答を受け取る

## 中身

| パス | 内容 |
|---|---|
| `docs/ver0-spec.md` | ver0 の指示書（範囲、構成、完了条件、作業ステップ） |
| `docs/loop.md` | ループの取り決め（ステップの回し方、止まる条件、保護ファイル、人の手順） |
| `CLAUDE.md` | Claude Code 向けの常設ルール |
| `corpus/manifest.yaml` | 題材の一覧（PDF本体は含まない） |
| `eval/questions.jsonl` | 評価セット（20問） |
| `eval/questions-review.md` | 評価セットの確認用一覧 |
| `compose.yaml` | サービス定義（常駐：ollama / weaviate / rag-api / open-webui、都度実行：ingest） |
| `config.yaml` | モデル、検索パラメータ、接続先などの設定 |
| `ragstack/` | 自作コード（設定の読み込み、接続先の解決、取り込み、質問応答の API、トレース） |
| `prompts/` | LLM への指示文（日本語）。システムプロンプトと、資料と質問を並べる枠 |
| `images/` | 自作イメージのビルド定義と、依存のロックファイル |
| `scripts/` | ホスト準備、起動、モデル取得、取り込み、トレースの表示、検証のスクリプト |
| `docs/progress.md` | 進捗メモ（いまの状態、人に決めてほしいこと、手順書に書く項目、周回の記録） |

## 起動方法

前提：WSL2（Ubuntu 24.04）、Podman、NVIDIA Container Toolkit（CDI 設定済み）、pipx が入っていること。

```bash
# 1. ホストの準備（初回だけ。podman-compose 1.6.0 を導入し、~/.bashrc に設定を1行追記する）
scripts/setup-host.sh
source ~/.bashrc

# 2. モデルの取得（初回だけ。約9GB。外部へ通信するのはこのときだけ）
scripts/pull-models.sh

# 3. rag-api のイメージを作る（初回と、ragstack/ か images/rag-api/ を変えたとき。外部へ通信する）
podman compose build rag-api

# 4. 起動
podman compose up -d

# 5. 確認（すべて ○ なら終了コード0）
scripts/verify.sh step1
```

- 画面は `http://localhost:3000`（Open WebUI）。このPCからだけ開ける。
- 止めるときは `podman compose down`。データ（`./data`、`./models`、`./traces`）は残る。
- `rag-api` のイメージが無いまま `podman compose up -d` を実行すると、その場でビルド（外部への通信）が始まる。先に手順3を済ませる。
- 動いている状態で `rag-api` のイメージを作り直したときは、`podman compose up -d --force-recreate rag-api` で、`rag-api` のコンテナだけを作り直す。イメージのタグが同じなので、`podman compose up -d` だけでは、動いているコンテナが古いイメージのまま残る。ほかのサービスは動いたままでよい。
- `podman compose` は、`PODMAN_COMPOSE_PROVIDER` が設定されていないと docker-compose を呼ぶことがある。`~/.bashrc` が読まれない環境（他のスクリプト、cron など）からは `scripts/up.sh` を使う。
- サービス同士は内部専用ネットワークでつながっており、コンテナから外部へは出られない。

## 題材について

題材のPDFはリポジトリに含めていない。`corpus/manifest.yaml` にある文書を各自で取得し、`file` に書かれたパス（`corpus/` 配下）に置く。取り込み時に SHA-256 を照合する。

## 取り込み方法

題材のPDFを置き、サービスを起動した状態で、次の順に実行する。

```bash
# 0. ingest のイメージを作る（初回と、ragstack/ か images/ingest/ を変えたとき。外部へ通信する）
podman compose --profile batch build ingest

# 1. 抽出：PDF → 中間ファイル（work/<project_id>/<doc_id>/pages.jsonl。1行が1ページ）
scripts/ingest.sh extract

# 2. 登録：中間ファイル → チャンク化 → 埋め込み → Weaviate
scripts/ingest.sh load

# 3. 確認（すべて ○ なら終了コード0）
scripts/verify.sh step2
```

- 抽出は、manifest にある文書だけを処理する。SHA-256 が manifest と一致しないPDFは拒否し、中間ファイルを作らない。
- 登録は題材を読まない。中間ファイルがあれば、抽出をやり直さずに何度でも実行できる。同じ文書を登録し直しても重複しない（文書ごとに入れ替える）。
- チャンクの大きさと重なり（`config.yaml` の `chunk`）を変えたときは、登録だけをやり直す。
- 1文書だけを処理するときは `--doc <doc_id>` を付ける（例：`scripts/ingest.sh extract --doc b-hgv-002`）。
- ingest は都度実行のコンテナで、`podman compose up -d` では起動しない。イメージが無いと `scripts/ingest.sh` は止まる。
- 抽出の結果を目で確かめるとき（1ページ目の本文を表示する例）：

  ```bash
  python3 -c 'import json,sys; print(json.loads(open(sys.argv[1], encoding="utf-8").readlines()[int(sys.argv[2]) - 1])["text"])' work/project_b/b-hgv-001/pages.jsonl 1
  ```

## 質問方法

題材の取り込み（上の「取り込み方法」）まで済ませた状態で使う。

1. ブラウザで `http://localhost:3000` を開く（`http://127.0.0.1:3000` でもよい。ほかの名前では開かない）。
2. 初回だけ、名前・メールアドレス・パスワードを入れてアカウントを作る。最初に作ったアカウントが管理者になる。入力した内容は、このPCの `data/open-webui` に保存されるだけで、外部には送られない。
3. 画面上部のモデルの選択に `local-rag` が出ていることを確かめる（出るのはこの1件だけ）。
4. 日本語で質問する。回答の末尾に「出典：[番号] 文書名 p.ページ」の行が付く。題材に書かれていないことを聞くと、「提供された資料からは分かりません。」と返り、出典は付かない。

```bash
# コマンドで確かめる（すべて ○ なら終了コード0。LLM を3回以上呼ぶので、1分ほどかかる）
scripts/verify.sh step3

# コマンドで1問だけ質問する（rag-api はこのPCにもポートを公開していないので、open-webui コンテナの中から呼ぶ）
podman exec open-webui python3 -c '
import json, sys, urllib.request
body = {"stream": False, "messages": [{"role": "user", "content": sys.argv[1]}]}
req = urllib.request.Request("http://rag-api:8000/v1/chat/completions", data=json.dumps(body).encode(),
                             headers={"Content-Type": "application/json"})
print(json.load(urllib.request.urlopen(req, timeout=300))["choices"][0]["message"]["content"])
' "ここに質問を書く"
```

- 質問は `open-webui` → `rag-api` → Weaviate（検索）と Ollama（生成）の順に流れる。Open WebUI から Ollama を直接呼ぶ経路は止めてある。
- 起動してから最初の質問は、モデルの読み込みで1分ほどかかることがある。そのあとは数秒〜十数秒。回答を考えている間（思考）は、画面に何も出ない。
- 同じPCで GPU を使うほかのアプリ（動画の書き出し、エミュレータ、ゲームなど）が動いていると、回答が1〜2分かかることがある。エラーにはならない。タスクマネージャーの GPU の欄で「専用 GPU メモリ」が上限近くなら、ほかのアプリを閉じる。
- 会話の続きとしては扱わない。検索も回答も、最後に送った質問だけで行う。ファイルの添付は使えない。
- 英語の文書にしか書かれていないことは、文書に出てくる表記（略語、型式、固有名詞）を質問に入れると見つかりやすい。日本語だけの質問では、拾えないことがある。
- `config.yaml`（モデル、`top_k`、`hybrid_alpha` など）か `prompts/` のファイルを変えたら、`podman restart rag-api` を実行する。`rag-api` は起動時に1回だけ読む。
- 内容に誤りがあると、`rag-api` は起動せずに終わる。`podman ps -a` で状態を見て、`podman logs rag-api` の最後の行（「エラー: …」）で理由を確かめる。
- `podman logs rag-api` には、質問ごとに `trace_id`、結果、件数、所要時間が1行で出る。質問文と回答は出ない（下の「トレース」で見る）。
- 回答が返らずにエラーが表示されたときは、文言に理由が書かれている（Weaviate か Ollama が起動していない、など）。`podman compose up -d` で起動し直してから、もう一度質問する。`rag-api` の再起動は要らない。

## トレース（質問ごとの記録）

質問を1つ受け付けるたびに、`rag-api` が、質問、拾ったチャンク、LLM に渡したプロンプト、回答、思考、そのときの設定、所要時間を、1行の JSON にして残す。あとから「なぜこの回答になったか」をたどるためのもの。

```bash
# 新しい順の一覧（時刻、結果、trace_id、利用者、質問の先頭 30 字）。既定は 20 件。件数は -n で変える
scripts/trace.sh list
scripts/trace.sh list -n 50

# 1件を表示する（質問 → 拾ったチャンク → プロンプト → 思考 → 回答 → 出典 の順）。長いので、ページャに渡すと読みやすい
scripts/trace.sh show <trace_id> | less

# コマンドで確かめる（すべて ○ なら終了コード0。LLM を2回呼ぶ）
scripts/verify.sh step4
```

- 置き場は `traces/YYYY-MM-DD.jsonl`（日付ごとに1ファイル。1行が質問1件）。`traces/` は、最初の `podman compose up -d` が作る。
- `trace_id` は、`scripts/trace.sh list` の一覧、`podman logs rag-api` の質問ごとの行、`rag-api` の応答（JSON の `trace_id`）に出る。Open WebUI の画面には出ない。画面で聞いた質問は、聞いた直後に `scripts/trace.sh list -n 1` を実行すると、いちばん上に出る。
- `scripts/trace.sh` は、`rag-api` のコンテナの中で動く。`rag-api` が起動していないと使えない。
- 時刻は日本時間（`compose.yaml` の `rag-api` の `TZ`）。日付の区切りも日本時間。一覧に出る時刻は、質問を受け付けた時刻。
- 利用者の欄には、Open WebUI が転送してくる利用者のID（英数字の並び）が入る。名前やメールアドレスは入らない。どのID が誰かは、Open WebUI の管理者の画面（ユーザーの一覧）で確かめる。
- 回答できなかった質問（検索先や LLM が止まっていた、など）と、回答の途中で画面を閉じた質問も、1行ずつ残る（結果の欄が「失敗」「切断」になる）。形の誤った要求は残らない。
- 設定の欄は、その回答に使った値（LLM、埋め込みモデル、`top_k` など）。チャンクの大きさだけは、`rag-api` を起動したときの `config.yaml` の値で、題材を登録したときの値とは限らない（登録のあとで `config.yaml` を変えた場合）。
- トレースは自動では消えない。目安は、質問1件で約 30KB（1,000 件で約 30MB）。要らなくなった日のファイルは、手で消してよい（`rm traces/2026-12-31.jsonl` のように、日付のファイルごと）。
- 質問、題材の本文、回答がそのまま入っている。git には入れない（`.gitignore` で除いてある）。人に渡すときは、中身を確かめる。
- `traces/` に書き込めないと、`rag-api` は起動せずに終わる（`podman logs rag-api` の最後の行に理由が出る）。動いている途中で書けなくなったとき（空き容量が無い、など）は、回答は返し、`podman logs rag-api` に「トレースを書けなかった」の行が出る。

## 依存の版の決め方

自作イメージ（`rag-api`、`ingest`）の Python パッケージは、`images/<名前>/requirements.in` に直接使うものを書き、`scripts/lock.sh` でロックファイル（`requirements.lock`。ハッシュつき）を作る。

- 版は、**公開から2週間以上たったもののうち、一番新しいもの**にする（出たばかりの版は、不具合や差し替えが見つかる前なので避ける）。`scripts/lock.sh` が、実行した時点の14日前を基準にして選ぶ。
- 例外は、勧告（脆弱性の報告）の修正版。公開から2週間たっていなくても使う。`scripts/lock.sh` の `EXCEPTIONS` に、勧告の番号と期限を添えて1行ずつ書き、`docs/progress.md` にも記録する。いまは3行ある（starlette、authlib、anyio）。期限を過ぎた行は、実行時に知らせて使わないので、消す。
- `scripts/lock.sh` は、実行のたびに全イメージを解決し直す。日がたってから実行すると、どのイメージのロックも変わりうる。実行したら、`git diff` で変わった版を確かめ、2つのイメージを作り直し（`podman compose build rag-api` と `podman compose --profile batch build ingest`）、`podman compose up -d --force-recreate rag-api` で `rag-api` のコンテナを作り直してから、`scripts/verify.sh all` を通す。
- 全パッケージのライセンスと、公開されている勧告（PyPI、OSV、GitHub の全体データベース、各リポジトリの勧告）を調べて、`docs/progress.md` に記録する。勧告を調べるのは、ロックのときと、各ステップの合格を報告する前。ロックした版に当たる勧告が見つかったら、止まって報告する。
- 決まりの本文は `docs/loop.md` の8章。

## ロードマップ

| 版 | 内容 |
|---|---|
| ver0 | 取り込み→検索→回答→評価をトレース込みで1本通し、ネット無しで再現する |
| ver1.0 | 日英ハイブリッド検索の作り込み、出典ページ表示、トレース基盤 |
| ver1.1 | プロジェクト別のDBインスタンスによる参照制御 |
| ver1.2 | 紙資料（OCR）、表、図 |
| ver2.x | エージェント化 |
