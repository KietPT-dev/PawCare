"""Internal-API-only V2 risk worker; it never connects to the database."""
import hashlib,os,pathlib,sys,time
import pandas as pd, requests
sys.path.insert(0,str(pathlib.Path(__file__).parents[1]/"src"))
from pawcare_ai.risk import restore,score
from pawcare_ai.schema import API_TO_RAW
ENABLED=os.getenv("PAWCARE_AI_ENABLED","false").lower()=="true"; BASE=os.getenv("PAWCARE_API_BASE_URL","").rstrip("/"); TOKEN=os.getenv("PAWCARE_AI_WORKER_TOKEN",""); MODEL_NAME="isolation_forest_v2"
def request(method,path,body=None):
    if not ENABLED: print(f"dry-run {method} {path}"); return None
    if not BASE or not TOKEN: raise RuntimeError("PAWCARE_API_BASE_URL and PAWCARE_AI_WORKER_TOKEN are required")
    return requests.request(method,BASE+path,json=body,headers={"X-PawCare-AI-Token":TOKEN},timeout=10)
def model_features(event):
    if event.get("payloadVersion")!=2: return None
    f=event.get("features");
    if not isinstance(f,dict): return None
    row={"transaction_id":str(event.get("eventId",""))}
    for api,local in API_TO_RAW.items():
        value=f.get(api)
        if api=="paymentContext": row[local]=str(value or "")
        elif isinstance(value,bool) or not isinstance(value,(int,float)): return None
        else: row[local]=value
    return row
def result_payload(row):
    snapshot={api:row[local] for api,local in API_TO_RAW.items()}; return {"modelName":MODEL_NAME,"modelVersion":str(row["model_version"]),"riskScore":float(row["risk_score"]),"riskLevel":str(row["risk_level"]),"confidence":float(row["confidence"]),"explanationSummary":str(row["explanation"]),"featureSnapshot":snapshot}
def run_once(model_data=None):
    response=request("GET","/api/v1/internal/ai/scoring-events")
    if response is None:return 0
    response.raise_for_status(); model_data=model_data or restore(os.getenv("PAWCARE_AI_MODEL","models/isolation_forest_v2.joblib")); seen=set(); processed=0
    for event in response.json():
        event_id=str(event.get("eventId","")); key=hashlib.sha256(event_id.encode()).hexdigest(); row=model_features(event)
        if not event_id or key in seen: continue
        if row is None: print(f"skip event={event_id}"); continue
        try: scored=score(model_data["model"],pd.DataFrame([row])).iloc[0]
        except (ValueError,KeyError): print(f"skip event={event_id}"); continue
        payload=result_payload({**row,**scored.to_dict()}); post=request("POST",f"/api/v1/internal/ai/scoring-events/{event_id}/result",payload); post.raise_for_status(); seen.add(key); processed+=1; print(f"event={event_id} level={payload['riskLevel']} confidence={payload['confidence']}")
    return processed
def main():
    interval=int(os.getenv("PAWCARE_AI_POLL_SECONDS","0")); model=None
    while True:
        try: model=model or restore(os.getenv("PAWCARE_AI_MODEL","models/isolation_forest_v2.joblib")); run_once(model)
        except requests.RequestException: print("AI worker request failed")
        if interval<=0:return
        time.sleep(interval)
if __name__=="__main__":main()
