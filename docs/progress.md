# 進捗メモ

セッションをまたぐ記憶はここに置く。書き方は `docs/loop.md` 5章。

## いまの状態
- ステップ：1（骨組み）。新しい取り決め（`docs/loop.md`、指示書13章）に合わせる作業まで完了
- 状態：人の確認待ち
- 直近の検証：scripts/verify.sh all → ○12 ×0 －0（2026-12-16、ブランチ `step1-align`）
- 次にやること：人の承認後、新しいセッションでステップ2（取り込み）の計画。ステップ2でイメージのビルドのために外部へ出るとき、`cr.weaviate.io` 側のダイジェストとの照合もあわせて行う（下の表の2）
- 人への依頼：`scripts/verify.sh all` の実行、`git diff main..step1-align -- scripts/verify.sh` の確認、ブラウザで Open WebUI（`http://localhost:3000`）が開くことの確認、main への取り込みと `ver0-step1` のタグ。指示書 13.3 の 0-4 の文言の修正（下の表の3）

## 人に決めてほしいこと・指示書との食い違い
| # | 日付 | 内容 | 選択肢とおすすめ | 結果 |
|---|---|---|---|---|
| 1 | 2026-12-16 | Weaviate のイメージを、公式ドキュメントの表記（`cr.weaviate.io`）ではなく Docker Hub（`docker.io/semitechnologies/weaviate:1.41.3`）から取得した。`cr.weaviate.io` が HTTP 429 を返し続けたため | Docker Hub のまま進める（おすすめ）／`cr.weaviate.io` から取り直す | 2026-12-16 承認。Docker Hub から取得したイメージのまま進める |
| 2 | 2026-12-16 | `cr.weaviate.io` が同じタグに返すダイジェストと、compose に書いたダイジェストの照合が**未了**（429 のため取得できていない） | 外部への問い合わせが要る。次に外部へ出る機会にあわせて行う | 2026-12-16 決定。ステップ2でイメージのビルドのために外部へ出るとき、あわせて行う（承認済み）。まだ 429 なら記録して次の機会に回す。期限はステップ8のバンドル作成前。**照合そのものは未了** |
| 3 | 2026-12-16 | 0-4（compose のイメージをすべてタグとダイジェストで固定）と自作イメージ。自作イメージ（`rag-api` など）はビルド前にダイジェストが決まらない | 0-4 の対象をレジストリから取得するイメージに限る（おすすめ）／自作イメージも含める | 2026-12-16 決定。0-4 の対象は、レジストリから取得するイメージ。自作イメージは、Containerfile の FROM をタグとダイジェストで固定し、パッケージはロックファイルで固定する。指示書の文言は人が直す（main への取り込みのあと）。verify.sh は今は全 `image:` 行を対象にしている。自作イメージを足すステップで、直された文言に合わせる |
| 4 | 2026-12-16 | ステップ1のタグ（`ver0-step1`）がまだ無い。`docs/loop.md` 6.1 では、次のステップを始める前提になっている | 人が 6.3 の手順で付ける | |

## 手順書に書く項目

持ち込み先でも必要になる設定と、環境によって結果が変わりうる事項。ステップ8で手順書に移す。

持ち込み先でも必要になる設定と、環境によって結果が変わりうる事項。

