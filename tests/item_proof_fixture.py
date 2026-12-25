import json
import hashlib


def plan(data):
    return {key: {"listComplete": True, "pieces": pieces} for key, pieces in data.items()}


def verified(queue, piece):
    artifact = queue / (piece + ".txt")
    artifact.write_bytes(b"reviewed")
    record = {"id": piece, "itemId": "X1", "dir": str(queue), "files": [artifact.name],
              "check": "test", "history": [{"rc": 0}]}
    raw = json.dumps(record).encode()
    (queue / "accepted" / (piece + ".json")).write_bytes(raw)
    bound = hashlib.sha256(raw).hexdigest()
    review = json.dumps({"piece_id": piece, "producer_record_sha256": bound}).encode()
    qc = queue / "qc" / piece
    qc.mkdir(parents=True, exist_ok=True)
    (qc / "ACCEPTANCE.json").write_bytes(review)
    (queue / "acceptance").mkdir(exist_ok=True)
    entries = [(artifact.name, hashlib.sha256(artifact.read_bytes()).hexdigest())]
    proof = {"id": piece, "status": "accepted", "producer_record_sha256": bound,
             "receipt_sha256": hashlib.sha256(review).hexdigest(),
             "acceptedHash": hashlib.sha256(json.dumps(entries).encode()).hexdigest()}
    (queue / "acceptance" / (piece + ".json")).write_text(json.dumps(proof))


def ticket(queue, name, pieces, stage="verified"):
    closed = queue / "closing" / "closed"
    closed.mkdir(exist_ok=True)
    sha = "a"*40
    records = {piece: queue / "accepted" / (piece + ".json") for piece in pieces}
    hashes = {p: hashlib.sha256(f.read_bytes()).hexdigest() for p, f in records.items() if f.exists()}
    path = closed / name
    path.write_text(json.dumps({"pieces": pieces, "sha": sha, "stage": stage,
                                "itemIds": ["X1"], "producerHashes": hashes}))
    path.with_suffix(".push.txt").write_text("PUSHED " + sha)
    path.with_suffix(".verify.txt").write_text("VERIFIED " + sha)
