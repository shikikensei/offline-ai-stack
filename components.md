# 部品・ライセンス一覧

`scripts/make-components.sh` が作る。手で直さない（直すのは、人が確かめた対応表 `components-known.json`）。

- 要確認：0 件
- 不適合：0 件
- 載せた部品：コンテナイメージ 6、Python パッケージ（rag-api） 26、リンク先（rag-api） 3、同梱ライブラリ（rag-api） 0、Python パッケージ（ingest） 24、リンク先（ingest） 3、同梱ライブラリ（ingest） 1、Python パッケージ（eval） 93、リンク先（eval） 4、同梱ライブラリ（eval） 22、モデル 4、単体ツール 4

「要確認」は、ライセンスを決められなかった部品（対応表に無い、版が違う、メタデータが読めない）。「不適合」は、使ってよいライセンスの決まり（`docs/ver0-spec.md` の2章-6）に合わない部品。どちらも 0 件でなければ、持ち込む前に直す。

## コンテナイメージ

`compose.yaml` の全サービス。ライセンスは、イメージのラベルではなく、人が確かめた対応表による。

| サービス | 名称 | タグ | ダイジェスト | ライセンス | 判定 | 条件・備考 |
|---|---|---|---|---|---|---|
| ollama | docker.io/ollama/ollama | 0.40.22 | sha256:d7edb5650ebf7affccf385e66c64dd65c73bb4d49b8d56f9d1250f5873ffcc06 | MIT | 可 | NVIDIA の GPU 用ライブラリを含む。無改変のイメージとして、コンテナで使うだけ（中身を取り出さない・作り直さない）。守る使い方（2027-01-01 に人が決定。docs/progress.md の表の38）：バンドルに入れて運ぶのは自分の機械の間だけ、NVIDIA の GPU のある機械で使う、バンドルを第三者に渡さない。イメージの中で確かめた名前（/usr/lib/ollama の cuda_v12・cuda_v13・mlx_cuda_v13）を、NVIDIA の公開文書と照らした結果：①CUDA Toolkit の EULA（docs.nvidia.com/cuda/eula。v13.5 のページ）の Attachment A（再配布できるファイルの一覧）にあるもの＝libcudart、libcublas、libcublasLt、libnvJitLink、libnvrtc、libnvrtc-builtins、libcufft、libcusolver、libcusparse。②同じ一覧に無いもの＝libnvfatbin（cuda_v13）。③libcudnn（9.29.0。10 ファイル）＝cuDNN の使用許諾（v. 2022-02-22）は、実行時のファイル（.so）を再配布できるとする（ファイル名の列挙は無い）。④libnccl＝NCCL（Apache-2.0。一部 BSD）。再配布の条件（NVIDIA の GPU のある機械で使う、ファイルを改変しない、単体で配らない、など）は、配布する側（Ollama）に向けたもので、受け取った側が別の機械へ写すことについての条項は、どちらの文書にも無かった。イメージの中の版（CUDA 12.8・13.0・13.1）に当たる EULA とは照らしていない。NVIDIA の使用許諾の文書は、イメージの中に見つからなかった。法的な判断はしていない。イメージの中にあるライセンス文書は /usr/lib/ollama の直下（CUDNN_LICENSE.txt＝NVIDIA の著作権表示の付いた MIT 形式の短い文面、CUTLASS_LICENSE.txt＝BSD-3-Clause、NVTX3_LICENSE.txt＝Apache-2.0 と LLVM の例外、ほかに llama.cpp・MLX・Go などのもの）。土台は Ubuntu 24.04 で、OS のパッケージ（Vulkan・Mesa を含む）と、同梱の libgomp・libgfortran・libquadmath・OpenBLAS のライセンスは、個々には調べていない |
| weaviate | docker.io/semitechnologies/weaviate | 1.41.3 | sha256:e300d41faf1cff599b567b3120c658a5bb7edc7eef8334951316cafb2ae814c2 | BSD-3-Clause（wl/ ディレクトリは Weaviate License。右の欄） | 可 | リポジトリの wl/ ディレクトリ（企業向けの機能：シャードの自己復旧、重複を除いたバックアップ、名前空間、API キーの期限、シャードの再配置の計画）は Weaviate License で、ライセンスキーがあるときだけ有効になる。ver0 はライセンスキーを設定せず（Community Edition）、これらの機能を使わない。LICENSE_KEY・LICENSE_KEY_FILE を設定しないこと（scripts/verify.sh の 0-7 が確かめる） |
| open-webui | ghcr.io/open-webui/open-webui | v0.14.0-slim | sha256:a1f53f3eef2c36ea9881940691eeed6a99fea48288485b78a8d3eba860814a1e | Open-WebUI-License | 可（独自ライセンス。条件は右の欄） | BSD-3-Clause の3条項に、4条が付く：「Open WebUI」の名称・ロゴなどの表示を変えない・消さない・隠さない。例外は、30 日の間の利用者が 50 人以下、著作権者の書面の許可、企業向けライセンスのどれか。ver0 は表示を変えていない。以前のライセンスの部分は LICENSE_HISTORY による |
| rag-api | localhost/offline-ai-stack/rag-api | ver0 | 0588a2d7db35edb02863a353f2b08334f20d9cbfab374a95d0973046025bd389（自作イメージのため、イメージ ID） | 自作（このリポジトリのコード。ライセンスは付けていない）。土台は docker.io/library/python:3.12.16-slim-bookworm@sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64（PSF-2.0） | 可 | Python 本体のライセンス。イメージには Debian 12 のパッケージも入っている（個々のライセンスは、イメージの中の /usr/share/doc/<パッケージ>/copyright。自作コードがつながるものは、下の「リンク先」の表） |
| ingest | localhost/offline-ai-stack/ingest | ver0 | 7e3dfc5699f3706ed8ac6931ee18ca6998ec07970a902eaf22efa210df299a29（自作イメージのため、イメージ ID） | 自作（このリポジトリのコード。ライセンスは付けていない）。土台は docker.io/library/python:3.12.16-slim-bookworm@sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64（PSF-2.0） | 可 | Python 本体のライセンス。イメージには Debian 12 のパッケージも入っている（個々のライセンスは、イメージの中の /usr/share/doc/<パッケージ>/copyright。自作コードがつながるものは、下の「リンク先」の表） |
| eval | localhost/offline-ai-stack/eval | ver0 | 08805bed14d1a609a78fbfbcde0954d92b1da04f72ec7a07e7908804b08f1bbd（自作イメージのため、イメージ ID） | 自作（このリポジトリのコード。ライセンスは付けていない）。土台は docker.io/library/python:3.12.16-slim-bookworm@sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64（PSF-2.0） | 可 | Python 本体のライセンス。イメージには Debian 12 のパッケージも入っている（個々のライセンスは、イメージの中の /usr/share/doc/<パッケージ>/copyright。自作コードがつながるものは、下の「リンク先」の表） |

