# 進捗メモ

セッションをまたぐ記憶はここに置く。書き方は `docs/loop.md` 5章。

## いまの状態
- ステップ：4（トレース）。ブランチ `step4-trace`。計画は 2026-12-31 に承認済み
- 状態：合格（`scripts/verify.sh all` が終了コード0）。完了報告を出して、人の確認を待っている。完了報告で挙げた表の 20・21 は、2026-12-31 に、どちらも「このまま」と決まった（記録だけを足した。コード・検査・README は変えていない）。ステップ5には進んでいない
- 直近の検証：scripts/verify.sh all → ○34 ×0 －0（2026-12-31 18:57。205 秒。決定の記録をコミットする直前。モデルが GPU から降りた状態から始めた。GPU メモリを取り合っている状態：開始時 4,788 MiB、終了時 14,114 MiB／16,303 MiB）
- 次にやること：人の確認と承認（`docs/loop.md` 6.3）。承認のあと、ステップ5（評価）を、計画から始める
- 人への依頼：①指示書13.4 の「人」の確認（ブラウザで1問聞く → `scripts/trace.sh list` で1行だけ増えていて、利用者の欄に ID が出ている → `scripts/trace.sh show <trace_id>` で、質問 → 拾ったチャンク → プロンプト → 回答がつながって読める）。②指示書5.3 の表に、足した4項目（`result`・`error`・`stream`・`sources`）を反映する（表の16。保護ファイル）。③main への取り込み、タグ、push

