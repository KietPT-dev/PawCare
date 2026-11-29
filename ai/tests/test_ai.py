import pathlib,sys
sys.path.insert(0,str(pathlib.Path(__file__).parents[1]/"src"))
from pawcare_ai.generator import generate_transactions
from pawcare_ai.risk import train,score

def test_vnd_generator_is_deterministic():
    a=generate_transactions(1000,42,.02); assert a.equals(generate_transactions(1000,42,.02)); assert a.amount_vnd.median()>50000 and "amount_vnd" not in train(a,42).feature_names_in_
def test_required_regressions():
    d=generate_transactions(4000,42,.02); m=train(d,42)
    low=d.iloc[[0]].copy(); low.loc[:,["amount_vnd","amount_log","account_age_days","prior_payment_count","has_customer_baseline","customer_median_amount_30d","amount_to_customer_median_ratio"]]=[2000,__import__('math').log1p(2000),2,0,0,0,1]; assert score(m,low).iloc[0].risk_level!="HIGH"
    normal=d[d.scenario.eq("NORMAL")].iloc[[0]]; assert score(m,normal).iloc[0].risk_level=="LOW"
    high=d[d.scenario.eq("BURST_PAYMENT")].copy(); high.loc[:,"prior_failed_attempts"]=7; high.loc[:,"amount_to_customer_median_ratio"]=8; high.loc[:,"has_customer_baseline"]=1; high.loc[:,"prior_payment_count"]=10; assert (score(m,high).risk_level=="HIGH").any()
    baseline=normal.copy(); baseline.loc[:,"amount_vnd"]=5000000; baseline.loc[:,"amount_log"]=__import__('math').log1p(5000000); baseline.loc[:,"customer_median_amount_30d"]=5000000; baseline.loc[:,"amount_to_customer_median_ratio"]=1; assert score(m,baseline).iloc[0].risk_level!="HIGH"
