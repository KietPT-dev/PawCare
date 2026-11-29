import argparse,pathlib,sys
import pandas as pd
from sklearn.metrics import precision_score,recall_score
sys.path.insert(0,str(pathlib.Path(__file__).parents[1]/"src"))
from pawcare_ai.risk import restore,score
p=argparse.ArgumentParser();p.add_argument("--input",default="data/generated/transactions-v2.csv");p.add_argument("--model",default="models/isolation_forest_v2.joblib");p.add_argument("--seed",type=int,default=20261127);a=p.parse_args();d=pd.read_csv(a.input);v=d.drop(d.sample(frac=.8,random_state=a.seed).index);s=score(restore(a.model)["model"],v);truth=v.scenario.ne("NORMAL");pred=s.risk_level.eq("HIGH");print({"precision":round(precision_score(truth,pred,zero_division=0),4),"recall":round(recall_score(truth,pred,zero_division=0),4),"false_positive_rate":round(((~truth)&pred).sum()/(~truth).sum(),4),"validation_rows":len(v)})