## 人に決めてほしいこと・指示書との食い違い
| # | 日付 | 内容 | 選択肢とおすすめ | 結果 |
|---|---|---|---|---|
| 1 | 2026-12-16 | Weaviate のイメージを、公式ドキュメントの表記（`cr.weaviate.io`）ではなく Docker Hub（`docker.io/semitechnologies/weaviate:1.41.3`）から取得した。`cr.weaviate.io` が HTTP 429 を返し続けたため | Docker Hub のまま進める（おすすめ）／`cr.weaviate.io` から取り直す | 2026-12-16 承認。Docker Hub から取得したイメージのまま進める |
| 2 | 2026-12-16 | `cr.weaviate.io` が同じタグに返すダイジェストと、compose に書いたダイジェストの照合が**未了**（429 のため取得できていない） | 外部への問い合わせが要る。次に外部へ出る機会にあわせて行う | **2026-12-18 決定：照合は打ち切る（この項目は閉じた）。** 取得元は Docker Hub（`docker.io/semitechnologies/weaviate`）を正とする。`cr.weaviate.io` 側のダイジェストとの照合は、行わないまま終える。経過：2026-12-16 に「ステップ2でイメージのビルドのために外部へ出るとき、あわせて行う。まだ 429 なら次の機会に回す。期限はステップ8のバンドル作成前」と決めた。2026-12-18（ステップ2のビルド時）に1回だけ問い合わせたが、`cr.weaviate.io` はまだ HTTP 429 だった。同じ問い合わせに Docker Hub は compose と同じダイジェスト（`sha256:e300d41f…`）を返した |
| 3 | 2026-12-16 | 0-4（compose のイメージをすべてタグとダイジェストで固定）と自作イメージ。自作イメージ（`rag-api` など）はビルド前にダイジェストが決まらない | 0-4 の対象をレジストリから取得するイメージに限る（おすすめ）／自作イメージも含める | 2026-12-16 決定。0-4 の対象は、レジストリから取得するイメージ。自作イメージは、Containerfile の FROM をタグとダイジェストで固定し、パッケージはロックファイルで固定する。指示書の文言は人が直す（main への取り込みのあと）。verify.sh は今は全 `image:` 行を対象にしている。自作イメージを足すステップで、直された文言に合わせる。2026-12-18：指示書の文言が直された（コミット f292444）。verify.sh の 0-4 を合わせた（ステップ2の周回1） |
| 4 | 2026-12-16 | ステップ1のタグ（`ver0-step1`）がまだ無い。`docs/loop.md` 6.1 では、次のステップを始める前提になっている | 人が 6.3 の手順で付ける | 2026-12-18 確認。タグ `ver0-step1` が付いている |
| 5 | 2026-12-18 | ライセンスの扱い（指示書2章-6、仮置きした判断7）。weaviate-client の依存に certifi（MPL-2.0）が必ず入る。ロック後の一覧には PSF-2.0（typing_extensions など）と MIT-0（cffi など）も出る見込み | MPL-2.0 を無改変の依存に限って認める（おすすめ）／MPL-2.0 は不可とし、公式クライアントを使わない | 2026-12-18 決定。①MPL-2.0 のパッケージは、改変せずに依存として使う場合に限り可（certifi に限らない）。該当するものは、この進捗メモと部品一覧に、名称・版・ライセンス・「無改変で使用」を明記する。MPL-2.0 のファイルを改変する必要が出たら、止まって報告する。②PSF-2.0 と MIT-0 は寛容ライセンスとして扱う（止まらない）。③指示書2章-6への反映は人が行う（2026-12-19 確認：反映済み。コミット 4c1aad6） |
| 6 | 2026-12-18 | 計画で「出たら止まって報告する」とした GPL 系の名称（例外条項つき）が出た。①pypdfium2 5.15.2 の `libpdfium.so` が、`libgcc_s.so.1` に動的リンクしている。`libgcc_s.so.1` は wheel の中ではなく、土台のイメージ（Debian bookworm）のパッケージ `libgcc-s1` 12.2.0 のもの。ライセンスは GPL-3 ＋ GCC Runtime Library Exception（実行時ライブラリ例外）。②同じリンクは pypdfium2 に限らない。weaviate-client の依存の grpcio・pydantic-core・cryptography・protobuf も `libgcc_s.so.1` にリンクしており、grpcio と protobuf は `libstdc++`（同じライセンス）にもリンクしている。Python 本体はリンクしていない。③pypdfium2 の wheel に入っているライセンス文書のうち、GPL の語が出るのは5つ（ここに挙げる4つと、同じ LLVM 例外の条項を持つ `android/libunwind.txt`）。`cibw_musl/libgcc_and_libstdc++.txt`（実行時ライブラリ例外と GPLv3 の本文。ディレクトリ名は musl 向けビルド用で、導入した wheel は glibc 向けの manylinux2014）、`icu.txt`（ビルド用スクリプト `pkg.m4`・`config.guess` の告知。どちらも例外条項つき）、`all_except_musl/llvm-libc.txt` と `dragonbox-Apache2-LLVM.txt`（LLVM 例外つき Apache-2.0 の本文にある、GPLv2 のソフトと組み合わせる場合の条項）。そのほかの同梱ライセンスは下の「pypdfium2 の同梱ライセンス」のとおり | A：土台のイメージに入っている実行時ライブラリ（libgcc・libstdc++＝GPL-3＋実行時ライブラリ例外、glibc＝LGPL）への動的リンクは、無改変で使う限り可とする。指示書2章-6の「コンテナとして使うだけのもの」と同じく一覧に書く（おすすめ。いまのイメージのまま続けられる）／B：pypdfium2 をやめ、Python だけで書かれた抽出ライブラリに替える（計画の変更になる。②のリンクは weaviate-client の依存に残る）／C：コンパイル済みのパッケージを使わない（公式クライアントも使えなくなり、計画を作り直す） | 2026-12-18 決定：A。方針は次のとおり。①自作コードが import するパッケージが、土台のイメージの実行時ライブラリに動的リンクすることは可。対象は、LGPL のライブラリ（glibc など）と、実行時ライブラリ例外つきの GPL のライブラリ（libgcc、libstdc++ など）。どちらも無改変で使う場合に限る。②例外条項の付かない GPL・AGPL のライブラリへのリンクが見つかったら、止まって報告する。③リンク先のライブラリの名称・版・ライセンスを、この進捗メモと部品一覧に書く（下の「リンク先の実行時ライブラリ」）。④指示書2章-6への反映は人が行う（2026-12-19 確認：反映済み。コミット 4c1aad6） |
| 7 | 2026-12-18 | 表の6の方針（例外条項の付かない GPL・AGPL のライブラリへのリンクが見つかったら報告する）に関わる事実。①ingest の実行中（`extract` と `load`）に読み込まれた共有ライブラリを全部調べた。例外条項の付かない GPL・AGPL のライブラリは**読み込まれていない**（一覧は下の「リンク先の実行時ライブラリ」）。②ただし、土台のイメージの Python には、ingest が使っていない標準モジュールで、次のライブラリにリンクしているものがある。`readline` → libreadline8（GPL-3+）、`_gdbm`（`dbm.gnu`）→ libgdbm6（GPL-3+）、`_dbm`（`dbm.ndbm`）→ libdb5.3（Sleepycat）。自作コードも、導入した 23 パッケージも、ingest の実行中にこれらを読み込んでいない（実測）。③Python の標準モジュール経由で読み込まれるライブラリに、これまでの方針に名前の出ていないライセンスがある。zlib（Zlib）、libbz2（bzip2 の BSD 系ライセンス）、liblzma（パブリックドメイン）。 | A：このまま進める。②は土台のイメージの中身（指示書2章-6の「コンテナとして使うだけのもの」）として一覧に書き、自作コードでは `readline` と `dbm` を import しない決まりにする。③は寛容ライセンスとして扱う。ステップ7の一覧生成で、実行中に読み込まれる共有ライブラリを調べ、②に当たるものがあれば警告する（おすすめ）／B：A に加えて、いまの段階で `scripts/verify.sh` に検査を足す（ingest の実行中に読み込まれる共有ライブラリに、②のものが無いこと）。指示書13章に無い検査なので、指示書への追記が要る／C：自作イメージから②のモジュールを取り除く（Containerfile で該当のファイルを消す）。土台のイメージの Python を変えることになる | 2026-12-18 決定：A。方針は次のとおり。①土台のイメージに含まれるが使っていないモジュール（`readline`、`dbm` など）は、「コンテナとして使うだけのもの」として扱い、一覧に書く。自作コードからは import しない。②Zlib、bzip2、パブリックドメインのライブラリは、寛容ライセンスとして扱う。③ステップ7の一覧生成で、実行中に読み込まれるライブラリを調べて警告する（下の「後のステップへの申し送り（ステップ2から）」のステップ7）。指示書2章-6への反映は、表の5・6とあわせて人に依頼している（2026-12-19 確認：反映済み。コミット 4c1aad6）。決定のあとに、使っていないモジュールのリンク先を全部調べた（周回6。下の「土台のイメージにあるが、使っていない標準モジュールのリンク先」） |
| 8 | 2026-12-19 | Python パッケージの版の選び方。ステップ3の計画で、公開から1〜3日の版（starlette 1.11.0、uvicorn 0.58.0）を挙げていた | 人の指示による | 2026-12-19 決定。公開から2週間以上たった版のうち、一番新しいものにする（理由：出たばかりの版は、不具合や差し替えが見つかる前なので避ける）。`rag-api` と ingest の両方に当て、ingest はロックし直す。仕組みは `scripts/lock.sh`（実行した時点の14日前を基準日時にして解決する。実行のたびに全イメージを解決し直す） |
| 9 | 2026-12-19 | 表の8の決まりで選ばれる版のうち3つが、公開されたばかりの勧告の対象だった。修正版はどれも公開から2週間未満。①starlette 1.10.0：GHSA-g2cf-gvmv-xqv6（高。multipart フォームの解析での DoS。勧告には、`request.form()` を呼ばない API は対象外とある）。修正は 1.11.0（2026-12-18 公開）。②grpcio 1.86.0：GHSA-7cp4-9h55-9589（緊急。`grpc.aio` のサーバでの遠隔コード実行。勧告には、クライアントは対象外とある）。修正は 1.86.1（12-14 公開）。③authlib 1.9.11：GHSA-2mw8-rwrm-44hv（中。OAuth 1 のサーバ側の署名検証）。修正は 1.9.12（12-16 公開）。自作コードと weaviate-client は、どの対象機能も使っていない（フォームを読まない。gRPC はクライアントだけ。認証なしで接続する） | 使用中の修正版（grpcio、authlib）は保ち、starlette は 1.10.0 にする（おすすめ）／3つとも修正版にする／3つとも決まりどおりにする | 2026-12-19 決定：3つとも修正版にする（決まりの例外）。例外は `scripts/lock.sh` に1行ずつ書き、修正版が2週間を過ぎたら消す（grpcio は 2026-12-29 以降、authlib は 12-31 以降、starlette は 2027-01-02 以降）。2026-12-31（ステップ4のロック）：この3行は消した。grpcio 1.86.1 は、公開から2週間が過ぎて、例外なしで選ばれる。authlib と starlette は、表の14の修正版の行に替えた |
| 10 | 2026-12-19 | anyio 4.16.0（httpx の依存。最新版。ステップ2で承認済みの ingest にも入っている）に、修正版の出ていない勧告がある。GHSA-g36m-r6gw-cj73（高。2026-11-19 公開。`run_process`・`open_process` に Path を1つだけ渡すと、シェル経由で実行される。対象は 4.5.0〜4.16.0）。この2つの関数を呼ぶ箇所は、自作コードにも、ingest のイメージに入っているパッケージ（anyio 自身を除く）にも無い（イメージの中を検索して確かめた） | 今の版のまま記録する（おすすめ）／対象外の古い版（4.5.0 より前）に下げる | 2026-12-19 決定：今の版のまま使い、記録する。自作コードは anyio を直接 import しない。修正版が出て2週間たったら上げる。**2026-12-31 決定（ステップ4の計画）：4.17.0（2026-12-29 22:16 UTC 公開）に、勧告の修正版として上げる（決まりの例外）。「自作コードは anyio を直接 import しない」の決まりは外す**（理由が無くなった。コードは `asyncio.to_thread` のままで、変えない）。確かめた事実：勧告の「修正版」の欄は空のまま（11-19 から更新なし）。4.17.0 の変更履歴（#1501）と wheel のコードで、同じ問題の修正を確かめた（asyncio 側は、パスを1要素のリストにして直接実行する形に変わった。trio 側も同じ）。2026-12-31 実施：ロックし直して 4.17.0 にした（`scripts/lock.sh` の例外の行。2027-01-13 以降は要らない）。stream と切断の動きは前と同じだった（下の「ステップ4」） |
| 11 | 2026-12-19 | 表の8の決まりを、指示書（2章の8「版を固定する」）に書き足すかどうか。2026-12-31 追記：あわせて、勧告を照会する時期（ロックのとき、および各ステップの合格の前）を、指示書か取り決め（`docs/loop.md`）に書くかどうか（表の14のとおり、ロックから 12 日で4件増えた） | 書き足す（おすすめ。保護ファイルなので人が行う）／進捗メモと `scripts/lock.sh` だけに置く | **2026-12-31 決定：版の決まりと、勧告を照会する時期は、人が `docs/loop.md` に書き足す。** 8章「版の決まり」として入った（コミット 78eaa1f）。照会の時期は、ロックのときと、各ステップの合格を報告する前 |
| 12 | 2026-12-19 | 表の8の決まりを、コンテナイメージにも当てるかどうか。今回は当てていない。イメージの作成日時（`podman image inspect` の Created。レジストリでの公開日は調べていない）は、ollama 0.40.22 が 2026-12-11、Weaviate 1.41.3 が 12-10、Open WebUI v0.14.0-slim が 12-07、土台の python 3.12.16-slim-bookworm が 11-24。前の3つは、2026-12-19 の時点で2週間未満 | 次にイメージの版を変えるときから当てる（おすすめ）／当てない（Python パッケージだけの決まりにする）／いまの3つも見直す（ステップ1・2の検証をやり直すことになる） | **2026-12-31 決定：コンテナイメージにも当てる。固定済みのイメージは変えず、次に版を上げるときから当てる**（`docs/loop.md` 8章） |
| 13 | 2026-12-19 | 3-4（答えが英語の文書にしか無い質問）の検証用の質問が、計画のままでは通らない。①計画で決めた質問は、日本語だけの文面。この質問では、`retrieval.top_k: 5`・`hybrid_alpha: 0.5`（指示書6章の値）のとき、答えの書いてある英語のチャンクが検索の 10 位になり、LLM に渡す上位5件に入らない。LLM は「資料からは分からない」と答え、出典が付かない。3-4 は、計画で「出典に英語の文書があること」まで確かめると決めたので × になる（12 回送って 12 回とも同じ）。②alpha を変えたときの、そのチャンクの順位：0（キーワードだけ）で 31 位、0.5 で 10 位、0.6 で 5 位、0.7 で 4 位、0.75 以上で 1 位。ベクトル検索だけなら 1 位で、日本語の質問の語が英語の本文に当たらないキーワード側が順位を下げている。③同じ内容の質問に原文の表記（DOD、FY2025）を入れると、alpha 0.5 のままで 1 位になり、英語の文書を出典にした日本語の回答が返る。④指示書11章の落とし穴「質問が日本語なので、英語文書に対してはキーワード検索が効かない」（対処は ver1.0 の「質問の英訳を併用」。ver0 では対処しなくてよい）に当たる事実 | A：検証用の質問を、原文の表記を含む文面に替える。判定（日本語であること、出典に英語の文書があること）は変えない。日本語だけの質問で英語の文書を拾えないことは、ver1.0 の課題として記録する（おすすめ。指示書5.2 の「固有名詞・略語・型式は原文の表記を残す」使い方に合う。候補の文面は、原文の表記 DOD・FY2025・FY2023 を入れ、前の年度との比較も聞くもの。いまの判定のままで 12 回中 12 回通った）／B：3-4 の判定を字義どおり（日本語で返ること）に戻す。質問は変えない（「分かりません」だけの回答でも通るので、検証が弱くなる）／C：`hybrid_alpha` を 0.75 以上にする、または `top_k` を 10 以上にする（指示書6章の値を変える。評価の前に検索パラメータを調整することになる） | 2026-12-31 決定：A。検証用の質問を、原文の表記（DOD、FY2025、FY2023）を含む文面に替えた（`scripts/verify.sh` の `STEP3_QUESTION_EN`）。判定は変えていない。日本語だけの質問で英語の文書を拾えないことは、ver1.0 の課題として残す（下の「後のステップへの申し送り（ステップ3から）」） |
| 14 | 2026-12-31 | ロックした版に、ロック（2026-12-18）のあとで公開された勧告が4件ある。2026-12-31 に照会し直して見つけた（PyPI の表示、OSV、GitHub の全体データベースには、まだ載っていない）。①starlette 1.11.0（`rag-api`）：GHSA-r9ph-x68w-rx5r（中。12-18 公開。末尾に改行の付いたパスが、付いていないルートに一致する。前段のプロキシなどで、パスの完全一致による制限をしている場合に、すり抜けられる。修正は 1.11.1）、GHSA-c375-xmjr-3hg8（中。12-19 公開。パスの1つの区切りに複数のパラメータを持つルートで、正規表現の処理に時間を使わせられる。修正は 1.11.2）、GHSA-x93w-7jmp-whwp（低。12-19 公開。Windows の NTFS 上で `StaticFiles` を使う場合に、隠れたデータが読める。修正は 1.11.2）。②authlib 1.9.12（両方のイメージ。weaviate-client の依存）：GHSA-7wgf-r6fq-5h3c（中。12-23 公開。細工した RSA の鍵（JWK）を読み込ませると、CPU を長く使わせられる。修正は 1.10.0）。③自作コードとの関係：`rag-api` のルートは固定のパス2本でパラメータが無く、前段でパスによる制限をしておらず、`StaticFiles` を使わず、Linux で動く。Weaviate には認証なしで接続していて、鍵を読み込む処理は通らない。4件とも、勧告の本文にある「対象外」の条件に当たる。④修正版の公開日：starlette 1.11.2 は 2026-12-19（表の8の決まりに合うのは 2027-01-02 以降）、authlib 1.10.0 は 12-21（2027-01-04 以降）。⑤今日ロックし直すと、基準日時が 12-16 に進み、ほかの版も動く（uvicorn 0.55.0 → 0.58.0、PyYAML 6.0.4 → 6.0.5、idna 3.21 → 3.22、protobuf 7.36.2 → 7.37.0）。 | A：今の版のままステップ3を終え、4件を記録する。修正版が決まりに合う日（2027-01-04）以降の最初のロックで上げる（そのときは例外が要らない。おすすめ）／B：今日ロックし直して、starlette 1.11.2 と authlib 1.10.0 を例外として入れる。ほかの4件も動くので、イメージの作り直し、stream と切断の動きの確かめ直し（uvicorn が3つ先の版になる）、勧告とライセンスの照会、検証をやり直す／C：starlette と authlib の2件だけを上げる（`scripts/lock.sh` の「実行のたびに全部を解決し直す」動きを変えることになる） | 2026-12-31 決定：A。今の版（starlette 1.11.0、authlib 1.9.12）のままステップ3を終え、4件を記録する。修正版が表の8の決まりに合う日（2027-01-04）以降の最初のロックで上げる（下の「後のステップへの申し送り（ステップ3から）」）。**2026-12-31 変更（ステップ4の依頼）：ロックのやり直しは、ステップ4の最初に行う。starlette 1.11.2 以上と authlib 1.10.0 以上は、公開から2週間未満でも、勧告の修正版として入れる**（`docs/loop.md` 8章の例外）。2026-12-31 実施（ステップ4の周回1）：ロックし直した（基準日時 2026-12-16T20:22:12Z）。starlette 1.11.2 と authlib 1.10.0 が入り、4件とも、ロックした版を対象にしなくなった。⑤の4つ（uvicorn 0.58.0、PyYAML 6.0.5、idna 3.22、protobuf 7.37.0）と anyio 4.17.0（表の10）も上がった。確かめ直しの結果は、下の「ステップ4」 |
| 15 | 2026-12-31 | トレースのファイル名（`traces/YYYY-MM-DD.jsonl`）の日付と `timestamp` を、どの時刻で書くか。`rag-api` のコンテナは UTC で動いていた（`TZ` が未設定。UTC のままだと、日本時間の朝9時までの質問が、前の日のファイルに入る） | 日本時間（おすすめ）／UTC | 2026-12-31 決定：日本時間。compose の `rag-api` に `TZ=Asia/Tokyo` を足す。`timestamp` は `+09:00` つきで書く。変換には、土台のイメージに入っている tzdata（public-domain）を使う |
| 16 | 2026-12-31 | トレースの項目を、指示書5.3 の表より増やす。①回答まで行かなかった要求（検索や LLM の失敗、stream の途中の切断）も1行残すための `result`（成功／失敗／切断）と `error`。②要求の `stream` の値。③回答に付けた出典 `sources`（`answer` は回答本文だけにして、出典の行は含めない） | 残す・足す（おすすめ）／成功した要求だけを残し、項目は表のとおりにする | 2026-12-31 決定：4項目とも足す。失敗と切断も1行残す。**指示書5.3 の表への反映は、人が行う**（保護ファイル） |
| 17 | 2026-12-31 | ブラウザで聞いた質問の `trace_id` を知る手段（Open WebUI の画面には出ない。4-6 が求めるのは、`trace_id` を渡すと1件を表示するコマンドだけ） | ログと一覧（おすすめ）／ログだけ／足さない | 2026-12-31 決定：`podman logs rag-api` の質問ごとの行に `trace_id` を足し、一覧（`scripts/trace.sh list`）も作る |
| 18 | 2026-12-31 | トレースの `config` のうちチャンクの設定（size、overlap）は、`rag-api` が起動時に読んだ `config.yaml` の値になる。登録済みのチャンクが、その値で作られたかまでは追えない（登録のあとで `config.yaml` を変え、取り込み直していないと食い違う） | 起動時の値を書き、制限として記録する（おすすめ）／登録の側にチャンクの設定を残す（取り込みの変更が要る） | 2026-12-31 決定：起動時の値を書き、制限として記録する。あわせて、利用者のヘッダのうち `rag-api` が読むのは ID だけにする（名前とメールは読まず、記録しない） |
| 19 | 2026-12-31 | 開発機では、GPU を使うほかのアプリ（Windows 側のエミュレータ）を閉じられない（人の事情）。GPU メモリを取り合うと、質問の所要時間が長くなる（下の「そのほかに確かめたこと（ステップ3）」） | — | 2026-12-31 決定：所要時間は前回より長く出る前提で進める。実測の確かめ直しは、秒数の一致ではなく動き（切断に気づく、後始末が呼ばれる、ほかの要求が待たされない）で判定し、時間が長いだけでは止まらない。実測値には「GPU メモリを取り合っている状態」と書き添える。`scripts/verify.sh` が1回の要求を待つ上限（180 秒）は変えない（時間切れが同じ原因で3回続いたら、止まって報告する） |
| 20 | 2026-12-31 | 質問の処理中に `rag-api` を止める・再起動すると（`podman restart rag-api`、`podman stop`、`podman compose down`）、10 秒で強制終了になり、処理中だった質問は、回答もトレースも残らない（1回、実機で観察した。下の「分かっている制限（ステップ4）」）。受け入れ条件（4-1〜4-6）には当たらない | このままにして、手順書に「止める前に、処理中の質問が無いことを確かめる」と書く（おすすめ。ver0 は1人で使う）／止める合図を受けたら、処理中の質問を打ち切って「失敗」として残す作りを足す（作りと、使う設定の確認が要る） | 2026-12-31 決定：このまま（作りは変えない。止める合図で打ち切って「失敗」と残す作りは足さない）。「止める前に、処理中の質問が無いことを確かめる」を、手順書に書く（下の「手順書に書く項目」の「rag-api を止めるとき」に入れた） |
| 21 | 2026-12-31 | トレースのファイルの権限は 644（置き場は 755）。同じホストのほかの利用者も読める。中身は、質問、題材の本文、回答。**2026-12-31 追記（訂正）**：「ほかの利用者も読める」のは、置き場までのディレクトリを辿れる場合に限る。開発機は、ログインできる利用者が1人（uid 1000）で、ホームディレクトリが 750 なので、ほかの利用者からは辿れない（`namei -l` と `/etc/passwd` で確かめた）。持ち込み先では、リポジトリを置く場所と、利用者の数で変わる | このまま（おすすめ。開発機は1人で使う。手順書に書く）／作るときに 600 にする（`ragstack/trace.py` の1箇所） | 2026-12-31 決定：このまま（644 のまま。`ragstack/trace.py` は変えない）。持ち込み先で、トレースを読める人を絞ることは、ver1.1（ログ分離）の課題にする（下の「後のステップへの申し送り（ステップ4から）」の ver1.1） |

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
| 検証スクリプトが使う道具 | `scripts/verify.sh` はホスト側で bash、awk、grep、sed、find、python3（標準ライブラリだけ）、podman と、cp・rm・mktemp などの基本コマンドを使う。curl は使わない（2026-12-18 に python3 へ置き換えた）。python3 は Ubuntu 24.04 に最初から入っている（3.12.3 で確認）。manifest（YAML）はホストの PyYAML（開発機には `python3-yaml` 6.0.1 が入っている）で読み、無ければ open-webui コンテナの python3 で読む。Weaviate への問い合わせも open-webui コンテナの python3 から行うので、ステップ2以降の検査は open-webui が起動していることが前提になる。jq は使っていない。git は 0-1・0-2 だけで使い、履歴が無い環境では「対象外」になる。 |
| ingest のイメージ | 開発機では `podman compose --profile batch build ingest` でビルドする（外部への通信が要る）。持ち込み先ではバンドルから読み込む。イメージが無い状態で `podman compose run` を実行するとビルドが始まってしまうので、`scripts/ingest.sh` と `scripts/verify.sh` は先にイメージの有無を見て、無ければ止まる（検証では × にする）。 |
| 取り込みの手順 | 中間ファイルと DB の中身はバンドルに入れない（指示書 8-4）。持ち込み先では、題材の PDF を `corpus/` に置き、サービスを起動してから `scripts/ingest.sh extract` → `scripts/ingest.sh load` → `scripts/verify.sh step2` の順に実行する。開発機での実測：extract は約3秒（2文書、67 ページ）、load は約4秒（105 チャンク）。その日の最初の load だけは、18 チャンクで約12秒かかった（原因は切り分けていない。埋め込みモデルの読み込み待ちと見ている）。`verify.sh step2` は約13秒。 |
| ingest 実行時の表示 | `scripts/ingest.sh` を実行するたびに、`AuthlibDeprecationWarning: The httpx module is deprecated; please use httpx2 instead.` と、その次の1行が表示される。weaviate-client の依存（Authlib）が出すもので、動作に影響はない。失敗したときは、podman が最後に `Error: executing … exit status 1` の1行を足す（ingest の終了コードがそのまま返っている）。 |
| 中間ファイルの所有者 | ingest のコンテナも、コンテナ内で root として動く。`work/` の中身はホストの実行ユーザーの所有になる（uid 1000、ディレクトリ 755、ファイル 644 で確認）。権限の調整は不要だった。`corpus/` は読み取り専用でマウントしている。 |
| 題材と中間ファイルの置き場所 | 既定はリポジトリの `corpus/` と `work/`。環境変数 `CORPUS_DIR`・`WORK_DIR` で替えられる（検証が複製を使うための仕組み。`scripts/ingest.sh` が絶対パスに直して compose に渡す）。 |
| ステップ2の検証の前提 | `scripts/verify.sh step2` は、3つのサービスが起動していること、ingest のイメージがあること、題材が置かれて extract と load が済んでいることが前提。検証の途中で、検証用のコレクション `VerifyChunk` を作って消す（本物の `Chunk` は読むだけ）。 |
| rag-api のイメージ | 開発機では `podman compose build rag-api` でビルドする（外部への通信が要る）。持ち込み先ではバンドルから読み込む。イメージが無い状態で `podman compose up -d` を実行すると、ビルドが始まってしまう。設定（`config.yaml`）とプロンプト（`prompts/`）はイメージに入れず、読み取り専用でマウントしている。 |
| 設定とプロンプトを変えたとき | `config.yaml` か `prompts/` のファイルを変えたら、`podman restart rag-api` を実行する（起動時に1回だけ読む。再起動しないと反映されない）。エディタの保存の仕方（上書き、置き換え）によらず、再起動で反映された。内容に誤りがあると、`rag-api` は起動せずに終わる。`podman ps -a` で `Exited (1)` と出て、`podman logs rag-api` の最後の行に「エラー: …」と理由が出る。`compose.yaml` の `OLLAMA_CONTEXT_LENGTH` と `config.yaml` の `llm.context_length` は同じ値にしておく（違うと、呼び出し元が替わるたびにモデルの読み込み直しが起きる。`scripts/verify.sh` の 1-4 が × になる）。 |
| 最初のログイン | Open WebUI に最初にサインアップした人が管理者になる（使い捨ての Open WebUI で確認）。`open-webui` のコンテナを作り直す（`compose.yaml` の open-webui の定義を変えて `podman compose up -d` する）と、署名用の鍵が作り直され、ログイン済みの画面はログインし直しになる。アカウントとチャットは `data/open-webui` に残る。 |
| 画面を開く URL | `http://localhost:3000` か `http://127.0.0.1:3000` で開く。CORS の許可をこの2つに絞ってある（`compose.yaml` の `CORS_ALLOW_ORIGIN`）。ほかの `Origin` からの要求には、許可のヘッダが返らない（実測）。 |
| モデルの選択 | モデルの一覧には `local-rag` の1件だけが出る（`config.yaml` の `api.model_id`）。LLM そのものの名前は出ない。 |
| 質問の待ち時間 | 起動してから最初の質問は、モデルの読み込みで時間がかかる（開発機の実測：LLM が載っていない状態からの最初の呼び出しが 55 秒、埋め込みモデルの読み込みが 3〜5 秒）。そのあとは、1問 1.5〜16 秒（56 問の中央値 3.2 秒）。思考の間（数秒〜十数秒）は画面に何も出ず、そのあと本文が一気に流れてくる。 |
| 会話の扱い | `rag-api` は、会話の履歴を使わない。検索も回答も、最後の質問だけで行う。前の質問を受けた「それは？」のような聞き方には答えられない（ver0 の制限）。ファイルの添付も使えない（内蔵の RAG を使わない構成のため）。 |
| rag-api のログ | `podman logs rag-api` に、質問ごとに1行（`trace_id`、stream、結果、件数、所要時間、字数）が出る。失敗したときは警告の行になり、末尾に `エラー=…`（利用者に返した文）が付く。質問文、拾ったチャンク、回答は出ない（トレースにある）。起動時に、`AuthlibDeprecationWarning` の2行が出る（ingest と同じ。動作に影響はない）。 |
| イメージを入れ替えたとき | タグを変えずにイメージを作り直した（または読み込み直した）ときは、`podman compose up -d` だけでは、動いているコンテナが古いイメージのまま残る。podman-compose 1.6.0 は、compose の定義が変わったかどうかだけを見て、作り直すサービスを決める（ソースで確認。イメージを作り直しても、定義のハッシュは変わらなかった）。`podman compose up -d --force-recreate rag-api` のように、サービスを名指しして作り直す。止まって作り直されるのは、名指ししたサービスだけ（2026-12-31 に `rag-api` で確認。ほかの3つは動いたままで、コンテナの ID と作成日時も変わらなかった）。先に `$PODMAN_COMPOSE_PROVIDER --verbose --dry-run up -d --force-recreate rag-api` で、止められるサービスを見られる。 |
| GPU メモリの取り合い | 同じPCで GPU を使うほかのアプリ（動画の書き出し、エミュレータ、ゲームなど）が動いていると、GPU の専用メモリが足りなくなり、回答が極端に遅くなる（開発機の実測：ふだん 3〜15 秒の質問が 90〜100 秒。プロンプトの処理が 37 トークン/秒まで落ちる。生成の速さは変わらない）。エラーにはならない。Windows のタスクマネージャーの「パフォーマンス」→ GPU で、「専用 GPU メモリ」が上限近くにあり、「共有 GPU メモリ」が 2 GB 前後まで増えていたら、これに当たる。ほかのアプリを閉じると戻る見込み（閉じて確かめてはいない）。2つのモデルが使うのは約 10.3 GB で、残りは約 6 GB。 |
| トレースの置き場と所有者 | `traces/YYYY-MM-DD.jsonl`（リポジトリの直下。日付ごとに1ファイル、1行が質問1件）。`traces/` は、無ければ `podman compose up -d` が作る。`rag-api` のコンテナの中では `/traces`（`compose.yaml` のマウント）。`rag-api` はコンテナ内で root として動くので、中身はホストの実行ユーザーの所有になる（uid 1000、ディレクトリ 755、ファイル 644 で確認。権限の調整は要らなかった）。読めるのは、ホストで置き場まで辿れる利用者（上位のディレクトリの権限で決まる）。開発機は、ログインできる利用者が1人で、ホームディレクトリが 750 なので、ほかの利用者からは辿れない。持ち込み先では、リポジトリを置く場所と、利用者の数で変わる。権限は変えずに使う（表の21 の決定。読める人を絞る件は、ver1.1 の課題）。git にもバンドルにも入れない（指示書9章、13.4 の 8-4）。`traces/` に書き込めないと、`rag-api` は起動せずに終わる（ログの最後の行に理由）。 |
| トレースの見方 | `scripts/trace.sh list [-n 件数]`（新しい順の一覧）と `scripts/trace.sh show <trace_id>`（1件の表示）。`rag-api` のコンテナの中で動くので、`rag-api` が起動していること。Open WebUI の画面には `trace_id` が出ない。画面で聞いた質問は、一覧のいちばん上（または `podman logs rag-api` の行）で探す。利用者の欄は Open WebUI の利用者の ID で、名前は Open WebUI の管理者の画面で確かめる。 |
| トレースの時刻 | 日本時間（`compose.yaml` の `rag-api` の `TZ: Asia/Tokyo`）。日付ごとのファイルの区切りも同じ。`TZ` を外すと UTC になる。持ち込み先が別の地域なら、この値を変える。時刻の変換には、土台のイメージに入っている tzdata を使う。 |
| トレースの増え方 | 自動では消えない。開発機の実測で、回答できた質問1件が約 31KB（24 件の平均。最大 38KB。`top_k` 5、チャンク 800 字のとき）。1,000 件で約 30MB。要らなくなった日のファイルは、ファイルごと手で消す。`scripts/verify.sh` を実行するたびに、検証が送った質問の行が増える（`all` で、送り直しが無ければ5行）。 |
| rag-api を止めるとき | **止める前に、処理中の質問が無いことを確かめる**（表の20 の決定）。`rag-api` を止める操作は、どれも、終了の合図のあと 10 秒待って強制終了する：`podman restart rag-api`（設定やプロンプトを変えたとき）、`podman compose up -d --force-recreate rag-api`（イメージを入れ替えたとき）、`podman stop rag-api`、`podman compose down`（`compose.yaml` に待ち時間の指定は無く、podman と podman-compose 1.6.0 の既定の 10 秒。コンテナの設定とソースで確認）。その時点で処理中だった質問は、回答もトレースも残らない（開発機で、`podman restart rag-api` を1回観察。受け手には、回答の本文が届く前に接続が切れた。Open WebUI の画面でどう見えるかは、確かめていない）。確かめ方：質問を送った人の画面で、回答が最後まで出ていること（利用者がほかにもいるときは、その人にも確かめる）。終わった質問は、`scripts/trace.sh list` の先頭に出る（行は、質問が終わるときに書かれる）。処理中の質問を `rag-api` の側で一覧する手段は無い。あとから気づく目安：処理中に再起動したときは、`podman logs rag-api` に `Waiting for connections to close.` の行が出て、再起動に約 10 秒かかった（何もしていないときは 0.87 秒）。そのときは、質問を送り直す。 |

