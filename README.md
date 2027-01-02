# offline-ai-stack

完全オフラインで動くローカルRAGとAIエージェントを、段階的に作るプロジェクト。LLMをはじめ、部品は設定で入れ替えられるようにする。

- 現在の段階：**ver1.0（日英の検索と出典の表示）**。ver0（骨格）は済んでいる。進み具合は `docs/progress.md`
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
| `compose.yaml` | サービス定義（常駐：ollama / weaviate / rag-api / open-webui、都度実行：ingest / eval） |
| `config.yaml` | モデル、検索パラメータ、接続先などの設定 |
| `ragstack/` | 自作コード（設定の読み込み、接続先の解決、取り込み、質問応答の API、トレース、評価） |
| `prompts/` | LLM への指示文（日本語）。システムプロンプト、資料と質問を並べる枠、評価用の「分からない」の判定 |
| `images/` | 自作イメージのビルド定義と、依存のロックファイル |
| `scripts/` | ホスト準備、起動、モデル取得、取り込み、トレースの表示、評価、一覧生成、検証のスクリプト |
| `components.md` | 部品・ライセンス一覧（`scripts/make-components.sh` が作る） |
| `components-known.json` | 一覧を作るときに使う、人が確かめたライセンスの対応表 |
| `docs/既知の制限.md` | 分かっている制限と、評価で失敗した質問の記録（ver1.x の課題） |
| `docs/progress.md` | 進捗メモ（いまの状態、人に決めてほしいこと、手順書に書く項目、申し送り、周回の記録） |
| `docs/archive/progress-ver0.md` | ver0（ステップ1〜8）の進捗メモ。決定の経緯（表の 1〜39）は、こちらにある |
| `tests/` | 自作コードの単体テスト（`scripts/test.sh` で実行する） |

## 起動方法

前提：WSL2（Ubuntu 24.04）、Podman、NVIDIA Container Toolkit（CDI 設定済み）、pipx が入っていること。

```bash
# 1. ホストの準備（初回だけ。podman-compose 1.6.0 と依存を、ロックした版で導入し、~/.bashrc に設定を1行追記する。PyPI へ通信する）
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

## 評価

評価セット（`eval/questions.jsonl`。20 問）を `rag-api` に流し、回答と検索結果を採点して、点数をファイルに出す。設定やモデルを変える前と後で実行し、点数を比べるためのもの。

```bash
# 0. eval のイメージを作る（初回と、ragstack/ か images/eval/ を変えたとき。外部へ通信する）
podman compose --profile batch build eval

# 1. 動作確認：2問だけ流す（1分ほど）
scripts/eval.sh run --limit 2

# 2. 全問を流す（実測で約 9 分。GPU をほかのアプリと取り合っていると、数倍かかることがある）
scripts/eval.sh run