## Python パッケージ：rag-api

イメージ `localhost/offline-ai-stack/rag-api:ver0` に導入されているもの（Debian 12.15、Python 3.12.16）。ロックは `images/rag-api/requirements.lock`（25 件）。

| 名称 | 版 | ライセンス | 判定 | ライセンスの出どころ | 由来 |
|---|---|---|---|---|---|
| annotated-types | 0.8.0 | MIT | 可 | License-Expression | ロック |
| anyio | 4.17.0 | MIT | 可 | License-Expression | ロック |
| Authlib | 1.10.0 | BSD-3-Clause | 可 | License-Expression | ロック |
| certifi | 2026.11.20 | MPL-2.0 | 可（無改変で使用） | License の欄 | ロック |
| cffi | 2.1.1 | MIT-0 | 可 | License-Expression | ロック |
| click | 8.5.1 | BSD-3-Clause | 可 | License-Expression | ロック |
| cryptography | 51.0.1 | Apache-2.0 OR BSD-3-Clause | 可 | License-Expression | ロック |
| grpcio | 1.86.1 | Apache-2.0 | 可 | License-Expression | ロック |
| h11 | 0.16.0 | MIT | 可 | License の欄 | ロック |
| httpcore | 1.0.9 | BSD-3-Clause | 可 | License-Expression | ロック |
| httpx | 0.28.1 | BSD-3-Clause | 可 | License の欄 | ロック |
| idna | 3.22 | BSD-3-Clause | 可 | License-Expression | ロック |
| joserfc | 1.8.0 | BSD-3-Clause | 可 | License の欄 | ロック |
| packaging | 26.4 | Apache-2.0 OR BSD-2-Clause | 可 | License-Expression | ロック |
| pip | 25.0.1 | MIT | 可 | License の欄 | ロックに無い（土台のイメージのもの）。ビルドのとき（ロックのハッシュに合う wheel の導入）にだけ使い、実行時には動かさない。25.0.1 には勧告が6件ある（docs/progress.md の表の34。次にイメージを作り直すときに、イメージから消す） |
| protobuf | 7.37.0 | BSD-3-Clause | 可 | License の欄 | ロック |
| pycparser | 3.12 | BSD-3-Clause | 可 | License-Expression | ロック |
| pydantic | 2.14.4 | MIT | 可 | License-Expression | ロック |
| pydantic_core | 2.50.5 | MIT | 可 | License-Expression | ロック |
| PyYAML | 6.0.5 | MIT | 可 | License の欄 | ロック |
| starlette | 1.11.2 | BSD-3-Clause | 可 | License-Expression | ロック |
| typing_extensions | 4.16.0 | PSF-2.0 | 可 | License-Expression | ロック |
| typing-inspection | 0.4.5 | MIT | 可 | License-Expression | ロック |
| uvicorn | 0.58.0 | BSD-3-Clause | 可 | License-Expression | ロック |
| validators | 0.36.0 | MIT | 可 | License の欄 | ロック |
| weaviate-client | 4.25.1 | BSD-3-Clause | 可 | License の欄「BSD 3-clause」 | ロック |

### リンク先の実行時ライブラリ：rag-api

パッケージの共有ライブラリが動的にリンクしている、土台のイメージのライブラリ（`ldd`）。

| Debian パッケージ | 版 | ライブラリ | ライセンス | 判定 | リンクしているパッケージ |
|---|---|---|---|---|---|
| libc6 | 2.36-9+deb12u14 | libc.so.6、libdl.so.2、libm.so.6、libpthread.so.0、librt.so.1 | LGPL-2.1 以降 | 可（無改変で使用（実行時ライブラリ）） | _cffi_backend.cpython-312-x86_64-linux-gnu.so、cryptography、google、grpc、pydantic_core、yaml |
| libgcc-s1 | 12.2.0-14+deb12u1 | libgcc_s.so.1 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 可（無改変で使用（実行時ライブラリ）） | cryptography、google、grpc、pydantic_core |
| libstdc++6 | 12.2.0-14+deb12u1 | libstdc++.so.6.0.30 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 可（無改変で使用（実行時ライブラリ）） | google、grpc |

### 同梱ライブラリ：rag-api

wheel に同梱された共有ライブラリ（Python の拡張モジュールを除く）。

無い。

### Python 本体と標準モジュールのリンク先：rag-api

土台のイメージの中身。**この表は、ライセンスを判定していない**（決まりに合うかを見ていない）。ライセンスの欄は、Debian のパッケージの copyright の表記を写しただけで、個別には読んでいないものもある。要確認・不適合の件数にも数えていない（`docs/既知の制限.md` の6章）。「自作コードから import しない」と書いたものは、標準モジュール `readline`・`dbm`・`nis` のリンク先（import しないことは、検査では確かめていない）。

