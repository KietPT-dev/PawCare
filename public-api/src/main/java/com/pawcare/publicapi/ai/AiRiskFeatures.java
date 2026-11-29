package com.pawcare.publicapi.ai;

import java.util.List;
import java.util.Map;

/** Allow-list shared by the internal AI endpoint and outbox producer. */
final class AiRiskFeatures {
    static final List<String> V1 = List.of("amount", "hourOfDay", "dayOfWeek", "accountAgeDays", "transactionCount10m", "transactionCount1h", "transactionCount24h", "amountSum24h", "priorFailedAttempts");
    static final List<String> V2 = List.of("amountVnd","amountLog","isBookingEscrow","accountAgeDays","priorPaymentCount","customerMedianAmount30d","amountToCustomerMedianRatio","hasCustomerBaseline","serviceExpectedPrice","amountToServicePriceRatio","transactionCount10m","transactionCount1h","transactionCount24h","amountSum24hBefore","minutesSincePreviousPayment","priorFailedAttempts","hourOfDay","dayOfWeek","paymentContext");
    private AiRiskFeatures() { }
    static Map<String,Object> allow(Map<String,Object> source, int version) {
        var safe=new java.util.LinkedHashMap<String,Object>();
        for (String key : version >= 2 ? V2 : V1) {
            Object value=source.get(key);
            if (value instanceof Number || ("paymentContext".equals(key) && value instanceof String)) safe.put(key, value);
        }
        return safe;
    }
    static boolean safe(Map<String,Object> source) { return source.keySet().stream().allMatch(k -> V1.contains(k) || V2.contains(k)); }
}
