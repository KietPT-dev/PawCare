# PawCare AI risk V2

This local, decision-support pipeline uses Contract V2 and never writes to the business database. It models VND ranges for grooming/spa, clinic, hotel/escrow and wallet top-ups. Synthetic rows are local only; they are not inserted into PawCare.

Run from `ai/` after installing requirements:

```bash
PYTHONPATH=src python scripts/generate_data.py --rows 85000 --seed 20261127 && PYTHONPATH=src python scripts/train_risk.py && PYTHONPATH=src python scripts/evaluate_risk.py
```

The deterministic 80/20 split reports precision, recall and false-positive rate on synthetic validation. The model uses `amountLog` and personal/service-relative ratios, never raw `amountVnd` as a model feature. It records schema version, seed, provenance, UTC train time and thresholds in its ignored joblib metadata.

`extract_training_data.py` is optional. It runs only with all `PAWCARE_AI_TRAIN_DB_URL`, `PAWCARE_AI_TRAIN_DB_USERNAME`, and `PAWCARE_AI_TRAIN_DB_PASSWORD`; that account must be SELECT-only. It reads only sanitized `ai_training_events_v2`, never logs connection details or PII, requires `PAWCARE_AI_TRAIN_MIN_RECORDS` (default 1000), and otherwise announces synthetic fallback. Its CSV is ignored.

The worker accepts only `payloadVersion=2`; V1 or incomplete events are skipped with identifier-only logs and never stop polling. It calls internal HTTP endpoints using `PAWCARE_AI_WORKER_TOKEN`, never a database. New/low-history customers receive low confidence (`0.35`) and cannot be HIGH merely for being new. Explanations name a real deviation (for example median ratio or 10-minute burst); missing baseline says there is insufficient personal history.

Generated CSVs, models, virtual environments, `.env.local`, credentials and PII are ignored. `../scripts/start-ai-local.sh` continues to launch the V2 local model.