| Debian パッケージ | 版 | ライセンス（copyright の表記） | 判定 | リンクしているモジュール |
|---|---|---|---|---|
| libbz2-1.0 | 1.0.8-5+b1 | BSD-variant（bzip2 のライセンス） | 判定していない（土台のイメージの中身） | _bz2 |
| libc6 | 2.36-9+deb12u14 | LGPL-2.1 以降 | 判定していない（土台のイメージの中身） | _asyncio、_bisect、_blake2 ほか（77 個） |
| libcom-err2 | 1.47.0-2+b2 | GPL-2（元のソース一式の表記） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libcrypt1 | 1:4.4.33-2 | License 欄が無い（本文に LGPL・GPL・パブリックドメインの語。個別には読んでいない） | 判定していない（土台のイメージの中身） | _crypt |
| libdb5.3 | 5.3.28+dfsg2-1 | Sleepycat and BSD-3-clause | 判定していない（自作コードから import しない標準モジュールのリンク先） | _dbm |
| libffi8 | 3.4.4-1 | Expat（MIT） | 判定していない（土台のイメージの中身） | _ctypes |
| libgdbm6 | 1.23-3 | GPL-3+ | 判定していない（自作コードから import しない標準モジュールのリンク先） | _gdbm |
| libgssapi-krb5-2 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libk5crypto3 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkeyutils1 | 1.6.3-2 | GPL-2+（ライブラリ本体は LGPL-2+） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkrb5-3 | 1.20.1-2+deb12u5 | License 欄が無い（BSD 形式と MIT 形式の許諾文が中心。GPL に触れる箇所がある。個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkrb5support0 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| liblzma5 | 5.4.1-1+deb12u2 | PD（パブリックドメイン） | 判定していない（土台のイメージの中身） | _lzma |
| libncursesw6 | 6.4-4 | MIT/X11 | 判定していない（土台のイメージの中身） | _curses、_curses_panel |
| libnsl2 | 1.3.0-2 | LGPL-2.1+ と LGPL-2.1、一部が BSD-3-clause | 判定していない（土台のイメージの中身） | nis |
| libreadline8 | 8.2-1.3 | GPL-3+ | 判定していない（自作コードから import しない標準モジュールのリンク先） | readline |
| libsqlite3-0 | 3.40.1-2+deb12u2 | public-domain | 判定していない（土台のイメージの中身） | _sqlite3 |
| libssl3 | 3.0.22-1~deb12u2 | Apache-2.0 | 判定していない（土台のイメージの中身） | _hashlib、_ssl |
| libtinfo6 | 6.4-4 | MIT/X11 | 判定していない（土台のイメージの中身） | _curses、_curses_panel、readline |
| libtirpc3 | 1.3.3+ds-1 | BSD-3-Clause | 判定していない（土台のイメージの中身） | nis |
| libuuid1 | 2.38.1-5+deb12u3 | BSD-3-clause | 判定していない（土台のイメージの中身） | _uuid |
| zlib1g | 1:1.2.13.dfsg-1 | Zlib | 判定していない（土台のイメージの中身） | binascii、zlib |

## Python パッケージ：ingest

イメージ `localhost/offline-ai-stack/ingest:ver0` に導入されているもの（Debian 12.15、Python 3.12.16）。ロックは `images/ingest/requirements.lock`（23 件）。

| 名称 | 版 | ライセンス | 判定 | ライセンスの出どころ | 由来 |
|---|---|---|---|---|---|
| annotated-types | 0.8.0 | MIT | 可 | License-Expression | ロック |
| anyio | 4.17.0 | MIT | 可 | License-Expression | ロック |
| Authlib | 1.10.0 | BSD-3-Clause | 可 | License-Expression | ロック |
| certifi | 2026.11.20 | MPL-2.0 | 可（無改変で使用） | License の欄 | ロック |
| cffi | 2.1.1 | MIT-0 | 可 | License-Expression | ロック |
| cryptography | 51.0.1 | Apache-2.0 OR BSD-3-Clause | 可 | License-Expression | ロック |
| grpcio | 1.86.1 | Apache-2.0 | 可 | License-Expression | ロック |
| h11 | 0.16.0 | MIT | 可 | License の欄 | ロック |
| httpcore | 1.0.9 | BSD-3-Clause | 可 | License-Expression | ロック |
| httpx | 0.28.1 | BSD-3-Clause | 可 | License の欄 | ロック |
| idna | 3.22 | BSD-3-Clause | 可 | License-Expression | ロック |
| joserfc | 1.8.0 | BSD-3-Clause | 可 | License の欄 | ロック |
| packaging | 26.4 | Apache-2.0 OR BSD-2-Clause | 可 | License-Expression | ロック |
| pip | 25.0.1 | MIT | 可 | License の欄 | ロックに無い（土台のイメージのもの）。ビルドのとき（ロックのハッシュに合う wheel の導入）にだけ使い、実行時には動かさない。25.0.1 には勧告が6件ある（docs/progress.md の表の34。次にイメージを作り直すときに、イメージから消す） |
| protobuf | 7.37.0 | BSD-3-Clause | 可 | License の欄 | ロック |
| pycparser | 3.12 | BSD-3-Clause | 可 | License-Expression | ロック |
| pydantic | 2.14.4 | MIT | 可 | License-Expression | ロック |
| pydantic_core | 2.50.5 | MIT | 可 | License-Expression | ロック |
| pypdfium2 | 5.15.2 | Apache-2.0 OR BSD-3-Clause | 可 | 対応表（wheel の中のライセンス文書（docs/progress.md の「pypdfium2 の同梱ライセンス」）） | ロック |
| PyYAML | 6.0.5 | MIT | 可 | License の欄 | ロック |
| typing_extensions | 4.16.0 | PSF-2.0 | 可 | License-Expression | ロック |
| typing-inspection | 0.4.5 | MIT | 可 | License-Expression | ロック |
| validators | 0.36.0 | MIT | 可 | License の欄 | ロック |
| weaviate-client | 4.25.1 | BSD-3-Clause | 可 | License の欄「BSD 3-clause」 | ロック |