| 項目 | 内容 |
|---|---|
| compose の実体の固定 | `PODMAN_COMPOSE_PROVIDER` に podman-compose の絶対パス（`$HOME/.local/bin/podman-compose`）を設定する。設定が無いと、docker-compose が入っている環境ではそちらが呼ばれて失敗する。設定は2箇所にある。対話シェル用は `~/.bashrc`（Ubuntu の `~/.bashrc` は対話シェルでしか読まれない）。スクリプト用は `scripts/lib/env.sh`（リポジトリに入っているので、持ち込み先での作業は不要）。 |
| podman-compose の版 | 1.6.0 を使う（apt 版 1.0.6 は使わない）。開発機では `pipx` で導入した。依存は PyYAML と python-dotenv。持ち込み先では wheel から導入する。 |
| compose 実行時の表示 | `podman compose` を実行するたびに「Executing external compose provider ...」と表示される。podman 4.9.3 では `PODMAN_COMPOSE_WARNING_LOGS=false` を設定しても消えなかった。動作に影響はない。 |
| podman の警告 | podman を実行するたびに `"/" is not a shared mount` という警告が出る。ステップ1の範囲では動作に影響が出ていない。対処は未検討。 |
| GPU | CDI に `nvidia.com/gpu=all` が登録されていること（`nvidia-ctk cdi list` で確認）。compose の `devices:` に書いた CDI 名は、podman-compose 1.6.0 がそのまま `podman run --device` に渡す。 |
| ポート公開 | 内部専用ネットワーク（`internal: true`）に載せたままで、`127.0.0.1:3000` の公開が効いた（podman 4.9.3、rootless、netavark）。Windows 側の `http://localhost:3000` からも届いた。環境によって結果が変わりうるので、持ち込み先でも `scripts/verify.sh step1` の 1-6 で確かめる。 |
| データの所有者 | 3つのイメージはどれも、コンテナ内で root として動く。rootless の podman ではコンテナ内の root がホストの実行ユーザーに対応するので、`./data` と `./models` の中身はすべてホストの実行ユーザーの所有になる。`sudo` なしで tar にまとめられ、削除もできる。 |
| 再起動 | 自動再起動の設定（restart）は入れていない。WSL を再起動した後は `podman compose up -d` を実行する。 |
| モデルの取得 | `scripts/pull-models.sh` は開発機だけで使う。持ち込み先では `./models` をバンドルから復元する。 |
| 検証スクリプトが使う道具 | `scripts/verify.sh` はホスト側で bash、awk、grep、find、curl、python3、podman を使う。python3 は Ubuntu 24.04 に最初から入っている（3.12.3 で確認）。curl は開発機では後から入れたものなので、持ち込み先に無ければ手順書の前提に書くか、コンテナの中の道具に替える（ステップ8で確かめる）。jq は使っていない。git は 0-1・0-2 だけで使い、履歴が無い環境では「対象外」になる。 |

### ステップ8で確かめること（未確認）

- compose はイメージを `タグ@ダイジェスト` で指定している。`podman save` と `podman load` を経た後も、この指定のまま起動できるかを確かめる。保存形式によってはダイジェストが引き継がれない可能性がある。

---

## 記録

### ステップ1

- まとめ：compose（ollama、weaviate、open-webui）、内部専用ネットワーク、GPU の受け渡し、モデル2つの取得までを作った。`scripts/verify.sh step1` の 1-1〜1-6 が ○。2モデルを同時に読み込んだ状態で VRAM の空きは約 3.9 GB。Weaviate は Docker Hub から取得した（`cr.weaviate.io` 側のダイジェストとの照合は未了）。その後、verify.sh・進捗メモ・README を新しい取り決めに合わせた（周回8〜10）。残した課題は下の「後のステップへの申し送り」。
- 周回1〜7（2026-12-16）：下の「周回の記録」の表（古い形式のまま残す）。
- 周回8（2026-12-16）：ねらい＝verify.sh を指示書13.2・13.3 に合わせる（検証を先に書く）／やったこと＝呼び方（複数、all）、1行表示と検査ID、常時検査 0-1〜0-6 を追加。1-1 のサービス一覧を compose.yaml から読む形に変更（0件なら ×）／結果＝`verify.sh all` → ○11 ×1（0-5：`scripts/lib/env.sh` のコメントにモデル名）／次＝各検査が失敗することの確認。
- 周回9（2026-12-16）：ねらい＝常時検査が本当に失敗するかを確かめる／やったこと＝スクラッチ用ディレクトリの複製の中だけで違反を作って実行（本体の保護ファイルと履歴には触れていない）／結果＝0-1〜0-6 がすべて ×。`services:` を読めない compose で 1-1 が ×。`.git` を外した写しで 0-1・0-2 が「－ 対象外」になり × に数えられない（○9 ×1 －2。× は直す前の 0-5）。引数なし・未実装のステップ・知らない引数は終了コード2／次＝0-5 を直す。複製は削除済み。
- 周回10（2026-12-16）：ねらい＝0-5 を通し、文書を合わせる／やったこと＝`scripts/lib/env.sh` のコメントの例を変更。この進捗メモを `docs/loop.md` 5章の形に組み替え（内容は削っていない）。README の「中身」に `docs/loop.md` を追加／結果＝`verify.sh step1` と `verify.sh all` → ○12 ×0 －0、終了コード0／次＝コミットして人の確認を待つ。