# 3. 確認（すべて ○ なら終了コード0。2問の評価を実行するので、1分ほどかかる。全問の結果が無いと 5-2〜5-6 が × になる）
scripts/verify.sh step5
```

- 質問は、ブラウザ（Open WebUI）と同じ `rag-api` の口に送る。評価専用の経路は無い。題材を取り込み、サービスが起動している状態で実行する。
- 結果は `eval/results/<日時>-full/` にできる。絞った実行（`--limit N`、`--ids ID…`）は `<日時>-subset/` になり、`scores.json` の `scope` も `subset` になる。前後を比べるのは、`-full` どうし。
  - `scores.json`：集計。指標ごとの平均と件数、種類別（`by_type`）・タグ別（`by_tag`）の集計、実行時設定（`config`）、コードの版（`code.commit`）、未コミットの変更があったファイルの一覧（`code.dirty_files`）、流した問数。
  - `per_question.csv`：1問1行。問の ID、種類、タグ、`trace_id`、指標ごとの点数、実行時設定。回答と拾ったチャンクは入っていない。`scripts/trace.sh show <trace_id>` で読む。
- 指標は6つ。どれも 0〜1 で、大きいほど良い。

  | 名前 | 意味 | 対象 |
  |---|---|---|
  | `faithfulness` | 忠実性：回答の内容が、拾ったチャンクに書いてあるか（RAGAS） | 答えのある 16 問 |
  | `context_precision` | 文脈の適合率：拾ったチャンクのうち、正解に役立つものが上位にあるか（RAGAS） | 同上 |
  | `context_recall` | 文脈の再現率：正解の内容が、拾ったチャンクに含まれているか（RAGAS） | 同上 |
  | `answer_relevancy` | 回答の関連性：回答が、質問に答える内容になっているか（RAGAS） | 同上 |
  | `source_match` | 出典一致率：正解の根拠のページのうち、拾ったチャンクに含まれていた割合 | 同上 |
  | `refusal_accuracy` | 「分からない」正答率：答えの無い質問に、答えを作らなかった割合 | 答えの無い 4 問 |

- 点数の欄には、数のほかに「採点不能」と「対象外」が入る。**採点不能**は、採点しようとしたが点が出なかった問（採点役の出力を読めなかった、回答が失敗していた）。0 点としては数えず、平均にも入れない。**対象外**は、その指標を当てない問（答えの無い質問に対する RAGAS の4指標、など）。`scores.json` には、指標ごとに `scored`（採点した数）・`unscorable`（採点不能）・`not_applicable`（対象外）が出る。採点不能が多い指標の平均は、当てにしない。
- 採点役は、このPCの中の LLM（`config.yaml` の `eval.judge_llm_model`）。いまは、回答に使うモデルと同じもの（自分の回答に甘い点が付く可能性がある）。**点数の絶対値は当てにしない**。同じ評価セット・同じ採点役で、前と後を比べるために使う。回答の側のモデル（`llm.model`）を差し替えても、採点役は `eval:` の値のまま変わらない。採点役を替えたら、前の結果とは比べられない。
- 採点役は、思考を止めて呼んでいる（`eval.judge_reasoning_effort: none`）。思考ありのままだと、出力の上限を思考が使い切って、採点結果を読めなくなる。
- 評価で送った質問も、トレースに1行ずつ残る。利用者の欄が `eval:<結果のディレクトリ名>` になるので、ブラウザからの質問（英数字の ID）や検証の質問（`verify-…`）と見分けられる。
- 途中で止めた実行（Ctrl+C など）は、`eval/results/.running-<日時>-…/` が残る。結果としては扱われない（`scores.json` が無い）。消してよい。トレースの行は残る（利用者の欄の名前に当たる結果のディレクトリが無いものが、止めた実行のもの）。
- 外部へは何も送らない。`eval` のコンテナは内部専用のネットワークにだけつながり、RAGAS の利用統計の送信は止めてある（`RAGAS_DO_NOT_TRACK`）。
- 結果は git に入れない（`.gitignore` で除いてある）。
- 点数の読み方の注意と、評価で分かった弱点は `docs/既知の制限.md` に書いてある。点数を見る前に読む。

### 採点の作りと、その確かめ方

- 採点役への指示文は、3つとも `prompts/` にある（`config.yaml` の `prompts.*` が指す）。忠実性の2つ（`faithfulness-statements.ja.yaml`：回答を主張に分ける。`faithfulness-nli.ja.yaml`：主張を資料と照らす）と、「分からない」の判定（`refusal-judge.ja.md`）。
- **指示文を変えると、採点の作りが変わる。変える前の結果とは比べられない**。`scores.json` の `config.eval.prompt_sha256` に、3つのファイルの SHA-256 が残る。比べるのは、この値が同じ結果どうしだけ。
- `scores.json` の `counts` に、答えの無い質問の数（`unanswerable`）と、そのうち回答に出典を付けた数（`unanswerable_with_sources`）が出る。`per_question.csv` の `source_count` は、回答に付いた出典の数。採点役の判定とは別に、トレースから数えている。「分からない」と答えるべき質問に出典が付いていたら、回答を読んで確かめる。
- 指示文を変えたら、採点の確認を流し直す（1分ほど。サービスが起動していること）：

  ```bash
  scripts/eval.sh judge-check --recorded 20261231-221029-full:q006 20261231-221955-full:q006
  ```

  - 「分からない」の判定を、人が正誤を付けた回答（`eval/results/judge-check/refusal-labels.csv`。人が書く。git には入れない）と照らす。
  - `--recorded` で指定した過去の回答（人が読んで、資料どおりと確かめてあるもの。`<結果のディレクトリ名>:<質問のID>`）の忠実性を採点し直す。1.0 になるはず。その評価の結果とトレースが残っていること。
  - 資料に根拠の無い主張をわざと混ぜた検証用の回答（`ragstack/eval/judge_check_cases.yaml`）で、混ぜた主張が「根拠なし」と判定されるかを見る。
  - 結果は `eval/results/judge-check/` の `result.json`（件数と、基準を満たしたか）、`refusal-rows.csv`、`faithfulness-rows.csv`（明細）。基準に届かなくても、終了コードは 0。結果を読んで、人が決める。

### 単体テスト

```bash
scripts/test.sh
```

`tests/` の下のテストを、`eval` のイメージの中で、ネットワークなしで実行する（標準の `unittest`）。サービスは起動していなくてよい。採点役の LLM は、テストの中の偽物を使う。作業ツリーの `ragstack/` を読むので、コードを直したあと、イメージを作り直さずに試せる。最後の行が `OK` なら成功。

## モデルの差し替え

LLM と埋め込みモデルは、`config.yaml` の変更だけで差し替える（コード、`compose.yaml`、イメージは変えない）。差し替えたら評価を流し直して、前と後を比べる。

```bash
# 0. 前の構成で全問を流しておく（比べる相手。作業ツリーに未コミットの変更が無い状態で）
scripts/eval.sh run