### リンク先の実行時ライブラリ：ingest

パッケージの共有ライブラリが動的にリンクしている、土台のイメージのライブラリ（`ldd`）。

| Debian パッケージ | 版 | ライブラリ | ライセンス | 判定 | リンクしているパッケージ |
|---|---|---|---|---|---|
| libc6 | 2.36-9+deb12u14 | libc.so.6、libdl.so.2、libm.so.6、libpthread.so.0、librt.so.1 | LGPL-2.1 以降 | 可（無改変で使用（実行時ライブラリ）） | _cffi_backend.cpython-312-x86_64-linux-gnu.so、cryptography、google、grpc、pydantic_core、pypdfium2_raw、yaml |
| libgcc-s1 | 12.2.0-14+deb12u1 | libgcc_s.so.1 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 可（無改変で使用（実行時ライブラリ）） | cryptography、google、grpc、pydantic_core、pypdfium2_raw |
| libstdc++6 | 12.2.0-14+deb12u1 | libstdc++.so.6.0.30 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 可（無改変で使用（実行時ライブラリ）） | google、grpc |

### 同梱ライブラリ：ingest

wheel に同梱された共有ライブラリ（Python の拡張モジュールを除く）。

| 置き場 | 名称 | ファイル | ライセンス | 判定 | ライセンスの出どころ |
|---|---|---|---|---|---|
| pypdfium2_raw | PDFium（FreeType、ICU、libjpeg-turbo などを静的に含む） | libpdfium.so | BSD-3-Clause | 可 | pypdfium2 の wheel の BUILD_LICENSES/（PDFium 本体は3条項の BSD。含む部品の文書は docs/progress.md の「pypdfium2 の同梱ライセンス」。例外条項の無い GPL・AGPL は無い：表の6） |

### Python 本体と標準モジュールのリンク先：ingest

土台のイメージの中身。**この表は、ライセンスを判定していない**（決まりに合うかを見ていない）。ライセンスの欄は、Debian のパッケージの copyright の表記を写しただけで、個別には読んでいないものもある。要確認・不適合の件数にも数えていない（`docs/既知の制限.md` の6章）。「自作コードから import しない」と書いたものは、標準モジュール `readline`・`dbm`・`nis` のリンク先（import しないことは、検査では確かめていない）。

| Debian パッケージ | 版 | ライセンス（copyright の表記） | 判定 | リンクしているモジュール |
|---|---|---|---|---|
| libbz2-1.0 | 1.0.8-5+b1 | BSD-variant（bzip2 のライセンス） | 判定していない（土台のイメージの中身） | _bz2 |
| libc6 | 2.36-9+deb12u14 | LGPL-2.1 以降 | 判定していない（土台のイメージの中身） | _asyncio、_bisect、_blake2 ほか（77 個） |
| libcom-err2 | 1.47.0-2+b2 | GPL-2（元のソース一式の表記） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libcrypt1 | 1:4.4.33-2 | License 欄が無い（本文に LGPL・GPL・パブリックドメインの語。個別には読んでいない） | 判定していない（土台のイメージの中身） | _crypt |
| libdb5.3 | 5.3.28+dfsg2-1 | Sleepycat and BSD-3-clause | 判定していない（自作コードから import しない標準モジュールのリンク先） | _dbm |
| libffi8 | 3.4.4-1 | Expat（MIT） | 判定していない（土台のイメージの中身） | _ctypes |
| libgdbm6 | 1.23-3 | GPL-3+ | 判定していない（自作コードから import しない標準モジュールのリンク先） | _gdbm |
| libgssapi-krb5-2 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libk5crypto3 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkeyutils1 | 1.6.3-2 | GPL-2+（ライブラリ本体は LGPL-2+） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkrb5-3 | 1.20.1-2+deb12u5 | License 欄が無い（BSD 形式と MIT 形式の許諾文が中心。GPL に触れる箇所がある。個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkrb5support0 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| liblzma5 | 5.4.1-1+deb12u2 | PD（パブリックドメイン） | 判定していない（土台のイメージの中身） | _lzma |
| libncursesw6 | 6.4-4 | MIT/X11 | 判定していない（土台のイメージの中身） | _curses、_curses_panel |
| libnsl2 | 1.3.0-2 | LGPL-2.1+ と LGPL-2.1、一部が BSD-3-clause | 判定していない（土台のイメージの中身） | nis |
| libreadline8 | 8.2-1.3 | GPL-3+ | 判定していない（自作コードから import しない標準モジュールのリンク先） | readline |
| libsqlite3-0 | 3.40.1-2+deb12u2 | public-domain | 判定していない（土台のイメージの中身） | _sqlite3 |
| libssl3 | 3.0.22-1~deb12u2 | Apache-2.0 | 判定していない（土台のイメージの中身） | _hashlib、_ssl |
| libtinfo6 | 6.4-4 | MIT/X11 | 判定していない（土台のイメージの中身） | _curses、_curses_panel、readline |
| libtirpc3 | 1.3.3+ds-1 | BSD-3-Clause | 判定していない（土台のイメージの中身） | nis |
| libuuid1 | 2.38.1-5+deb12u3 | BSD-3-clause | 判定していない（土台のイメージの中身） | _uuid |
| zlib1g | 1:1.2.13.dfsg-1 | Zlib | 判定していない（土台のイメージの中身） | binascii、zlib |

