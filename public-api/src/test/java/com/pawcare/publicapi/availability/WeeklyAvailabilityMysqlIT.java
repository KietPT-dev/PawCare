package com.pawcare.publicapi.availability;

import com.pawcare.publicapi.web.ApiException;
import java.time.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.transaction.support.TransactionTemplate;
import static org.junit.jupiter.api.Assertions.*;

@EnabledIfEnvironmentVariable(named="PAWCARE_WEEKLY_MYSQL_TEST",matches="1")
class WeeklyAvailabilityMysqlIT {
 @Test void concurrencyAndShiftBoundaries() throws Exception {
  var ds=new DriverManagerDataSource("jdbc:mysql://127.0.0.1:3306/pawcare_booking_verify_20261212?serverTimezone=Asia/Ho_Chi_Minh","root","");
  var db=new JdbcTemplate(ds); var tx=new TransactionTemplate(new DataSourceTransactionManager(ds));
  var service=new WeeklyAvailabilityService(db); long base=System.currentTimeMillis();
  LocalDateTime start=LocalDate.now(WeeklyAvailabilityService.ZONE).plusDays(1).atTime(10,0);
  db.update("INSERT INTO providers VALUES (?,'SHOP','APPROVED',1,1),(?,'INDIVIDUAL','APPROVED',1,1)",base,base+1);
  db.update("INSERT INTO staff VALUES (?,?,1),(?,?,1),(?,?,0)",base,base,base+1,base,base+2,base);
  for(long staff: new long[]{base,base+1}) db.update("INSERT INTO provider_weekly_availability(provider_id,staff_id,weekday,is_active,start_time,end_time) VALUES(?,?,?,1,'09:00','12:00'),(?,?,?,1,'13:00','17:00')",base,staff,start.getDayOfWeek().getValue(),base,staff,start.getDayOfWeek().getValue());
  db.update("INSERT INTO provider_weekly_availability(provider_id,staff_id,weekday,is_active,start_time,end_time) VALUES (?,NULL,?,1,'09:00','17:00')",base+1,start.getDayOfWeek().getValue());
  CountDownLatch begin=new CountDownLatch(1); AtomicInteger won=new AtomicInteger();
  ExecutorService pool=Executors.newFixedThreadPool(2);
  Callable<Void> action=()->{begin.await();try {tx.executeWithoutResult(s->{service.validate(base,base,start,30,null);db.update("INSERT INTO bookings(provider_id,staff_id,status,booking_start,booking_end) VALUES(?,?,'CONFIRMED',?,?)",base,base,start,start.plusMinutes(30));});won.incrementAndGet();}catch(ApiException e){assertEquals("SLOT_TAKEN",e.code());}return null;};
  var a=pool.submit(action);var b=pool.submit(action);begin.countDown();a.get(15,TimeUnit.SECONDS);b.get(15,TimeUnit.SECONDS);pool.shutdown();assertEquals(1,won.get());
  tx.executeWithoutResult(s->service.validate(base,base+1,start,30,null));
  tx.executeWithoutResult(s->service.validate(base,base,start.plusMinutes(30),30,null));
  tx.executeWithoutResult(s->service.validate(base,base,start.plusWeeks(1),30,null));
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base,base,start.withHour(8),30,null)));
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base,base,LocalDateTime.now(WeeklyAvailabilityService.ZONE).minusMinutes(1),30,null)));
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base,base,start.withHour(12),30,null)));
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base,base+2,start,30,null)));
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base,base+100,start,30,null)));
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base,base,start.plusDays(1),30,null)));
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base,null,start,30,null)));
  tx.executeWithoutResult(s->{service.validate(base+1,null,start,30,null);db.update("INSERT INTO bookings(provider_id,staff_id,status,booking_start,booking_end) VALUES (?,NULL,'PENDING_APPROVAL',?,?)",base+1,start,start.plusMinutes(30));});
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base+1,null,start,30,null)));
  db.update("UPDATE bookings SET status='CANCELLED' WHERE provider_id=?",base+1);
  tx.executeWithoutResult(s->service.validate(base+1,null,start,30,null));
  db.update("UPDATE bookings SET status='PENDING_PAYMENT',payment_hold_expires_at=DATE_ADD(NOW(),INTERVAL 15 MINUTE) WHERE provider_id=?",base+1);
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base+1,null,start,30,null)));
  db.update("UPDATE bookings SET payment_hold_expires_at=NULL WHERE provider_id=?",base+1);
  assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base+1,null,start,30,null)));
  db.update("UPDATE bookings SET payment_hold_expires_at=DATE_SUB(NOW(),INTERVAL 1 MINUTE) WHERE provider_id=?",base+1);
  tx.executeWithoutResult(s->service.validate(base+1,null,start,30,null));
  db.update("UPDATE bookings SET status='REJECTED' WHERE provider_id=?",base+1);
  tx.executeWithoutResult(s->service.validate(base+1,null,start,30,null));
  db.update("UPDATE providers SET accepting_bookings=0 WHERE id=?",base+1);
  assertEquals("PROVIDER_CLOSED",assertThrows(ApiException.class,()->tx.executeWithoutResult(s->service.validate(base+1,null,start.plusHours(2),30,null))).code());
 }
}