### ステップ8で確かめること（未確認）

- compose はイメージを `タグ@ダイジェスト` で指定している。`podman save` と `podman load` を経た後も、この指定のまま起動できるかを確かめる。保存形式によってはダイジェストが引き継がれない可能性がある。

---

## 記録

### ステップ1

- まとめ：compose（ollama、weaviate、open-webui）、内部専用ネットワーク、GPU の受け渡し、モデル2つの取得までを作った。`scripts/verify.sh step1` の 1-1〜1-6 が ○。2モデルを同時に読み込んだ状態で VRAM の空きは約 3.9 GB。Weaviate は Docker Hub から取得した（`cr.weaviate.io` 側のダイジェストとの照合は未了のまま、2026-12-18 に打ち切りと決定。上の表の2）。その後、verify.sh・進捗メモ・README を新しい取り決めに合わせた（周回8〜10）。残した課題は下の「後のステップへの申し送り」。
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
- `cr.weaviate.io` が同じタグに対して返すダイジェストとの照合は、行っていない（429 のため取得できなかった）。2026-12-18 に、照合は打ち切り、取得元は Docker Hub を正とすると決まった（上の表の2）。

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

### ステップ2

- まとめ：取り込み（`ingest extract`／`ingest load`）を作った。自作イメージ `localhost/offline-ai-stack/ingest:ver0` の中で、pypdfium2 で抽出し、Ollama の `/api/embed` で埋め込み、公式クライアントで Weaviate に登録する。2文書（67 ページ）から 105 チャンク（`b-hgv-001` が 87、`b-hgv-002` が 18。ベクトルは 1024 次元）を、コレクション `Chunk` に登録した。`scripts/verify.sh step2` の 2-1〜2-10 が ○。分かったこと：weaviate-client は既定で接続のたびに PyPI へ版を問い合わせる（`skip_init_checks=True` で止めた）。コンパイル済みのパッケージは、土台のイメージの libgcc・libstdc++ に動的リンクする（上の表の6で可と決定）。残した課題：指示書2章-6への反映（人）、抽出の質の目視（人）、manifest から外した文書の後始末（下の申し送り）。合格のあとに決まったこと（2026-12-18）：表の7は A（使っていないモジュールのリンク先は「コンテナとして使うだけのもの」。Zlib・bzip2・パブリックドメインは寛容ライセンス）。`cr.weaviate.io` 側のダイジェスト照合は打ち切り（表の2。取得元は Docker Hub を正とする）。
- 計画（2026-12-18 承認）で決まったこと：
  - 1-1 の対象から、`profiles:` を持つサービス（都度実行の `ingest`）を除く。
  - `config.yaml` に `ollama.base_url` と、`projects` の各項目の `weaviate_grpc_port` を足す。
  - 2-5・2-6 は検証用のコレクション（`VerifyChunk`）に小さい1文書だけを登録して確かめ、終わったら消す。本物のコレクション（`Chunk`）には検証から書き込まない。そのために `ingest load` に `--collection` を用意する。2-7〜2-9 は本物を読むだけ。
  - ライセンスの扱いは上の表の5。
- 周回1（2026-12-18）：ねらい＝検証を先に書く／やったこと＝verify.sh に、0-4 の対象変更（既製サービスの `image:` とビルド定義の `FROM`）、curl から python3 への置き換え（1-6）、1-1 の対象（常駐だけ）、ステップ2の 2-1〜2-10 を入れた／結果＝実装前の `verify.sh step2` → ○7 ×9（× は 2-2〜2-10）。スクラッチ用の複製の中で違反を作り、0-4（13通り。未固定の FROM、変数の FROM、ビルド定義なし、多段の扱いなど）、1-1（`profiles:` の無い ingest、全サービスが都度実行）、2-1（PDF なし、1バイト変更）、1-6（応答の無いポート）が × になることを確認。ホストに PyYAML が無い場合（open-webui コンテナで manifest を読む経路）でも 2-1 が動くことを確認。複製は削除済み／次＝ロックファイル、Containerfile、イメージのビルド。
- 周回2（2026-12-18）：ねらい＝イメージの土台を作り、計画の「まだ確かめられていない事項」を確かめる／やったこと＝ロックファイル（23 パッケージ、ハッシュつき）、`images/ingest/Containerfile`、`.containerignore`、compose の `ingest` サービス、`config.yaml` の2キーを作り、イメージをビルドした。外部へ出たのは、土台イメージの取得、`uv pip compile`、ビルド、`cr.weaviate.io` への問い合わせ1回。そのあと、ネットワークなしのコンテナで、入ったパッケージのライセンス情報とクライアントのソースを読んだ／結果＝`verify.sh step1` → ○12 ×0（0-4 は `image:` 3 件、`FROM` 1 件）。確かめた結果は下の表。pypdfium2 の同梱ライセンスに GPL 系の名称（例外条項つき）が出たので、止まる条件3で中断した（上の表の6）／次＝表の6の回答待ち。`ragstack/ingest/` は置き場だけで、中身はまだ無い。
- 周回3（2026-12-18）：ねらい＝表の6の決定（A）を受けて ingest を実装し、1文書で通してから全文書に広げる／やったこと＝`ragstack/`（config、targets、ingest の manifest・extract・chunk・embed・store・cli）と `scripts/ingest.sh` を作成。`b-hgv-002` を検証用のコレクション（`VerifyChunk`）に登録して、定義・件数・ベクトルを確かめた（18 件。2回目も 18 件で ID も同じ）。それを消してから、全文書を `Chunk` に登録した。失敗時の動き（接続先・モデル名・文脈長の誤り5通り、抽出と引数の誤り8通り）を、複製と検証用のコレクションだけで確かめた／結果＝`verify.sh step2` → ○16 ×0（実装後の1回目で通過。約13秒）。`verify.sh all` → ○22 ×0 －0／次＝README に取り込み方法を足し、コミットして人の確認待ち。
- 周回4（2026-12-18）：ねらい＝ステップ2の検査が形だけになっていないかを確かめる（合格のあと。検査は変えていない）／やったこと＝スクラッチ用ディレクトリの複製だけを使った。①2-2・2-3・2-7・2-8・2-9 の判定に、78 通りの入力（そのままのもの5、わざと壊したもの 73）を与えた。②`scripts/ingest.sh` を、まねの4種類（何でも受け入れる、いつも失敗する、2回目の登録で1件増える、接続先のキーを読むファイルが2つ）に差し替えて `verify.sh step2` を実行した。③`podman-compose --dry-run up -d` で、起動の動きを確かめた／結果＝①壊した入力はすべて ×、そのままの入力は ○。②順に、2-4・2-5・2-6 が ×、2-4・2-5・2-6 が ×、2-6 が ×（18 件と 19 件）、2-10 が ×。どの場合も、検証用のコレクションは消えており、`Chunk` は 105 件のまま。③`ingest` はビルドも起動もされず、既存の3つのコンテナは作り直されない／次＝コミットして人の確認待ち。
- 周回5（2026-12-18）：ねらい＝表の6の方針に照らして、実行中に読み込まれる共有ライブラリを、Python 本体が使うものまで確かめる／やったこと＝ingest の `extract` と `load` を1つのプロセスで動かし（登録先は検証用のコレクション。終わってから消した）、`/proc/self/maps` から共有ライブラリを全部拾って、Debian パッケージとライセンスを引いた／結果＝読み込まれたのは 9 パッケージ。例外条項の付かない GPL・AGPL のものは無い。一方、土台のイメージの Python には、使っていないモジュール（`readline`、`_gdbm`、`_dbm`）で GPL-3+ などのライブラリにリンクしているものがあると分かった／次＝表の7として人の判断を仰ぐ（検査とコードは変えていない）。
- 周回6（2026-12-18）：ねらい＝人の決定（表の7は A、表の2は打ち切り）を進捗メモに反映する。あわせて、表の7の②に書いた事実（モジュール、版、ライセンスの表記）を確かめ直す／やったこと＝ネットワークなしのコンテナで、土台のイメージの Python の拡張モジュール 79 個のリンク先を `ldd` で全部調べ、copyright の表記を読んだ。表の2を閉じ、表の7に決定を書き、申し送りを足した。コード・検査・イメージは変えていない／結果＝表の7の②の3件は、記録のとおりだった。ほかに、使っていないモジュールのリンク先が 12 パッケージあった（`nis` 経由の libkeyutils1 と libcom-err2 は、パッケージ全体の表記が GPL-2 系）。`verify.sh all` → ○22 ×0 －0／次＝人の確認（`docs/loop.md` 6.3）。ステップ3は、承認のあとに新しいセッションで始める。

#### 固定した版（ステップ2）

| 部品 | 版 | ダイジェスト・備考 |
|---|---|---|
| 土台のイメージ | `docker.io/library/python:3.12.16-slim-bookworm` | `sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64`。Python 3.12.16、pip 25.0.1、Debian 12（glibc 2.36）。コンテナ内の実行ユーザーは root |
| ingest のイメージ | `localhost/offline-ai-stack/ingest:ver0` | 207 MB。ビルドは約5秒（土台を取得済みの場合） |
| uv（開発機） | 0.10.12 | ロックファイルの生成だけに使う。イメージには入れない |

#### Python パッケージとライセンス（ingest のイメージ、23 件）

`images/ingest/requirements.lock` の全件。ライセンスは、イメージに入った各パッケージのメタデータの値（2026-12-18 に確認）。直接使うのは pypdfium2、weaviate-client、PyYAML、httpx の4つで、残りは間接依存。

| パッケージ | 版 | ライセンス | 入った理由 |
|---|---|---|---|
| annotated-types | 0.8.0 | MIT | pydantic |
| anyio | 4.16.0 | MIT | httpx |
| Authlib | 1.9.12 | BSD-3-Clause | weaviate-client |
| **certifi** | 2026.11.20 | **MPL-2.0（無改変で使用）** | httpcore、httpx、weaviate-client |
| cffi | 2.1.1 | MIT-0 | cryptography |
| cryptography | 51.0.1 | Apache-2.0 OR BSD-3-Clause | authlib、joserfc |
| grpcio | 1.86.1 | Apache-2.0 | weaviate-client |
| h11 | 0.16.0 | MIT | httpcore |
| httpcore | 1.0.9 | BSD-3-Clause | httpx |
| httpx | 0.28.1 | BSD-3-Clause | 直接、weaviate-client |
| idna | 3.22 | BSD-3-Clause | anyio、httpx |
| joserfc | 1.8.0 | BSD-3-Clause | authlib |
| packaging | 26.4 | Apache-2.0 OR BSD-2-Clause | weaviate-client |
| protobuf | 7.37.0 | BSD-3-Clause | weaviate-client |
| pycparser | 3.12 | BSD-3-Clause | cffi |
| pydantic | 2.14.4 | MIT | weaviate-client |
| pydantic-core | 2.50.5 | MIT | pydantic |
| pypdfium2 | 5.15.2 | 「BSD-3-Clause, Apache-2.0, dependency licenses」（メタデータの表記。同梱分は下） | 直接 |
| PyYAML | 6.0.5 | MIT | 直接 |
| typing-extensions | 4.16.0 | PSF-2.0 | anyio、grpcio、pydantic ほか |
| typing-inspection | 0.4.5 | MIT | pydantic |
| validators | 0.36.0 | MIT | weaviate-client |
| weaviate-client | 4.25.1 | 「BSD 3-clause」（メタデータの表記） | 直接 |

- 表の5の扱い（MIT、BSD、Apache-2.0、PSF-2.0、MIT-0、無改変の MPL-2.0）に当たらないものは、この一覧には無い。
- joserfc は計画に書いていなかった間接依存（Authlib が求める）。

#### pypdfium2 の同梱ライセンス（5.15.2。導入したのは manylinux2014 x86_64 の wheel）

- 中身は PDFium 159.0.8149.0（`sourcebuild-toolchained`。V8・XFA なし）。`libpdfium.so` は 8.3 MB で、リンク先は libpthread、libm、libgcc_s、libc（どれも土台のイメージのもの。wheel には入っていない）。
- pypdfium2 自体は Apache-2.0 または BSD-3-Clause（文書と例は CC-BY-4.0）。
- wheel に入っているライセンス文書（`BUILD_LICENSES/`）を、本文の決まり文句で分けた結果：

| 区分 | 文書 |
|---|---|
| BSD 形式 | pdfium、libopenjpeg、libjpeg_turbo（IJG の文書も付く）、`pbin_and_sbuild/libyuv` |
| MIT 形式 | fast_float、lcms、pdfium-binaries、simdutf、`pbin_and_sbuild/brotli` |
| Apache-2.0 | abseil、highway |
| LLVM 例外つき Apache-2.0 | dragonbox（Boost 1.0 との選択）、`all_except_musl/llvm-libc` |
| 固有の許諾文 | agg23（Anti-Grain Geometry 2.3）、freetype（FreeType Project License）、harfbuzz（"Old MIT"）、icu（Unicode License V3 と第三者の告知）、libpng（PNG Reference Library License）、libtiff、zlib |
| ほかのビルド向け（ディレクトリ名から。導入した wheel に当たるかは未確認） | `android/`（3件）、`pbin_musl/musl`、`cibw_musl/libgcc_and_libstdc++`（GCC Runtime Library Exception と GPLv3）、`v8_xfa/`（6件） |

- GPL の語が出る文書は、`cibw_musl/libgcc_and_libstdc++`、icu、`all_except_musl/llvm-libc`、dragonbox（LLVM 例外つきのほう）、`android/libunwind` の5つ。前の4つの中身は上の表の6に書いた。`android/libunwind` は llvm-libc と同じ LLVM 例外の条項。
- pypdfium2 の README には「一部のビルドは libgcc の実行時ライブラリにリンクすることがある。使うビルドを確かめること」とある。導入した wheel は該当する（動的リンク）。

#### リンク先の実行時ライブラリ（表の6の方針による記録）

2つの方法で調べた（2026-12-18。どちらもコンテナの中で実行）。

1. 導入した 23 パッケージのうち、コンパイル済みの部分を持つ7つ（pypdfium2、grpcio、protobuf、pydantic-core、cryptography、cffi、PyYAML）の共有ライブラリを `ldd` で調べた。リンク先は、下の表で「直接」と書いた3つだけ。wheel の中に同梱された共有ライブラリは無く、解決できないリンク先も無かった。
2. ingest を実際に動かし（`extract` と `load` を1つのプロセスで実行。登録先は検証用のコレクション）、終わった時点でそのプロセスが読み込んでいた共有ライブラリを `/proc/self/maps` から全部拾った。Python 本体の標準モジュール（`_ssl`、`_ctypes` など 32 個）が読み込むものも含む。