## Python パッケージ：eval

イメージ `localhost/offline-ai-stack/eval:ver0` に導入されているもの（Debian 12.15、Python 3.12.16）。ロックは `images/eval/requirements.lock`（92 件）。

| 名称 | 版 | ライセンス | 判定 | ライセンスの出どころ | 由来 |
|---|---|---|---|---|---|
| aiohappyeyeballs | 2.7.1 | PSF-2.0 | 可 | License の欄 | ロック |
| aiohttp | 3.14.5 | Apache-2.0 AND MIT | 可 | License-Expression | ロック |
| aiosignal | 1.4.0 | Apache-2.0 | 可 | License の欄「Apache 2.0」 | ロック |
| annotated-doc | 0.0.7 | MIT | 可 | License-Expression | ロック |
| annotated-types | 0.8.0 | MIT | 可 | License-Expression | ロック |
| anyio | 4.17.0 | MIT | 可 | License-Expression | ロック |
| appdirs | 1.4.4 | MIT | 可 | License の欄 | ロック |
| attrs | 26.1.0 | MIT | 可 | License-Expression | ロック |
| certifi | 2026.11.20 | MPL-2.0 | 可（無改変で使用） | License の欄 | ロック |
| charset-normalizer | 3.5.3 | MIT | 可 | License の欄 | ロック |
| click | 8.5.1 | BSD-3-Clause | 可 | License-Expression | ロック |
| datasets | 5.2.0 | Apache-2.0 | 可 | License の欄「Apache 2.0」 | ロック |
| dill | 0.4.1 | BSD-3-Clause | 可 | License の欄 | ロック |
| diskcache | 5.6.4 | Apache-2.0 | 可 | License の欄「Apache 2.0」 | ロック |
| distro | 1.9.0 | Apache-2.0 | 可 | License の欄「Apache License, Version 2.0」 | ロック |
| docstring_parser | 0.18.0 | MIT | 可 | License の欄 | ロック |
| filelock | 4.6.1 | MIT | 可 | License-Expression | ロック |
| frozenlist | 1.8.0 | Apache-2.0 | 可 | License の欄 | ロック |
| fsspec | 2026.9.0 | BSD-3-Clause | 可 | License-Expression | ロック |
| h11 | 0.16.0 | MIT | 可 | License の欄 | ロック |
| hf-xet | 1.8.2 | Apache-2.0 | 可 | License-Expression | ロック |
| httpcore | 1.0.9 | BSD-3-Clause | 可 | License-Expression | ロック |
| httpcore2 | 2.18.4 | BSD-3-Clause | 可 | License-Expression | ロック |
| httpx | 0.29.0 | BSD-3-Clause | 可 | License-Expression | ロック |
| httpx-sse | 0.4.3 | MIT | 可 | License の欄 | ロック |
| httpx2 | 2.18.4 | BSD-3-Clause AND MIT | 可 | License-Expression | ロック |
| huggingface_hub | 2.8.0 | Apache-2.0 | 可 | License の欄 | ロック |
| idna | 3.22 | BSD-3-Clause | 可 | License-Expression | ロック |
| instructor | 1.18.0 | MIT | 可 | License の欄 | ロック |
| Jinja2 | 3.1.6 | BSD-3-Clause | 可 | 対応表（wheel の中の LICENSE.txt（3条項）） | ロック |
| jiter | 0.18.0 | MIT | 可 | License-Expression | ロック |
| jsonpatch | 1.49 | BSD-3-Clause | 可 | License-Expression | ロック |
| jsonpointer | 3.12 | BSD-3-Clause | 可 | License-Expression | ロック |
| langchain | 1.7.0 | MIT | 可 | License の欄 | ロック |
| langchain-classic | 1.1.0 | MIT | 可 | License の欄 | ロック |
| langchain-community | 0.4.2 | MIT | 可 | License の欄 | ロック |
| langchain-core | 1.9.5 | MIT | 可 | License の欄 | ロック |
| langchain-openai | 1.8.10 | MIT | 可 | License の欄 | ロック |
| langchain-protocol | 0.0.22 | MIT | 可 | License の欄 | ロック |
| langchain-text-splitters | 1.2.0 | MIT | 可 | License の欄 | ロック |
| langgraph | 1.3.4 | MIT | 可 | License-Expression | ロック |
| langgraph-checkpoint | 4.4.1 | MIT | 可 | License-Expression | ロック |
| langgraph-prebuilt | 1.1.3 | MIT | 可 | License-Expression | ロック |
| langgraph-sdk | 0.4.17 | MIT | 可 | License-Expression | ロック |
| langsmith | 0.17.0 | MIT | 可 | License-Expression | ロック |
| markdown-it-py | 4.4.0 | MIT | 可 | 分類子 | ロック |
| MarkupSafe | 3.0.4 | BSD-3-Clause | 可 | License-Expression | ロック |
| mdurl | 0.1.2 | MIT | 可 | 分類子 | ロック |
| meteorjson | 3.13.0 | MPL-2.0 AND (Apache-2.0 OR MIT) | 可（無改変で使用） | License-Expression | ロック |
| multidict | 7.3.0 | Apache-2.0 | 可 | License-Expression | ロック |
| multiprocess | 0.70.19 | BSD-3-Clause | 可 | License の欄 | ロック |
| nest-asyncio | 1.6.0 | BSD-2-Clause | 可 | 対応表（wheel の中の LICENSE（BSD 2-Clause License）） | ロック |
| networkx | 3.7 | BSD-3-Clause | 可 | License-Expression | ロック |
| numpy | 2.5.5 | BSD-3-Clause AND 0BSD AND MIT AND Zlib AND CC0-1.0 | 可 | License-Expression | ロック |
| openai | 3.72.0 | Apache-2.0 | 可 | License-Expression | ロック |
| ormsgpack | 1.13.1 | Apache-2.0 OR MIT | 可 | License-Expression | ロック |
| packaging | 26.4 | Apache-2.0 OR BSD-2-Clause | 可 | License-Expression | ロック |
| pandas | 3.1.2 | BSD-3-Clause | 可 | License-Expression | ロック |
| pillow | 13.0.0 | MIT-CMU | 可 | License-Expression | ロック |
| pip | 25.0.1 | MIT | 可 | License の欄 | ロックに無い（土台のイメージのもの）。ビルドのとき（ロックのハッシュに合う wheel の導入）にだけ使い、実行時には動かさない。25.0.1 には勧告が6件ある（docs/progress.md の表の34。次にイメージを作り直すときに、イメージから消す） |
| propcache | 0.5.4 | Apache-2.0 | 可 | License の欄 | ロック |
| pyarrow | 26.0.1 | Apache-2.0 | 可 | License-Expression | ロック |
| pydantic | 2.14.4 | MIT | 可 | License-Expression | ロック |
| pydantic_core | 2.50.5 | MIT | 可 | License-Expression | ロック |
| pydantic-settings | 2.16.4 | MIT | 可 | License-Expression | ロック |
| Pygments | 2.21.0 | BSD-2-Clause | 可 | License-Expression | ロック |
| python-dateutil | 4.0.0 | BSD-3-Clause | 可 | License-Expression | ロック |
| python-dotenv | 1.2.5 | BSD-3-Clause | 可 | License-Expression | ロック |
| PyYAML | 6.0.5 | MIT | 可 | License の欄 | ロック |
| ragas | 0.4.4 | Apache-2.0 | 可 | 対応表（wheel の中の LICENSE（Apache License Version 2.0）） | ロック |
| regex | 2026.12.10 | Apache-2.0 AND CNRI-Python | 可 | License-Expression | ロック |
| requests | 2.34.2 | Apache-2.0 | 可 | License の欄 | ロック |
| requests-toolbelt | 1.0.0 | Apache-2.0 | 可 | License の欄「Apache 2.0」 | ロック |
| rich | 15.0.0 | MIT | 可 | License の欄 | ロック |
| scikit-network | 0.33.5 | BSD-3-Clause | 可 | 対応表（wheel の中の LICENSE（3条項）） | ロック |
| scipy | 1.18.1 | BSD-3-Clause | 可 | 対応表（wheel の中の LICENSE.txt（3条項）） | ロック |
| shellingham | 1.5.4 | ISC | 可 | License の欄「ISC License」 | ロック |
| sniffio | 1.3.1 | MIT OR Apache-2.0 | 可 | License の欄 | ロック |
| SQLAlchemy | 2.1.10 | MIT | 可 | License-Expression | ロック |
| tenacity | 9.2.1 | Apache-2.0 | 可 | License-Expression | ロック |
| tiktoken | 0.14.0 | MIT | 可 | 対応表（wheel の中の LICENSE（MIT License）） | ロック |
| tqdm | 4.70.2 | MPL-2.0 AND MIT | 可（無改変で使用） | License の欄 | ロック |
| truststore | 0.10.5 | MIT | 可 | License-Expression | ロック |
| typer | 0.29.4 | MIT | 可 | License-Expression | ロック |
| typing_extensions | 4.16.0 | PSF-2.0 | 可 | License-Expression | ロック |
| typing-inspection | 0.4.5 | MIT | 可 | License-Expression | ロック |
| tzdata | 2026.6 | Apache-2.0 | 可 | License の欄 | ロック |
| urllib3 | 2.8.1 | MIT | 可 | License-Expression | ロック |
| uuid_utils | 0.20.0 | BSD-3-Clause | 可 | License-Expression | ロック |
| websockets | 17.4 | BSD-3-Clause | 可 | License-Expression | ロック |
| xxhash | 4.1.0 | BSD-2-Clause | 可 | License の欄 | ロック |
| yarl | 1.25.1 | Apache-2.0 | 可 | License の欄 | ロック |
| zstandard | 0.26.0 | BSD-3-Clause | 可 | License-Expression | ロック |

