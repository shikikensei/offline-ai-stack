"""出典の付与（指示書5.2）。

LLM には資料を [1]、[2]… の番号つきで渡し、根拠にした資料の番号を回答に書かせる。
ここでは、回答の本文からその番号を拾い、番号ごとに「出典：[1] <文書名> p.12」の行を作る。
見るのは回答の本文だけ（思考モードの出力は対象にしない。指示書4.3）。
番号が1つも書かれていなければ、出典は付かない（「分かりません」と答えたとき）。
"""

import re
import unicodedata

# [1]、[1, 2]、[1、2]、[1-3] のような書き方（角括弧の中が、数字と区切りだけのもの）
_BRACKET = re.compile(r"\[([0-9][0-9\s,、・\-‐–—~〜]*)\]")
# 括弧の中の1項目。「1-3」のような範囲か、数字1つ
_ITEM = re.compile(r"([0-9]+)\s*[\-‐–—~〜]\s*([0-9]+)|([0-9]+)")


def cited_numbers(answer: str, count: int) -> list[int]:
    """回答の本文に書かれた資料の番号（1〜count）を、小さい順に、重複なしで返す。

    渡した資料に無い番号（0、count より大きい数）は捨てる。範囲は、両端が 1〜count に収まるものだけ拾う。
    """
    # 全角の括弧や数字で書かれても拾えるように、半角にそろえてから探す
    text = unicodedata.normalize("NFKC", answer)
    found = set()
    for group in _BRACKET.findall(text):
        for first, last, single in _ITEM.findall(group):
            if single:
                numbers = [int(single)]
            elif 1 <= int(first) <= int(last) <= count:
                numbers = list(range(int(first), int(last) + 1))
            else:
                numbers = []
            found.update(n for n in numbers if 1 <= n <= count)
    return sorted(found)


def source_lines(hits: list, numbers: list[int]) -> list[str]:
    """番号ごとの出典の行。hits は検索結果（番号、文書名、ページを持つ）。"""
    by_number = {hit.number: hit for hit in hits}
    lines = []
    for number in numbers:
        hit = by_number[number]
        if hit.page_start == hit.page_end:
            pages = f"p.{hit.page_start}"
        else:
            pages = f"p.{hit.page_start}-{hit.page_end}"
        lines.append(f"出典：[{number}] {hit.title} {pages}")
    return lines


def sources_tail(answer: str, hits: list) -> tuple[str, list]:
    """回答の本文の後ろに付け足す文字列と、出典にしたチャンク（hits の要素。番号の順）を返す。

    出典が無ければ（"", []）。出典にしたチャンクは、トレースに残すために返す（指示書5.3）。
    """
    numbers = cited_numbers(answer, len(hits))
    lines = source_lines(hits, numbers)
    if not lines:
        return "", []
    by_number = {hit.number: hit for hit in hits}
    return "\n\n" + "\n".join(lines), [by_number[number] for number in numbers]