| Debian パッケージ | 版 | ライブラリ | ライブラリのライセンス（パッケージの copyright による） | 読み込む側 |
|---|---|---|---|---|
| libc6（glibc） | 2.36-9+deb12u14 | libc.so.6、libm.so.6、libpthread.so.0、libdl.so.2、librt.so.1、ld-linux-x86-64.so.2 | LGPL-2.1 以降 | 直接（7つすべて）、Python 本体 |
| libgcc-s1 | 12.2.0-14+deb12u1 | libgcc_s.so.1 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 直接（pypdfium2、grpcio、protobuf、pydantic-core、cryptography） |
| libstdc++6 | 12.2.0-14+deb12u1 | libstdc++.so.6 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 直接（grpcio、protobuf） |
| libffi8 | 3.4.4-1 | libffi.so.8 | Expat（MIT） | Python の `_ctypes`（pypdfium2 が使う） |
| libssl3 | 3.0.22-1~deb12u2 | libssl.so.3、libcrypto.so.3 | Apache-2.0 | Python の `_ssl`、`_hashlib` |
| zlib1g | 1:1.2.13.dfsg-1 | libz.so.1 | Zlib | Python の `zlib`、`binascii` |
| libbz2-1.0 | 1.0.8-5+b1 | libbz2.so.1.0 | BSD-variant（bzip2 のライセンス） | Python の `_bz2` |
| liblzma5 | 5.4.1-1+deb12u2 | liblzma.so.5 | PD（パブリックドメイン） | Python の `_lzma` |
| libuuid1 | 2.38.1-5+deb12u3 | libuuid.so.1 | BSD-3-clause | Python の `_uuid` |

- どれも無改変で使う。ingest の実行中に、例外条項の付かない GPL・AGPL のライブラリは読み込まれていない。
- ライセンスの扱い：libc6（LGPL）と libgcc-s1・libstdc++6（実行時ライブラリ例外つきの GPL）は、表の6で可と決定。zlib1g（Zlib）、libbz2-1.0（bzip2 の BSD 系）、liblzma5（パブリックドメイン）は、表の7で寛容ライセンスとして扱うと決定。libffi8（Expat＝MIT）、libssl3（Apache-2.0）、libuuid1（BSD-3-clause）は、指示書2章-6の寛容ライセンスに当たる。
- ステップ7への申し送りは、下の「後のステップへの申し送り（ステップ2から）」にまとめた。

#### 土台のイメージにあるが、使っていない標準モジュールのリンク先（表の7の決定による記録）

- 表の7の決定（2026-12-18）：土台のイメージに含まれるが使っていないモジュール（`readline`、`dbm` など）は、「コンテナとして使うだけのもの」として扱い、部品一覧に書く。自作コードからは import しない。
- 調べ方（周回6）：ネットワークなしのコンテナで、土台のイメージの Python の拡張モジュール 79 個すべてを `ldd` で調べた（間接のリンク先も含む）。リンク先は Debian の 22 パッケージ。うち7つは、上の表にあるもの（実行中に読み込まれる）。残りの 15 パッケージが下の表で、ingest の実行中にはどれも読み込まれていない（周回5）。
- 右の欄は、Debian パッケージの copyright の表記。「全体」は `Files: *` の行。

| モジュール | リンク先の Debian パッケージ（版） | copyright の表記 |
|---|---|---|
| `readline` | libreadline8（8.2-1.3） | 全体が GPL-3+ |
| `_gdbm`（`dbm.gnu`） | libgdbm6（1.23-3） | 全体が GPL-3+ |
| `_dbm`（`dbm.ndbm`） | libdb5.3（5.3.28+dfsg2-1） | 全体が Sleepycat and BSD-3-clause |
| `readline`、`_curses`、`_curses_panel` | libtinfo6（6.4-4） | 全体が MIT/X11 |
| `_curses`、`_curses_panel` | libncursesw6（6.4-4） | 全体が MIT/X11 |
| `_sqlite3` | libsqlite3-0（3.40.1-2+deb12u2） | 全体が public-domain |
| `_crypt` | libcrypt1（1:4.4.33-2） | `License:` 欄が無い。本文に LGPL・GPL・パブリックドメインの語がある（個別には読んでいない） |
| `nis` | libnsl2（1.3.0-2） | ソースは LGPL-2.1+ と LGPL-2.1、一部が BSD-3-clause |
| `nis` | libtirpc3（1.3.3+ds-1） | 全体が BSD-3-Clause |
| `nis` | libgssapi-krb5-2、libkrb5-3、libk5crypto3、libkrb5support0（どれも 1.20.1-2+deb12u5） | 4つとも `License:` 欄が無い。libkrb5-3 の本文は、BSD 形式と MIT 形式の許諾文が中心で、GPL に触れる箇所がある（個別には読んでいない） |
| `nis` | libkeyutils1（1.6.3-2） | 全体が GPL-2+。ライブラリ本体（`keyutils.*`）は LGPL-2+ |
| `nis` | libcom-err2（1.47.0-2+b2） | 全体が GPL-2（元のソース一式の表記。このライブラリに当たる個別の記載は読んでいない） |

- `_tkinter` は、リンク先（libtk8.6、libtcl8.6）がイメージに無く、読み込めない。
- 自作コードから import しないもの：`readline`、`dbm`（表の7の決定）。`nis` も同じ扱いにしておく（リンク先に、全体の表記が GPL-2・GPL-2+ のパッケージがあるため。ここは Claude の解釈で、人の確認は取っていない）。
- そのほか（`_curses`、`_sqlite3`、`_crypt`）を自作コードで使うことになったら、その時点でリンク先を表の5・6・7に照らして確かめる。当たらないものがあれば、止まって報告する（ここも Claude の解釈）。

#### 計画の「まだ確かめられていない事項」の結果（周回3まで）

| 事項 | 結果 |
|---|---|
| クライアントでの `kagome_ja` の指定名 | `Tokenization.KAGOME_JA`（値は `kagome_ja`）がある。weaviate-client 4.25.1 の定義で確認 |
| クライアントが接続時に外部へ出ようとしないか | **出ようとする。** 既定では、接続のたびに `https://pypi.org/pypi/weaviate-client/json` を取得して版を比べる（失敗しても無視される）。`skip_init_checks=True` を渡すと、この版の確認、gRPC の疎通確認、OIDC 設定の取得が行われない（`connect/v4.py` で確認）。実装では `skip_init_checks=True` を使い、疎通は自分で確かめる |
| `self_provided()` を名前なしで呼べるか、`DataObject` に `vector` と `uuid` を同時に渡せるか | どちらも可。`self_provided(*, name=None, quantizer=None, vector_index_config=None)`、`DataObject(properties, uuid, vector, references)`。実際の登録でも確かめた。コレクションの定義では、ベクトルは名前つき（`default`、hnsw、cosine）として作られ、登録したベクトルも `default` の名前で入る（1024 次元） |
| Python イメージのパッチつきタグとダイジェスト | 上の「固定した版」のとおり（3.12 系の最新パッチ） |
| pypdfium2 の Linux x86_64 用 wheel | ある（manylinux2014）。同梱ライセンスは上のとおりで、表の6で可と決定 |
| `cr.weaviate.io` 側のダイジェスト照合 | 2026-12-18 の問い合わせでも HTTP 429。同じ日に、照合は打ち切りと決まった（上の表の2） |
| 日本語PDFの抽出の質 | 2文書とも全ページからテキストが取れた（67 ページ、テキストの無いページは 0。`b-hgv-001` が 63,064 文字、`b-hgv-002` が 12,561 文字）。抜き出して見た範囲では、文字化けと語順の乱れは無かった。行の区切りは CR+LF で返る。行末のハイフンは、制御文字 U+0002 に置き換わり、改行を詰めた形で返る（`b-hgv-001` に 18 か所、`b-hgv-002` に 4 か所）。中間ファイルには抽出したままを残し、登録のときに LF とハイフンに直している。人の目視はこれから |
| 埋め込みの文脈長（800 文字が収まるか） | 収まった。埋め込んだトークンは、`b-hgv-001` が 87 チャンクで 40,097（平均 461）、`b-hgv-002` が 18 チャンクで 3,415（平均 190）。`truncate: false` で呼んでおり、文脈長を超えると Ollama は HTTP 400（`the input length exceeds the context length`）を返す。これは検証用の入力（意味のない4万文字）で確かめた。黙って切り詰められることはない |
| rootless での `work/` の所有者、`:ro` のマウント | `work/` の中身はホストの実行ユーザー（uid 1000）の所有になった。`corpus/` の読み取り専用マウントも、そのまま読めた。調整は不要 |
| `podman compose run` の終了コード（計画の表には無い。2-4 が頼る） | コンテナの終了コードがそのまま返る（成功 0、拒否・失敗 1、引数の誤り 2） |

- そのほかに分かったこと：weaviate を import すると、Authlib が「httpx のモジュールは非推奨」という警告を1行出す（動作に影響はない）。`podman compose run` は既定で端末を割り当てるので、スクリプトからは `-T` を付ける。イメージが無いと `run` がビルドを始める（上の「手順書に書く項目」）。

#### 計画から変えた点（ステップ2）

| # | 変えた点 | 理由 |
|---|---|---|
| 1 | `.containerignore` を「要るものだけを戻す」形にした（ビルドに送るのは `images/` と `ragstack/` だけ） | 除くものを並べる形だと、後から増えたディレクトリを除き忘れる |
| 2 | `scripts/ingest.sh` は、イメージの有無を先に見る、`-T` を付ける、`CORPUS_DIR`・`WORK_DIR` を絶対パスに直す | イメージが無いと `podman compose run` がビルド（外部への通信）を始める。既定では端末を割り当てるので、スクリプトから呼べない。`./` で始まらない相対パスは、名前つきボリュームと解釈される |
| 3 | 0-4 は、compose の `build:` が指すファイルに加えて、`Containerfile`・`Dockerfile` という名前のファイルも調べる。`build:` があるのにビルド定義を読めないときも × にする | compose から参照されていないビルド定義を見落とさないため（厳しくする方向の変更） |
| 4 | 埋め込みを `truncate: false` で呼ぶ（計画では、応答の `prompt_eval_count` を見て切り詰めを判断するとしていた） | 超えたらエラーになるので、黙って切られることがない。判断の手間も要らない |
| 5 | Weaviate への接続に `skip_init_checks=True` を付け、疎通（準備完了の確認、gRPC 経由の件数の問い合わせ）を自前で確かめる | 既定のままだと、接続のたびに PyPI へ版を問い合わせる（指示書2章-5）。計画の「止める設定があれば使う」に当たる |
| 6 | 登録の前に、テキストを2点だけ整える（CR+LF → LF、U+0002 → `-`）。中間ファイルは抽出したまま | 計画には書いていなかった。制御文字が本文に残ると、キーワード検索と LLM への入力の両方に障る。抽出側ではなく登録側に置いたのは、やり直しやすいため |
| 7 | チャンクの本文は前後の空白を除く。`page_start`・`page_end` は、空白を除いた本文の最初と最後の文字のページ。空白だけの区間はチャンクにしない | ページの区切りの改行だけが掛かったチャンクが、隣のページにまたがると数えられるのを防ぐ |
| 8 | `ingest extract` は、PDF のページ数が manifest の `pages` と違う文書も拒否する（計画では、SHA-256 の不一致と、ファイルが無い場合だけを書いていた） | 全ページを拾えていない中間ファイルを残さない |
| 9 | `ingest extract` は、拒否した文書があっても残りを処理し、最後に終了コード1を返す。`ingest load` は、1文書でも失敗したらそこで止まる | 抽出の拒否は文書ごとの問題。登録の失敗は設定やサービスの問題であることが多い |
| 10 | 計画に無いファイル：`ragstack/__init__.py`、`ragstack/ingest/__init__.py`、`ragstack/ingest/__main__.py` | Python のパッケージとして動かすために要る |
| 11 | 計画に無い間接依存：joserfc 1.8.0（BSD-3-Clause） | Authlib が求める。ロックして分かった |

#### 後のステップへの申し送り（ステップ2から）

- **自作コードと自作イメージの決まり（表の5・6・7。ステップ3以降も同じ）**：①自作コードから `readline` と `dbm` を import しない（`nis` も同じ扱い。上の「土台のイメージにあるが、使っていない標準モジュールのリンク先」）。②自作イメージを新しく作ったとき、依存を足したときは、ロック後の全パッケージのライセンスと、コンパイル済みのパッケージのリンク先（`ldd`。名称・版・ライセンス）を調べて、この進捗メモに書く。③例外条項の付かない GPL・AGPL のライブラリへのリンク、表の5・6・7に当たらないライセンス、MPL-2.0 のファイルを改変する必要、のどれかが出たら、止まって報告する。
- **ステップ3**：`Chunk` のベクトルは名前つき（`default`）で入っている。検索のときの指定は、計画の段階で公式ドキュメントを確かめる。キーワード検索の対象は `text` だけ（ほかの文字列のプロパティは完全一致の絞り込み用で、検索の対象にしていない）。`text` のトークナイズは英語の文書にも `kagome_ja` が掛かる（英語の語のキーワード検索でも返ることは、検証用のコレクションで確かめた）。コレクションの既定で、英語のストップワード（`stopwords.preset: en`）が有効になっている。接続先は `ragstack/targets.py` の `resolve_target` で引き、接続には `skip_init_checks=True` を付ける（`ragstack/ingest/store.py` の `connect` と同じ）。
- **ステップ6（追記）**：`ingest load` は、文書ごとに「既存チャンクを消す → 入れる」の順で動く（1回の操作ではない）。入れる段で失敗すると、その文書のチャンクが無い状態で止まる（原因を直してやり直せば戻る）。次元の違うベクトルを入れようとした場合が、これに当たる。
- **ステップ7**（表の5・6・7の決定から）：
  - 部品一覧（`components.md`）に、指示書10章の項目に加えて次を載せる。①certifi は「MPL-2.0（無改変で使用）」と明記する。②自作イメージごとに、リンク先の実行時ライブラリ（名称・版・ライセンス。上の「リンク先の実行時ライブラリ」の表）。③土台のイメージにあるが使っていない標準モジュールのリンク先（上の表）を、「コンテナとして使うだけのもの」として。
  - 一覧生成のときに、自作イメージごとに、実行中に読み込まれる共有ライブラリを調べる。表の7の②に当たるもの（libreadline8、libgdbm6、libdb5.3 など、可と決めていないライセンスのライブラリ）が読み込まれていたら、警告する（表の7の決定）。調べ方の実績：コンテナの中で処理を一通り動かし、`/proc/self/maps` → `dpkg -S` → `/usr/share/doc/<パッケージ>/copyright` の順に引く（周回5）。動かさずに調べるなら `ldd`（周回6）。警告の出し方と、対象の決め方は、ステップ7の計画で決める。
  - 指示書10章と 13.4（7-1〜7-7）には、上の②③の記載と、この警告についての検査が無い。ステップ7の計画のときに、検査を足すかどうかを相談する（足すなら、指示書への追記は人が行う）。
- **ステップ8**：自作イメージ（`localhost/offline-ai-stack/ingest:ver0`）もバンドルに入れる。持ち込み先での取り込みは、上の「手順書に書く項目」の「取り込みの手順」。
- **manifest から文書を外したとき**：その文書の中間ファイル（`work/<project_id>/<doc_id>/`）と登録済みのチャンクは、自動では消えない（2-7 が × になるので気づける）。消す手段は作っていない。必要になったら、その時点の計画に入れる。

- **Weaviate の版を上げるとき**：`scripts/verify.sh` の 2-9（BM25 だけの検索）は GraphQL（`POST /v1/graphql`）に頼っている。GraphQL は公式ドキュメントで「非推奨」とされ、自前運用では 2027-05-01 までは有効、その後の最初のマイナー版から既定で無効になる。版を上げるときに置き換える。置き換え先の候補として、REST リファレンス（1.41.3）に `POST /v1/search/{collection}/bm25` の記載がある（**書式は未確認**）。検証のそれ以外（スキーマ、全件の読み出し、検証用コレクションの削除）は REST を使っている。
- **ステップ6**：埋め込みモデルを替えると、ベクトルの次元が変わりうる。コレクションは最初に入れたベクトルの次元で固定されるので、次元の違うモデルに替えたときに「`ingest load` のやり直しだけ」で済ませる方法（コレクションの作り直しなど）は、ステップ6の計画で決める。

### ステップ3