### リンク先の実行時ライブラリ：eval

パッケージの共有ライブラリが動的にリンクしている、土台のイメージのライブラリ（`ldd`）。

| Debian パッケージ | 版 | ライブラリ | ライセンス | 判定 | リンクしているパッケージ |
|---|---|---|---|---|---|
| libc6 | 2.36-9+deb12u14 | libc.so.6、libdl.so.2、libm.so.6、libpthread.so.0、librt.so.1 | LGPL-2.1 以降 | 可（無改変で使用（実行時ライブラリ）） | PIL、aiohttp、charset_normalizer、frozenlist、hf_xet、jiter、markupsafe、meteorjson、multidict、numpy、numpy.libs、ormsgpack、pandas、pillow.libs、propcache、pyarrow、pydantic_core、regex、scikit_network.libs、scipy、scipy.libs、sknetwork、sqlalchemy、tiktoken、uuid_utils、websockets、xxhash、yaml、yarl、zstandard |
| libgcc-s1 | 12.2.0-14+deb12u1 | libgcc_s.so.1 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 可（無改変で使用（実行時ライブラリ）） | PIL、frozenlist、hf_xet、jiter、numpy、ormsgpack、pandas、pillow.libs、pyarrow、pydantic_core、scipy、scipy.libs、sknetwork、tiktoken、uuid_utils |
| libstdc++6 | 12.2.0-14+deb12u1 | libstdc++.so.6.0.30 | GPL-3 以降＋GCC Runtime Library Exception 3.1 | 可（無改変で使用（実行時ライブラリ）） | PIL、frozenlist、numpy、pandas、pillow.libs、pyarrow、scipy、sknetwork |
| zlib1g | 1:1.2.13.dfsg-1 | libz.so.1.2.13 | Zlib | 可 | PIL、pillow.libs、scipy、scipy.libs |