#### 結果（周回7まで。当時の verify.sh は6項目で、検査IDが無い形式）


`scripts/verify.sh step1` が終了コード0（6項目すべて ○）。
`podman compose down` → `podman compose up -d` でやり直した直後にも通ることを確認した。

#### 周回の記録

| 周回 | 試したこと | 結果 | 次にやること |
|---|---|---|---|
| 1 | `scripts/lib/env.sh`、`config.yaml`、`scripts/verify.sh` を作り、何も起動していない状態で verify を実行 | 6項目すべて ×（想定どおり） | ホストの準備 |
| 2 | `scripts/setup-host.sh` を作って実行 | podman-compose 1.6.0 を導入できた。`PODMAN_COMPOSE_PROVIDER` に絶対パスを渡す方法が podman 4.9.3 で効いた。`PODMAN_COMPOSE_WARNING_LOGS=false` は効かなかったので `env.sh` から外した | イメージの取得 |
| 3 | 3つのイメージを取得 | Ollama と Open WebUI は成功。Weaviate は `cr.weaviate.io` が `toomanyrequests`（HTTP 429）を返し、5回続けて失敗した | 取得元を変える |
| 4 | Weaviate を Docker Hub（`docker.io/semitechnologies/weaviate:1.41.3`）から取得 | 成功 | compose の作成 |
| 5 | `compose.yaml`、`scripts/up.sh`、`scripts/pull-models.sh` を作り、起動して verify を実行（モデルは取得中） | 1・2・5・6 が ○。3・4 は ×（モデルが未取得のため）。内部専用ネットワークのままでポート公開が効いたので、公開用ネットワークは追加していない | モデルの取得完了を待つ |
| 6 | モデルの取得完了後に verify を実行 | 6項目すべて ○、終了コード0 | 「100% GPU」という表示の裏取り |
| 7 | verify を修正（公開ポートの確認を、compose に属する全コンテナの列挙に変更。起動直後でも通るよう、立ち上がり待ちを追加）。`setup-host.sh` を再実行し、`down` → `up -d` でやり直してから verify を実行 | `setup-host.sh` は2回目には何も変更しなかった。verify は6項目すべて ○、終了コード0 | コミット |

#### 取り決めから外れた点

「同じ失敗が3回続いたら止まって報告する」という取り決めがあったが、周回3では Weaviate の取得を同じエラーのまま5回試し、止まらずに取得元を Docker Hub に切り替えて先へ進めた。切り替えの根拠と未確認の点は、次の節の注に書いた。

#### 固定した版

| 部品 | イメージ | ダイジェスト | コンテナ内の実行ユーザー |
|---|---|---|---|
| Ollama | `docker.io/ollama/ollama:0.40.22` | `sha256:d7edb5650ebf7affccf385e66c64dd65c73bb4d49b8d56f9d1250f5873ffcc06` | root |
| Weaviate | `docker.io/semitechnologies/weaviate:1.41.3` | `sha256:e300d41faf1cff599b567b3120c658a5bb7edc7eef8334951316cafb2ae814c2` | root |
| Open WebUI | `ghcr.io/open-webui/open-webui:v0.14.0-slim` | `sha256:a1f53f3eef2c36ea9881940691eeed6a99fea48288485b78a8d3eba860814a1e` | root |
| podman-compose | 1.6.0（pipx で導入） | — | — |