- まとめ：質問応答を作った。自作イメージ `localhost/offline-ai-stack/rag-api:ver0`（Starlette と uvicorn）が、OpenAI 互換の受け口2本（`GET /v1/models`、`POST /v1/chat/completions`。stream あり・なし）を、内部ネットワークの中だけで待ち受ける。質問ごとに、検索先の解決（`ragstack/targets.py` の `resolve_search_targets`）→ 質問の埋め込み → Weaviate のハイブリッド検索（上位5件）→ プロンプトの組立（`prompts/` の2ファイル）→ Ollama の `/api/chat`（文脈長は `options.num_ctx` で渡す）→ 回答の本文に書かれた資料の番号から出典の行を作って末尾に付ける、の順に動く。思考は本文と分けて受け取り、返さない。Open WebUI は、補助機能6つを止め、CORS を localhost の2つに絞った。版の選び方（公開から2週間以上）を `scripts/lock.sh` に入れ、ingest もロックし直した。`scripts/verify.sh step3` の 3-1〜3-6 が ○、`all` が ○28。分かったこと：①日本語だけの質問では、英語の文書が上位5件に入らないことがある（表の13。ver1.0 の課題）。②リポジトリの勧告は、12 日のあいだに4件増えた（表の14）。照会は、ロックのときだけでなく、合格の前にもやり直す。③GPU をほかのアプリと取り合うと、エラーにならないまま、回答が 90 秒台まで遅くなる。残した課題：下の「分かっている制限」と「後のステップへの申し送り」。人のブラウザでの確認はこれから。
- 計画（2026-12-19 承認）で決まったこと：
  - 文脈長：`rag-api` が LLM を呼ぶたびに、`config.yaml` の `llm.context_length` を `options.num_ctx` として渡す。ollama サービスの定義、compose の `OLLAMA_CONTEXT_LENGTH`、verify 1-4 は変えない。渡すのは LLM の呼び出しだけで、埋め込みには渡さない（ここは Claude の解釈）。
  - API 鍵：`rag-api` は鍵を検査しない（内部ネットワークだけに置く）。compose の `OPENAI_API_KEY` はダミー値のまま。呼び出し元の認証と、転送ヘッダの信頼は ver1.1 の課題。
  - Open WebUI の補助機能：6つとも止める（タイトル、タグ、フォローアップ、検索クエリ、取得クエリ、オートコンプリートの生成）。チャットの題名は最初の質問文になる。
  - CORS：`http://localhost:3000` と `http://127.0.0.1:3000` に絞る。
  - 3-4 は「出典に英語の文書があること」まで確かめる（字義より厳しく読む。「分かりません」だけの回答を通さないため）。モデルの表示名は `local-rag`。会話の履歴は使わず、最後の質問だけで検索・回答する。
  - 受け口の部品は Starlette と uvicorn（FastAPI は採らない。受け口が2本で、依存が増えるため）。自作コードは anyio を直接 import せず、スレッドに回す処理は標準ライブラリの `asyncio.to_thread` で書く。
  - 版の選び方と勧告の扱いは、上の表の8〜10。`scripts/lock.sh` は、実行のたびに全イメージを解決し直す。
- 周回0（2026-12-19）：ねらい＝準備／やったこと＝main からブランチ `step3-qa` を切った。計画の確認の中で決まったこと（表の8〜12、上の「計画で決まったこと」）をこのメモに書いた。コードと検査はまだ変えていない／結果＝—／次＝検証を先に書く。
- 周回1（2026-12-19）：ねらい＝検証を先に書く／やったこと＝`scripts/verify.sh` に `step3`（3-1〜3-6）と、manifest の題名・言語・ページ数を返す補助コマンドを足した。既存の検査の行は変えていない。判定の部分をスクラッチに取り出し、作りものの応答 81 通り（出典なし、英語の回答、無い文書名、範囲外のページ、1個だけの `data:`、`[DONE]` なし、接続先が2件、など）を与えて、通す・落とすが想定どおりになることを確かめた／結果＝`scripts/verify.sh step3` は ○6 ×6（常時検査は ○、3-1〜3-6 は実装前なので ×。1 秒）。作りものの応答では、3-6 が「行頭の箇条書きの記号を落としてコードに写した行」を見逃したので、記号を取り除いてから照らすように直した／次＝最初の観察。
- 周回2（2026-12-19）：ねらい＝計画の「最初の観察」、ロック、イメージ／やったこと＝①実機の Ollama で、思考の分かれ方、`num_ctx` の効き方、`target_vector` の要否を確かめた（下の表の1〜3）。②`scripts/lock.sh` を「実行した時点の14日前を基準日時にして、全イメージを解決し直す」形に書き直し、`images/rag-api/requirements.in` を新しく作り、ingest の PyYAML を 6.0.4 に直してロックした（基準日時 2026-12-04T16:58:44Z）。③`images/rag-api/Containerfile` と compose の `rag-api` サービスを書き、イメージをビルドした／結果＝ロックは計画の見込みと同じ（`rag-api` 25 件、ingest 23 件。ingest で変わったのは idna・protobuf・PyYAML の3件）。全 26 パッケージの公開日時・ライセンス・勧告を照会し、計画の「止まって報告する場合」（見込みに無いパッケージ、表の5・6・7に当たらないライセンス、決めていない勧告）に当たるものは無かった／次＝実装。
- 周回3（2026-12-19）：ねらい＝実装（stream なし → stream → 出典 → compose の反映）／やったこと＝`ragstack/api/`（app、pipeline、search、llm、prompts、citations）、`prompts/` の2ファイル、`ragstack/targets.py` の `resolve_search_targets`、`config.yaml` の2キー（`prompts.user`、`api.model_id`）を作った。開発用の使い捨てコンテナで1問ずつ通したあと、空実行（`podman-compose --dry-run up -d`）で「止めて作り直すのは open-webui だけ」を確かめ、`podman compose up -d` で反映した／結果＝`scripts/verify.sh step3` → ○11 ×1（37 秒）。× は 3-4 で、3 回とも「出典が無い」（上の表の13）。途中で見つけて直したもの：stream の途中で受け手が切断すると、後始末（LLM との接続を閉じる、ログを出す）が実行されなかった → 後始末を、応答の終了時に必ず呼ばれる場所（Starlette の background）に移した／次＝3-4 の原因の観察と、残りの確認。
- 周回4（2026-12-19）：ねらい＝3-4 の原因を観察で確かめる。計画の「まだ確かめられていない事項」の残り（4・6・7・8）と、申し送り（CORS、補助機能）を確かめる／やったこと＝①質問の文面を変えて、検索の順位と回答を比べた（表の13）。②数値だけを聞く質問で、回答が数値と番号だけになり、日本語の文にならない例が 14 回中 4 回あった → システムプロンプトに「日本語の文で答える」の1行を足した（足したあとは 10 回中 0 回）。③使い捨てのコンテナと作りものの設定で、再起動での読み直しと、失敗時の動きを確かめた。④weaviate を1回止めて、起動し直した。⑤ingest のイメージを作り直し、2つのイメージのライセンスとリンク先を調べた。⑥使い捨ての Open WebUI（本物と同じ設定。公開ポートなし、保存先なし）を API から動かした。使い捨てのコンテナは全部消した／結果＝下の表のとおりで、3-4 以外は想定どおり。`scripts/verify.sh step2` → ○16 ×0（14 秒。作り直した ingest のイメージで実行。`Chunk` は 105 件のまま）。`scripts/verify.sh all` → ○27 ×1（50 秒。× は 3-4）。3-4 については、検証・設定・質問を変えていない／次＝表の13の決定を待つ。

- 周回5（2026-12-31）：ねらい＝表の13の決定（A）を受けて 3-4 を通す／やったこと＝`scripts/verify.sh` の 3-4 の質問を替えた（判定は変えていない）。あいだが 12 日空いたので、ロックした 26 件の勧告を照会し直した／結果＝`scripts/verify.sh step3` → ○12 ×0（3 分 26 秒）。`scripts/verify.sh all` → ○28 ×0（72 秒）。1回目が遅かった原因は、Windows 側のほかのアプリによる GPU メモリの不足（下の「そのほかに確かめたこと」）で、スタックの変更によるものではない。勧告の照会で、ロックのあとに公開された4件が見つかった（表の14。止まる条件の6）。決定は A（今の版のまま記録する）。コミットの直前に `scripts/verify.sh all` をもう一度実行して、○28 ×0 を確かめた／次＝人の確認（指示書13.4 の「人」）。

#### 固定した版（ステップ3）

| 部品 | 版 | 備考 |
|---|---|---|
| `rag-api` のイメージ | `localhost/offline-ai-stack/rag-api:ver0` | 200 MB。土台は ingest と同じ（`python:3.12.16-slim-bookworm@sha256:44cf1793…`）。ビルドは約6秒（土台を取得済みの場合）。パッケージ 25 件 |
| ingest のイメージ（作り直し） | `localhost/offline-ai-stack/ingest:ver0` | 207 MB。パッケージ 23 件（3件の版が変わった） |
| ロックの基準日時 | 2026-12-04T16:58:44Z | `scripts/lock.sh` を 2026-12-18T16:58Z に実行した。例外は3行（表の9） |

#### Python パッケージ（2つのイメージのロックの全 26 件。2026-12-19 に照会、12-31 に照会し直した）

- 「決まり」は、表の8（公開から2週間以上）に合うか。「公開」は、その版の最初のファイルが PyPI に置かれた日時。
- ライセンスは、イメージに入った各パッケージのメタデータの値。ステップ3で新しく入ったのは click、starlette、uvicorn の3件（どれも BSD-3-Clause）。表の5の扱い（MIT、BSD、Apache-2.0、PSF-2.0、MIT-0、無改変の MPL-2.0）に当たらないものは無い。
- 直接使うのは、`rag-api` が starlette、uvicorn、weaviate-client、PyYAML、httpx、ingest が pypdfium2、weaviate-client、PyYAML、httpx。残りは間接依存。

| パッケージ | 版 | 公開（UTC） | 決まり | ライセンス | 入るイメージ | リポジトリの勧告（総数） | この版が対象 |
|---|---|---|---|---|---|---|---|
| annotated-types | 0.8.0 | 2026-07-23 20:16 | ○ | MIT | 両方 | 0 | 無し |
| anyio | 4.16.0 | 2026-11-01 11:20 | ○ | MIT | 両方 | 4 | GHSA-g36m-r6gw-cj73（表の10） |
| authlib | 1.9.12 | 2026-12-16 13:43 | 例外（表の9） | BSD-3-Clause | 両方 | 34 → 35（12-31） | 12-19 は無し。12-31 は GHSA-7wgf-r6fq-5h3c（表の14） |
| certifi | 2026.11.20 | 2026-11-20 23:37 | ○ | **MPL-2.0（無改変で使用）** | 両方 | 4 | 無し |
| cffi | 2.1.1 | 2026-08-03 21:19 | ○ | MIT-0 | 両方 | 0 | 無し |
| click | 8.5.1 | 2026-11-06 17:36 | ○ | BSD-3-Clause | rag-api | 0 | 無し |
| cryptography | 51.0.1 | 2026-12-04 04:08 | ○ | Apache-2.0 OR BSD-3-Clause | 両方 | 19 | 無し |
| grpcio | 1.86.1 | 2026-12-14 19:05 | 例外（表の9） | Apache-2.0 | 両方 | 13 | 無し |
| h11 | 0.16.0 | 2025-04-24 03:35 | ○ | MIT | 両方 | 1 | 無し |
| httpcore | 1.0.9 | 2025-04-24 22:06 | ○ | BSD-3-Clause | 両方 | 0 | 無し |
| httpx | 0.28.1 | 2024-12-06 15:37 | ○ | BSD-3-Clause | 両方 | 0 | 無し |
| idna | 3.21 | 2026-12-04 01:41 | ○ | BSD-3-Clause | 両方 | 2 | 無し |
| joserfc | 1.8.0 | 2026-11-03 10:45 | ○ | BSD-3-Clause | 両方 | 12 | 無し |
| packaging | 26.4 | 2026-11-23 21:44 | ○ | Apache-2.0 OR BSD-2-Clause | 両方 | 0 | 無し |
| protobuf | 7.36.2 | 2026-09-17 20:07 | ○ | BSD-3-Clause（メタデータの表記は「3-Clause BSD License」） | 両方 | 7 | 無し |
| pycparser | 3.12 | 2026-10-22 13:40 | ○ | BSD-3-Clause | 両方 | 0 | 無し |
| pydantic | 2.14.4 | 2026-11-19 12:57 | ○ | MIT | 両方 | 8 | 無し |
| pydantic-core | 2.50.5 | 2026-11-19 12:53 | ○ | MIT | 両方 | 8 | 無し |
| pypdfium2 | 5.15.2 | 2026-11-09 15:32 | ○ | 「BSD-3-Clause, Apache-2.0, dependency licenses」（同梱分はステップ2の記録） | ingest | 0 | 無し |
| pyyaml | 6.0.4 | 2026-11-20 23:34 | ○ | MIT | 両方 | 0 | 無し |
| starlette | 1.11.0 | 2026-12-18 15:14 | 例外（表の9） | BSD-3-Clause | rag-api | 11 → 14（12-31） | 12-19 は無し。12-31 は GHSA-r9ph-x68w-rx5r、GHSA-c375-xmjr-3hg8、GHSA-x93w-7jmp-whwp（表の14） |
| typing-extensions | 4.16.0 | 2026-07-02 08:40 | ○ | PSF-2.0 | 両方 | 0 | 無し |
| typing-inspection | 0.4.5 | 2026-11-04 14:13 | ○ | MIT | 両方 | 0 | 無し |
| uvicorn | 0.55.0 | 2026-11-28 13:03 | ○ | BSD-3-Clause | rag-api | 0 | 無し |
| validators | 0.36.0 | 2026-10-11 11:01 | ○ | MIT | 両方 | 0 | 無し |
| weaviate-client | 4.25.1 | 2026-11-30 15:16 | ○ | BSD-3-Clause（メタデータの表記は「BSD 3-clause」） | 両方 | 0 | 無し |

- 照会したのは4か所：PyPI の表示（各版の `vulnerabilities` と、取り下げの印）、OSV（一括の照会）、GitHub の全体データベース（全件を1回で照会）、各パッケージのリポジトリが公開している勧告。前の3つは、26 件とも 0 件で、取り下げられた版も無い。照会が効いていることは、古い版（starlette 1.0.0）で OSV が 10 件、GitHub の全体データベースが 4 件を返すことで確かめた。
- リポジトリの勧告は、25 のリポジトリ（pydantic と pydantic-core は同じ）で合計 115 件。この版が対象のまま残るのは、anyio の1件だけ（表の10で決定済み）。機械的に範囲を比べると対象に見えるものが、ほかに 15 件ある（cryptography 10、certifi・h11・joserfc・pydantic・starlette が各1）。どれも範囲に上限が書かれていない古い勧告で、修正版の番号がこの版以前であることを確かめた。
- 2026-12-31 の照会し直し：変わったのは starlette（勧告が3件増えた）と authlib（1件増えた）の2つで、増えた4件はどれも今の版を対象にしている（表の14で、今の版のまま記録すると決定）。ほかの 24 件は 12-19 と同じ。PyPI の表示、OSV、GitHub の全体データベースは、26 件とも 0 件のまま（対照の starlette 1.0.0 は 10 件と 4 件）。anyio の勧告（表の10）には、まだ修正版が書かれていない（anyio 4.17.0 が 12-29 に公開されている。この勧告を直した版かどうかは確かめていない）。
- 表の14の4件が、ver0 の使い方に当たらないことの裏づけ（2026-12-31。動いている `rag-api` の中を読んだ）：ルートは `/v1/models` と `/v1/chat/completions` の2本だけで、パスにパラメータが無い（`ragstack/api/app.py`）。`starlette.staticfiles` は読み込まれていない。`rag-api` は内部ネットワークの中だけで待ち受けていて、前段でパスによる制限をしていない。weaviate-client が authlib を使うのは OAuth2 のクライアント（`authlib.integrations.httpx_client`。2ファイル）だけで、勧告の対象の `authlib.jose` は読み込まれない。外から受け取った鍵（JWK）を読み込む処理は、自作コードにも weaviate-client にも無い。
- joserfc 1.8.0（両方のイメージ）：authlib の勧告（GHSA-7wgf-r6fq-5h3c）の本文に、同じコードが joserfc にもあり、別に報告したと書かれている。joserfc のリポジトリの勧告（12 件）には、2026-12-31 の時点で載っていない。joserfc は weaviate-client を読み込むときに一緒に読み込まれるが、鍵を読み込む処理を通らないのは authlib と同じ。次のロックのときに、勧告が出ているかを確かめる。
- 「この版が範囲に入りうる」と機械的に出る勧告は、2026-12-31 の時点で 20 件：表の14の4件、anyio の1件（表の10）、範囲の書き方が開いている古い勧告 15 件（certifi 1、cryptography 10、h11 1、joserfc 1、pydantic 1、starlette 1。どれも、修正版が今の版より古い。12-19 に確かめたものと同じ）。
- リンク先（`ldd`。表の6の方針による記録）：コンパイル済みの部分を持つのは、`rag-api` が6つ（grpcio、protobuf、pydantic-core、cryptography、cffi、PyYAML）、ingest がそれに pypdfium2 を足した7つ。リンク先は、どちらのイメージもステップ2と同じ3つ（libc6 2.36-9+deb12u14、libgcc-s1 12.2.0-14+deb12u1、libstdc++6 12.2.0-14+deb12u1）。wheel に同梱された共有ライブラリと、解決できないリンク先は無い。
- 動いている `rag-api`（質問に 20 回以上答えたあとのプロセス）が読み込んでいた共有ライブラリは 53 個で、Debian パッケージにすると8つ（libc6、libgcc-s1、libstdc++6、libssl3、zlib1g、libbz2-1.0、liblzma5、libuuid1）。ステップ2の「リンク先の実行時ライブラリ」の表から libffi8 を除いたもので、新しいものは無い。`readline`・`dbm` 系のモジュールは読み込まれていない。

#### 計画の「まだ確かめられていない事項」の結果（ステップ3）