### 同梱ライブラリ：eval

wheel に同梱された共有ライブラリ（Python の拡張モジュールを除く）。

| 置き場 | 名称 | ファイル | ライセンス | 判定 | ライセンスの出どころ |
|---|---|---|---|---|---|
| numpy.libs | OpenBLAS（LAPACK と、静的に含む libgfortran） | libscipy_openblas64_-4b78795a.so | BSD-3-Clause AND BSD-3-Clause-Open-MPI AND GPL-3.0-or-later WITH GCC-exception-3.1 | 可（無改変で使用（実行時ライブラリ）） | numpy の wheel の LICENSE.txt |
| pillow.libs | libXau | libXau-154567c4.so.6.0.0 | MIT-open-group | 可 | pillow の wheel の LICENSE（XAU の節） |
| pillow.libs | libavif（AOM、dav1d、libyuv を含む） | libavif-c6062d5f.so.16.4.2 | BSD-2-Clause AND BSD-3-Clause | 可 | pillow の wheel の LICENSE（LIBAVIF、AOM、DAV1D、LIBYUV の節） |
| pillow.libs | Brotli | libbrotlicommon-53534446.so.1.2.0、libbrotlidec-7e5462ba.so.1.2.0 | MIT | 可 | pillow の wheel の LICENSE（BROTLI の節） |
| pillow.libs | FreeType | libfreetype-57f805ba.so.6.20.6 | FTL | 可 | pillow の wheel の LICENSE（FREETYPE2 の節。FTL か GPL-2 の選択で、FTL を選ぶ） |
| pillow.libs | HarfBuzz | libharfbuzz-fb49c9fc.so.0.61450.0 | HarfBuzz-Old-MIT | 可 | pillow の wheel の LICENSE（HARFBUZZ の節） |
| pillow.libs | libjpeg（libjpeg-turbo） | libjpeg-6dc8d115.so.62.4.0 | IJG | 可 | pillow の wheel の LICENSE（LIBJPEG の節） |
| pillow.libs | Little CMS | liblcms2-88eaba2f.so.2.0.19 | MIT | 可 | pillow の wheel の LICENSE（LCMS2 の節） |
| pillow.libs | liblzma（XZ Utils） | liblzma-de26b416.so.5.8.4 | Public-Domain | 可 | pillow の wheel の LICENSE（LIBLZMA の節：liblzma is in the public domain） |
| pillow.libs | OpenJPEG | libopenjp2-e530e1bf.so.2.5.4 | BSD-2-Clause | 可 | pillow の wheel の LICENSE（OPENJPEG の節） |
| pillow.libs | libpng | libpng16-1d1ba958.so.16.58.0 | libpng-2.0 | 可 | pillow の wheel の LICENSE（LIBPNG の節） |
| pillow.libs | libsharpyuv（libwebp の一部） | libsharpyuv-0066295b.so.0.1.2 | BSD-3-Clause | 可 | pillow の wheel の LICENSE（LIBWEBP の節） |
| pillow.libs | libtiff | libtiff-20b7e810.so.6.3.0 | libtiff | 可 | pillow の wheel の LICENSE（LIBTIFF の節） |
| pillow.libs | libwebp | libwebp-51b0b3f7.so.7.2.0、libwebpdemux-9fe2abcc.so.2.0.17、libwebpmux-8fb1c9f6.so.3.1.2 | BSD-3-Clause | 可 | pillow の wheel の LICENSE（LIBWEBP の節） |
| pillow.libs | libxcb | libxcb-9065bb12.so.1.1.0 | MIT | 可 | pillow の wheel の LICENSE（XCB の節） |
| pillow.libs | Zstandard | libzstd-40ad5e7e.so.1.5.7 | BSD-3-Clause | 可 | pillow の wheel の LICENSE（ZSTD の節） |
| pyarrow | Apache Arrow（C++ の本体） | libarrow.so.2600、libarrow_acero.so.2600、libarrow_compute.so.2600、libarrow_dataset.so.2600、libarrow_flight.so.2600、libarrow_python.so、libarrow_python.so.2600、libarrow_python.so.2600.1.0、libarrow_python_flight.so、libarrow_python_flight.so.2600、libarrow_python_flight.so.2600.1.0、libarrow_python_parquet_encryption.so、libarrow_python_parquet_encryption.so.2600、libarrow_python_parquet_encryption.so.2600.1.0、libarrow_s3.so.2600、libarrow_substrait.so.2600 | Apache-2.0 | 可 | pyarrow の wheel の LICENSE.txt（静的に含む第三者の部品の許諾文も、この文書にある。例外条項の無い GPL・AGPL の語は無い：docs/progress.md のステップ5） |
| pyarrow | Apache Parquet（C++ の本体） | libparquet.so.2600 | Apache-2.0 | 可 | pyarrow の wheel の LICENSE.txt |
| scikit_network.libs | libgomp（GCC の実行時ライブラリ） | libgomp-a34b3233.so.1.0.0 | GPL-3.0-or-later WITH GCC-exception-3.1 | 可（無改変で使用（実行時ライブラリ）） | wheel に記載が無い。GCC の実行時ライブラリのライセンス（docs/progress.md の表の22） |
| scipy.libs | libgfortran（GCC の実行時ライブラリ） | libgfortran-040039e1-0352e75f.so.5.0.0、libgfortran-83c28eba.so.5.0.0 | GPL-3.0-or-later WITH GCC-exception-3.1 | 可（無改変で使用（実行時ライブラリ）） | scipy の wheel の LICENSE.txt |
| scipy.libs | libquadmath | libquadmath-2284e583.so.0.0.0、libquadmath-96973f99-934c22de.so.0.0.0 | LGPL-2.1-or-later | 可（無改変で使用（実行時ライブラリ）） | scipy の wheel の LICENSE.txt |
| scipy.libs | OpenBLAS（LAPACK を含む） | libscipy_openblas-5f890258.so | BSD-3-Clause AND BSD-3-Clause-Open-MPI | 可 | scipy の wheel の LICENSE.txt |