# 1. config.yaml を書き換える。1回に替えるのは1つだけにする（何が効いたかを分けるため）
#      LLM          → llm.model
#      埋め込みモデル → embedding.model
#    採点役（eval.judge_llm_model、eval.judge_embedding_model）は変えない。

# 2. モデルが未取得なら取得する（開発機だけ。外部へ通信する。config.yaml にある2つのモデルを取得する）
scripts/pull-models.sh
podman exec ollama ollama list                       # 取得できたか
podman exec ollama ollama show --license <モデル名>   # ライセンス（指示書2章-6 に合うか）

# 3. 埋め込みモデルを替えたときだけ：登録をやり直す（抽出はやり直さない）
scripts/ingest.sh load

# 4. rag-api に設定を読み直させる（処理中の質問が無いことを確かめてから）
podman restart rag-api

# 5. 動作確認（2問）のあと、全問を流す
scripts/eval.sh run --limit 2
scripts/eval.sh run
```

- **順序を守る**：埋め込みモデルを替えたら、必ず 3（登録のやり直し）→ 4（再起動）の順に行う。`scores.json` とトレースに残る `embedding.model` は、`rag-api` が起動時に読んだ設定の値で、登録済みのチャンクがそのモデルで埋め込まれたかまでは記録されない。次元が同じモデルどうしだと、登録をやり直し忘れても検索はエラーにならず、意味のない結果が返る。
- **文脈長**：`llm.context_length` は変えない。変えるときは `compose.yaml` の `OLLAMA_CONTEXT_LENGTH` も同じ値にする必要があり、`config.yaml` だけの差し替えではなくなる。
- **次元の違う埋め込みモデル**：コレクション `Chunk` は、いま入っているベクトルの次元（`scripts/ingest.sh load` の出力に出る）で作られている。次元の違うモデルに替えると、`scripts/ingest.sh load` は登録の段で失敗し、その文書のチャンクが無い状態で止まる見込み（文書ごとに「既存を消す → 入れる」の順で動くため。ver0 では試していない。設定を戻して `scripts/ingest.sh load` をやり直せば戻る）。次元の違うモデルを使うには、コレクションの作り直しが要る。ver0 では手順を用意していない。取得したモデルの次元は、`podman exec ollama ollama show <モデル名>` の embedding length で、登録の前に確かめる。
- **質問側の前置き**：埋め込みモデルによっては、質問にだけ決まった文字列を前置きして埋め込むことを求めるものがある（例：`snowflake-arctic-embed2` は `query: `）。`rag-api` は前置きを付けない。そういうモデルに差し替えた結果は「付けずに流した結果」になる（`docs/既知の制限.md` 1章の10）。配布元の説明で確かめてから比べる。
- **ライセンスの確かめ**：`ollama show --license` の出力が空のモデルがある（license の層が無い配布物）。その場合は、配布元の説明で確かめて記録する。
- **入力の上限**：埋め込みモデルの入力の上限がチャンク（`chunk.size` 字）より短いと、`scripts/ingest.sh load` は失敗する（黙って切り詰めない）。
- **比べ方**：`eval/results/<日時>-full/scores.json` どうしを比べる。`config` にその実行のモデル名、`code.commit` にコードの版、`code.dirty_files` に未コミットの変更（差し替えた実行では `config.yaml`）が残る。採点役は差し替えても変わらないので、LLM を替えた結果は「採点役と回答役が違う」構成になる。回答の関連性は、同じ構成でも実行のたびに揺れる。読み方の目安は `docs/既知の制限.md` の1章。
- **戻し方**：`config.yaml` を元に戻し（`git diff -- config.yaml` が空になること）、埋め込みモデルを替えていたら `scripts/ingest.sh load` をやり直し、`podman restart rag-api` を実行する。そのあと `scripts/verify.sh all` を通す。取得したモデルは `models/` に残る（消すときは `podman exec ollama ollama rm <モデル名>`）。
- 差し替えたままの状態では、`scripts/verify.sh` を実行しない（6-5 が × になる。ほかの検査も、既定の構成を前提にしている）。
- ver0 で確かめた差し替え（2027-01-01）：LLM を `granite4.1:8b` に、埋め込みモデルを `snowflake-arctic-embed2`（`bge-m3` と同じ 1024 次元）に、それぞれ単独で差し替えて全問を流した。どちらも、上の手順だけで動いた。全問1回は約 6〜9 分（GPU をほかのアプリと取り合っている状態）。結果は `docs/既知の制限.md` の5章。
- 確認：`scripts/verify.sh step6` は、同じコードの版で流した3つの結果（既定、LLM だけ差し替え、埋め込みだけ差し替え）があること、差し替えた実行の未コミットの変更が `config.yaml` だけだったこと、中間ファイルが作り直されていないこと、`config.yaml` が既定に戻っていることを調べる。3つを流す前に、それまでの変更をコミットしておく。

## 部品・ライセンス一覧

使っている部品とライセンスの一覧は、リポジトリ直下の `components.md`。手では直さず、スクリプトで作り直す。

```bash
scripts/make-components.sh      # components.md を作り直す（サービスが起動していること）
scripts/verify.sh step7         # 一覧の中身を確かめる
```

- **作り直すとき**：イメージの版を上げた、ロックを作り直した、モデルを取得・削除した、podman-compose の版を変えたとき。作り直さないと、`scripts/verify.sh step7` の 7-1 が × になる（古い一覧を残さないため）。
- **載るもの**：`compose.yaml` の全イメージ、自作イメージごとの Python パッケージ・リンク先の実行時ライブラリ・wheel に同梱のライブラリ・標準モジュールのリンク先、取得済みのモデル、単体ツール（podman-compose とその依存、podman）。開発機でロックを作る道具（uv）は、動かすのに要らないので載せていない。
- **外へは出ない**：自作イメージの中は、ネットワークなしのコンテナで調べる。持ち込み先でも実行できる。
- **先頭の2つの件数**：
  - 「要確認」＝ライセンスを決められなかった部品。空欄にはせず、理由つきで数える。
  - 「不適合」＝使ってよいライセンスの決まり（`docs/ver0-spec.md` の2章-6）に合わない部品。
  - どちらかが1件でもあると、警告を表示して終了コード 1 で終わる（一覧は書く）。`scripts/verify.sh step7` の 7-9 も × になる。
- **ライセンスの決め方**：

  | 部品 | 決め方 |
  |---|---|
  | イメージ | 人が確かめた対応表（`components-known.json`）。名称とタグの両方が合うものだけ。イメージのラベルは使わない |
  | Python パッケージ | イメージの中のメタデータ。`License-Expression` → `License` の文字列（1行のもの）→ 分類子、の順。どれでも決まらないものは、対応表の個別の行（名称と版が合うもの） |
  | モデル | `ollama show --license` の本文が、Apache-2.0 か MIT の本文だけでできているもの。空のもの・見分けられないものは、対応表（名称と ID が合うもの） |
  | ツール | 導入済みのメタデータ。無いものは、対応表（名称と版が合うもの） |
  | リンク先・同梱ライブラリ | 対応表 |

- **「要確認」が出たら**：その部品のライセンスを、配布元の文書（公式リポジトリの LICENSE、wheel の中のライセンス文書、モデルの配布元の説明）で自分で読んで確かめ、`components-known.json` に、出どころと確かめた日を添えて書く。版・タグ・ID が変わると、前に確かめた行は使われなくなる（確かめ直すため）。ライセンスの名前が区分の表（`licenses`）に無いときは、2章-6 のどれに当たるかを決めてから足す。判断に迷うものは、足す前に相談する。
- **Weaviate のライセンスキー**：Weaviate のリポジトリは、企業向けの機能（`wl/` ディレクトリ）だけが別のライセンスで、ライセンスキーがあるときだけ有効になる。ver0 はキーを設定しない。`compose.yaml` の Weaviate に `LICENSE_KEY`・`LICENSE_KEY_FILE` を足さないこと（`scripts/verify.sh` の常時検査 0-7 が確かめる）。

## 持ち込み（バンドルと復元）

ネットワークにつながらない PC へは、バンドルを作って運び、復元する。手順の全体は `docs/持ち込み手順書.md`。

```bash
# 開発機：バンドルを作る（コミットしていない変更が無い状態で。数分。約 23 GB）
scripts/make-bundle.sh            # bundle/ を作る。作り直すときは --replace
scripts/verify.sh step8           # バンドルの中身を確かめる

