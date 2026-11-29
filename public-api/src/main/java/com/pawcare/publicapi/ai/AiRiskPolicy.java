package com.pawcare.publicapi.ai;

import java.util.Map;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

/** Configuration-only safety policy: sparse history is uncertainty, not fraud. */
@Component
final class AiRiskPolicy {
 private final int minimumPrior; private final int extremeVelocity; private final int extremeFailures;
 AiRiskPolicy(@Value("${pawcare.ai.risk.minimum-prior-payments:3}") int minimumPrior,@Value("${pawcare.ai.risk.extreme-velocity-10m:6}") int extremeVelocity,@Value("${pawcare.ai.risk.extreme-failed-attempts:5}") int extremeFailures){this.minimumPrior=minimumPrior;this.extremeVelocity=extremeVelocity;this.extremeFailures=extremeFailures;}
 String cap(String submitted,Map<String,Object> f){int prior=n(f,"priorPaymentCount"),base=n(f,"hasCustomerBaseline"),velocity=n(f,"transactionCount10m"),failed=n(f,"priorFailedAttempts");return "HIGH".equals(submitted)&&(base==0||prior<minimumPrior)&&velocity<extremeVelocity&&failed<extremeFailures?"MEDIUM":submitted;} private int n(Map<String,Object>f,String k){return f.get(k) instanceof Number n?n.intValue():0;}
}