### Python 本体と標準モジュールのリンク先：eval

土台のイメージの中身。**この表は、ライセンスを判定していない**（決まりに合うかを見ていない）。ライセンスの欄は、Debian のパッケージの copyright の表記を写しただけで、個別には読んでいないものもある。要確認・不適合の件数にも数えていない（`docs/既知の制限.md` の6章）。「自作コードから import しない」と書いたものは、標準モジュール `readline`・`dbm`・`nis` のリンク先（import しないことは、検査では確かめていない）。

| Debian パッケージ | 版 | ライセンス（copyright の表記） | 判定 | リンクしているモジュール |
|---|---|---|---|---|
| libbz2-1.0 | 1.0.8-5+b1 | BSD-variant（bzip2 のライセンス） | 判定していない（土台のイメージの中身） | _bz2 |
| libc6 | 2.36-9+deb12u14 | LGPL-2.1 以降 | 判定していない（土台のイメージの中身） | _asyncio、_bisect、_blake2 ほか（77 個） |
| libcom-err2 | 1.47.0-2+b2 | GPL-2（元のソース一式の表記） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libcrypt1 | 1:4.4.33-2 | License 欄が無い（本文に LGPL・GPL・パブリックドメインの語。個別には読んでいない） | 判定していない（土台のイメージの中身） | _crypt |
| libdb5.3 | 5.3.28+dfsg2-1 | Sleepycat and BSD-3-clause | 判定していない（自作コードから import しない標準モジュールのリンク先） | _dbm |
| libffi8 | 3.4.4-1 | Expat（MIT） | 判定していない（土台のイメージの中身） | _ctypes |
| libgdbm6 | 1.23-3 | GPL-3+ | 判定していない（自作コードから import しない標準モジュールのリンク先） | _gdbm |
| libgssapi-krb5-2 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libk5crypto3 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkeyutils1 | 1.6.3-2 | GPL-2+（ライブラリ本体は LGPL-2+） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkrb5-3 | 1.20.1-2+deb12u5 | License 欄が無い（BSD 形式と MIT 形式の許諾文が中心。GPL に触れる箇所がある。個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| libkrb5support0 | 1.20.1-2+deb12u5 | License 欄が無い（個別には読んでいない） | 判定していない（自作コードから import しない標準モジュールのリンク先） | nis |
| liblzma5 | 5.4.1-1+deb12u2 | PD（パブリックドメイン） | 判定していない（土台のイメージの中身） | _lzma |
| libncursesw6 | 6.4-4 | MIT/X11 | 判定していない（土台のイメージの中身） | _curses、_curses_panel |
| libnsl2 | 1.3.0-2 | LGPL-2.1+ と LGPL-2.1、一部が BSD-3-clause | 判定していない（土台のイメージの中身） | nis |
| libreadline8 | 8.2-1.3 | GPL-3+ | 判定していない（自作コードから import しない標準モジュールのリンク先） | readline |
| libsqlite3-0 | 3.40.1-2+deb12u2 | public-domain | 判定していない（土台のイメージの中身） | _sqlite3 |
| libssl3 | 3.0.22-1~deb12u2 | Apache-2.0 | 判定していない（土台のイメージの中身） | _hashlib、_ssl |
| libtinfo6 | 6.4-4 | MIT/X11 | 判定していない（土台のイメージの中身） | _curses、_curses_panel、readline |
| libtirpc3 | 1.3.3+ds-1 | BSD-3-Clause | 判定していない（土台のイメージの中身） | nis |
| libuuid1 | 2.38.1-5+deb12u3 | BSD-3-clause | 判定していない（土台のイメージの中身） | _uuid |
| zlib1g | 1:1.2.13.dfsg-1 | Zlib | 判定していない（土台のイメージの中身） | binascii、zlib |

## モデル

Ollama に取得済みのもの（`ollama list`）。版は ID。

| 名称 | 版（ID） | ライセンス | ファイルサイズ | 判定 | ライセンスの出どころ・条件 |
|---|---|---|---|---|---|
| bge-m3:latest | 790764642607 | MIT | 1.2 GB | 可 | license の層 |
| gemma4:12b | 6114515d63c1 | Apache-2.0 | 8.0 GB | 可 | license の層 |
| granite4.1:8b | 444af1c4b2fe | Apache-2.0 | 5.3 GB | 可 | license の層 |
| snowflake-arctic-embed2:latest | 5de93a84837d | Apache-2.0 | 1.2 GB | 可 | 対応表（Ollama の配布物に license の層が無い。配布元（Snowflake）のモデルカードの license: apache-2.0 と、配布物の template の層に入っている Apache-2.0 の全文（docs/progress.md の表の31）） |

## 単体ツール

コンテナの外で使うもの。

| 名称 | 版 | ライセンス | 判定 | 役目 | ライセンスの出どころ |
|---|---|---|---|---|---|
| podman-compose | 1.6.0 | GPL-2.0-only | 可（単体のツール・コンテナとして使うだけ） | podman-compose 本体 | License-Expression |
| python-dotenv | 1.2.5 | BSD-3-Clause | 可 | podman-compose の依存 | License-Expression |
| PyYAML | 6.0.5 | MIT | 可 | podman-compose の依存 | License の欄 |
| podman | 4.9.3 | Apache-2.0 | 可 | 前提ソフト | 対応表（公式リポジトリ containers/podman のタグ v4.9.3 の LICENSE） |
