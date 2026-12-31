"""rag-api に質問を送る（指示書8.2：GUI と同じ経路を通す）。

- Open WebUI と同じ POST /v1/chat/completions を、同じ stream ありで呼ぶ。評価専用の口は使わない。
- 利用者のヘッダに eval:<run_id> を付ける。トレースの user に残り、検証やブラウザからの質問の行と区別できる。
- 返すのは trace_id と、応答を最後（[DONE]）まで受け取れたかどうかだけ。回答と検索結果は、trace_id で
  トレースから読む（指示書8.2）。
- 標準ライブラリだけを使う。
"""

import json
import time
import urllib.error
import urllib.request
from dataclasses import dataclass

# Open WebUI が利用者の ID を載せるヘッダ。rag-api は、この値をトレースの user に書く
# （ragstack/api/app.py の USER_ID_HEADER と同じ名前。scripts/verify.sh の 4-4 が確かめている）。
USER_ID_HEADER = "X-OpenWebUI-User-Id"
USER_PREFIX = "eval:"


@dataclass(frozen=True)
class Asked:
    trace_id: str | None
    completed: bool        # [DONE] まで受け取った
    error: str | None      # 途中で分かった失敗（HTTP のエラー、応答の中の error、接続の失敗）
    seconds: float


def ask(base_url: str, model_id: str, question: str, run_id: str, timeout_sec: int) -> Asked:
    body = json.dumps({"model": model_id, "stream": True,
                       "messages": [{"role": "user", "content": question}]}).encode("utf-8")
    request = urllib.request.Request(
        base_url + "/v1/chat/completions", data=body, method="POST",
        headers={"Content-Type": "application/json", USER_ID_HEADER: USER_PREFIX + run_id})
    started = time.monotonic()
    trace_id, completed, error = None, False, None
    try:
        with urllib.request.urlopen(request, timeout=timeout_sec) as response:
            for raw in response:
                line = raw.decode("utf-8", errors="replace").strip()
                if not line.startswith("data:"):
                    continue          # 空行と、思考中に届くコメント行（: keep-alive）
                data = line[len("data:"):].strip()
                if data == "[DONE]":
                    completed = True
                    break
                try:
                    event = json.loads(data)
                except ValueError:
                    error = "応答の data: を JSON として読めなかった"
                    continue
                if isinstance(event, dict):
                    trace_id = event.get("trace_id") or trace_id
                    if event.get("error"):
                        error = "rag-api が応答の中でエラーを返した"
    except urllib.error.HTTPError as e:
        error = f"rag-api が HTTP {e.code} を返した"
        try:
            payload = json.loads(e.read().decode("utf-8", errors="replace"))
            trace_id = payload.get("trace_id") if isinstance(payload, dict) else None
        except (ValueError, OSError):
            pass
    except (urllib.error.URLError, OSError) as e:
        error = f"rag-api に届かなかった（または、応答の途中で切れた）: {type(e).__name__}: {e}"
    return Asked(trace_id=trace_id, completed=completed, error=error, seconds=time.monotonic() - started)
