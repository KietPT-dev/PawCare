from __future__ import annotations
import numpy as np
import pandas as pd
from .schema import RAW_COLUMNS

def generate_transactions(rows=85_000, seed=20261127, anomaly_rate=.02):
    """Deterministic non-PII VND events; this data is never inserted into a DB."""
    if rows < 100 or not .001 <= anomaly_rate <= .10: raise ValueError("rows >=100 and anomaly-rate 0.1%-10% required")
    r=np.random.default_rng(seed); ctx=r.choice(["BOOKING_ESCROW_PAYMENT","WALLET_TOP_UP"],rows,p=[.68,.32])
    bands=np.where(ctx=="BOOKING_ESCROW_PAYMENT",r.choice([180000,350000,650000,1200000],rows,p=[.30,.32,.25,.13]),r.choice([50000,100000,200000,500000],rows,p=[.28,.36,.25,.11]))
    median=np.round(bands*r.uniform(.72,1.35,rows)); amount=np.round(median*r.lognormal(0,.25,rows)/1000)*1000
    prior=r.integers(0,90,rows); base=(prior>=3).astype(int); median=np.where(base,median,0); service=np.where(ctx=="BOOKING_ESCROW_PAYMENT",bands,0)
    age=r.integers(0,1800,rows); c10=r.poisson(.18,rows); c1=c10+r.poisson(.8,rows); c24=c1+r.poisson(4,rows); failed=r.poisson(.06,rows); mins=r.integers(20,20160,rows); hour=r.integers(6,23,rows); day=r.integers(0,7,rows)
    scenario=np.full(rows,"NORMAL",object); n=round(rows*anomaly_rate); ix=r.choice(rows,n,False); labels=np.array(["BASELINE_DEVIATION","BURST_PAYMENT","REPEATED_FAILURE","NIGHT_UNUSUAL_AMOUNT","RAPID_WITHDRAWAL"]); assigned=r.choice(labels,n)
    for label in labels:
        j=ix[assigned==label]; scenario[j]=label
        if label=="BASELINE_DEVIATION": amount[j]=np.maximum(1500000,np.round(np.maximum(median[j],200000)*r.uniform(4,9,len(j))/1000)*1000)
        elif label=="BURST_PAYMENT": c10[j]=r.integers(8,16,len(j)); c1[j]=c10[j]+r.integers(4,14,len(j)); mins[j]=r.integers(0,10,len(j))
        elif label=="REPEATED_FAILURE": failed[j]=r.integers(4,9,len(j)); c10[j]=r.integers(4,10,len(j))
        elif label=="NIGHT_UNUSUAL_AMOUNT": hour[j]=r.choice([0,1,2,3,4],len(j)); amount[j]=np.maximum(900000,np.round(np.maximum(median[j],150000)*r.uniform(4,8,len(j))/1000)*1000)
        else: ctx[j]="WALLET_TOP_UP"; amount[j]=r.integers(3000000,12000000,len(j)); c10[j]=r.integers(3,9,len(j)); mins[j]=r.integers(0,8,len(j))
    ratio=np.divide(amount,np.maximum(median,1),out=np.ones(rows),where=median>0); service_ratio=np.divide(amount,np.maximum(service,1),out=np.ones(rows),where=service>0); before=np.maximum(0,amount*(c24*r.uniform(.2,.8,rows)))
    out=pd.DataFrame({"transaction_id":[f"syn-v2-{seed}-{i:06d}" for i in range(rows)],"amount_vnd":amount,"amount_log":np.log1p(amount),"is_booking_escrow":(ctx=="BOOKING_ESCROW_PAYMENT").astype(int),"account_age_days":age,"prior_payment_count":prior,"customer_median_amount_30d":median,"amount_to_customer_median_ratio":ratio,"has_customer_baseline":base,"service_expected_price":service,"amount_to_service_price_ratio":service_ratio,"transaction_count_10m":c10,"transaction_count_1h":c1,"transaction_count_24h":c24,"amount_sum_24h_before":before,"minutes_since_previous_payment":mins,"prior_failed_attempts":failed,"hour_of_day":hour,"day_of_week":day,"payment_context":ctx,"is_synthetic":True,"scenario":scenario})
    return out[RAW_COLUMNS]

def generate_growth(days=90,seed=20261127):
    r=np.random.default_rng(seed); dates=pd.date_range("2026-01-01",periods=days,freq="D"); return pd.DataFrame([{"date":str(d.date()),"table":t,"row_count":max(0,round(b+i*s+r.normal(0,s*.18)))} for t,b,s in [("wallet_transactions",900000,2600),("chat_messages",400000,1800),("notifications",550000,2100)] for i,d in enumerate(dates)])