| # | 事項 | 結果 |
|---|---|---|
| 1 | 思考が `message.thinking` に分かれて届くか | 分かれて届く（Ollama 0.40.22）。stream なしでは、`message` の項目が `content`・`role`・`thinking` の3つ。stream では 111 行のうち 108 行が思考、2 行が本文で、本文に思考は混ざらなかった。モデルが載っていない状態からの最初の呼び出しは 55 秒（うち読み込み 11 秒）、載っていれば1秒未満 |
| 2 | `num_ctx` が効くか。同じ値なら読み込み直しが起きないか | 効く。同じ値（16384）なら `load_duration` は 0 秒で、`ollama run` と交互に呼んでも読み込み直しは起きなかった。8192 を渡すと読み込み直しが起き（20.7 秒）、`ollama ps` の CONTEXT が 8192 になった。16384 に戻すと、もう一度読み込み直し（6.2 秒）。`options` を渡さない呼び出しは、サーバ側の値（16384）のままで、読み込み直しは無い。確認のあと 16384 に戻した |
| 3 | `target_vector="default"` が要るか | 要らない。渡しても渡さなくても、同じ結果が返った。渡していない |
| 4 | LLM が番号の引用に従うか。1問の所要時間 | 従う。`rag-api` のログに残った 56 問のうち、出典が1件以上付いたのは 45 問（1件 36、2件 5、3件 4）。0件の 11 問は、どれも「資料からは分からない」という回答（表の13の質問が 9 回、題材に無いことを聞いた質問が 2 回）。番号の書き方は `[1]`、`[1][2]`、`[1, 2]` の3通りが出た。所要時間は、最小 1.5 秒、中央値 3.2 秒、90% 点 9.2 秒、最大 15.7 秒（思考の長さで変わる。思考は 616〜4,421 字、本文は 16〜233 字）。埋め込みは 0.02 秒（読み込みがあると 3〜5 秒）、検索は 0.02 秒 |
| 5 | `podman compose up -d` で作り直されるのが open-webui だけか | open-webui だけ。podman-compose 1.6.0 は、サービスごとの設定のハッシュ（ラベル `io.podman.compose.config-hash`）を比べて、変わったサービスだけを止めて作り直す。空実行は `--verbose --dry-run` で読める（`--dry-run` だけだと何も表示されない）。反映のあとも、ollama と weaviate の作成日時は 2026-12-16 のまま |
| 6 | `config.yaml`・`prompts/` を直したあと、再起動で読み直されるか | 読み直される。作りものの設定で、①同じファイルに上書き、②別のファイルを作って置き換え、の2通りを試した。どちらも、再起動しないと古い値のままで、`podman restart` のあとに新しい値になった。プロンプトの書き換えも、再起動のあとの回答に反映された。置き場の無い枠、無いファイルを指定すると、起動時に1行のエラーを出して終了コード1で終わる |
| 7 | 起動順に依存しないか | 依存しない。weaviate を止めて質問 → 3 回試したあと（4.1 秒）、HTTP 503 と日本語の文言が返る。weaviate を起動し直すと（準備完了まで 1.5 秒）、`rag-api` を再起動しなくても回答が返った。Ollama に届かない設定でも、同じく 503（4.1 秒）。Ollama に無いモデル名のときは、やり直さずに 502。どれも stream の指定によらず、HTTP のエラーで返る |
| 8 | stream の間もほかの要求に応答できるか。切断したら生成が止まるか | 応答できる（7.5 秒の stream の間に `GET /v1/models` を 36 回送り、最大 0.002 秒）。思考の途中で切断すると、`rag-api` は次の送信（最長1秒後）で切断に気づいて LLM との接続を閉じ、Ollama のログに `cancel task` が出て、GPU の使用率が2秒以内に 2% まで下がった。そのあとの質問にも、ふつうに答えた |

#### そのほかに確かめたこと（ステップ3）

- **VRAM**：LLM（文脈長 16384）と埋め込みモデルが同時に載った状態で、13,457 MiB／16,303 MiB。質問を繰り返しても、どちらも載ったままだった。
- **GPU メモリが足りないときの遅さ**（2026-12-31）：検証が 3 分 26 秒かかった（12-19 は 37 秒）。Ollama を直接呼んで内訳を測ると、プロンプトの処理が 2,180 トークンで 58.8 秒（37 トークン/秒）、生成は 64 トークンで 0.5 秒（120〜170 トークン/秒）だった。処理中の GPU は、使用率 99%、電力 75〜80 W。Windows の性能カウンタでは、GPU の専用メモリが 15,109 MiB（上限 16,303 MiB）、共有メモリが 2,107 MiB で、このうち WSL の分（Ollama）は専用 9,228 MiB、共有 1,510 MiB。Windows 側のほかのアプリが専用メモリを数 GB 使っており、Ollama の分の一部が共有メモリ（主記憶）に押し出されていた。Ollama の読み込み時の割り当て（ログ）は 12-18 と同じで、ドライバの版は 610.88。同じ質問をもう一度送ると速い（Ollama が、前の呼び出しの計算結果を使い回すため）。VRAM の使用量の推移：モデルなしで 2,111 MiB（12-16）、2つ載せて 12,411 MiB（12-16）、13,457 MiB（12-19）、約 15,400 MiB（12-31）。
- **CORS**：`Origin` が `http://localhost:3000` か `http://127.0.0.1:3000` の要求にだけ、許可のヘッダ（`access-control-allow-origin`）が返る。ほかの `Origin`（別のホスト名、別のポート）には返らず、事前確認（`OPTIONS`）は HTTP 400 になる。起動ログから、`CORS_ALLOW_ORIGIN` が `*` であるという警告が消えた。
- **Open WebUI との連携**（使い捨ての Open WebUI を、API から動かした）：最初のサインアップで管理者になる。モデルの一覧は `local-rag` の1件だけ（0.02 秒）。`/api/chat/completions` に質問すると、stream ありでも、なしでも、出典つきの回答が返る。思考の印（`<think` など）は無く、stream なしの `message` の項目は `content` と `role` だけ。補助機能の受け口（`/api/v1/system_model/` の title・tags・follow_up・queries の2種・auto）は、6つとも「無効」と返り、`rag-api` への `POST` は、質問2回ぶんの2行だけ増えた。
- **stream の途中に送る行**：思考の間、1秒ごとに SSE のコメント行（`: keep-alive`）を送っている。Open WebUI v0.14.0 は、画面からの質問では `data:` で始まらない行を読み飛ばす（`utils/middleware.py` で確認）。API から直接呼んだ場合は、そのまま呼び出し元に届く。
- **6つの設定で止まらない補助機能**：`/api/v1/system_model/` には、ほかに image_prompt、emoji、moa の受け口がある。ふつうのチャットでは呼ばれない（画像生成、通話、複数モデルの回答の統合のときに使われる）。止める設定は調べていない。
- **検索結果が0件のとき**：台帳（`projects`）を、チャンクの無い区分（`common`）だけにした設定で試した。検索は 0 件になり（区分での絞り込みが効いている）、stream ありでも、なしでも、「資料からは分からない」という回答が出典なしで返った。
- **誤った要求**：無いモデル名は 404、質問が空・`messages` なし・JSON でない本文・フォームは 400、無い URL は 404、メソッド違いは 405。どれも OpenAI 形式の JSON で、文言は日本語。
- **停止にかかる時間**：何もしていない `rag-api` の `podman restart` は 0.6 秒。起動してから1〜2秒以内に止めようとすると、10 秒かかる（podman が SIGTERM のあと 10 秒待って SIGKILL する。推定：起動の途中は、まだ終了の合図を受け取る準備ができていない）。回答の途中で止めた場合は測っていない。
- **再現しなかった遅れ**：compose に反映する前、開発用の使い捨てコンテナを起動・再起動した直後に、open-webui コンテナからの最初の名前解決が 10 秒かかることが 3 回あった（2回目からは 0.00 秒）。反映のあとに、条件を変えて 14 回試したが、再現しなかった（0.002 秒）。原因は分かっていない（podman 4.9.3、aardvark-dns 1.4.0）。`scripts/verify.sh` の 3-1 は、応答を最大 60 秒待つので影響を受けない。

#### 計画から変えた点（ステップ3）

| # | 変えた点 | 理由 |
|---|---|---|
| 1 | 3-3 に「本文の断片が、同時に届いていないこと」の判定を足した（最初の断片と最後の断片の到着の差が 0.005 秒以上）。**しきい値は、検証を書いたとき（周回1）に 0.2 秒と置き、実装のあとで 0.005 秒に下げた** | 計画の判定（`data:` が2個以上）だけだと、全部をためてから一度に送る実装でも通る（厳しくする方向の追加）。下げた理由：LLM の生成が速く、130 字の本文（断片 72 個）が 0.33 秒で届いた。短い回答だと 0.2 秒を切り、正しく流していても × になる。まとめて送った場合は、1ミリ秒以内に全部が届く。作りものの応答（差が 0 秒、0.003 秒、0.03 秒）で、落とす・落とす・通すになることを確かめた。計画の判定は変えていない |
| 2 | 3-6 は、行頭の箇条書きの記号（`-`、`#`、`1.` など）を取り除いてから、ほかのファイルと照らす | 記号だけを落としてコードに写した行を見逃したため（周回1。厳しくする方向の変更） |
| 3 | `scripts/lock.sh` は、期限を過ぎた例外の行を、知らせたうえで使わない（計画では「知らせる」だけ）。共有するパッケージの版がイメージの間で違ったら、警告を出す | 期限を過ぎた例外が黙って効き続けるのを防ぐ。版の食い違いは、片方だけロックし直したときに起きうる |
| 4 | stream で、思考の間に1秒ごとのコメント行（`: keep-alive`）を送る | 計画に無かった。Starlette は、受け手の切断を、次に何かを送るときにしか生成の側へ伝えない。思考の間は送るものが無いので、切断しても生成が最後まで続いてしまう。画面には何も出ない（計画の「思考の間は画面に何も出ない」は変わらない） |
| 5 | システムプロンプトに「主語と述語のそろった日本語の文で答える」の1行を足し、「質問の繰り返しは書かない」を外した | 数値だけを聞く質問で、回答が数値と番号だけになる例があった（指示書2章-9「回答は常に日本語」に反する）。ねらいは形を整えることで、点数を上げるための調整ではない |
| 6 | 出典の番号は、`[1-3]` のような範囲と、全角の括弧・数字も拾う。渡した資料に無い番号は捨てる | 計画には `[1]`〜`[k]` としか書いていなかった。拾い損ねると、出典が付かない。作りものの回答 19 通りで確かめた |
| 7 | 要求に `model` が無いときは受け付ける。あって、`api.model_id` と違うときは 404 | 計画に書いていなかった |
| 8 | LLM の呼び出しをやり直すのは、つながらないときと、HTTP 500 番台のときだけ。400 番台（無いモデル名など）は、やり直さずに 502 を返す | 待っても直らない誤りで、時間を使わないため |
| 9 | 計画に無いファイル：`ragstack/api/__init__.py` | Python のパッケージとして動かすために要る |
| 10 | 計画に無い確認：使い捨ての Open WebUI を起動して、API から動かした（本物の `data/open-webui` には触れていない） | 人のブラウザでの確認の前に、Open WebUI との連携（モデルの一覧、stream の受け渡し、補助機能の停止）を確かめるため |
| 11 | 3-4 の検証用の質問を替えた（計画：日本語だけの文面 → 原文の表記 DOD・FY2025・FY2023 を含み、前の年度との比較も聞く文面）。判定は計画のまま | 表の13（人の決定）。計画の文面では、答えのある英語のチャンクが上位5件に入らない。比較も聞く形にしたのは、回答が1文だけだと、日本語の判定（ひらがな 10 字以上）の境目に来るため（原文の表記を足しただけの文面でも、プロンプトを直したあとは 10 回中 10 回通ったが、余裕が小さい） |
| 12 | 計画に無い確認：合格の前に、ロックした全件の勧告を照会し直した（2026-12-31） | 最初の照会（12-19）から 12 日たったため。4件が新しく見つかった（表の14） |

#### 分かっている制限（ステップ3）

- 会話の履歴を使わない（計画で決めたとおり）。思考の間は画面に何も出ない。管理画面で変えた設定は、再起動で戻る。
- 題材の本文に、もとから `[1]` のような番号（文献の番号など）があり、LLM がそれを回答に写すと、資料の番号として拾ってしまう。見分ける手段は入れていない。ステップ5の評価で、出典の当たり外れとして表れる。
- stream なしの要求は、受け手が途中で切断しても、生成が最後まで続く（Open WebUI の画面からの質問は stream ありなので、当たらない）。
- 日本語だけの質問では、英語の文書のチャンクが上位に入らないことがある（表の13）。

#### 後のステップへの申し送り（ステップ3から）

- **勧告の照会の時期**：ロックのときだけでなく、各ステップの合格の前にも、ロックの全件を照会し直す（ステップ3では、12 日のあいだに4件増えた。表の14）。決まりとして書くかどうかは、表の11。
- **ロックをやり直すとき → 2026-12-31 に、ステップ4の最初でやり直した（表の14 の変更。結果と、次のロックへの申し送りは、下の「ステップ4」）。以下は、そのときまでの申し送り（①〜④は済み）**：①表の14の4件を直した版（starlette 1.11.2 以降、authlib 1.10.0 以降）が、2027-01-04 から表の8の決まりに合う。その日以降にロックすれば、例外なしで入る。②`scripts/lock.sh` の例外の3行は消す（grpcio は 2026-12-29、authlib は 12-31、starlette は 2027-01-02 で期限が来る。過ぎた行は、実行時に知らせて使わない）。③ほかの版も動く。2026-12-31 の時点で、決まりに合う新しい版があるのは、uvicorn（0.58.0）、PyYAML（6.0.5）、idna（3.22）、protobuf（7.37.0）。uvicorn は3つ先の版になるので、起動の引数と、stream・切断の動き（上の表の8）を確かめ直す。④anyio は、GHSA-g36m-r6gw-cj73 の修正版が出て2週間たったら上げる（表の10。4.17.0 が 12-29 に公開されている。修正版かどうかを確かめる）。ロックのあとは、全件を4か所（PyPI、OSV、GitHub の全体データベース、各リポジトリの勧告）で照会して、このメモに書く。`requirements.in` に直接書く版は、その時点で決まりに合う最新にし、版が変わったら、その版のドキュメントを読み直す。
- **ステップ4（トレース）**：①`trace_id` を応答に入れる。いまの応答の `id`（`chatcmpl-` で始まる。要求ごとに一意）を使うか、別に持つかを決める。②利用者のID は、ヘッダ `X-OpenWebUI-User-Id` から受け取って、検索先の解決に渡すところまで作ってある（ログには出していない）。③思考は、LLM の応答から分けて受け取っているが、いまは字数を数えるだけで捨てている。④`./traces` を `rag-api` に、書き込みできる形でマウントする（compose の変更が要る。`rag-api` だけが作り直される見込み）。⑤stream が途中で切断されたときも1行を残すかどうかを決める（後始末の場所はある）。
- **ステップ5（評価）**：①LLM の呼び出しに、温度と乱数の種を渡していない（モデルの既定）。同じ質問でも回答が変わる。評価で固定するかを決める。②採点役が OpenAI 互換の経路で Ollama を呼ぶ場合、文脈長はサーバ側の値（compose の `OLLAMA_CONTEXT_LENGTH`）が効く。③表の13の事実（日本語だけの質問で、英語の文書が上位に入らない）は、評価で失敗した質問として表れる見込み。指示書11章のとおり、ver1.x の課題一覧に残す。④2つのモデルが載った状態の VRAM の空きは、約 2.8 GB。
- **ステップ6（差し替え）**：文脈長の違う LLM に替えるときは、`config.yaml` に加えて compose の `OLLAMA_CONTEXT_LENGTH` も直すことになり、6-3（未コミットの変更が `config.yaml` だけ）と当たる。その時点で相談する。`config.yaml` を変えたあとは `podman restart rag-api` が要る。
- **ステップ7・8**：部品一覧に、`rag-api` のイメージのパッケージ 25 件（上の表）とリンク先を載せる。各部品の勧告も照会する。バンドルに `rag-api` のイメージを入れる。手順書には、上の「手順書に書く項目」に足した8行を移す。
- **ver1.0**：質問の英訳の併用（表の13）。会話の履歴を使った検索。
- **ver1.1**：`rag-api` は、呼び出し元を確かめていない（鍵を検査しない。内部ネットワークの中からなら、誰でも呼べる）。利用者のID も、ヘッダの値をそのまま信じている。呼び出し元の認証と、署名つきの利用者情報（Open WebUI には JWT で渡す設定がある）を検討する。モデルごとの利用の制限も、いまは無い。

### ステップ4

- まとめ：前半でロックをやり直し（勧告の修正版3つ。コミット b507233）、後半でトレースを作った。`rag-api` は、質問として受け付けた要求を、終わり方（成功・失敗・切断）によらず `traces/YYYY-MM-DD.jsonl` に1行ずつ残し、応答とログに `trace_id` を入れる。書き出し先を決めて追記するのは `ragstack/trace.py` の `write_trace` の1箇所。`scripts/trace.sh show <trace_id>` で1件、`scripts/trace.sh list` で一覧を見る。`scripts/verify.sh step4` は実装のあと1回目で通り、`scripts/verify.sh all` は ○34 ×0（2026-12-31）。完了報告で人に決めてほしいとした2件（表の 20・21）は、2026-12-31 に、どちらも「このまま」と決まった。
- 計画（2026-12-31 承認）で決まったこと：
  - 前半でロックをやり直す（表の14）。例外にするのは、勧告の修正版の3つ（starlette 1.11.2、authlib 1.10.0、anyio 4.17.0）。ステップ1〜3の検査が通ることを確かめてから、トレースの実装に入る。
  - トレースは `traces/YYYY-MM-DD.jsonl` に、1要求1行で書く。項目は、指示書5.3 の 10 項目に `result`・`error`・`stream`・`sources` を足す（表の16）。時刻は日本時間（表の15）。
  - `trace_id` は、要求ごとの UUID（16進 32 桁）。応答の最上位（stream では `data:` の JSON すべて）に入れ、応答の `id` は `chatcmpl-` に同じ値を続けたものにする（ステップ3の申し送り①への答え）。
  - 書き出し先を決めて追記するのは、`ragstack/trace.py` の関数1つだけにする（指示書5.3）。読む側と、表示のコマンド（`scripts/trace.sh` の `show`・`list`）も同じファイルに置く。
  - compose で変えるのは `rag-api` だけ（`TZ` と `./traces` のマウント）。open-webui は変えない（`ENABLE_FORWARD_USER_INFO_HEADERS` は設定済み。`compose.yaml` と、動いているコンテナの環境変数で確かめた）。`rag-api` 以外が作り直される見込みが出たら、実行せずに止まる。
  - 「1問につき1回」は、検査 ID を足さずに、使い捨ての Open WebUI と、人のブラウザでの確認で、トレースの件数として確かめる。
  - 所要時間の扱いは、表の19。
