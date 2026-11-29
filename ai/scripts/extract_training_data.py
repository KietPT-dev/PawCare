"""Read only the sanitized V2 view; credentials and rows are never printed."""
import os, pathlib, sys
from urllib.parse import urlparse
import pandas as pd
sys.path.insert(0,str(pathlib.Path(__file__).parents[1]/"src"))
from pawcare_ai.schema import API_TO_RAW, RAW_COLUMNS

required=("PAWCARE_AI_TRAIN_DB_URL","PAWCARE_AI_TRAIN_DB_USERNAME","PAWCARE_AI_TRAIN_DB_PASSWORD")
if not all(os.getenv(k) for k in required):
    print("training DB not configured; fallback=synthetic"); raise SystemExit(0)
url=urlparse(os.environ[required[0]])
if url.scheme not in ("mysql","mysql+pymysql") or not url.hostname: raise SystemExit("invalid training DB configuration")
import pymysql
conn=pymysql.connect(host=url.hostname,port=url.port or 3306,user=os.environ[required[1]],password=os.environ[required[2]],database=url.path.lstrip("/"),read_timeout=20,write_timeout=20)
try:
    raw=pd.read_sql("SELECT feature_snapshot FROM ai_training_events_v2",conn)
finally: conn.close()
minimum=int(os.getenv("PAWCARE_AI_TRAIN_MIN_RECORDS","1000"))
if len(raw)<minimum: print(f"training DB rows={len(raw)} below minimum={minimum}; fallback=synthetic"); raise SystemExit(0)
events=pd.json_normalize(raw.feature_snapshot).rename(columns=API_TO_RAW); events["transaction_id"]=[f"db-v2-{i}" for i in range(len(events))]; events["is_synthetic"]=False; events["scenario"]="UNKNOWN"
for col in RAW_COLUMNS:
    if col not in events: events[col]=0
out=pathlib.Path(os.getenv("PAWCARE_AI_TRAIN_OUTPUT","data/generated/sanitized-db-v2.csv")); out.parent.mkdir(parents=True,exist_ok=True); events[RAW_COLUMNS].to_csv(out,index=False); print(f"sanitized_training_rows={len(events)} output={out}")
