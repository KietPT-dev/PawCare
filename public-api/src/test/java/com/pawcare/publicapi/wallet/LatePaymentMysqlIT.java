package com.pawcare.publicapi.wallet;

import com.pawcare.publicapi.bonita.BookingWorkflowOutbox;
import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.Statement;
import java.util.Map;
import java.util.concurrent.*;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.transaction.support.TransactionTemplate;
import com.pawcare.publicapi.availability.PaymentHoldExpiry;
import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.mock;

@EnabledIfEnvironmentVariable(named="PAWCARE_WEEKLY_MYSQL_TEST",matches="1")
class LatePaymentMysqlIT {
 @Test void webhookWaitingForLockRechecksTimeAfterDeadline() throws Exception {
  var ds=new DriverManagerDataSource("jdbc:mysql://127.0.0.1:3306/pawcare_weekly_schema_verify_20261212?serverTimezone=Asia/Ho_Chi_Minh","root","");
  var db=new JdbcTemplate(ds);var tx=new TransactionTemplate(new DataSourceTransactionManager(ds));long id=System.currentTimeMillis()+2000000;
  try(Connection c=ds.getConnection();Statement st=c.createStatement()) {
   st.execute("SET FOREIGN_KEY_CHECKS=0");
   st.execute("INSERT INTO user_profiles(id,full_name,role_code) VALUES ("+id+",'Isolated fixture','CUSTOMER')");
   st.execute("INSERT INTO bookings(id,customer_profile_id,pet_id,provider_id,service_id,booking_start,booking_end,status,estimated_price,payment_hold_expires_at) VALUES ("+id+","+id+",1,1,1,DATE_ADD(NOW(),INTERVAL 1 DAY),DATE_ADD(NOW(),INTERVAL 1 DAY)+INTERVAL 30 MINUTE,'PENDING_PAYMENT',50000,NOW()+INTERVAL 2 SECOND)");
   st.execute("INSERT INTO payment_deposits(id,user_id,booking_id,payment_code,amount,status) VALUES ("+id+","+id+","+id+",'PAW"+id+"',50000,'CREATED')");
  }
  var svc=new WalletService(db,mock(BookingWorkflowOutbox.class),"secret","MB","123","PawCare");
  var payload=Map.<String,Object>of("referenceCode","fixture-bank-"+id,"content","PAW"+id,"transferAmount",50000);
  var pool=Executors.newSingleThreadExecutor();
  try(Connection lock=ds.getConnection();Statement st=lock.createStatement()) {
   lock.setAutoCommit(false);st.executeQuery("SELECT id FROM bookings WHERE id="+id+" FOR UPDATE").close();
   var result=pool.submit(()->tx.execute(s->svc.processBankWebhook("secret",payload)));
   Thread.sleep(3000);lock.commit();assertEquals(true,result.get(15,TimeUnit.SECONDS).get("creditedToWallet"));
  } finally {pool.shutdown();}
 }
 @Test void onTimeWebhookHoldsEscrowExactlyOnce() throws Exception {
  var ds=new DriverManagerDataSource("jdbc:mysql://127.0.0.1:3306/pawcare_weekly_schema_verify_20261212?serverTimezone=Asia/Ho_Chi_Minh","root","");
  var db=new JdbcTemplate(ds);var tx=new TransactionTemplate(new DataSourceTransactionManager(ds));long id=System.currentTimeMillis()+1000000;
  try(Connection c=ds.getConnection();Statement st=c.createStatement()) {
   st.execute("SET FOREIGN_KEY_CHECKS=0");
   st.execute("INSERT INTO user_profiles(id,full_name,role_code) VALUES ("+id+",'Isolated fixture','CUSTOMER')");
   st.execute("INSERT INTO bookings(id,customer_profile_id,pet_id,provider_id,service_id,booking_start,booking_end,status,estimated_price,payment_hold_expires_at) VALUES ("+id+","+id+",1,1,1,DATE_ADD(NOW(),INTERVAL 1 DAY),DATE_ADD(NOW(),INTERVAL 1 DAY)+INTERVAL 30 MINUTE,'PENDING_PAYMENT',50000,NOW()+INTERVAL 15 MINUTE)");
   st.execute("INSERT INTO payment_deposits(id,user_id,booking_id,payment_code,amount,status) VALUES ("+id+","+id+","+id+",'PAW"+id+"',50000,'CREATED')");
  }
  var svc=new WalletService(db,mock(BookingWorkflowOutbox.class),"secret","MB","123","PawCare");
  var payload=Map.<String,Object>of("referenceCode","fixture-bank-"+id,"content","PAW"+id,"transferAmount",50000);
  var first=tx.execute(s->svc.processBankWebhook("secret",payload));var second=tx.execute(s->svc.processBankWebhook("secret",payload));
  assertEquals("ESCROW_HELD",first.get("status"));assertEquals(true,second.get("idempotent"));
  assertEquals("PENDING_APPROVAL",db.queryForObject("SELECT status FROM bookings WHERE id=?",String.class,id));
  assertEquals(0,new BigDecimal("50000").compareTo(db.queryForObject("SELECT locked_balance FROM wallets WHERE owner_type='USER' AND owner_id=?",BigDecimal.class,id)));
  assertEquals(1,db.queryForObject("SELECT COUNT(*) FROM wallet_transactions WHERE booking_id=? AND type='ESCROW_HOLD'",Integer.class,id));
  var extra=Map.<String,Object>of("referenceCode","fixture-extra-"+id,"content","PAW"+id,"transferAmount",25000);
  var extraPool=Executors.newFixedThreadPool(2);var gate=new CountDownLatch(1);
  Callable<Map<String,Object>> deliver=()->{gate.await();return tx.execute(s->svc.processBankWebhook("secret",extra));};
  var ea=extraPool.submit(deliver);var eb=extraPool.submit(deliver);gate.countDown();
  var extraResult=ea.get(15,TimeUnit.SECONDS);var extraRetry=eb.get(15,TimeUnit.SECONDS);extraPool.shutdown();
  assertEquals(true,extraResult.get("creditedToWallet"));assertEquals(true,extraRetry.get("creditedToWallet"));
  assertNotEquals(extraResult.get("idempotent"),extraRetry.get("idempotent"));
  assertEquals(0,new BigDecimal("25000").compareTo(db.queryForObject("SELECT available_balance FROM wallets WHERE owner_type='USER' AND owner_id=?",BigDecimal.class,id)));
  assertEquals(2,db.queryForObject("SELECT COUNT(*) FROM payment_bank_transfers WHERE payment_deposit_id=?",Integer.class,id));
 }
 @Test void expiredHoldBecomesExpiredOnlyOnce() throws Exception {
  var ds=new DriverManagerDataSource("jdbc:mysql://127.0.0.1:3306/pawcare_weekly_schema_verify_20261212?serverTimezone=Asia/Ho_Chi_Minh","root","");
  var db=new JdbcTemplate(ds);var tx=new TransactionTemplate(new DataSourceTransactionManager(ds));long id=System.currentTimeMillis()+500000;
  try(Connection c=ds.getConnection();Statement st=c.createStatement()) {
   st.execute("SET FOREIGN_KEY_CHECKS=0");
   st.execute("INSERT INTO bookings(id,customer_profile_id,pet_id,provider_id,service_id,booking_start,booking_end,status,estimated_price,payment_hold_expires_at) VALUES ("+id+",1,1,1,1,DATE_ADD(NOW(),INTERVAL 1 DAY),DATE_ADD(NOW(),INTERVAL 1 DAY)+INTERVAL 30 MINUTE,'PENDING_PAYMENT',50000,NOW()-INTERVAL 1 MINUTE)");
  }
  var expiry=new PaymentHoldExpiry(db,tx);expiry.expire();expiry.expire();
  assertEquals("EXPIRED",db.queryForObject("SELECT status FROM bookings WHERE id=?",String.class,id));
  assertEquals(1,db.queryForObject("SELECT COUNT(*) FROM booking_status_history WHERE booking_id=? AND new_status='EXPIRED'",Integer.class,id));
 }
 @Test void lateWebhookIsCreditedExactlyOnceAndBookingStaysExpired() throws Exception {
  var ds=new DriverManagerDataSource("jdbc:mysql://127.0.0.1:3306/pawcare_weekly_schema_verify_20261212?serverTimezone=Asia/Ho_Chi_Minh","root","");
  var db=new JdbcTemplate(ds);var tx=new TransactionTemplate(new DataSourceTransactionManager(ds));long id=System.currentTimeMillis();
  try(Connection c=ds.getConnection();Statement st=c.createStatement()) {
   st.execute("SET FOREIGN_KEY_CHECKS=0");
   st.execute("INSERT INTO user_profiles(id,full_name,role_code) VALUES ("+id+",'Isolated fixture','CUSTOMER')");
   st.execute("INSERT INTO bookings(id,customer_profile_id,pet_id,provider_id,service_id,booking_start,booking_end,status,estimated_price,payment_hold_expires_at) VALUES ("+id+","+id+",1,1,1,DATE_ADD(NOW(),INTERVAL 1 DAY),DATE_ADD(NOW(),INTERVAL 1 DAY)+INTERVAL 30 MINUTE,'PENDING_PAYMENT',50000,NOW()-INTERVAL 1 MINUTE)");
   st.execute("INSERT INTO payment_deposits(id,user_id,booking_id,payment_code,amount,status) VALUES ("+id+","+id+","+id+",'PAW"+id+"',50000,'CREATED')");
  }
  var svc=new WalletService(db,mock(BookingWorkflowOutbox.class),"secret","MB","123","PawCare");
  var payload=Map.<String,Object>of("referenceCode","fixture-bank-"+id,"content","PAW"+id,"transferAmount",50000);
  var expiry=new PaymentHoldExpiry(db,tx);
  var pool=Executors.newFixedThreadPool(2);var start=new CountDownLatch(1);
  var a=pool.submit(()->{ start.await(); return tx.execute(s->svc.processBankWebhook("secret",payload)); });
  var b=pool.submit(()->{ start.await(); expiry.expire(); return null; });
  start.countDown();var first=a.get(15,TimeUnit.SECONDS);b.get(15,TimeUnit.SECONDS);pool.shutdown();
  var second=tx.execute(s->svc.processBankWebhook("secret",payload));
  assertEquals(true,first.get("creditedToWallet"));assertEquals(true,second.get("idempotent"));
  assertEquals("EXPIRED",db.queryForObject("SELECT status FROM bookings WHERE id=?",String.class,id));
  assertEquals(0,new BigDecimal("50000").compareTo(db.queryForObject("SELECT available_balance FROM wallets WHERE owner_type='USER' AND owner_id=?",BigDecimal.class,id)));
  assertEquals(1,db.queryForObject("SELECT COUNT(*) FROM wallet_transactions WHERE booking_id=? AND type='DEPOSIT'",Integer.class,id));
  assertEquals(0,db.queryForObject("SELECT COUNT(*) FROM wallet_transactions WHERE booking_id=? AND type='ESCROW_HOLD'",Integer.class,id));
 }
}