- 周回0（2026-12-31）：ねらい＝準備／やったこと＝main（78eaa1f）からブランチ `step4-trace` を切った。計画の確認で決まったこと（表の 10〜12・14 の結果、表の 15〜19、上の「計画で決まったこと」）をこのメモに書いた。コードと検査は、まだ変えていない／結果＝—／次＝ロックのやり直し。
- 周回1（2026-12-31）：ねらい＝ロックのやり直しと、ステップ1〜3の確かめ直し／やったこと＝`scripts/lock.sh` の例外を3行とも入れ替え、`requirements.in` の直接の指定を、決まりに合う最新に直して（starlette 1.11.2、uvicorn 0.58.0、PyYAML 6.0.5）、ロックした。全 26 件の勧告を4か所で照会した。2つのイメージを作り直して、ライセンスとリンク先を調べた。空実行で確かめてから `rag-api` だけを作り直し、stream と切断の動きを確かめ直した／結果＝ロックは計画の見込みと同じ（変わったのは7件。`rag-api` 25 件、ingest 23 件のまま。新しいパッケージは無い）。ロックした版を対象にする勧告は無い。ライセンスとリンク先は前と同じ。stream・切断・再起動の動きは前と同じ（下の表）。`scripts/verify.sh all` → ○28 ×0 －0（58 秒。GPU メモリを取り合っている状態）／次＝検証を先に書く。
- 周回2（2026-12-31）：ねらい＝検証を先に書く／やったこと＝`scripts/verify.sh` に `step4`（4-1〜4-6）を足した。既存の検査の行は変えていない（`rag-api` に要求を送る補助に、ヘッダを付ける任意の引数と、環境変数が設定されているかだけを返すコマンドを足した）。質問は 3-2 のものを使い回し、stream なし・ありで1回ずつ送る。要求ごとに、その要求だけの利用者の値をヘッダに付ける。判定の部分をスクラッチに取り出し、作りものの入力 96 通り（項目の欠け、同じ ID が2行、別の日のファイル、別の利用者、登録と違う本文、範囲外のページ、秒とミリ秒の取り違え、UTC の時刻、JWT 化の設定、表示の欠け、など）で、通す・落とすが想定どおりになることを確かめた／結果＝`scripts/verify.sh step4` → ○6 ×6（常時検査は ○、4-1〜4-6 は実装前なので ×。95 秒。GPU メモリを取り合っている状態）／次＝実装。
- 周回3（2026-12-31）：ねらい＝実装／やったこと＝`ragstack/trace.py`（新規。書き出し先を決めて追記する `write_trace`、中身の形を決める `make_record`、読む側、表示のコマンド）、`ragstack/api/app.py`（要求1件分の記録 `_Run`。後始末を stream あり・なしで1つにして、ログとトレースを1回だけ書く）、`ragstack/api/pipeline.py`（実行時設定の控え、思考と出典を呼び出し側へ）、`ragstack/api/citations.py`（出典にしたチャンクを返す）、`compose.yaml`（`rag-api` に `TZ` と `./traces`）、`scripts/trace.sh`（新規）。使い捨てのコンテナ（ネットワークなし。検索と LLM を作りものに差し替え、トレースの置き場はスクラッチ）で 80 項目を確かめた：成功・失敗・本文なし・想定外のエラー・切断（思考の途中、応答が始まる前）のどれでも1要求1行、同時 8 件で行が混ざらない、置き場に書けなくなっても回答は返る、置き場が無い・読み取り専用なら起動時に1行のエラーで終わる／結果＝80 項目とも想定どおり／次＝compose に反映して `scripts/verify.sh step4`。
- 周回4（2026-12-31）：ねらい＝反映と検証／やったこと＝`podman compose build rag-api`（イメージ `b81ce7437c25`）。空実行（`--verbose --dry-run up -d`）で、止めて作り直すのが `rag-api` だけであることを確かめてから `podman compose up -d`。`rag-api` は `7d6b815fa7ef` → `a0a324286383`（2026-12-31 06:04:18 作成）。ollama `f93d75d0ed31`・weaviate `90333ef87938`・open-webui `fc5958be0bbd` は、ID も作成日時も前のまま。`traces/` は podman-compose が作った（所有者はホストの実行ユーザー、755）／結果＝`scripts/verify.sh step4` → ○12 ×0（1回目で通った。38 秒）。`scripts/verify.sh all` → ○34 ×0（75 秒）。どちらも GPU メモリを取り合っている状態／次＝計画8章の残りと5章。
- 周回5（2026-12-31）：ねらい＝計画8章の残り・5章・勧告の照会し直し・README／やったこと＝①実機で、思考の途中の切断、LLM の応答が始まる前の切断、同時の4件、Weaviate を止めたときの失敗を送り、どれもトレースとログが1要求1行になることを見た（下の「実機で確かめたこと」）。②使い捨ての Open WebUI から、ブラウザと同じ形で2問送り、トレースが2行・`POST` のログが2行であることを見た。③見直しで2点を直した（トレースの追記を、ためずに1行そのまま書く形にした。トレースを書けなかったときは、原因によらずログに1行出して回答を返す）。開発用の 80 項目を通し直し、`rag-api` のイメージを作り直して（`b6a8a61cc5e1`）、空実行で確かめてから `rag-api` だけを作り直した（`a0a324286383` → `97d97f6f4ab0`。ほかの3つは、ID も作成日時も前のまま）。README の手順どおり、ingest のイメージも作り直した（`dcf634cf6b34`）。④勧告を4か所で照会し直した（06:18。該当なし）。⑤README に「トレース」の節を足した／結果＝`scripts/verify.sh all` → ○34 ×0（06:22 に 80 秒、コミットの直前の 06:25 に 70 秒。どちらも GPU メモリを取り合っている状態）／次＝コミットして報告し、止まる。
- 合格の報告のあと（2026-12-31）：ねらい＝人の決定の記録／やったこと＝表の 20・21 に、決定（どちらも「このまま」）を書いた。表の20 の「止める前に、処理中の質問が無いことを確かめる」を、「手順書に書く項目」の「rag-api を止めるとき」に入れた（止める操作と 10 秒の出どころを、コンテナの設定・podman-compose のソース・空実行の記録で確かめて書いた）。表の21 の「持ち込み先で、トレースを読める人を絞る」を、ver1.1（ログ分離）の課題として申し送りに書いた。あわせて、表の21 の「同じホストのほかの利用者も読める」を確かめ直して訂正した（置き場まで辿れる場合に限る。開発機は、ホームディレクトリが 750 で、ほかの利用者からは辿れない）。コード・検査・README は変えていない／結果＝`scripts/verify.sh all` → ○34 ×0（18:57。205 秒。モデルが GPU から降りた状態から始め、3-2 が 75 秒、3-4 が 57 秒かかった。どの項目も1回目で通った。GPU メモリを取り合っている状態）／次＝人の確認と承認を待つ。

#### 固定した版（ステップ4）

| 部品 | 版 | 備考 |
|---|---|---|
| ロックの基準日時 | 2026-12-16T20:22:12Z | `scripts/lock.sh` を 2026-12-30T20:22Z（日本時間 12-31 05:22）に実行した。例外は3行（下の表の「例外」） |
| `rag-api` のイメージ（作り直し） | `localhost/offline-ai-stack/rag-api:ver0` | 201 MB。パッケージ 25 件（7件の版が変わった）。ビルドは約6秒。ID は `b6a8a61cc5e1`（トレースの実装を入れた最後のもの。周回1の時点は `ae1b95655e02`、周回4は `b81ce7437c25`） |
| ingest のイメージ（作り直し） | `localhost/offline-ai-stack/ingest:ver0` | 208 MB。パッケージ 23 件（5件の版が変わった）。ID は `dcf634cf6b34`（`ragstack/` を変えたので、周回5で作り直した。取り込みのコードは変えていない。周回1の時点は `bca8fef3b8a6`） |

- コンテナイメージ（ollama、Weaviate、Open WebUI、土台の python）は変えていない。
- トレースの実装で足したパッケージ・イメージ・モデルは無い（`ragstack/trace.py` は標準ライブラリだけ）。新しく使い始めたのは、土台のイメージに入っている tzdata 2026f-0+deb12u1（時刻を日本時間にするため。Debian の copyright では public-domain）。
- `scripts/lock.sh` の例外の3行が要らなくなる日：starlette は 2027-01-03、authlib は 01-05、anyio は 01-13（その日以降にロックすると、例外なしで同じ版以上が選ばれる。過ぎた行は、実行時に知らせて使わない）。

#### Python パッケージ（2つのイメージのロックの全 26 件。2026-12-31 05:25〜05:33 に照会、06:18 に照会し直した）

- 列の意味は、ステップ3の表と同じ。「決まり」が「例外」のものは、`docs/loop.md` 8章の「勧告の修正版」。版の列のかっこは、ステップ3のロックでの版。
- ライセンスは、作り直したイメージに入った各パッケージのメタデータの値（ネットワークなしのコンテナで読んだ）。26 件とも、前の版と同じ。表記が変わったのは protobuf だけ（「3-Clause BSD License」→「BSD-3-Clause」）。表の5の扱いに当たらないものは無い。

| パッケージ | 版 | 公開（UTC） | 決まり | ライセンス | 入るイメージ | リポジトリの勧告（総数） | この版が対象 |
|---|---|---|---|---|---|---|---|
| annotated-types | 0.8.0 | 2026-07-23 20:16 | ○ | MIT | 両方 | 0 | 無し |
| anyio | 4.17.0（← 4.16.0） | 2026-12-29 22:16 | 例外（GHSA-g36m-r6gw-cj73 の修正版。表の10） | MIT | 両方 | 4 | 無し |
| authlib | 1.10.0（← 1.9.12） | 2026-12-21 21:01 | 例外（GHSA-7wgf-r6fq-5h3c の修正版。表の14） | BSD-3-Clause | 両方 | 35 | 無し |
| certifi | 2026.11.20 | 2026-11-20 23:37 | ○ | **MPL-2.0（無改変で使用）** | 両方 | 4 | 無し |
| cffi | 2.1.1 | 2026-08-03 21:19 | ○ | MIT-0 | 両方 | 0 | 無し |
| click | 8.5.1 | 2026-11-06 17:36 | ○ | BSD-3-Clause | rag-api | 0 | 無し |
| cryptography | 51.0.1 | 2026-12-04 04:08 | ○ | Apache-2.0 OR BSD-3-Clause | 両方 | 19 | 無し |
| grpcio | 1.86.1 | 2026-12-14 19:05 | ○（2週間が過ぎた。前は例外） | Apache-2.0 | 両方 | 13 | 無し |
| h11 | 0.16.0 | 2025-04-24 03:35 | ○ | MIT | 両方 | 1 | 無し |
| httpcore | 1.0.9 | 2025-04-24 22:06 | ○ | BSD-3-Clause | 両方 | 0 | 無し |
| httpx | 0.28.1 | 2024-12-06 15:37 | ○ | BSD-3-Clause | 両方 | 0 | 無し |
| idna | 3.22（← 3.21） | 2026-12-10 23:00 | ○ | BSD-3-Clause | 両方 | 2 | 無し |
| joserfc | 1.8.0 | 2026-11-03 10:45 | ○ | BSD-3-Clause | 両方 | 12 | 無し |
| packaging | 26.4 | 2026-11-23 21:44 | ○ | Apache-2.0 OR BSD-2-Clause | 両方 | 0 | 無し |
| protobuf | 7.37.0（← 7.36.2） | 2026-12-09 16:24 | ○ | BSD-3-Clause | 両方 | 7 | 無し |
| pycparser | 3.12 | 2026-10-22 13:40 | ○ | BSD-3-Clause | 両方 | 0 | 無し |
| pydantic | 2.14.4 | 2026-11-19 12:57 | ○ | MIT | 両方 | 8 | 無し |
| pydantic-core | 2.50.5 | 2026-11-19 12:53 | ○ | MIT | 両方 | 8 | 無し |
| pypdfium2 | 5.15.2 | 2026-11-09 15:32 | ○ | 「BSD-3-Clause, Apache-2.0, dependency licenses」（同梱分はステップ2の記録） | ingest | 0 | 無し |
| pyyaml | 6.0.5（← 6.0.4） | 2026-12-15 00:31 | ○ | MIT | 両方 | 0 | 無し |
| starlette | 1.11.2（← 1.11.0） | 2026-12-19 14:19 | 例外（GHSA-r9ph-x68w-rx5r・GHSA-c375-xmjr-3hg8・GHSA-x93w-7jmp-whwp の修正版。表の14） | BSD-3-Clause | rag-api | 14 | 無し |
| typing-extensions | 4.16.0 | 2026-07-02 08:40 | ○ | PSF-2.0 | 両方 | 0 | 無し |
| typing-inspection | 0.4.5 | 2026-11-04 14:13 | ○ | MIT | 両方 | 0 | 無し |
| uvicorn | 0.58.0（← 0.55.0） | 2026-12-16 10:15 | ○ | BSD-3-Clause | rag-api | 0 | 無し |
| validators | 0.36.0 | 2026-10-11 11:01 | ○ | MIT | 両方 | 0 | 無し |
| weaviate-client | 4.25.1 | 2026-11-30 15:16 | ○ | BSD-3-Clause（メタデータの表記は「BSD 3-clause」） | 両方 | 0 | 無し |

- 照会した4か所と結果：PyPI の表示（各版の `vulnerabilities` と、取り下げの印）、OSV（一括の照会）、GitHub の全体データベースは、26 件とも 0 件で、取り下げられた版も無い。照会が効いていることは、古い版（starlette 1.0.0）で OSV が 10 件、GitHub の全体データベースが 4 件を返すことで確かめた。
- 各リポジトリの勧告は、25 のリポジトリで合計 119 件（2026-12-31 のステップ3の照会と同じ数）。機械的な範囲の比較だけに頼らず、生のデータを保存して、全件の範囲と修正版を目で読んだ。**ロックした版を対象にするものは無い。** 内訳：①表の14の4件と anyio の1件（表の10）は、範囲の上限がロックした版より下になった（starlette は `< 1.11.2` と `< 1.11.1`、authlib は `< 1.10.0`、anyio は `<= 4.16.0`）。②範囲に上限が書かれていない古い勧告は、どれも修正版がロックした版以前（一番近いのは cryptography の 50.0.0 と certifi の 2026.10.18）。③pip のパッケージとして書かれていない勧告が 22 件ある（生態系の欄が空のもの、ほかの言語向けのもの、別のパッケージのもの。grpc 10、protobuf 6、cryptography 4、authlib 2）。Python に関わりうるものは、どれも修正版がロックした版以前（grpc の GHSA-35hf-jj6v-x87p と GHSA-789x-2j29-32jg は、修正版が 1.86.1 で、ロックした版と同じ）。
- joserfc 1.8.0：リポジトリの勧告は 12 件のまま（最新は 2026-11-03 公開）。authlib の勧告（GHSA-7wgf-r6fq-5h3c）の本文が触れていた、joserfc の同じコードについての勧告は、まだ公開されていない。合格の報告の前の照会で、もう一度見る。
- anyio：GHSA-g36m-r6gw-cj73 の「修正版」の欄は、空のまま。4.17.0 の変更履歴にある別の修正（UNIX ソケットの `local_mode`）の勧告 GHSA-rj4j-hmqp-rh3q は、まだ公開されていない（リポジトリの勧告と GitHub の全体データベースの、どちらの API も HTTP 404）。`rag-api` と ingest は、UNIX ソケットを使わない。
- **合格の報告の前の照会し直し（2026-12-31 06:18。`docs/loop.md` 8章）**：ロックの 26 件は、05:25 の照会のときと同じ版。PyPI の表示は 26 件とも 0 件で、取り下げも無い。OSV は 0 件、GitHub の全体データベースは 0 件（対照の starlette 1.0.0 は、OSV 10 件、全体データベース 4 件）。各リポジトリの勧告は、25 のリポジトリで 119 件。生のデータを保存し直して 05:32 の保存と比べ、増えた・消えた・変わった勧告は 0 件だった（勧告の番号、状態、更新日時、対象の範囲、修正版を比べた）。05:32 に全件を読んだ結果（ロックした版を対象にするものは無い）が、そのまま当てはまる。joserfc は 12 件のまま（同じコードについての勧告は、まだ公開されていない）。anyio の GHSA-rj4j-hmqp-rh3q は、まだ公開されていない（404）。GHSA-g36m-r6gw-cj73 の「修正版」の欄は、空のまま。
- リンク先（`ldd`）：コンパイル済みの部分を持つパッケージは前と同じ（`rag-api` が6つ、ingest が7つ）。リンク先も前と同じ3つ（libc6 2.36-9+deb12u14、libgcc-s1 12.2.0-14+deb12u1、libstdc++6 12.2.0-14+deb12u1）。wheel に同梱された共有ライブラリと、解決できないリンク先は無い。

#### stream と切断の確かめ直し（計画の 1.4。2026-12-31）

