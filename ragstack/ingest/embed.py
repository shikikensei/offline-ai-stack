"""埋め込み（Ollama の POST /api/embed）。

モデル名と呼び出し先は config.yaml（embedding.model、ollama.base_url）の値を受け取る。
"""

import httpx

# 1回の呼び出しで送るチャンクの数
BATCH_SIZE = 16


class EmbedError(Exception):
    """埋め込めなかった。メッセージは、そのまま利用者に見せる。"""


class Embedder:
    def __init__(self, base_url: str, model: str):
        self._model = model
        self._base_url = base_url.rstrip("/")
        # trust_env=False：プロキシなどの環境変数を見ない（内部ネットワークの中だけで通信する）
        # 読み取りの待ち時間は長めに取る（モデルが載っていないと、最初の呼び出しで読み込みが走る）
        self._client = httpx.Client(
            base_url=self._base_url,
            timeout=httpx.Timeout(600.0, connect=10.0),
            trust_env=False,
        )
        self.tokens = 0   # これまでに埋め込んだ入力のトークン数（Ollama の応答の合計）

    def close(self) -> None:
        self._client.close()

    def embed(self, texts: list[str]) -> list[list[float]]:
        """テキストを埋め込み、同じ順のベクトルを返す。"""
        vectors: list[list[float]] = []
        for i in range(0, len(texts), BATCH_SIZE):
            vectors.extend(self._embed_batch(texts[i:i + BATCH_SIZE]))
        dims = {len(v) for v in vectors}
        if len(dims) > 1:
            raise EmbedError(f"ベクトルの次元がそろっていない: {sorted(dims)}")
        return vectors

    def _embed_batch(self, texts: list[str]) -> list[list[float]]:
        # truncate=False：入力がモデルの文脈長を超えたら、黙って切り詰めずにエラーにする
        body = {"model": self._model, "input": texts, "truncate": False}
        try:
            response = self._client.post("/api/embed", json=body)
        except httpx.HTTPError as e:
            raise EmbedError(
                f"Ollama（{self._base_url}）を呼び出せなかった: {type(e).__name__}: {e}"
                "（podman compose up -d で起動しているか確かめる）") from None
        if response.status_code != 200:
            raise EmbedError(
                f"Ollama の埋め込みが HTTP {response.status_code} を返した: {response.text[:300]}")
        try:
            data = response.json()
            embeddings = data["embeddings"]
        except (ValueError, KeyError, TypeError):
            raise EmbedError("Ollama の応答に embeddings が無い") from None
        if not isinstance(embeddings, list) or len(embeddings) != len(texts):
            raise EmbedError(
                f"Ollama が返したベクトルの数が、送ったテキストの数と違う（送った数 {len(texts)}）")
        if any(not isinstance(v, list) or not v for v in embeddings):
            raise EmbedError("Ollama が空のベクトルを返した")
        count = data.get("prompt_eval_count")
        if isinstance(count, int):
            self.tokens += count
        return embeddings
