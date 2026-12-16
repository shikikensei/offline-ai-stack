# offline-ai-stack

完全オフラインで動くローカルRAGとAIエージェントを、段階的に作るプロジェクト。LLMをはじめ、部品は設定で入れ替えられるようにする。

- 現在の段階：**ver0（骨格）** のステップ1（骨組み）まで。進み具合は `docs/progress.md`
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
| `compose.yaml` | サービス定義（ollama / weaviate / open-webui） |
| `config.yaml` | モデル、検索パラメータ、接続先などの設定 |
| `scripts/` | ホスト準備、起動、モデル取得、検証のスクリプト |
| `docs/progress.md` | 進捗メモ（いまの状態、人に決めてほしいこと、手順書に書く項目、周回の記録） |

## 起動方法

前提：WSL2（Ubuntu 24.04）、Podman、NVIDIA Container Toolkit（CDI 設定済み）、pipx が入っていること。

```bash
# 1. ホストの準備（初回だけ。podman-compose 1.6.0 を導入し、~/.bashrc に設定を1行追記する）
scripts/setup-host.sh
source ~/.bashrc

# 2. モデルの取得（初回だけ。約9GB。外部へ通信するのはこのときだけ）
scripts/pull-models.sh

# 3. 起動
podman compose up -d

# 4. 確認（すべて ○ なら終了コード0）
scripts/verify.sh step1
```

- 画面は `http://localhost:3000`（Open WebUI）。このPCからだけ開ける。
- 止めるときは `podman compose down`。データ（`./data`、`./models`）は残る。
- `podman compose` は、`PODMAN_COMPOSE_PROVIDER` が設定されていないと docker-compose を呼ぶことがある。`~/.bashrc` が読まれない環境（他のスクリプト、cron など）からは `scripts/up.sh` を使う。
- サービス同士は内部専用ネットワークでつながっており、コンテナから外部へは出られない。

## 題材について

題材のPDFはリポジトリに含めていない。`corpus/manifest.yaml` にある文書を各自で取得し、`file` に書かれたパス（`corpus/` 配下）に置く。取り込み時に SHA-256 を照合する。

## ロードマップ

| 版 | 内容 |
|---|---|
| ver0 | 取り込み→検索→回答→評価をトレース込みで1本通し、ネット無しで再現する |
| ver1.0 | 日英ハイブリッド検索の作り込み、出典ページ表示、トレース基盤 |
| ver1.1 | プロジェクト別のDBインスタンスによる参照制御 |
| ver1.2 | 紙資料（OCR）、表、図 |
| ver2.x | エージェント化 |
