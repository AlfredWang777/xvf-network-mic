"""Compare local Shandianshuo history with human-confirmed references.

Usage: python check-transcripts.py references.json
Input: [{"record_id":"...", "target":"...", "terms":["..."]}]
Supply a new recording ID with the same target to compare another run.
"""
import argparse
from difflib import SequenceMatcher
import json
import os
from pathlib import Path
import unicodedata


def normalize(text):
    text = unicodedata.normalize("NFC", text)
    chars = []
    for i, c in enumerate(text):
        if c.isspace() or c in "。，、！？；：‘’“”「」『』（）,!?;":
            continue
        if c == "." and not (0 < i < len(text)-1 and text[i-1].isalnum() and text[i+1].isalnum()):
            continue
        chars.append(c)
    return "".join(chars)


def edit_distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        nxt = [i]
        for j, y in enumerate(b, 1):
            nxt.append(min(row[j] + 1, nxt[-1] + 1, row[j-1] + (x != y)))
        row = nxt
    return row[-1]


def score(actual, target, terms, dictionary):
    heard, expected = normalize(actual), normalize(target)
    if not expected:
        raise ValueError("A nonempty confirmed target is required")
    edits = edit_distance(heard, expected)
    gaps = [{"actual": heard[i:j], "target": expected[k:l]}
            for tag, i, j, k, l in SequenceMatcher(None, heard, expected, autojunk=False).get_opcodes()
            if tag != "equal"]
    hits = []
    for term in terms:
        token = normalize(term)
        if not token or token not in expected:
            raise ValueError(f"Target is missing the specified term: {term}")
        hits.append({"term": term, "expected_count": expected.count(token),
                     "actual_count": heard.count(token), "in_current_dictionary": term in dictionary})
    return {"edits": edits, "target_characters": len(expected), "cer": edits / len(expected),
            "differences": gaps, "terms": hits}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("references", type=Path)
    default_root = Path(os.environ.get("APPDATA", ".")) / "Shandianshuo/workspace"
    parser.add_argument("--workspace", type=Path, default=default_root)
    args = parser.parse_args()
    history = json.loads((args.workspace / "history/transcriptions.json").read_bytes())["records"]
    records = {r["id"]: r for r in history}
    lines = (args.workspace / "library/DICTIONARY.md").read_text(encoding="utf-8-sig").splitlines()
    dictionary = {line.rsplit("->", 1)[-1].strip() for line in lines if line.strip() and not line.lstrip().startswith("#")}
    results = []
    for ref in json.loads(args.references.read_bytes()):
        record = records[ref["record_id"]]
        result = {"record_id": record["id"], "status": record.get("status")}
        for stage, field in (("asr", "original_text"), ("final", "text")):
            actual = record.get(field)
            result[stage] = None if actual is None else score(actual, ref["target"], ref.get("terms", []), dictionary)
        if result["asr"] is not None and result["final"] is not None:
            review = {}
            for raw, final in zip(result["asr"]["terms"], result["final"]["terms"]):
                raw_ok = raw["actual_count"] == raw["expected_count"]
                final_ok = final["actual_count"] == final["expected_count"]
                if raw_ok and final_ok:
                    reason = "correct_at_both_stages"
                elif raw_ok:
                    reason = "changed_during_polishing"
                elif final_ok:
                    reason = "corrected_during_polishing"
                elif raw["in_current_dictionary"]:
                    reason = "already_listed_review_audio_and_context"
                else:
                    reason = "review_audio_then_trial_dictionary"
                review[raw["term"]] = reason
            result["term_review"] = review
        results.append(result)
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
