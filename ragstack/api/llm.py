"""LLM の呼び出し（Ollama の POST /api/chat）。

- モデル名、呼び出し先、文脈長は config.yaml（llm.model、ollama.base_url、llm.context_length）の値を受け取る。
- 文脈長は、呼び出しのたびに options.num_ctx として渡す。compose.yaml の OLLAMA_CONTEXT_LENGTH と同じ値に
  しておけば、ほかの呼び出し元（ollama run など）と交互に呼んでも、モデルの読み込み直しは起きない。
- 思考モード（think）は指定しない（モデルの既定に任せる）。Ollama は、思考を message.thinking に、
  回答の本文を message.content に分けて返す。ここでも分けたまま扱い、混ぜない（指示書4.3）。
- 応答は、常にストリーム（1行に1つの JSON）で受け取る。
"""

import json

import httpx

# Ollama の最後の行（done: true）から控える項目
_STATS_KEYS = ("done_reason", "total_duration", "load_duration", "prompt_eval_count", "eval_count")


class LLMError(Exception):
    """LLM から回答を得られなかった。メッセージは、そのまま利用者に見せる。"""


class LLMUnavailable(LLMError):
    """LLM につながらなかった、または一時的に応じられない状態だった（少し待てば直ることがある）。"""


class ChatStream:
    """/api/chat の応答。反復すると（種類, テキスト）を順に返す。種類は "thinking"（思考）か "content"（本文）。

    最後まで読むと、stats に Ollama の集計（done_reason、eval_count など）が入る。
    使い終わったら close() する。途中でやめるときも close() する（接続を閉じると、Ollama は生成をやめる）。
    """

    def __init__(self, client: httpx.Client, response: httpx.Response, where: str):
        self._client = client
        self._response = response
        self._where = where
        self.stats: dict = {}

    def close(self) -> None:
        self._response.close()
        self._client.close()

    def __iter__(self):
        try:
            for line in self._response.iter_lines():
                if not line.strip():
                    continue
                try:
                    data = json.loads(line)
                except ValueError:
                    raise LLMError("Ollama の応答を読めなかった（JSON ではない行があった）") from None
                if not isinstance(data, dict):
                    raise LLMError("Ollama の応答を読めなかった（行の形が違う）")
                if data.get("error"):
                    raise LLMError(f"Ollama がエラーを返した: {str(data['error'])[:300]}")
                message = data.get("message")
                if isinstance(message, dict):
                    thinking, content = message.get("thinking"), message.get("content")
                    if isinstance(thinking, str) and thinking:
                        yield "thinking", thinking
                    if isinstance(content, str) and content:
                        yield "content", content
                if data.get("done"):
                    self.stats = {key: data.get(key) for key in _STATS_KEYS}
                    return
            raise LLMError("Ollama の応答が、終わりの印（done）の前に切れた")
        except httpx.HTTPError as e:
            raise LLMError(f"Ollama（{self._where}）の応答が途中で切れた: {type(e).__name__}: {e}") from None
        finally:
            self.close()


def open_chat(base_url: str, model: str, context_length: int, messages: list[dict]) -> ChatStream:
    """/api/chat を呼び、応答の読み始めまで進める。つながらなければ LLMUnavailable、断られたら LLMError。"""
    where = base_url.rstrip("/")
    # trust_env=False：プロキシなどの環境変数を見ない（内部ネットワークの中だけで通信する）
    # 読み取りの待ち時間は長めに取る（モデルが載っていないと、最初の呼び出しで読み込みが走る）
    client = httpx.Client(base_url=where, timeout=httpx.Timeout(600.0, connect=10.0), trust_env=False)
    body = {
        "model": model,
        "messages": messages,
        "stream": True,
        "options": {"num_ctx": context_length},
    }
    try:
        response = client.send(client.build_request("POST", "/api/chat", json=body), stream=True)
    except httpx.HTTPError as e:
        client.close()
        raise LLMUnavailable(
            f"Ollama（{where}）を呼び出せなかった: {type(e).__name__}: {e}"
            "（podman compose up -d で起動しているか確かめる）") from None
    if response.status_code != 200:
        try:
            detail = response.read().decode("utf-8", errors="replace")[:300]
        except httpx.HTTPError:
            detail = ""
        response.close()
        client.close()
        error = LLMUnavailable if response.status_code >= 500 else LLMError
        raise error(f"Ollama の /api/chat が HTTP {response.status_code} を返した: {detail}")
    return ChatStream(client, response, where)
