from __future__ import annotations
from datetime import datetime, timezone
import numpy as np
from joblib import dump, load
from sklearn.ensemble import IsolationForest
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import RobustScaler
from . import MODEL_VERSION
from .schema import FEATURE_COLUMNS, SCHEMA_VERSION

def feature_frame(frame):
    x=frame.copy(); x["amount_sum_24h_before_log"]=np.log1p(x["amount_sum_24h_before"].clip(lower=0)); x["minutes_since_previous_payment_log"]=np.log1p(x["minutes_since_previous_payment"].clip(lower=0)); return x[FEATURE_COLUMNS]
def train(frame,seed=20261127,contamination=.02):
    model=Pipeline([("scale",RobustScaler()),("model",IsolationForest(n_estimators=250,contamination=contamination,random_state=seed))]).fit(feature_frame(frame)); raw=-model.decision_function(feature_frame(frame)); lo,hi=np.quantile(raw,[.01,.99]); model.pawcare_score_calibration_={"lower":float(lo),"upper":float(hi)}; return model
def save(model,path,seed,provenance="synthetic"):
    dump({"version":MODEL_VERSION,"schemaVersion":SCHEMA_VERSION,"seed":seed,"features":FEATURE_COLUMNS,"model":model,"metadata":{"schemaVersion":SCHEMA_VERSION,"seed":seed,"dataProvenance":provenance,"trainedAt":datetime.now(timezone.utc).isoformat(),"thresholds":{"medium":.55,"high":.75}}},path)
def restore(path): return load(path)
def score(model,frame,medium=.55,high=.75):
    c=model.pawcare_score_calibration_; raw=-model.decision_function(feature_frame(frame)); norm=np.clip((raw-c["lower"])/(c["upper"]-c["lower"]),0,1); out=frame[["transaction_id"]].copy(); out["risk_score"]=norm.round(4); levels=np.where(norm>=high,"HIGH",np.where(norm>=medium,"MEDIUM","LOW")); weak=(frame.has_customer_baseline.eq(0)|frame.prior_payment_count.lt(3)); out["risk_level"]=np.where(weak&(levels=="HIGH"),"MEDIUM",levels); out["confidence"]=np.where(weak,.35,.75)
    def explain(r):
        if not r.has_customer_baseline or r.prior_payment_count<3:return "Chưa đủ lịch sử để so sánh cá nhân"
        if r.amount_to_customer_median_ratio>=4:return f"Giá trị gấp {r.amount_to_customer_median_ratio:.1f} lần median 30 ngày"
        if r.transaction_count_10m>=8:return f"{int(r.transaction_count_10m)} giao dịch trong 10 phút"
        if r.prior_failed_attempts>=4:return f"{int(r.prior_failed_attempts)} lần thanh toán thất bại trước đó"
        return "Phù hợp với lịch sử giao dịch cá nhân"
    out["explanation"]=frame.apply(explain,axis=1); out["model_version"]=MODEL_VERSION; return out