- 判定は動きで行った（表の19）。秒数は参考で、**どれも GPU メモリを取り合っている状態**での値（モデルを載せる前から、ほかのアプリが 4,811 MiB を使っていた。2つのモデルを載せて 14,081 MiB／16,303 MiB）。このときは、ステップ3で見たプロンプトの処理の遅れ（1問に約1分）は出なかった。
- 対象は、anyio 4.17.0・uvicorn 0.58.0・starlette 1.11.2 の `rag-api`。コードは変えていない。

| 項目 | 判定（動き） | 実測（参考。GPU メモリを取り合っている状態） |
|---|---|---|
| 起動 | 前と同じ | 起動の引数は同じ（`uvicorn ragstack.api.app:app --host 0.0.0.0 --port 8000`）。HTTP の実装は h11、ループは asyncio（uvicorn 0.58.0 が先に探す zttp・zuvloop と、httptools・uvloop は、イメージに入っていない） |
| ほかの要求が待たされない | 前と同じ（待たされない） | 26.4 秒かかった質問（LLM の応答が始まるまで 22.4 秒。モデルの読み込みを含む）の間に、`GET /v1/models` を 105 回送った。すべて 200 で、最大 0.004 秒。質問の応答の終わりまで待たされたものは無い |
| 切断に気づく | 前と同じ（気づく） | 思考の途中（送ってから 3.3 秒後）に切断 → 1.02 秒後に `rag-api` のログが「結果=切断」、1.04 秒後に Ollama のログに `cancel task`。生成は 3.7 秒・思考 1,022 字で打ち切られた（切断しなかった質問は、8〜15 秒・1,773〜5,300 字） |
| 後始末が呼ばれる | 前と同じ | 切断のログは1行だけ（2行にならない）。次の質問には、8.8 秒で答えた |
| LLM の応答が始まる前の切断（新しく測った） | コードの読みどおり。応答が始まるまでは気づかず、始まった直後に気づく | 送ってから 1.2 秒後に切断 → その 0.51 秒後（LLM の応答が始まった時点。生成を始めてから 1.33 秒）に「結果=切断」が1行（思考 0 字）。Ollama の `cancel task` も同じ時刻。この要求では、uvicorn の `POST` の行は出ない（応答を返す前に切断されたため） |
| あいだをあけた質問 | 答える | 15 秒あけて stream あり（9.4 秒）、さらに 15 秒あけて stream なし（11.4 秒）。どちらも回答が返った（anyio 4.17.0 は、10 秒使わないワーカースレッドを終了させる。終了したあとの質問）。何もしていないときのスレッドは2本 |
| 再起動 | 前と同じ | 何もしていないときの `podman restart rag-api` は 0.87 秒。そのあとの質問（stream あり 15.1 秒、なし 8.3 秒）に答えた |

- **作り直したのは `rag-api` だけ**：空実行（`podman-compose --verbose --dry-run up -d --force-recreate rag-api`）で、止めて作り直す対象が `rag-api` だけであることを見てから実行した。ollama（`f93d75d0ed31`、2026-12-16 01:52:06 作成）、weaviate（`90333ef87938`、12-16 01:52:07）、open-webui（`fc5958be0bbd`、12-19 02:19:26）は、ID も作成日時も前と同じ。`rag-api` は `f56bf4d3df9b` → `7d6b815fa7ef`（12-31 05:26:23 作成）。
- 分かったこと（「分かっている制限」に入れる）：LLM の応答が始まる前に受け手が切断しても、`rag-api` は、応答が始まるまで気づかない（版によらない、今の作り。`rag-api` は、LLM の応答の読み始めを待ってから、受け手への応答を始める）。GPU メモリの取り合いでプロンプトの処理が長いときは、その間、生成が続く。このステップでは直さない。

#### 計画の「まだ確かめられていない事項」の結果（ステップ4）

| # | 事項 | 結果 |
|---|---|---|
| 1 | ロックの結果が見込みと同じか | 同じ（7件の版が変わり、数は `rag-api` 25・ingest 23 のまま。新しく入るパッケージは無い） |
| 2 | ビルド、ライセンス、リンク先 | ビルドは通った。ライセンスの表示は 26 件とも前の版と同じ。リンク先も前と同じ3つ（上の記録） |
| 3 | authlib 1.10.0 で weaviate-client の import と接続が通るか | 通る（`scripts/verify.sh` の step2・step3 が通った） |
| 4 | anyio 4.17.0・uvicorn 0.58.0 で、stream と切断の動きが前と同じか | 同じ（上の「stream と切断の確かめ直し」） |
| 5 | `rag-api` だけが作り直されるか | そのとおり。3回とも（`up -d --force-recreate rag-api` が2回、compose を変えたあとの `up -d` が1回）、空実行で対象が `rag-api` だけであることを見てから実行した。ollama `f93d75d0ed31`、weaviate `90333ef87938`、open-webui `fc5958be0bbd` は、ID も作成日時も、ステップの最初から変わっていない |
| 6 | `./traces` の所有者と権限 | ホストの実行ユーザー（uid 1000）。ディレクトリ 755、ファイル 644。`chmod` などの調整はしていない |
| 7 | 切断・失敗のときも1行になるか | なる（下の「実機で確かめたこと」） |
| 8 | 同時の要求で行が混ざらないか | 混ざらない（実機で4件、作りものの LLM で8件） |
| 9 | 使い捨ての Open WebUI に、ブラウザと同じ形の要求を API から送れるか | 送れた。v0.14.0 の `main.py` を読んで組み立てた：新しいチャットは `parent_id` を null にして送る（チャットの ID はサーバーが決めて返す）。続きは `chat_id` と `parent_id` を付ける。どちらも `session_id`・`id`（回答のメッセージの ID）・`user_message`・`background_tasks`（題名・タグ・続きの質問を true）を付けると、裏で実行され、回答はチャットに保存される（応答は `chat_id` と `run_ids` だけ）。ブラウザそのもの（画面と WebSocket）は通していない。人の確認で見る |
| 10 | 反映後のコンテナで `timestamp` が `+09:00` になるか | なる（4-3 が毎回確かめる） |

#### 実機で確かめたこと（トレース。2026-12-31）

- 秒数は参考で、**どれも GPU メモリを取り合っている状態**での値（ほかのアプリの分を含めて 14,288〜14,341 MiB／16,303 MiB）。判定は、行の数と中身で行った。質問は、検証用のもの（3-2 と同じ）。
- 実装より前に、作りものの検索と LLM で 80 項目を確かめた（周回3）。下の表は、本物の Weaviate・Ollama での確かめ。

| 確かめたこと | 結果（トレース） | 実測（参考。GPU メモリを取り合っている状態） |
|---|---|---|
| 思考の途中で切断（stream） | 1行。結果は「切断」。思考は途中まで、本文は 0 字。ログも1行 | 送ってから 5.7 秒後に切断 → 1.0 秒後に行ができた（思考 1,928 字）。最後のイメージでも、もう1回同じ結果（5.2 秒後に切断、思考 1,904 字） |
| LLM の応答が始まる前に切断（stream） | 1行。結果は「切断」。思考 0 字。ログも1行 | 送ってから 1.2 秒後に切断 → 0.76 秒後（LLM の応答が始まった時点）に行ができた |
| Weaviate を止めて質問（stream なし・あり） | どちらも HTTP 503 のエラー応答に `trace_id` が入り、1行ずつ。結果は「失敗」、`error` に利用者へ返した文、`retrieved` と `prompt` は空。ログも1行ずつ（警告） | 4.7 秒と 4.1 秒（数秒おきに3回試してから諦める作り）。Weaviate は同じコンテナを起動し直した（2回目の確認で準備完了）。そのあとの質問には 10.6 秒で答えた |
| 同時に4件（stream あり・なしを2件ずつ） | 4行。どれも JSON として読め、利用者の値と1対1。ログも1行ずつ | Ollama が1件ずつ処理するので、18.6・24.4・32.9・41.5 秒で順に終わった |
| 使い捨ての Open WebUI から2問（計画5章） | `user` がその利用者の ID の行が2行（成功2）。`rag-api` のログの `POST /v1/chat/completions` も、その Open WebUI からは2行（ほかに `GET /v1/models` が1行）。回答から 20 秒以上たってから数えても同じ | 1問目（新しいチャット、stream あり）8.1 秒、2問目（同じチャットの続き、stream なし）12.2 秒。チャットの題名は質問の文のまま、タグ 0、続きの質問の候補 0（裏の補助機能は、3つとも true で送っても、LLM を呼ばない） |
| `user` に入る値（実物での裏づけ） | Open WebUI がサインアップのときに返した利用者の ID と同じ | — |
| 質問の処理中に `podman restart rag-api`（計画に無い確かめ。1回） | **行は残らない**（ログの質問ごとの行も出ない）。表の20 | 送ってから3秒後に再起動。`rag-api` は終了の合図のあとも応答を続けたが、10 秒で強制終了された（再起動は 10.4 秒）。受け手には、本文が届く前に接続が切れた。Ollama は、その時点で生成をやめた |

- 使い捨ての Open WebUI は、compose の open-webui と同じイメージ・同じ環境変数（17 個）で、公開ポートなし・マウントなしで起動し、確かめたあとに消した。本物の open-webui のコンテナ（`fc5958be0bbd`）と `data/open-webui` には触れていない（`webui.db` の更新時刻は、前後で同じ）。
- 検証と上の確かめで、`traces/2026-12-31.jsonl` には、06:22 の時点で 29 行ある（成功 24、切断 3、失敗 2）。そのあとも、検証を回すたびに増える。消していない（指示書13.2）。

#### 計画から変えた点（ステップ4）

| # | 変えた点 | 理由 |
|---|---|---|
| 1 | `scripts/verify.sh` の `rag-api` への補助に、環境変数が「設定されているか」だけを返すコマンド（`env-set`）を足した（計画は、ヘッダを付ける引数だけ） | 4-4 で、利用者のヘッダを JWT にまとめる設定（秘密の値）が無いことを見る。値そのものを検証の出力に写さないため |
| 2 | 4-3 に、計画の表に無い照合を足した（`retrieved` に同じ `chunk_id` が2回無い、`sources` が `retrieved` の同じ番号の文書・ページを指す、`thinking` が `answer` に混ざっていない、`latency_ms` の合計が生成以上） | 作りものの入力で判定を確かめているときに、見落としうる誤りとして出てきたため。条件を厳しくする方向の変更 |
| 3 | ログの行の形を、計画（`trace_id=…` を足す）より広く変えた。失敗も同じ形の1行にまとめ、末尾に `エラー=…` を付ける（前は、別の形の行が1〜2行）。本文が1字も無かった回答は、結果を「本文なし」ではなく「失敗」と出す | 後始末を stream あり・なしで1つにまとめ、ログとトレースを同じところで1回だけ書くようにしたため。`scripts/verify.sh` は、ログの形に頼っていない |
| 4 | 想定していないエラー（HTTP 500）と、処理の取り消しも、「失敗」として1行残す。500 の応答にも `trace_id` を入れる（計画は 502・503） | 「受け付けた要求は、結果によらず1行」を、想定していない経路でも守るため |
| 5 | トレースの中身の形（項目の名前と並び）を決める関数 `make_record` を、`ragstack/trace.py` に置いた | 形を決める側と、読んで表示する側を、同じファイルにそろえるため。書き出し先を決めて追記するのは、計画どおり `write_trace` の1つだけ |
| 6 | 使い捨ての Open WebUI への1問目は、`chat_id` を付けずに `parent_id` を null にして送った（計画は「保存したチャットを作って、`chat_id` つきで2問」） | v0.14.0 では、新しいチャットは質問の受け口が自分で作り、ID を返す作りになっていたため（ソースで確認）。2問目は、返ってきた `chat_id` を付けて、同じチャットの続きとして送った |
| 7 | 計画に無い確かめを1つ足した：質問の処理中の `podman restart rag-api`（1回） | 「分かっている制限」を、推測ではなく観察で書くため。`rag-api` の再起動だけで、ほかのコンテナには触れていない |
| 8 | ingest のイメージも作り直した（計画の3章には無い） | README の手順（`ragstack/` を変えたら ingest も作り直す）に合わせ、2つのイメージの中身をコミットの内容とそろえるため。取り込みのコードは変えていない |

#### 分かっている制限（ステップ4）

- **処理中に `rag-api` を止めると、その質問は残らない**（表の20。2026-12-31 決定：このまま。止める前の確認を、手順書に書く）：`podman restart rag-api`・`podman stop`・`podman compose down` は、10 秒待って強制終了する。それまでに終わらなかった質問は、回答もトレースも残らない。
- **stream なしの要求は、受け手が切断しても「成功」と残る**：生成が最後まで続く作り（ステップ3の制限）のままなので、トレースには回答つきの「成功」の行が残る（作りものの LLM で確認）。
- **LLM の応答が始まる前の切断**は、応答が始まった時点で「切断」と残る（それまでは気づかない。上の「stream と切断の確かめ直し」）。
- **`config` のチャンクの設定**は、`rag-api` を起動したときの `config.yaml` の値（表の18）。登録したときの値までは追えない。
- **検索までに失敗した行**は、`latency_ms` の `embedding` と `search` が null になる（合計だけ残る。埋め込みが済んでいても、内訳は残らない）。
- **トレースを書けなかったとき**（空き容量が無い、など）は、回答は返すが、その質問の行は残らない（ログに「トレースを書けなかった」の行が出る。作りものの置き場で確認）。
- **`user` は、届いたヘッダの値をそのまま残す**：`rag-api` は呼び出し元を検査しない。内部ネットワークの中にいるのは open-webui だけ、という前提（権限制御は ver0 の範囲外）。ヘッダが無い要求は `user` が null になる。
- **トレースは消さない・切り替えない**：増え続ける（1件 約 31KB）。古いファイルを消すのは人。権限は 644（表の21。2026-12-31 決定：このまま。読めるのは、ホストで置き場まで辿れる利用者。持ち込み先で絞る件は、ver1.1 の課題）。
- **一覧の並び**は、質問が終わった順の逆（同時に聞いた質問は、受け付けた順と入れ替わることがある）。Open WebUI の画面には `trace_id` が出ない。

#### 後のステップへの申し送り（ステップ4から）

- **ステップ5（評価）**：検索結果と回答は、応答の `trace_id` でトレースから取る（指示書8章）。読む関数は `ragstack/trace.py` の `find_trace(trace_id)`（戻り値は、見つけた行の並びと、読めなかった行の数。ふつうは1件）。採点に渡すのは、`answer`（回答の本文だけ。出典の行は入っていない）と、`retrieved` の各要素の `text`。回答できなかった質問は、`result` が「成功」ではない行として残る（`error` に理由）。評価を別のコンテナで動かすなら、`./traces` をそのコンテナにも渡す（置き場を知っているのは `ragstack/trace.py` だけ）。`scripts/verify.sh` を回すたびに、検証の質問の行が増える（評価の行と混ざるので、`trace_id` で引く）。
- **次にロックするとき**（表の14 の続き）：`scripts/lock.sh` の例外3行の期限（starlette 2027-01-03、authlib 01-05、anyio 01-13）。anyio の GHSA-g36m-r6gw-cj73 は、勧告の「修正版」の欄が空のまま（4.17.0 が修正版であることは、変更履歴とコードで確かめた）。未公開の GHSA-rj4j-hmqp-rh3q（anyio）と、joserfc の「同じコード」の勧告を、次の照会で読む。protobuf 7.37.1 は 2027-01-01 21:01 UTC、pypdfium2 5.16.0 は 01-04 18:23 UTC を過ぎると、決まりに合うようになる。
- **部品・ライセンス一覧（ステップ7）**：土台のイメージの tzdata 2026f-0+deb12u1 を、使っている部品に足す。
- **指示書5.3 への反映**（人）：`result`・`error`・`stream`・`sources` の4項目と、`answer` に出典の行を含めないこと（表の16）。
- **手順書（ステップ8）**：上の「手順書に書く項目」に、ステップ4で足した5行（トレースの4行と「rag-api を止めるとき」）を移す。止める前の確認（表の20）は、`rag-api` を止める手順のどれにも関わる（設定やプロンプトを変えたとき、イメージを入れ替えたとき、止めるとき）。
- **ver1.1（need-to-know、ログ分離）の課題**：
  - **持ち込み先で、トレースを読める人を絞る**（表の21。ver0 は「このまま」と決定）。いまの作り：トレースは、全プロジェクトの分が同じファイルに入る。ファイルは 644、置き場は 755（置き場は、無ければ podman-compose が作る）。所有者はホストの実行ユーザー（`rag-api` がコンテナ内の root で書くため）。読めるのは、ホストで置き場まで辿れる利用者の全員で、利用者ごと・プロジェクトごとの絞り込みは無い（`scripts/trace.sh` も、全件を表示する）。開発機は、ログインできる利用者が1人で、ホームディレクトリが 750 なので、ほかの利用者からは辿れない。持ち込み先では、リポジトリを置く場所と、利用者の数で変わる。ver1.1 で決めること：誰に読ませるか（運用の担当だけか、プロジェクトの担当ごとか）、絞り方（作るときの権限、置き場の分け方）、表示のコマンドで見せる範囲。
  - **トレースをプロジェクト単位に分けるとき**：変えるのは、`ragstack/trace.py` の `write_trace`（書く先。ファイルを作るときの権限も、ここで決まる）と `_files`（読む先）。
- **Open WebUI の版を上げるとき**：利用者のヘッダの名前と、まとめ方（JWT 化）の設定を、4-4 が見ている。受け口の作り（新しいチャットの作り方、裏の補助機能）は v0.14.0 のソースで確かめたもので、版が変わると変わりうる。
