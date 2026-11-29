import argparse,pathlib,sys
import pandas as pd
sys.path.insert(0,str(pathlib.Path(__file__).parents[1]/"src"))
from pawcare_ai.risk import train,save
p=argparse.ArgumentParser();p.add_argument("--input",default="data/generated/transactions-v2.csv");p.add_argument("--model",default="models/isolation_forest_v2.joblib");p.add_argument("--seed",type=int,default=20261127);p.add_argument("--db-ratio",type=float,default=0);a=p.parse_args();d=pd.read_csv(a.input);tr=d.sample(frac=.8,random_state=a.seed);pathlib.Path(a.model).parent.mkdir(parents=True,exist_ok=True);save(train(tr,a.seed),a.model,a.seed,"synthetic" if not a.db_ratio else f"synthetic+sanitized_db ratio={a.db_ratio}");print(f"model_saved={a.model} train_rows={len(tr)} validation_rows={len(d)-len(tr)}")