# 持ち込み先：復元する（バンドルを置いた場所から実行する）
bash <バンドル>/restore.sh --check-only            # 中身を SHA256SUMS と照らすだけ
bash <バンドル>/restore.sh --dest ~/offline-ai-stack
```

- **バンドルに入るもの**：`compose.yaml` の全イメージ、`models/`（`models.tar`）、podman-compose 本体と依存の wheel、リポジトリ（評価セットを除く）、作成元のコミット ID、`components.md`、`SHA256SUMS`。
- **入らないもの**：題材の PDF、評価セット、中間ファイル、DB の中身、トレース、評価結果。題材と評価セットは別に運び、残りは持ち込み先で作り直す。
- **持ち込み先で実行する検証**：`scripts/verify.sh step1 step2 step3 step4 step5`。
- **まっさらな環境では、まだ確かめていない**（`docs/既知の制限.md` の7章、手順書の9章）。
- バンドルは、自分の機械の間だけで運ぶ（Ollama のイメージが NVIDIA のライブラリを含むため。`components.md` の ollama の行）。

## 依存の版の決め方

自作イメージ（`rag-api`、`ingest`、`eval`）の Python パッケージは、`images/<名前>/requirements.in` に直接使うものを書き、`scripts/lock.sh` でロックファイル（`requirements.lock`。ハッシュつき）を作る。

- 版は、**公開から2週間以上たったもののうち、一番新しいもの**にする（出たばかりの版は、不具合や差し替えが見つかる前なので避ける）。`scripts/lock.sh` が、実行した時点の14日前を基準にして選ぶ。
- 例外は、勧告（脆弱性の報告）の修正版。公開から2週間たっていなくても使う。`scripts/lock.sh` の `EXCEPTIONS` に、勧告の番号と期限を添えて1行ずつ書き、`docs/progress.md` にも記録する。期限を過ぎた行は消す（`scripts/verify.sh` の 9-2 が、期限を過ぎた行が残っていると × にする）。いまは6行ある（starlette、authlib、anyio、httpx2、httpcore2、python-dotenv）。期限を過ぎた行は、実行時に知らせて使わないので、消す。
- `scripts/lock.sh` は、実行のたびに全イメージを解決し直す。日がたってから実行すると、どのイメージのロックも変わりうる。実行したら、`git diff` で変わった版を確かめ、3つのイメージを作り直し（`podman compose build rag-api`、`podman compose --profile batch build ingest`、`podman compose --profile batch build eval`）、`podman compose up -d --force-recreate rag-api` で `rag-api` のコンテナを作り直してから、`scripts/verify.sh all` を通す。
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