注：Weaviate の取得元について

- 公式ドキュメントの表記は `cr.weaviate.io/semitechnologies/weaviate`。
- `cr.weaviate.io` の認証先は Docker Hub（`auth.docker.io`、サービス名 `registry.docker.io`）になっている。
- 今回、`cr.weaviate.io` はイメージの取得にもマニフェストの問い合わせにも HTTP 429 を返し続けた。同じ時点で、Docker Hub 側の取得回数の残りは 100/100 だった。
- Docker Hub が `semitechnologies/weaviate:1.41.3` に対して返すダイジェストは、compose に書いた値と一致している。
- **未確認**：`cr.weaviate.io` が同じタグに対して返すダイジェストとの照合（429 のため取得できていない）。

#### モデル（2026-12-16 取得）

Ollama のタグは後から中身が差し替わることがある。取り直したときに ID が下の値と違っていたら、中身が変わっている。

| モデル | ID（`ollama list`） | ダイジェスト（全桁） | サイズ | 中身 | ライセンス |
|---|---|---|---|---|---|
| `gemma4:12b` | `6114515d63c1` | `6114515d63c17436a7c0417d82820ac65ad643e2806c5a3c89cb62846436ed0b` | 8.0 GB（8,021,618,941 バイト） | 11.9B パラメータ、Q4_K_M | Apache License 2.0 |
| `bge-m3:latest` | `790764642607` | `7907646426070047a77226ac3e684fbbe8410524f7b4a74d02837e43f2146bab` | 1.2 GB（1,157,672,605 バイト） | 566.70M パラメータ、F16 | MIT |

- ダイジェストとサイズは Ollama の API（`/api/tags`）の値。ライセンスは `ollama show <モデル> --license` の出力で確認した。
- `gemma4:12b` は、ollama.com のタグ一覧では `312246b09fab` と表示される。これはマニフェスト一覧のダイジェストで、`ollama list` の ID はそこから選ばれたマニフェストのダイジェスト。どちらも `./models` に保存されている。
- `gemma4:12b` の重みの本体は `sha256-bb722270d543…`（7,381,383,680 バイト）。ほかに projector（175,115,616 バイト）と draft（465,109,152 バイト）の層が含まれ、読み込み時にどちらも GPU に載る。
- `./models` 全体の大きさは 8.6 GB。

#### VRAM の実測

RTX 5070 Ti（16,303 MiB）。`nvidia-smi` の使用量で、Windows 側が使っている分を含む。

| 状態 | 使用量 | 増えた量 |
|---|---|---|
| モデルを読み込んでいない | 2,111 MiB | — |
| `gemma4:12b` を読み込んだ（文脈長 16384） | 11,502 MiB | 9,391 MiB |
| `bge-m3` も読み込んだ | 12,411 MiB | 909 MiB |

- 2つを同時に読み込んだ状態で、空きは 3,892 MiB。
- 2つとも全層が GPU に載った。Ollama のログでは `gemma4:12b` が 49/49 層、`bge-m3` が 25/25 層。
- `ollama ps` の SIZE 列は `gemma4:12b` で 1.4 GB と表示され、重みの大きさを含んでいない。VRAM の判断には `nvidia-smi` を使う。
- `OLLAMA_CONTEXT_LENGTH=16384` は埋め込みモデルにも適用されるが、`bge-m3` は上限の 8192 になる（ログに警告が1行出る。動作に問題はない）。
- この設定を外した場合の既定の文脈長は、この GPU では 4096（ログの `default_num_ctx=4096`）。

#### 「実装中に確かめること」の結果

| 項目 | 結果 |
|---|---|
| podman-compose 1.6.0 が `devices: nvidia.com/gpu=all` を `--device` に渡すか | 渡す（ソースで確認。コンテナ内で `nvidia-smi` が GPU を表示） |
| `PODMAN_COMPOSE_PROVIDER` に絶対パスを渡せるか（podman 4.9.3） | 渡せる |
| `internal: true` のネットワークでポート公開が効くか | 効く。公開用ネットワーク `rag-public` は追加していない |
| 内部専用ネットワークから外へ出られないか | 出られない。コンテナ内にデフォルト経路が無く、外部への接続は `Network is unreachable` になる。サービス同士の名前解決と通信はできる |
| Weaviate と Open WebUI のダイジェスト | 上の表のとおり |
| Open WebUI の版固定 slim タグの有無 | ある（`v0.14.0-slim`）。これを使った |
| Open WebUI の利用統計送信に関する環境変数名 | 環境変数リファレンスの全文を検索したが、`ANONYMIZED_TELEMETRY`、`DO_NOT_TRACK`、`SCARF_NO_ANALYTICS` の記載は無かった。ドキュメントで確認できないので compose には書いていない。イメージ自体が既定で `SCARF_NO_ANALYTICS=true`、`DO_NOT_TRACK=true`、`ANONYMIZED_TELEMETRY=false` を設定している |
| 各イメージ内の HTTP クライアント | `ollama` には無い。`weaviate` には wget がある。`open-webui` には curl と python3 がある。verify は open-webui の python3 から内部ネットワーク経由で確かめている |
| 埋め込みモデルをコンテナ内から読み込ませる方法 | `ollama run <埋め込みモデル> "文"`（公式ドキュメントに記載の形）で読み込める |
| 一時コンテナでの取得方法 | `--entrypoint /bin/sh` で起動し、`ollama serve` を裏で動かしてから `ollama pull` を実行する。取得中に compose 側の `ollama` が動いていても問題なく、取得後は再起動なしでモデルが見えた |
| Ollama の文脈長 | `ollama ps` の CONTEXT 列で `gemma4:12b` が 16384 |
| バインドマウントの書き込み権限 | 問題なし。`:U` や userns の指定は不要だった。`./data` と `./models` に、ホストの実行ユーザー以外が所有するファイルは1つも無い |
| モデルの ID とサイズ | 上の表のとおり |

設定が効いていることを、追加で次のとおり確かめた。

- Ollama：起動ログに `Ollama cloud disabled: true`。
- Open WebUI：起動ログに `Offline mode enabled`。
- Weaviate の `kagome_ja`：試験用のコレクションで確認し、確認後に削除した。`kagome_ja` のプロパティは作成できた。有効にしていない `kagome_kr` は「トークナイザが有効でない」というエラーで拒否された。同じ日本語の文を登録して BM25 で「大気圏」「滑空」を検索すると、`kagome_ja` では1件ヒットし、既定の `word` では0件だった。

#### 後のステップへの申し送り

- **ステップ2**：Weaviate 1.41.3 では、外部APIを使うモジュール（`text2vec-openai` など）が既定で読み込まれている。コレクションを作るときに、ベクトル化モジュールを使わない設定を明示する。
- **ステップ3**：
  - Open WebUI の接続先（`OPENAI_API_BASE_URL`）は `http://rag-api:8000/v1` を仮に置いてある。`rag-api` が無いので、今はモデル一覧が空になる。
  - `OPENAI_API_KEY` は仮の値。鍵の扱いを決める。
  - `ENABLE_PERSISTENT_CONFIG`、`ENABLE_OLLAMA_API` などが画面上で効いていることは、まだ確かめていない（管理者アカウントの作成が要るため）。
  - タイトル生成などの補助機能を整理する（`rag-api` に余計な要求が飛ぶため）。
  - Open WebUI の起動ログに、`CORS_ALLOW_ORIGIN` が `*` であるという警告が出ている。公開先は localhost だけだが、設定するかを検討する。
  - `OLLAMA_CONTEXT_LENGTH`（compose）と `config.yaml` の `llm.context_length` が二重管理になっている。verify は両者の一致を確かめているだけ。
- **ステップ5**：2つのモデルを読み込んだ状態の空きは約 3.9 GB。評価で負荷が上がったときの VRAM を見る。
